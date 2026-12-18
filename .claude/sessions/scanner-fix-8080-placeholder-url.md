# Session: scanner fix-8080-placeholder-url (kubestellar-mcp, docs #8080)

The gitops_check_drift repo_url example (https://github.com/org/manifests) was
flagged by the docs site's nightly link checker on the mirrored
tool-schemas page. Fixed at the Go registration source
(pkg/mcp/server/drift/register.go) with the angle-bracket placeholder form
(<org>), regenerated docs/tool-schemas.md with the repo's own generator
(--check verified byte-stable before and after; no Go test pins the literal),
plus a CHANGELOG [Unreleased] Fixed entry.

The docs-side mirror page sync is deliberately NOT in this PR: the mirror
drift gate compares against this repo's default branch, so syncing before
this merges would itself redden. Follow-up lives in
kubestellar/docs .claude/sessions/scanner-fix-8080-links.md.
