#!/bin/bash
# scripts/__tests__/startup-failure-patrol-helpers.sh
#
# Shared scaffold for the startup-failure-patrol suite parts
# (issue #1796, the patrol split). The suite was one 4347-line
# file; the split follows the repository's own file-split rules
# (a part of name.test.sh is name.<part>.test.sh, so the .test.
# suffix stays last and run_shell_tests.sh's flat discovery keeps
# finding it). Everything two or more parts consume lives here:
# the counters and assert helpers, the repo paths, the work_dir,
# and the gh stub factories (the plain page stub, the capped
# window stub, the policies stub, the audit stub and the
# migration-gap stub).
#
# This is NOT a suite: no test bodies, and the name carries no
# .test. segment, so run_shell_tests.sh does not collect it. The
# part files source it; nothing else does.

TESTS_RUN=0
TESTS_PASSED=0
TESTS_FAILED=0

pass() {
  TESTS_RUN=$((TESTS_RUN + 1))
  TESTS_PASSED=$((TESTS_PASSED + 1))
  echo "  ✓ $1"
}

fail() {
  TESTS_RUN=$((TESTS_RUN + 1))
  TESTS_FAILED=$((TESTS_FAILED + 1))
  echo "  ✗ $1"
  echo "    → $2"
}

assert_contains() {
  local name="$1" haystack="$2" needle="$3"
  if grep -qF -- "$needle" <<< "$haystack"; then
    pass "$name"
  else
    fail "$name" "expected output to contain: $needle
--- output ---
$haystack
--------------"
  fi
}

assert_not_contains() {
  local name="$1" haystack="$2" needle="$3"
  if grep -qF -- "$needle" <<< "$haystack"; then
    fail "$name" "expected output to NOT contain: $needle
--- output ---
$haystack
--------------"
  else
    pass "$name"
  fi
}

assert_exit_code() {
  local name="$1" expected="$2" actual="$3"
  if [ "$expected" -eq "$actual" ]; then
    pass "$name"
  else
    fail "$name" "expected exit $expected, got $actual"
  fi
}

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck disable=SC2034  # assigned here, read by the family suites that source this helpers file (the #1796 split's sourcing contract)
SCRIPT="$ROOT/scripts/startup_failure_patrol.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT

# make_stub_gh <dir> <tsv> <exit_code> [stub_name]
# Writes a fake gh that prints <tsv> and exits <exit_code>, recording
# argv to <dir>/<stub_name>.argv (default gh.argv).
make_stub_gh() {
  local dir="$1" tsv="$2" exit_code="$3" name="${4:-gh}"
  mkdir -p "$dir"
  cat > "$dir/$name" <<STUB
#!/bin/bash
printf '%s\n' "\$*" > "$dir/$name.argv"
if [ "\$1" != "api" ]; then
  echo "unexpected gh invocation: \$*" >&2
  exit 99
fi
# The policies endpoint answers the 403 shape the repository token
# gets live (list-runs resolves its burst cutoff there first and falls
# back loudly); serving the run TSV for it would make the helper parse
# run rows as policies.
for arg in "\$@"; do
  case "\$arg" in
    repos/*/actions/policies*)
      echo "gh: Resource not accessible by integration (HTTP 403)" >&2
      exit 1 ;;
  esac
done
printf '%s' "$tsv"
exit $exit_code
STUB
  chmod +x "$dir/$name"
}

# make_page_stub_gh <dir> <page1_file> <page2_file>
# Serves page1 for the first gh api call and page2 for the second,
# recording each argv as <dir>/gh.argv.<n>. A third call fails the
# stub so a runaway loop is caught.
make_page_stub_gh() {
  local dir="$1" page1="$2" page2="$3"
  mkdir -p "$dir"
  cat > "$dir/gh" <<STUB
#!/bin/bash
# The policies endpoint answers the 403 shape the repository token
# gets live and does NOT consume a numbered page slot (list-runs
# resolves its burst cutoff there first; the walk's page numbering
# must stay keyed on run-page requests only).
for arg in "\$@"; do
  case "\$arg" in
    repos/*/actions/policies*)
      echo "gh: Resource not accessible by integration (HTTP 403)" >&2
      exit 1 ;;
  esac
done
count="\$(ls "$dir" 2>/dev/null | grep -c '^gh\.argv\.' || true)"
n=\$((count + 1))
printf '%s\n' "\$*" > "$dir/gh.argv.\$n"
if [ "\$1" != "api" ]; then
  echo "unexpected gh invocation: \$*" >&2
  exit 99
fi
if [ "\$n" -eq 1 ]; then
  cat "$page1"
  exit 0
elif [ "\$n" -eq 2 ]; then
  cat "$page2"
  exit 0
fi
echo "unexpected extra gh api call #\${n}: \$*" >&2
exit 99
STUB
  chmod +x "$dir/gh"
}


make_capped_stub_gh() {
  # make_capped_stub_gh <dir> <window_total_or_empty>
  # Serves MAX_PAGES full pages of 100 in-class runs each, recording
  # each argv. When <window_total_or_empty> is non-empty, every page
  # also carries the `# window_total <n>` marker the real --jq
  # projection emits from the API response's total_count field; when
  # empty, the pages carry no total to verify against (the
  # unverified-capped case below).
  local dir="$1" window_total="$2"
  mkdir -p "$dir"
  {
    printf '#!/usr/bin/env bash\n'
    printf "dir='%s'\n" "$dir"
    printf "window_total='%s'\n" "$window_total"
    cat <<'STUB'
printf '%s\n' "$*" > "$dir/gh.argv.$(ls "$dir" | grep -c '^gh\.argv\.' | xargs -I{} expr {} + 1)"
if [ "$1" != "api" ]; then
  echo "unexpected gh invocation: $*" >&2
  exit 99
fi
calls=$(ls "$dir" | grep -c '^gh\.argv\.' || true)
if [ -n "$window_total" ]; then
  printf '# window_total %s\n' "$window_total"
fi
printf '# page_runs 100\n'
start=$(( (calls - 1) * 100 + 1 ))
end=$(( calls * 100 ))
for i in $(seq "$start" "$end"); do
  printf '%s\tPR Verifier\t2026-12-05T02:00:00Z\tbranch-cap\n' "$i"
done
STUB
  } > "$dir/gh"
  chmod +x "$dir/gh"
}

