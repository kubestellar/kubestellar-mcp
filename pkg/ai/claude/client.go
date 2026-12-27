package claude

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"time"

	"k8s.io/klog/v2"

	"github.com/kubestellar/kubestellar-mcp/pkg/metrics"
)

// ErrAPIResponse is the sentinel wrapped into the error returned when the
// Claude API responds with a non-200 status (e.g. rate limiting, auth
// failure, server error). It is an alias of metrics.ErrAIAPIResponse -
// the sentinel lives below the classifier, so metrics.ClassifyError
// itself produces the ai_api error kind from it and callers may keep
// checking this name with errors.Is (kubestellar-mcp#1786).
var ErrAPIResponse = metrics.ErrAIAPIResponse

// marshalRequest is the JSON encoder sendRequest uses to serialize the
// provider request. It is a package-level variable (the same seam shape
// pkg/cmd/ai/query.go uses for newClaudeQueryClient) so tests can drive
// the marshal-error branch of sendRequest: Request's fields are all
// marshalable, so the arm is otherwise unreachable through any input.
// Production code always uses json.Marshal.
var marshalRequest = json.Marshal

const (
	DefaultBaseURL = "https://api.anthropic.com/v1"
	DefaultModel   = "claude-sonnet-4-20250514"

	// providerName is the bounded, closed metrics label for this AI
	// provider. It must stay a fixed constant - never the user-configurable
	// model string - so the "provider" label cannot grow unbounded.
	providerName = "claude"
)

// Client is a Claude API client
type Client struct {
	apiKey     string
	baseURL    string
	model      string
	httpClient *http.Client
}

// Message represents a conversation message
type Message struct {
	Role    string `json:"role"`
	Content string `json:"content"`
}

// Request represents a Claude API request
type Request struct {
	Model     string    `json:"model"`
	MaxTokens int       `json:"max_tokens"`
	System    string    `json:"system,omitempty"`
	Messages  []Message `json:"messages"`
}

// Response represents a Claude API response
type Response struct {
	ID           string         `json:"id"`
	Type         string         `json:"type"`
	Role         string         `json:"role"`
	Content      []ContentBlock `json:"content"`
	Model        string         `json:"model"`
	StopReason   string         `json:"stop_reason"`
	StopSequence string         `json:"stop_sequence"`
	Usage        Usage          `json:"usage"`
}

// ContentBlock represents a content block in the response
type ContentBlock struct {
	Type string `json:"type"`
	Text string `json:"text"`
}

// Usage represents token usage
type Usage struct {
	InputTokens  int `json:"input_tokens"`
	OutputTokens int `json:"output_tokens"`
}

// ErrorResponse represents an API error
type ErrorResponse struct {
	Type  string `json:"type"`
	Error struct {
		Type    string `json:"type"`
		Message string `json:"message"`
	} `json:"error"`
}

// ClientOption configures the client
type ClientOption func(*Client)

// WithBaseURL sets a custom base URL
func WithBaseURL(url string) ClientOption {
	return func(c *Client) {
		c.baseURL = url
	}
}

// WithModel sets the model to use
func WithModel(model string) ClientOption {
	return func(c *Client) {
		c.model = model
	}
}

// WithHTTPClient sets a custom HTTP client
func WithHTTPClient(httpClient *http.Client) ClientOption {
	return func(c *Client) {
		c.httpClient = httpClient
	}
}

// NewClient creates a new Claude client
func NewClient(opts ...ClientOption) (*Client, error) {
	apiKey := os.Getenv("ANTHROPIC_API_KEY")
	if apiKey == "" {
		return nil, fmt.Errorf("ANTHROPIC_API_KEY environment variable not set")
	}

	c := &Client{
		apiKey:  apiKey,
		baseURL: DefaultBaseURL,
		model:   DefaultModel,
		httpClient: &http.Client{
			Timeout: 120 * time.Second,
		},
	}

	for _, opt := range opts {
		opt(c)
	}

	return c, nil
}

