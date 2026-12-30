package cluster

import (
	"os"
	"path/filepath"
	"testing"
	"time"

	"k8s.io/client-go/tools/clientcmd"
	clientcmdapi "k8s.io/client-go/tools/clientcmd/api"
)

// writeKubeconfigAt writes a kubeconfig with the given contexts at exactly
// path, so a test can rewrite the same file a Discoverer is pointed at (the
// mutation the snapshot's freshness contract must observe: a cache that
// never expires would keep serving the pre-edit set forever,
// kubestellar-mcp#1790).
func writeKubeconfigAt(t *testing.T, path string, contexts map[string]string, currentContext string) {
	t.Helper()

	config := clientcmdapi.NewConfig()
	config.CurrentContext = currentContext
	for name, server := range contexts {
		config.Contexts[name] = &clientcmdapi.Context{Cluster: name, AuthInfo: name}
		config.Clusters[name] = &clientcmdapi.Cluster{Server: server}
		config.AuthInfos[name] = &clientcmdapi.AuthInfo{}
	}

	if err := clientcmd.WriteToFile(*config, path); err != nil {
		t.Fatalf("WriteToFile() error = %v", err)
	}
}

// TestDiscoverClustersSnapshotSkipsSecondRead pins the snapshot's core
// contract: within the TTL, a second DiscoverClusters call must not
// re-read the kubeconfig from disk (kubestellar-mcp#1790). The read is
// observed by rewriting the kubeconfig between the two calls: a cached
// second call returns the FIRST call's cluster set (the snapshot) while
// an uncached one returns the second file's set. Before #1790, every
// tools/call that named a cluster re-read and re-parsed the kubeconfig
// on this path.
func TestDiscoverClustersSnapshotSkipsSecondRead(t *testing.T) {
	path := filepath.Join(t.TempDir(), "config")
	writeKubeconfigAt(t, path, map[string]string{
		"alpha": "https://alpha.example.com",
	}, "alpha")

	d := NewDiscoverer(path)

	first, err := d.DiscoverClusters("kubeconfig")
	if err != nil {
		t.Fatalf("first DiscoverClusters() error = %v", err)
	}
	if len(first) != 1 || first[0].Name != "alpha" {
		t.Fatalf("first discovery = %#v, want alpha", first)
	}

	// Edit the kubeconfig: add a second context.
	writeKubeconfigAt(t, path, map[string]string{
		"alpha": "https://alpha.example.com",
		"beta":  "https://beta.example.com",
	}, "alpha")

	second, err := d.DiscoverClusters("kubeconfig")
	if err != nil {
		t.Fatalf("second DiscoverClusters() error = %v", err)
	}

	if len(second) != 1 || second[0].Name != "alpha" {
		t.Fatalf("second discovery within TTL returned %#v, want the cached single alpha set (the snapshot must not re-read the kubeconfig within its TTL, #1790)", second)
	}
}

// TestDiscoverClustersSnapshotRefreshesAfterTTL pins the freshness half:
// once the TTL has elapsed, discovery must observe the edited kubeconfig
// again, so an operator's edit lands within TTL + one call rather than
// never (#1790's invariant: the bound is never older than the most
// recent successful discovery plus TTL).
func TestDiscoverClustersSnapshotRefreshesAfterTTL(t *testing.T) {
	path := filepath.Join(t.TempDir(), "config")
	writeKubeconfigAt(t, path, map[string]string{
		"alpha": "https://alpha.example.com",
	}, "alpha")

	d := NewDiscoverer(path)
	d.SetSnapshotTTL(20 * time.Millisecond)

	if _, err := d.DiscoverClusters("kubeconfig"); err != nil {
		t.Fatalf("first DiscoverClusters() error = %v", err)
	}

	writeKubeconfigAt(t, path, map[string]string{
		"alpha": "https://alpha.example.com",
		"beta":  "https://beta.example.com",
	}, "alpha")

	time.Sleep(60 * time.Millisecond)

	refreshed, err := d.DiscoverClusters("kubeconfig")
	if err != nil {
		t.Fatalf("post-TTL DiscoverClusters() error = %v", err)
	}
	if len(refreshed) != 2 {
		t.Fatalf("post-TTL discovery returned %d clusters, want 2 (the snapshot must refresh after the TTL)", len(refreshed))
	}
}

// TestDiscoverClustersSnapshotIsPerSource pins that the cache is keyed by
// source: an "all" discovery must not serve a "kubeconfig"-only snapshot
// (or vice versa), because "all" is the documented union contract and a
// future kubestellar arm would widen it silently if the cache collapsed
// the two keys.
func TestDiscoverClustersSnapshotIsPerSource(t *testing.T) {
	path := filepath.Join(t.TempDir(), "config")
	writeKubeconfigAt(t, path, map[string]string{
		"alpha": "https://alpha.example.com",
	}, "alpha")

	d := NewDiscoverer(path)
	d.SetSnapshotTTL(time.Hour) // long enough that only the key can miss

	if _, err := d.DiscoverClusters("kubeconfig"); err != nil {
		t.Fatalf("kubeconfig DiscoverClusters() error = %v", err)
	}

	// Rewrite the file so a fresh "all" walk would observe a different set.
	writeKubeconfigAt(t, path, map[string]string{
		"alpha": "https://alpha.example.com",
		"beta":  "https://beta.example.com",
	}, "alpha")

	all, err := d.DiscoverClusters("all")
	if err != nil {
		t.Fatalf("all DiscoverClusters() error = %v", err)
	}
	if len(all) != 2 {
		t.Fatalf("all discovery returned %d clusters, want 2 (the snapshot must be keyed per source, not shared across sources)", len(all))
	}
}

