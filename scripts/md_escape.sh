#!/bin/bash
# scripts/md_escape.sh - shared markdown-escaping helper for the
# scripts that render text into GitHub issues or step summaries.
#
# md_escape_field <string> - print <string> as inert markdown
# table-cell or inline-code-span content. A field interpolated into an
# auto-filed issue must not be able to break out of the code span,
# split a table row, or plant live link syntax: the runbook's
# incident-class bodies interpolate Actions-API fields (workflow names,
# head branches), and a PR's source branch is attacker-chosen (Git
# ref-name rules still allow backticks, pipes, brackets, <, > and &).
# Escapes & < > ` [ ] as HTML entities (they render as the literal
# characters on GitHub, so the reader still sees the original text) and
# | as \| so a cell cannot break the table layout - the same rule the
# sibling implementations in kubestellar/homebrew-tap
# (lib_emit_summary.sh) and kubestellar/console-marketplace use.
# sed is used rather than bash ${var//pat/repl}: a literal & in a
# pattern replacement is special under bash 5.2's patsub_replacement
# (it reuses the matched text), and the entity replacements all
# contain &.
md_escape_field() {
  printf '%s' "$1" | sed \
    -e 's/&/\&amp;/g' \
    -e 's/</\&lt;/g' \
    -e 's/>/\&gt;/g' \
    -e 's/`/\&#96;/g' \
    -e 's/\[/\&#91;/g' \
    -e 's/\]/\&#93;/g' \
    -e 's/|/\\|/g'
}