make_policy_stub_gh() {
  local dir="$1" runs_tsv="$2" policy_created="$3" allow_event="$4"
  mkdir -p "$dir"
  cat > "$dir/gh" <<STUB
#!/bin/bash
url=""
jqexpr=""
prev=""
for a in "\$@"; do
  case "\$a" in
    repos/*) url="\$a" ;;
  esac
  if [ "\$prev" = "--jq" ]; then jqexpr="\$a"; fi
  prev="\$a"
done
if [ "\$1" != "api" ]; then
  echo "unexpected gh invocation: \$*" >&2
  exit 99
fi
run_jq() {
  # run_jq <json> - apply the captured --jq expression to <json> the
  # way real gh does (jq -r over the response body). A compile error
  # is the stub's failure, not a silent passthrough: the patrol
  # parses the projection's TSV fields, so raw JSON on stdout would
  # corrupt the parse (the gap the #1285 review found in the first
  # cut: a jq projection that did not compile, its error swallowed
  # by 2>/dev/null || true in the script, kept the whole suite green
  # because the stub printed raw JSON and the fallback arms carried
  # every assertion - a jq regression could not turn the suite red).
  if [ -z "\$jqexpr" ]; then
    printf '%s' "\$1"
    return 0
  fi
  if ! printf '%s' "\$1" | jq -r "\$jqexpr"; then
    echo "stub gh: --jq expression failed to compile: \$jqexpr" >&2
    exit 98
  fi
}
case "\$url" in
  repos/kubestellar/kubestellar-mcp/actions/policies)
    run_jq '{"total_count":1,"policies":[{"id":28096,"created_at":"$policy_created","enforcement":"active"}]}'
    exit 0 ;;
  repos/kubestellar/kubestellar-mcp/actions/policies/28096)
    run_jq '{"id":28096,"created_at":"$policy_created","enforcement":"active","rules":[{"type":"restrict_action_events","parameters":{"allowed_events":["issues","$allow_event","workflow_dispatch"]}}]}'
    exit 0 ;;
  *"actions/runs"*)
    printf '%s' "$runs_tsv"
    exit 0 ;;
esac
echo "unexpected gh invocation: \$*" >&2
exit 99
STUB
  chmod +x "$dir/gh"
}

make_stub_gh_audit() {
  local dir="$1" listing="$2" comments="$3" exit_code="${4:-0}" open_listing="${5:-[]}" events="${6:-[]}"
  mkdir -p "$dir"
  cat > "$dir/gh" <<STUB
#!/bin/bash
n="\$(cat "$dir/gh.calls" 2>/dev/null || echo 0)"
n=\$(( n + 1 ))
printf '%s\n' "\$n" > "$dir/gh.calls"
printf '%s\n' "\$*" > "$dir/gh.argv.\$n"
if [ "\$1" != "api" ]; then
  echo "unexpected gh invocation: \$*" >&2
  exit 99
fi
# The URL is argv[2] of the gh api invocation (argv[3] holds --jq), so
# the path shape is matched against \$2, never \$3. state=open is
# matched before state=closed because the closed URL carries no other
# state token but the open one must not fall through to it.
case "\$2" in
  *"state=open"*)
    printf '%s' '$open_listing'
    ;;
  *"state=closed"*)
    printf '%s' '$listing'
    ;;
  *"/events"*)
    printf '%s' '$events'
    ;;
  *"/comments"*)
    printf '%s' '$comments'
    ;;
  *)
    echo "unexpected api path: \$*" >&2
    exit 98
    ;;
esac
exit $exit_code
STUB
  chmod +x "$dir/gh"
}

make_gap_stub() {
  # make_gap_stub <dir> <newest_run> <last_change> <exit_code>
  # Both calls' --jq projections are applied by the caller, so the
  # stub serves the POST-jq values (the make_stub_gh convention: the
  # raw total_count, not the JSON array, is what the count stub
  # serves). An empty newest_run stands for jq's `// empty` on an
  # empty run array; an empty last_change for the same on an empty
  # commits array.
  local dir="$1" newest="$2" last_change="$3" exit_code="$4"
  mkdir -p "$dir"
  : > "$dir/gh.argv"
  cat > "$dir/gh" <<STUB
#!/bin/bash
printf '%s\n' "\$*" >> "$dir/gh.argv"
if [ "\$1" = "run" ]; then
  # run list --repo R --workflow W --event schedule --limit 1
  # --json createdAt --jq '.[0].createdAt // empty'
  if [ -n "$newest" ]; then
    printf '%s\n' "$newest"
  fi
  exit 0
fi
if [ "\$1" = "api" ]; then
  if [ -n "$last_change" ]; then
    printf '%s\n' "$last_change"
  fi
  exit $exit_code
fi
echo "unexpected gh invocation: \$*" >&2
exit 99
STUB
  chmod +x "$dir/gh"
}