// Query sends a query to Claude and returns the response
func (c *Client) Query(ctx context.Context, systemPrompt, userQuery string) (string, error) {
	req := Request{
		Model:     c.model,
		MaxTokens: 4096,
		System:    systemPrompt,
		Messages: []Message{
			{Role: "user", Content: userQuery},
		},
	}

	return c.sendRequest(ctx, req)
}

// Chat sends a multi-turn conversation to Claude
func (c *Client) Chat(ctx context.Context, systemPrompt string, messages []Message) (string, error) {
	req := Request{
		Model:     c.model,
		MaxTokens: 4096,
		System:    systemPrompt,
		Messages:  messages,
	}

	return c.sendRequest(ctx, req)
}

func (c *Client) sendRequest(ctx context.Context, req Request) (result string, err error) {
	start := time.Now()
	defer func() {
		duration := time.Since(start)
		metrics.RecordAIQuery(providerName, duration, err, metrics.ClassifyError(err))

		// Structured, bounded lifecycle logging: provider is a fixed
		// constant (never the user-configurable model string) and no raw
		// error text or request/response content is logged, so this cannot
		// leak API keys or grow unbounded - mirrors the tool-call lifecycle
		// logging in pkg/mcp/server.
		if err != nil {
			klog.Errorf("ai query failed: provider=%s duration=%s", providerName, duration)
		} else {
			klog.V(2).Infof("ai query succeeded: provider=%s duration=%s", providerName, duration)
		}
	}()

	body, err := marshalRequest(req)
	if err != nil {
		return "", fmt.Errorf("failed to marshal request: %w", err)
	}

	httpReq, err := http.NewRequestWithContext(ctx, "POST", c.baseURL+"/messages", bytes.NewReader(body))
	if err != nil {
		return "", fmt.Errorf("failed to create request: %w", err)
	}

	httpReq.Header.Set("Content-Type", "application/json")
	httpReq.Header.Set("x-api-key", c.apiKey)
	httpReq.Header.Set("anthropic-version", "2023-06-01")

	resp, err := c.httpClient.Do(httpReq)
	if err != nil {
		return "", fmt.Errorf("failed to send request: %w", err)
	}
	defer func() {
		_ = resp.Body.Close()
	}()

	respBody, err := io.ReadAll(resp.Body)
	if err != nil {
		return "", fmt.Errorf("failed to read response: %w", err)
	}

	if resp.StatusCode != http.StatusOK {
		// Subdivide the ai_api population by why the provider rejected
		// the request (metrics.RecordAIQueryErrorStatus,
		// kubestellar-mcp#1848): the status code
		// is in hand here and nowhere else on the error path - the
		// sentinel the defer classifies on carries no code, so without
		// this call every non-2xx rejection lands on
		// error_kind="ai_api" with no series telling a 429 (back off and
		// retry) from a 401 (fix the credential) from a 5xx (provider
		// outage, read the status page). ClassifyAIStatus maps the code
		// to a closed enum before it reaches a label, never the raw
		// code or body.
		metrics.RecordAIQueryErrorStatus(providerName, resp.StatusCode)
		var errResp ErrorResponse
		if err := json.Unmarshal(respBody, &errResp); err != nil {
			return "", fmt.Errorf("API error (status %d): %s: %w", resp.StatusCode, string(respBody), ErrAPIResponse)
		}
		return "", fmt.Errorf("API error: %s - %s: %w", errResp.Error.Type, errResp.Error.Message, ErrAPIResponse)
	}

	var apiResp Response
	if err := json.Unmarshal(respBody, &apiResp); err != nil {
		return "", fmt.Errorf("failed to parse response: %w", err)
	}

	if len(apiResp.Content) == 0 {
		return "", fmt.Errorf("empty response from API")
	}

	// Concatenate all text content blocks
	for _, block := range apiResp.Content {
		if block.Type == "text" {
			result += block.Text
		}
	}

	return result, nil
}

// GetModel returns the current model
func (c *Client) GetModel() string {
	return c.model
}