// TestDiscoverClustersSnapshotFailureKeepsLastGood pins the degradation
// contract: a discovery failure after a successful snapshot must keep the
// last good set for label bounding rather than collapsing to nothing (the
// same degradation registerDiscoveredClusters logs and continues past,
// #1790's invariant). A broken kubeconfig after a good discovery leaves
// KnownClusterNames reporting the last good set.
func TestDiscoverClustersSnapshotFailureKeepsLastGood(t *testing.T) {
	path := filepath.Join(t.TempDir(), "config")
	writeKubeconfigAt(t, path, map[string]string{
		"alpha": "https://alpha.example.com",
	}, "alpha")

	d := NewDiscoverer(path)

	if _, err := d.DiscoverClusters("kubeconfig"); err != nil {
		t.Fatalf("first DiscoverClusters() error = %v", err)
	}

	// Break the kubeconfig on disk.
	if err := os.WriteFile(path, []byte("clusters: ["), 0o600); err != nil {
		t.Fatalf("WriteFile() error = %v", err)
	}

	known := d.KnownClusterNames()
	if len(known) != 1 || known[0] != "alpha" {
		t.Fatalf("KnownClusterNames() after a failed refresh = %#v, want the last good [alpha]", known)
	}
}

// TestDiscoverClustersSnapshotCopyIsDefensive pins that a caller cannot
// mutate the cached snapshot through a returned slice: the second call
// within TTL must see the same set the first call returned even after
// the first caller edited its copy.
func TestDiscoverClustersSnapshotCopyIsDefensive(t *testing.T) {
	path := filepath.Join(t.TempDir(), "config")
	writeKubeconfigAt(t, path, map[string]string{
		"alpha": "https://alpha.example.com",
	}, "alpha")

	d := NewDiscoverer(path)
	d.SetSnapshotTTL(time.Hour)

	first, err := d.DiscoverClusters("kubeconfig")
	if err != nil {
		t.Fatalf("first DiscoverClusters() error = %v", err)
	}
	first[0].Name = "mutated"

	second, err := d.DiscoverClusters("kubeconfig")
	if err != nil {
		t.Fatalf("second DiscoverClusters() error = %v", err)
	}
	if len(second) != 1 || second[0].Name != "alpha" {
		t.Fatalf("second discovery saw %#v, want the unmutated alpha set (the snapshot must hand out copies)", second)
	}
}

// TestKnownClusterNamesColdProcessIsNil pins the cold-start read: a
// Discoverer whose first discovery has not run (or has never succeeded)
// reports no names, so the bounded-label path degrades to "other" exactly
// as a process with no registration does - the degraded read must never
// manufacture a set (#1790).
func TestKnownClusterNamesColdProcessIsNil(t *testing.T) {
	path := filepath.Join(t.TempDir(), "config")
	writeKubeconfigAt(t, path, map[string]string{
		"alpha": "https://alpha.example.com",
	}, "alpha")

	d := NewDiscoverer(path)
	if known := d.KnownClusterNames(); known != nil {
		t.Fatalf("KnownClusterNames() before any discovery = %#v, want nil (cold process reports nothing)", known)
	}
}

// TestDiscoverClustersDefaultTTLServesSecondCall pins the snapshot's
// default window (snapshotTTL, no SetSnapshotTTL override): two
// back-to-back calls must serve the first call's set - the kubeconfig is
// rewritten between them, so a second disk read would return the edited
// set instead. This is the production path every tools/call takes; the
// other snapshot tests pin their windows through SetSnapshotTTL.
func TestDiscoverClustersDefaultTTLServesSecondCall(t *testing.T) {
	path := filepath.Join(t.TempDir(), "config")
	writeKubeconfigAt(t, path, map[string]string{
		"alpha": "https://alpha.example.com",
	}, "alpha")

	d := NewDiscoverer(path)

	first, err := d.DiscoverClusters("kubeconfig")
	if err != nil {
		t.Fatalf("first DiscoverClusters() error = %v", err)
	}
	if len(first) != 1 || first[0].Name != "alpha" {
		t.Fatalf("first DiscoverClusters() = %#v, want the alpha set", first)
	}

	// Rewrite the kubeconfig: a cached second call still serves alpha.
	writeKubeconfigAt(t, path, map[string]string{
		"beta": "https://beta.example.com",
	}, "beta")

	second, err := d.DiscoverClusters("kubeconfig")
	if err != nil {
		t.Fatalf("second DiscoverClusters() error = %v", err)
	}
	if len(second) != 1 || second[0].Name != "alpha" {
		t.Fatalf("second DiscoverClusters() = %#v, want the cached alpha set (the default TTL must serve the snapshot)", second)
	}
}
