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
manually:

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

The withhold is a two-part gate:

- `.goreleaser.yaml`'s `brews` entries carry
  `skip_upload: '{{ if .Env.HOMEBREW_TAP_TOKEN }}false{{ else }}true{{ end }}'`,
  so GoReleaser skips the Homebrew publish whenever the `HOMEBREW_TAP_TOKEN`
  env var is empty, whatever emptied it. This part is in the tree and
  guarded by `scripts/__tests__/homebrew-skip-upload.test.sh`.
- `release.yml` withholds `HOMEBREW_TAP_TOKEN` on nightly releases, which is
  what actually empties it per release type. This part is a workflow-file
  change (spec below).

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

### Split release gate: spec for the `release.yml` half (tracked, not implemented)

The `HOMEBREW_TAP_TOKEN` withhold in `.github/workflows/release.yml` is a
workflow-file change; this repository's scripts cannot carry it in the same
PR as the goreleaser half. The exact replacement is:

In `.github/workflows/release.yml`, in the `Run GoReleaser` step's `env:`
block, replace the unconditional tap token:

```yaml
          HOMEBREW_TAP_TOKEN: ${{ secrets.HOMEBREW_TAP_TOKEN }}
```

with the release-type-conditional form (same shape as
kubestellar/console#25207):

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
reference works as written. Until this lands, the goreleaser half above is a
no-op on nightlies (the token is always set, so `skip_upload` never fires);
`scripts/__tests__/homebrew-skip-upload.test.sh` fails if this spec is
dropped or edited into ambiguity, so the two halves cannot silently drift
apart.

The same change belongs in `.github/workflows/goreleaser.yml` (the manual
re-run fallback for an existing tag): its `Run GoReleaser` step passes
`HOMEBREW_TAP_TOKEN: ${{ secrets.HOMEBREW_TAP_TOKEN }}` unconditionally.
That workflow has no `determine-version` job to read a release type from, so
gate it on the tag itself instead, right below the existing env line:

```yaml
          # Manual fallback only: goreleaser.yml re-releases an existing
          # tag, so gate the tap publish on what the tag names rather
          # than a release-type job. Nightly tags (vX.Y.Z-nightly.DATE)
          # must not overwrite the stable Formula/kubestellar-{ops,deploy}.rb
          # (same fix as kubestellar/console#25207, ported for #1414).
          HOMEBREW_TAP_TOKEN: ${{ !contains(github.event.inputs.tag, '-nightly.') && secrets.HOMEBREW_TAP_TOKEN || '' }}
```

Both workflow halves are order-independent of the goreleaser half in this
runbook's tree, but quietest with the goreleaser half in first: until
`skip_upload` exists, withholding the token instead makes GoReleaser fail
the publish step outright on a nightly (an empty tap token with no skip is
an auth error, not a skip), which would page the scheduled-run alert in the
`notify` job for every nightly until the goreleaser half merges.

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
