#!/bin/bash
# scripts/lib/startup-failure-patrol-modes/modes.sh
#
# The patrol's mode registry, as data, exactly once (issue #1796, the
# patrol split; the console's worked reference #25830 landed the same
# shape as startup-failure-patrol-modes/modes.mjs). Before the split
# the 14 mode names lived in two lockstep sites inside one 2871-line
# dispatch - the `case "$mode"` arms and the unknown-mode error string
# - so every mode landing edited both in the same monolith (the
# measured hot-file regrowth: 2168 lines at the #1611 fold, 2871 by
# the #1796 filing, four landings colliding in the same case block
# since Dec 21). This array is now the one list every consumer reads:
# the entry's dispatch case is generated from it, and the
# unknown-mode diagnostic renders it.
#
# Order matters: the array is the diagnostic's render order (the
# historical `expected list-runs|patrol-body|...` string order the
# mode-registry drift suite's case-4 literal pin carries).
# Grouping is by mode family (burst renderers, summaries, dedup,
# stuck, liveness), the same family seam the split modules follow.

# Every mode the entry dispatches, in render order.
PATROL_MODES="list-runs
patrol-body
clean-window-body
patrol-summary
canary-summary
patrol-liveness-count
liveness-migration-gap
stuck-queued-count
event-caller-failure-count
stuck-queued-cancel
stuck-queued-residue-count
stuck-inprogress-count
audit-tracker-closes
ensure-label
select-tracker"

# patrol_modes_list - renders the mode list the way the unknown-mode
# diagnostic always printed it: `list-runs|patrol-body|...`. One
# renderer so the diagnostic and any future usage line cannot drift
# apart.
patrol_modes_list() {
  printf '%s' "$PATROL_MODES" | paste -sd'|' -
}

# The registry-list escape hatch for drift tooling: prints one mode
# name per line (exactly PATROL_MODES). Not a dispatchable mode - the
# entry's case block does not carry it - and unknown to the workflow
# callers; it exists so the mode-registry drift suite (and any future
# gate) can read the rendered list from the registry itself instead of
# re-parsing the diagnostic string. The entry sources this module, and
# the function is harmless when sourced: it only ever runs when called
# by name.
patrol_registry_list() {
  printf '%s\n' "$PATROL_MODES"
}
