#!/bin/bash
# scripts/__tests__/startup-failure-patrol.label.test.sh
#
# The ensure-label sections (67-72): the incident-template labeling half.
# Part of the startup-failure-patrol suite, split by mode family
# in issue #1796 (the patrol split). The shared harness (counters,
# asserts, repo paths, gh stub factories) lives in
# startup-failure-patrol-helpers.sh; this part carries only its
# own family's sections. Sourced verbatim from the pre-split
# single-file suite - no test was added, dropped or reworded.
# shellcheck disable=SC2154  # work_dir (and other scaffold vars) are assigned by the sourced helpers module


set -uo pipefail

# shellcheck source=scripts/__tests__/startup-failure-patrol-helpers.sh
. "$(cd "$(dirname "$0")" && pwd)/startup-failure-patrol-helpers.sh"

# --- 67-72. ensure-label (#1581, the incident-template labeling
# half): the create is idempotent, the verify re-reads the live list,
# and the exit polarity mirrors every mode (a dead query must never
# read as label-present). The stub serves the label list and records
# the create's argv, so both call shapes are pinned. ---
# --- 67. the base shape: create then verify, present on stdout ---
stub_ensure="$work_dir/stub_ensure"
mkdir -p "$stub_ensure"
cat > "$stub_ensure/gh" <<STUB
#!/bin/bash
printf '%s\n' "\$*" > "$stub_ensure/gh.argv"
if [ "\$1" = "label" ] && [ "\$2" = "create" ]; then
  printf '%s\n' "\$*" > "$stub_ensure/create.argv"
  exit 0
fi
if [ "\$1" = "label" ] && [ "\$2" = "list" ]; then
  printf '%s\n' "kind/bug"
  printf '%s\n' "kind/incident"
  exit 0
fi
echo "unexpected gh invocation: \$*" >&2
exit 99
STUB
chmod +x "$stub_ensure/gh"
output=$(GH="$stub_ensure/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" ensure-label 2>&1)
code=$?
assert_exit_code "ensure-label base exit" 0 "$code"
assert_contains "ensure-label prints the present line" "$output" "label=kind/incident status=present"
create_argv="$(cat "$stub_ensure/create.argv")"
assert_contains "ensure-label create names the label" "$create_argv" "kind/incident"
assert_contains "ensure-label create targets the repository" "$create_argv" "--repo kubestellar/kubestellar-mcp"
assert_contains "ensure-label create carries the specced description" "$create_argv" \
  "Service-impacting incident per docs/severity-levels.md"
assert_contains "ensure-label create carries the specced color" "$create_argv" "--color d93f0b"

# --- 68. an already-existing label: the create fails harmlessly
# (duplicate) and the verify still reports present ---
stub_ensure_dup="$work_dir/stub_ensure_dup"
mkdir -p "$stub_ensure_dup"
cat > "$stub_ensure_dup/gh" <<STUB
#!/bin/bash
if [ "\$1" = "label" ] && [ "\$2" = "create" ]; then
  echo "gh: already exists (HTTP 422)" >&2
  exit 1
fi
if [ "\$1" = "label" ] && [ "\$2" = "list" ]; then
  printf '%s\n' "kind/incident"
  exit 0
fi
echo "unexpected gh invocation: \$*" >&2
exit 99
STUB
chmod +x "$stub_ensure_dup/gh"
output=$(GH="$stub_ensure_dup/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" ensure-label 2>&1)
code=$?
assert_exit_code "ensure-label duplicate-label exit" 0 "$code"
assert_contains "ensure-label duplicate still reports present" "$output" "status=present"

# --- 69. an absent-after-create state exits 1 (permissions change) ---
stub_ensure_absent="$work_dir/stub_ensure_absent"
mkdir -p "$stub_ensure_absent"
cat > "$stub_ensure_absent/gh" <<STUB
#!/bin/bash
if [ "\$1" = "label" ] && [ "\$2" = "create" ]; then
  echo "gh: Forbidden (HTTP 403)" >&2
  exit 1
fi
if [ "\$1" = "label" ] && [ "\$2" = "list" ]; then
  printf '%s\n' "kind/bug"
  exit 0
fi
echo "unexpected gh invocation: \$*" >&2
exit 99
STUB
chmod +x "$stub_ensure_absent/gh"
output=$(GH="$stub_ensure_absent/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" ensure-label 2>&1)
code=$?
assert_exit_code "ensure-label absent-after-create exit" 1 "$code"
assert_contains "ensure-label absent line" "$output" "status=absent"
assert_contains "ensure-label absent diagnostic names the permission check" "$output" \
  "issues: write permission"

