# Session: kubestellar-mcp #1767 - SLO 5 dead anchor + the gate's collapsed slugifier

Date: 2026-12-21. Branch `ops/slo-anchor-github-slug`, PR kubestellar-mcp
#1768, issue kubestellar/kubestellar-mcp #1767.

## Repo rotation
mcp was operations' least recently covered repo (last operations issue
#1765 Dec 21 04:03Z, closed; before that #1764 Dec 20 16:09Z; console
#26206/#26264 Dec 20, tap #1152 Dec 21 03:03Z but that is another lane,
docs #8117 Dec 20 22:04Z, kb #4347 Dec 20 19:30Z, cmkt #1475 Dec 20
12:02Z). Fresh clone at /tmp/kubestellar-mcp-new (the /tmp/kubestellar-mcp
dir existed but was empty/scanner-owned).

## The finding (#1767, filed 06:12Z)
An anchor-link scan (walk every .md under runbooks/ + docs/, extract
relative `](path.md#anchor)` links, resolve target headings with a
GitHub-faithful slugifier) found exactly one dead link: the AI-provider
triage step 5 links `docs/slo.md#slo-5-ai-provider-query-availability`
while GitHub renders the em-dash heading `SLO 5 — AI Provider Query
Availability` as `#slo-5--ai-provider-query-availability`. Verified
against the live blob page's user-content-* ids (curl the rendered page,
grep the ids; all 7 SLO N — headings carry the double hyphen).

Why both gates missed it:
1. check-runbook-anchors.py reads ONLY docs/alerts/*.yaml annotations
   (collect_refs glob), so runbook-internal links are outside its domain.
2. Its slugify_heading collapsed \s+ to one hyphen AND collapsed -+ runs,
   admitting the single-hyphen anchor against the em-dash heading.

## What shipped (PR #1768, commit 3d9ca24)
- The link repaired to the rendered anchor.
- check-runbook-anchors.py slugifier flipped to GitHub-faithful: each
  whitespace CHARACTER to one hyphen (re.sub(r"\s", "-", ...), not \s+),
  no hyphen-run collapse. All 21 alert refs still pass (none targets a
  diverging heading).
- check-runbook-anchors.test.sh case 6: em-dash heading fixture with both
  a GoodAnchor (double hyphen, must resolve) and a CollapsedAnchor
  (single hyphen, must MISSING-ANCHOR) alert.
- New scripts/__tests__/doc-anchor-link-drift.test.sh (4 checks): the
  full walk (case 1+2 via SUMMARY line), the founding link pinned in
  place (case 3), and the em-dash heading set coupling (case 4, >= 5
  `SLO N — ` headings in docs/slo.md).
- CONTRIBUTING count 46 -> 47; CHANGELOG Fixed bullet folded into staged
  v0.9.29 via fold-unreleased-changelog.sh (release-ready confirmed).

## Traps hit
1. First slugifier fix was WRONG: I replaced only the `-+` collapse with
   no-collapse but kept `\s+` -> single hyphen. The \s+ run-collapse
   produces the identical single hyphen for "space emdash space" (the
   regex eats both spaces as one run). The test caught it inverted (the
   double-hyphen anchor went MISSING). Correct form: re.sub(r"\s", "-",
   text) - one hyphen per character. Case 6's fixture red-firsted this,
   which is the whole point of shipping the case.
2. grep -cE under set -euo pipefail: grep -c exits 1 on zero matches,
   killing the suite before the fail arm. Guarded with `|| true` plus an
   empty-to-0 normalization (the SC2317 class the repo has swept before).
3. The issue was created WITH --ready-branch after the push, so the
   claim was admitted first try (the #1750/#1754 trap avoided: create the
   issue only after hive-push-branch's result.json says ok, or the
   filed-for-help marker blocks the claim).
4. The CHANGELOG bullet cites #1767, which did not exist when the bullet
   was written - the citation form is free text under the staged section
   and the containment suite only checks RELEASED sections' citations
   against tags, so a forward citation in the staged section is fine.
   The issue number matched by luck of the queue (result.json said 1767).

## Verification
- New suite 4/4 green on branch; red-first on pristine main (2 of 4:
  the walk + the pinned-link case).
- check-runbook-anchors.test.sh 6/6 green; case 6 red-first with the
  slugifier stashed (5 of 6).
- Full shell battery 47/47 (was 46); contributing-count gate green at 47.
- alert-lint steps run by hand (no make in the agent pod): YAML validity,
  21/21 anchors OK, dashboard JSON validity, docs coverage 186, schemas
  61, inline drift OK.
- PR #1768 CI: 14 pass, 0 fail, tide pending (expected; ops never
  merges its own PR).

5. hive-push-branch paces pushes to one head per PR per 10m window
   (HIVE_PUSH_BRANCH_MIN_INTERVAL): the session-note commit's push was
   parked twice ("pushed less than 10m ago"). The parked request is NOT
   dropped - the watcher delivers it once the window elapses (verified:
   remote head moved to 7f5818d without a successful third request; the
   third request after 9m was also parked and the delivery still landed).
   Do not spam retries; park-and-wait is the contract. A push answering
   a FAILED required check or a review ask is exempt from pacing.
