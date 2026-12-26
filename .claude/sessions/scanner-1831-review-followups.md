# Session: review follow-ups on PR #1831 (canary fold-outcome legs, issue #1830)

2026-12-26, scanner pass (one repair attempt this kick).

## Review findings addressed

1. (P3 info, security) The two new fold-outcome vocabulary error
   arms (`canary.sh` 251/258 at head `546f94c`) echoed the raw env
   value verbatim into a single-quoted stderr line, allowing
   multi-line log forging on the exit-1 path. Fixed by flattening
   the value (newline and carriage return both to a single space)
   before it reaches the echo; the case blocks still validate the
   raw value, so the vocabulary contract is unchanged.
2. (P3 low, correctness) The `GITHUB_STEP_SUMMARY` table's
   delimiter row carried 15 dash groups against the 16-column
   header and value rows (pre-existing, carried forward by the
   fold-outcome extension). Fixed by completing the row to 16
   cells.

## Tests added (red-first)

- `startup-failure-patrol.canary.test.sh` section 62j-2: a
  forged multi-line `FOLD_OUTCOME_STATUS` must refuse as exactly
  one stderr line with the flattened value in the message; a
  forged carriage-return `FOLD_OUTCOME_ACTION` must echo
  flattened. Both pin the `(got 'forged second-line')` shape.
- Section 63 extension: every row of the rendered summary table
  (header, delimiter, value) must carry the same pipe count (17).

## Verified statically

- `fold-outcome-status-doc-drift.test.sh` pins
  `FOLD_OUTCOME_STATUS must be one of ${FOLD_OUTCOME_STATUS_VOCABULARY}`
  and the `case "$canary_fold_outcome_status" in` block shape;
  both still grep-hit the edited file.
- `canary-summary-wiring-doc-drift.test.sh`'s leg derivation
  counts only `\${NAME:-unknown}` reads between arm boundaries;
  the flatten lines do not match that shape.
- bash -n on both edited files; the flatten semantics and the
  pipe-count logic were exercised in isolation.

Commit: 48e5f1d on `ops/fold-outcome-record-legs` (DCO signed).
Changelog: one Fixed bullet under [Unreleased]. CI is the verdict.