# --- 70. a dead label-list query is fatal (never reads as present) ---
stub_ensure_dead="$work_dir/stub_ensure_dead"
make_stub_gh "$stub_ensure_dead" "gh: authentication failed" 1
output=$(GH="$stub_ensure_dead/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" ensure-label 2>&1)
code=$?
assert_exit_code "ensure-label dead-list exit" 1 "$code"
assert_contains "ensure-label dead-list diagnostic" "$output" "gh label list failed"

# --- 71. missing REPOSITORY is the required-env-var refusal ---
output=$(GH="$stub_ensure/gh" "$SCRIPT" ensure-label 2>&1)
code=$?
assert_exit_code "ensure-label missing-env exit" 1 "$code"
assert_contains "ensure-label missing-env message" "$output" \
  "missing required env var REPOSITORY"

# --- 72. the ENSURE_LABEL_* overrides reach the create ---
stub_ensure_ovr="$work_dir/stub_ensure_ovr"
mkdir -p "$stub_ensure_ovr"
cat > "$stub_ensure_ovr/gh" <<STUB
#!/bin/bash
if [ "\$1" = "label" ] && [ "\$2" = "create" ]; then
  printf '%s\n' "\$*" > "$stub_ensure_ovr/create.argv"
  exit 0
fi
if [ "\$1" = "label" ] && [ "\$2" = "list" ]; then
  printf '%s\n' "custom/label"
  exit 0
fi
echo "unexpected gh invocation: \$*" >&2
exit 99
STUB
chmod +x "$stub_ensure_ovr/gh"
output=$(GH="$stub_ensure_ovr/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  ENSURE_LABEL_NAME="custom/label" ENSURE_LABEL_DESCRIPTION="Custom" ENSURE_LABEL_COLOR="112233" \
  "$SCRIPT" ensure-label 2>&1)
code=$?
assert_exit_code "ensure-label overrides exit" 0 "$code"
assert_contains "ensure-label override name reaches the create" \
  "$(cat "$stub_ensure_ovr/create.argv")" "custom/label"
assert_contains "ensure-label override color reaches the create" \
  "$(cat "$stub_ensure_ovr/create.argv")" "112233"

# --- 73. the verify reads past gh label list's 30-default (this
# repository carries 100+ labels and kind/* sorts late, so a
# default-limit read never reaches kind/incident and reports the
# just-created label absent - the exact false-absent the first CI run
# of the ensure workflow red on; the mode must pass a limit that
# covers the whole list) ---
stub_ensure_paged="$work_dir/stub_ensure_paged"
mkdir -p "$stub_ensure_paged"
cat > "$stub_ensure_paged/gh" <<STUB
#!/bin/bash
if [ "\$1" = "label" ] && [ "\$2" = "create" ]; then
  exit 0
fi
if [ "\$1" = "label" ] && [ "\$2" = "list" ]; then
  limit_seen=""
  for arg in "\$@"; do
    case "\$arg" in
      --limit) : ;;
      1000) limit_seen="yes" ;;
    esac
  done
  if [ "\$limit_seen" = "yes" ]; then
    printf '%s\n' "kind/bug"
    printf '%s\n' "kind/incident"
  fi
  printf '%s\n' "\$*" > "$stub_ensure_paged/gh.argv"
  exit 0
fi
echo "unexpected gh invocation: \$*" >&2
exit 99
STUB
chmod +x "$stub_ensure_paged/gh"
output=$(GH="$stub_ensure_paged/gh" REPOSITORY="kubestellar/kubestellar-mcp" \
  "$SCRIPT" ensure-label 2>&1)
code=$?
assert_exit_code "ensure-label limit-verify exit" 0 "$code"
assert_contains "ensure-label limit-verify reads past the 30-default" "$output" \
  "status=present"
assert_contains "ensure-label limit-verify passes the 1000 limit" \
  "$(cat "$stub_ensure_paged/gh.argv" 2>/dev/null || echo missing)" "--limit 1000"


# --- The suite tally: every family above counts. ---
echo ""
if [ "$TESTS_FAILED" -ne 0 ]; then
  echo "✗ $TESTS_FAILED of $TESTS_RUN patrol checks failed (label part)"
  exit 1
fi
echo "✓ $TESTS_RUN patrol checks passed (label part)"
