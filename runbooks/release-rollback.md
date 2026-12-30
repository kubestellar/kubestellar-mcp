# Release Rollback Runbook

Covers what to do when an automated release from `.github/workflows/release.yml`
(and its downstream `ghcr-publish.yml` and Homebrew tap publish steps) ships a
regression. The release pipeline runs **unattended on a schedule** (nightly at
05:00 UTC, weekly on Sunday) in addition to manual `workflow_dispatch`, so a bad
release can both go undetected longer and be immediately superseded by the next
scheduled run before a fix lands. Follow these steps in order.

## 0. Detecting a silently-failed (not just bad) release run

The steps below assume you already know a release shipped a regression.
There is a distinct, currently-undetected failure mode: the scheduled
`release.yml` run fails outright (e.g. an expired `WORKFLOW_SYNC_TOKEN`, a
GoReleaser/Homebrew publish error, or the version-bump logic erroring) and
no release is cut at all. Issues #694, #771, #783, and #851 each documented
this gap; the underlying fix — an automated alert step in the `notify` job —
has now landed (see kubestellar-mcp#865): on a failed *scheduled* run
(`github.event_name == 'schedule'`), the job opens a `release-alert`-labeled
tracking issue instead of only writing a `$GITHUB_STEP_SUMMARY`. Manual
`workflow_dispatch` runs are not alerted, so still check for those
manually.

### First: is the red step `Changelog pre-flight`? (a deliberate gate, not a broken pipeline)

Since kubestellar-mcp#1613 the `release` job runs a `Changelog pre-flight`
step *before* the tag is pushed: `scripts/check-release-changelog.sh`
fails the release when entry bullets still sit under `## [Unreleased]`
(the promotion to the release heading was not performed) or when
`CHANGELOG.md` has no `## [vX.Y.Z]` section for the version being cut.
Nightly tags are exempt (the changelog covers stable releases only), so
this failure class appears on the weekly stable path.

**A red `Changelog pre-flight` is the gate working as designed**, not an
infrastructure fault like the expired-token / publish-error /
version-bump failures the generic steps below address. Nothing shipped:
the step runs before `Create and push tag`, so no tag, GitHub Release,
GHCR image, or Homebrew formula exists, and nothing needs rolling back.
Distinguish it by the red step's name in the failed run's job list
(`Changelog pre-flight`), and by its log line, which names the class
exactly: `N entry bullet(s) still under [Unreleased]`,
`CHANGELOG.md has no '## [vX.Y.Z]' section`, or
`the '## [vX.Y.Z]' heading is malformed` (the heading-shape class added
after a heading rewrite doubled the v0.9.28 date unseen, #1675).

**The remedy is the changelog promotion, not a fix to the workflow.**
Perform the promotion the gate is asking for (move the `## [Unreleased]`
bullets under `## [vX.Y.Z] - YYYY-MM-DD` for the version the run was
cutting - see CONTRIBUTING.md, "Release notes and the changelog"; if the
log line names the malformed-heading class, repair the heading line to
`## [vX.Y.Z] - YYYY-MM-DD` with exactly one date while performing the
same promotion), then
re-dispatch `release.yml` via `workflow_dispatch` with
`release_type=weekly`: the version calculation re-derives the same next
patch version from the latest stable tag, so the re-dispatch cuts the
same tag the gate blocked. Do **not** follow §1 below ("stop the
bleeding", disabling the workflow): that path is for a bad release that
*shipped*; a pre-flight red shipped nothing, and the next nightly is
exempt from the gate and keeps flowing regardless.

The expected full sequence when the weekly stable reds here: the run
fails at the pre-flight, the `notify` job opens a `release-alert` issue
pointing at this section, the promotion PR lands, the re-dispatch cuts
the stable, and the next weekly run is green again. Only the missing
stable for the week is user-visible; nightlies kept publishing
throughout.

**The by-hand form of the promotion is
`scripts/fold-unreleased-changelog.sh`** (kubestellar-mcp#1676): it
performs this exact act - every `## [Unreleased]` bullet moves into the
staged section's matching `### <Category>` block, `[Unreleased]` keeps
its subheadings and loses its bullets, and the run is idempotent (a
clean window writes nothing and reads `status":"clean"` in its
`UNRELEASED_FOLD_SUMMARY` record). Run it with `--dry-run` first to
preview the fold, then plainly to write it; commit the result as the
promotion PR. It refuses malformed input rather than guessing (a bullet
with no category, a wrapped bullet - a continuation line under
`[Unreleased]` the fold's `- `-line model cannot move without
stranding it, an unparsable version heading, a staged section with
no category blocks - each exits 2 naming the line), and when no staged
section exists (every version's tag is pushed) it is a no-op: the
entries stay under `[Unreleased]` for the next promotion to create,
because the fold never creates a version section - the section creation
stays the deliberate pre-tag act this remedy describes. The scheduled
workflow half has landed (PR #1688, closing kubestellar-mcp#1676's
workflow half): `.github/workflows/changelog-unreleased-fold.yml` runs
the fold daily at 04:12 UTC and publishes it through a PR (never a
direct `main` push, the console #25882 GH006 lesson). The time is
load-bearing, not cosmetic: the fold runs BEFORE the 05:00 UTC
release cluster so its result has the pre-tag window to reach main -
the original 06:43 cron fired 1h43m AFTER the Sunday 05:00 tag
attempt, so the automation could never deliver the remedy for the
window it was in and #1742/#1743/#1764 each needed a hand fold
(`scripts/__tests__/fold-cron-window-drift.test.sh` pins the
ordering). The alert
canary's fold-liveness leg (`Check changelog-unreleased-fold ran in
last 24h`, the #1689 wiring) files a frozen tracker if it stops
running. The by-hand script above remains the remedy when the gate
reds between daily runs - or when the canary files the fold's
never-runs tracker and the fold needs performing while the workflow is
repaired.

**The fold-outcome alarm fires after the deadline it guards
(kubestellar-mcp#1840).** The canary's fold-outcome leg (`Check
the fold reached main (no armed pre-flight gate)`, PR #1822) is
the only automated detector for the armed-gate state this
section's deadline names, and the canary cron fires daily at
08:00 UTC - three hours AFTER the 05:00 UTC release cluster. A
gate that re-arms after the day's 04:12 UTC fold (the #1825
shape: a `CHANGELOG.md` merge carrying pre-fold bullets) sits
armed until the next fold slot while the only detector next
fires at 08:00 UTC, three hours after the Sunday 05:00 UTC tag
attempt reddens on it - the 2026-12-26 firing is the live shape
(gate re-armed 06:29Z Saturday, leg reddened 08:03 UTC and filed
#1826, post-hoc for a release window had one fired at 05:00).
The 48 minutes between the fold's 04:12 slot and the 05:00
release cluster hold no detector, which is why the by-hand fold
above stays the standing remedy for a gate armed inside that
window (recovery folds #1824, #1827, #1839). The structural fix
- a fold-outcome read anchored between the fold slot and the
release cluster, either a post-fold verification step in
`changelog-unreleased-fold.yml` or a second canary slot before
05:00 UTC - is workflow work tracked on #1840;
`fold-outcome-alarm-window-drift.test.sh` pins this paragraph so
the disjoint stays documented while that half waits.

**When the fold PR itself is the strand (the needs-rebase state).**
The fold workflow cuts its branch from whatever `main` the 04:12 UTC
run checks out, and any `CHANGELOG.md` merge that lands after the
branch is cut conflicts with it: both sides move the same
`[Unreleased]` bullets. A fold PR that misses its day's maintainer
touch therefore goes `needs-rebase` (tide fails "PR has a merge
conflict"; its `pull_request` workflow runs sit at `action_required`
with no required check reporting), and the gate it exists to drain
stays armed on `main` - the very treadmill the fold landed to end,
held open by the fold's own PR. The canary's fold-liveness leg cannot
see this state: it counts runs (the workflow ran, so the leg is
green), not merges (the fold's result never reached `main`). Diagnose
with the gate, not the Actions tab:

```sh
scripts/fold-unreleased-changelog.sh --check
# exit 1 + status":"pending"  => bullets still under [Unreleased] on
# this main: the fold PR has not landed (stranded, or the day's fold
# has not run yet - check the PR, not the run count)
# exit 0                      => the fold reached main; nothing to do
```

The remedy is mechanical: rebase the open fold PR onto current `main`
and re-run the fold script on the rebased tree (it folds the newer
bullets alongside the older ones), or close the stranded PR and push a
fresh `changelog/fold-*` branch cut from current `main`. Do NOT
resolve the conflict by keeping both sides' versions of the same
bullet, and do not trust the workflow's reuse path to converge for
you: the fold script moves every `[Unreleased]` bullet it finds
unconditionally - it performs no duplicate-skip, so a fold run on a
stale base (what the reuse path's force-push produces) re-appends
bullets that `main` already merged into the staged section. The
strand's deadline is the next weekly stable window (Sunday 05:00 UTC):
a `--check` exit 1 that survives to that window reds the release's
`Changelog pre-flight` and costs the stable its slot.

**When the fold PR is held, not conflicting (the authorship hold).**
The same `--check` exit 1 with a fold PR that has nothing to rebase is
a different strand, and the rebase remedy above is the wrong one for
it. The discriminator is one look at the PR: a `MERGEABLE` fold PR
(ahead of `main`, no merge conflict; `git merge-tree --write-tree
origin/main <head>` exits clean) whose `pull_request` workflow runs
sit at `action_required` with zero jobs is the authorship hold, not
the needs-rebase state - the runs were never refused, they were never
started. The cause is the fold workflow's own App-token mint: the
`Mint KubeStellar MCP App token` step carries `continue-on-error`,
and while the `KUBESTELLAR_MCP_APP_ID` /
`KUBESTELLAR_MCP_APP_PRIVATE_KEY` repository secrets are unset it logs
`The 'client-id' (or deprecated 'app-id') input must be set to a
non-empty string`, falls back to `APP_SLUG: github-actions`, and the
log reads `Authoring as github-actions[bot]`. GitHub Actions holds the
workflow runs of a `github-actions[bot]`-authored PR for approval, so
no required check ever reports (Build and Test, CodeQL and Copilot DCO
all `action_required`, zero jobs), tide cannot act without checks, and
the held runs conclude `action_required` rather than `failure` - which
also places them outside every failure-conclusion alert. The 2026-12-30
instance: PR #1877 (cut from current `main` at 04:18 UTC, fold content
complete and correct) held all day while the gate it would drain
stayed armed toward the Sunday 2027-01-03 05:00 UTC weekly, with the
canary's fold-outcome leg reddening and filing a tracker whose body
prescribed the rebase-and-refold remedy for a conflict that did not
exist (the alarm body hardcodes the needs-rebase hypothesis; read the
PR, not the alarm text).

The remedy is one maintainer touch, not a rebase: comment `/ok-to-test`
on the held fold PR (unholds its workflow runs; the checks then report
and tide can act with `/lgtm` + `/approve`), or use "Approve and run"
in the PR's Actions panel, or close the held PR and open a fresh fold
PR authored by an identity whose runs are not held - a fold branch cut
from current `main` carrying the same fold is equivalent, since the
fold script is deterministic and idempotent from the same base. There
is nothing to rebase and a rebase changes nothing about the hold: the
blocker is the PR's authorship, not its base. The strand's deadline is
the same weekly stable window (Sunday 05:00 UTC) the needs-rebase
strand names. The durable fix is owner-only: set the two App secrets
so the 04:12 UTC fold authors its PR as the App bot and its checks run
unattended (`gh secret set KUBESTELLAR_MCP_APP_ID --repo
kubestellar/kubestellar-mcp --body "<numeric App ID>"` and `gh secret
set KUBESTELLAR_MCP_APP_PRIVATE_KEY --repo kubestellar/kubestellar-mcp
< the-private-key.pem`); until they exist, every fold PR the workflow
itself opens is born held.

**Performing the promotion will not redden the containment suite.**
`scripts/__tests__/changelog-tag-containment-drift.test.sh` (the #1457
mislabel guard) skips a version section whose tag does not exist yet -
that staged state is exactly what this gate requires before the tag is
pushed, so the promotion PR's own run stays green on a full checkout
(kubestellar-mcp#1628; the skip is named in the checker's summary line,
never silent). A containment red that names a bullet *inside the section
being cut* after the tag has landed is a genuine post-tag mislabel (a
merge that missed the tag, the #1447 rebase-collision class) - move that
bullet to the section whose tag contains its merge, or back under
`[Unreleased]` if the change is not released at all.

If the red step is anything other than `Changelog pre-flight`, continue
with the generic steps:

1. Compare the most recent GitHub Release timestamp under **Releases**
   against the cron schedule (nightly `0 5 * * *`, weekly `0 5 * * 0`,
   UTC). If more than ~36 hours have passed since the last nightly slot
   with no new release *and* there were merged commits since the last
   release, the nightly run likely failed rather than legitimately having
   nothing to ship.
2. Check **Actions → Release** run history for recent red (failed) runs.
3. If a run failed, open an issue documenting the failure (link the failed
   run) so a maintainer can fix the underlying cause, then trigger a
   manual `workflow_dispatch` run once the fix lands rather than waiting
   for the next cron slot.
4. If only the `publish-ghcr` job is red and its log shows the image
   manifests were pushed before a `#N exporting to GitHub Actions Cache ...
   ERROR: error writing layer blob: not_found` line, the image itself is
   fine — the GHA cache service dropped the layer-cache upload
   (kubestellar-mcp#1014). `cache-to` now carries `ignore-error=true` so
   this is no longer fatal, but for the affected release the provenance
   attestation and post-publish verification did not run and
   `publish-mcp-registry` was skipped. Recover with **Re-run failed jobs**
   on the release run in the Actions UI: that re-executes `publish-ghcr`
   and, once it is green, the dependent `publish-mcp-registry` job. If
   you instead dispatch `ghcr-publish.yml` with the release tag, only the
   GHCR image is republished — that workflow does not know about the
   registry job in `release.yml` — so you must then also dispatch
   `publish-mcp-registry.yml` with the same tag, or the release stays
   missing from the MCP Registry.

### GoReleaser selected a nightly tag during a stable release

If `Create and push tag` reports the expected stable tag but GoReleaser's
`using tags` / `current` log names an older nightly tag, multiple tags point
at the same commit. GoReleaser's automatic tag selection can choose the nightly
and fail with `422 ... ReleaseAsset ... already_exists` when uploading assets
(kubestellar-mcp#1331, run [40164657906](https://github.com/kubestellar/kubestellar-mcp/actions/runs/40164657906)).
`release.yml` now sets `GORELEASER_CURRENT_TAG` to the `determine-version`
output so the binaries, release assets, GHCR image, and MCP Registry use the
same version.

Before recovery, compare the intended stable tag with the `current` tag in the
failed run and inspect both GitHub Releases. Do not delete the nightly release,
its assets, or either tag to work around the collision. Once the fix lands,
a maintainer can dispatch a new `patch` release from the corrected workflow;
re-running an old run uses its old workflow and does not pick up the fix.
Verify GoReleaser's `current` tag matches the calculated version, then confirm
`release`, `publish-ghcr`, and `publish-mcp-registry` all succeed. Recovery of
already-published artifacts remains a maintainer action.

## 1. Stop the bleeding: pause the next scheduled run

The nightly/weekly cron in `release.yml` will otherwise re-publish before a fix
merges.

1. Go to **Actions → Release → ⋯ → Disable workflow** in the
   `kubestellar/kubestellar-mcp` repo. This blocks both the cron triggers and
   manual `workflow_dispatch` runs until re-enabled.
2. Post in the incident channel/issue that the Release workflow is disabled and
   why, with a reminder to re-enable it once the fix is verified.
3. Re-enable the workflow only after the corrected version has been built,
   tested, and is ready to ship (or after confirming the regression does not
   warrant blocking releases).

## 2. Mark the bad GitHub Release

1. Open the bad release under **Releases** in the repo.
2. Edit the release: prepend the title with `[YANKED]` and add a note at the
   top of the release body pointing to the version that fixes the regression
   (or stating a fix is pending).
3. Check **"Set as a pre-release"** so it no longer shows as "Latest" on the
   releases page, even if it was a stable (non-nightly) release.
4. Do **not** delete the release or its git tag — downstream consumers
   (Homebrew formula, GHCR image tags, docs version branch) reference it by
   tag, and deleting it breaks those references without removing the
   already-distributed artifacts.

## 3. Roll back the GHCR image

`ghcr-publish.yml` pushes `ghcr.io/kubestellar/kubestellar-mcp` tagged with the
exact version, the `{major}.{minor}` floating tag, and — for any non-nightly
release — the mutable `latest` tag. A bad stable release means `latest` now
points at broken code.

1. Identify the last known-good version tag (the stable release immediately
   before the bad one).
2. Re-run `ghcr-publish.yml` via `workflow_dispatch`, passing the known-good
   tag as the `tag` input. This rebuilds and re-pushes that version's image,
   which overwrites the `latest` tag (and matching `{major}.{minor}` tag) back
   to the known-good digest.
3. Confirm with `docker manifest inspect ghcr.io/kubestellar/kubestellar-mcp:latest`
   that the digest now matches the known-good build, not the bad one.
4. Leave the bad version's own immutable version tag (e.g. `:0.9.3`) in place
   for forensic/reproducibility purposes — only `latest` and the shared
   `{major}.{minor}` tag need to be moved off of it.

## 4. Revert the Homebrew formula

GoReleaser pushes updated formulas for `kubestellar-ops` and
`kubestellar-deploy` directly to `Formula/` in `kubestellar/homebrew-tap` on
every **stable** release. Nightly releases must not touch the formulas: a
nightly overwriting the stable formula serves a one-night build to every
`brew install`/`brew upgrade` user under the stable channel (the
kubestellar/homebrew-tap#423 class of failure; the same defect, fixed
kubestellar/console#25207, left both formulas at
`v0.9.26-nightly.20261204` until kubestellar/homebrew-tap#827 repinned
them to `0.9.25`).

The withhold is a three-part gate:

- `.goreleaser.yaml`'s `brews` entries carry
  `skip_upload: '{{ if .Env.HOMEBREW_TAP_TOKEN }}false{{ else }}true{{ end }}'`,
  so GoReleaser skips the Homebrew publish whenever the `HOMEBREW_TAP_TOKEN`
  env var is empty, whatever emptied it. This part is in the tree and
  guarded by `scripts/__tests__/homebrew-skip-upload.test.sh`.
- `release.yml` withholds `HOMEBREW_TAP_TOKEN` on nightly releases, which is
  what actually empties it per release type. This part is in the tree too
  (same guard), in the `Run GoReleaser` step's `env:` block:

  ```yaml
          # Withhold the tap token on nightly releases so GoReleaser's
          # skip_upload check in .goreleaser.yaml skips the Homebrew
          # publish: a nightly must not overwrite the stable
          # Formula/kubestellar-{ops,deploy}.rb (same fix as
          # kubestellar/console#25207).
          HOMEBREW_TAP_TOKEN: ${{ needs.determine-version.outputs.release_type != 'nightly' && secrets.HOMEBREW_TAP_TOKEN || '' }}
  ```

  `determine-version` (this workflow's job id; note the hyphen, unlike
  console's `determine_version`) already outputs `release_type`, so the
  reference works as written. Stable runs (weekly/patch/minor/major)
  evaluate to the secret exactly as before; nightly runs evaluate to the
  empty string and GoReleaser skips the brew pipe.

If a nightly run has already overwritten the formulas, the repair is the
same repin as a bad stable release:

1. In `kubestellar/homebrew-tap`, find the commit that bumped the affected
   formula(s) to the bad version.
2. Open a revert PR restoring the previous formula content (previous `url`,
   `sha256`, and `version`). Do not merge it yourself — operations agents
   never merge their own PRs; tag a maintainer for review given the
   user-facing urgency. Follow kubestellar/homebrew-tap's
   `runbooks/formula-rollback.md` (Option A) so the restored file is
   byte-identical to goreleaserbot's own stable-tag commit for that version
   and the next stable publish applies cleanly on top.
3. Once merged, `brew upgrade kubestellar-ops`/`kubestellar-deploy` will
   reinstall the known-good version for anyone who has not already upgraded,
   and stops the bad version from being newly installed.

### The manual fallback: `goreleaser.yml`

`.github/workflows/goreleaser.yml` (the manual re-run fallback for an
existing tag) gates the same withhold on the tag itself rather than a
release-type job, because it has no `determine-version` job to read from.
Its `Run GoReleaser` step carries:

```yaml
          # Manual fallback only: goreleaser.yml re-releases an existing
          # tag, so gate the tap publish on what the tag names rather
          # than a release-type job. Nightly tags (vX.Y.Z-nightly.DATE)
          # must not overwrite the stable Formula/kubestellar-{ops,deploy}.rb
          # (same fix as kubestellar/console#25207, ported for #1414).
          HOMEBREW_TAP_TOKEN: ${{ !contains(github.event.inputs.tag, '-nightly.') && secrets.HOMEBREW_TAP_TOKEN || '' }}
```

Both halves of the gate are in the tree and guarded by
`scripts/__tests__/homebrew-skip-upload.test.sh`, so they cannot silently
drift apart: the test fails if a `brews` entry loses `skip_upload`, if its
polarity flips, if either workflow's token withhold is dropped or edited
into ambiguity, or if the token env var is renamed.

## 5. Check the docs version branch dispatch

For non-prerelease (stable) versions, `release.yml` fires a
`create-version-branch` repository_dispatch to `kubestellar/docs`, which cuts
a new versioned docs branch there.

1. If the bad release only affects runtime behavior (not documented
   CLI/API surface), no docs action is needed.
2. If the bad release's docs branch describes now-inaccurate behavior (e.g. a
   flag or tool that doesn't work as documented), open an issue in
   `kubestellar/docs` referencing this rollback and the affected version
   branch so the docs team can annotate or hold that branch until the fix
   ships.

## 6. Ship the fix

1. Merge the fix through the normal PR process.
2. Re-enable the Release workflow (step 1) and trigger a `patch` release via
   `workflow_dispatch` rather than waiting for the next cron run, so the fix
   reaches users as quickly as the original bad release did.
3. Update the yanked release's notes (step 2) with a link to the fixed
   version once it is published.

## 7. Postmortem

File a postmortem using `docs/postmortem-template.md` for any rollback that
reached users (i.e. anything beyond a caught-in-CI failure). Reference the
yanked release tag, the GHCR/Homebrew rollback actions taken, and any gaps
this runbook didn't cover.
