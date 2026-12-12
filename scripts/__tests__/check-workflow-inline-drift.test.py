#!/usr/bin/env python3
"""Behavior tests for scripts/check_workflow_inline_drift.py - the
copy-identity gate ported from kubestellar/console's #25601 (itself
the port of console-marketplace#1247, the accepted
console-marketplace#1245 ruling) as this repository's half of issue
#1543.

The gate exists because the same shell/jq logic pasted inline at
multiple .github/workflows/*.yml sites drifts silently: .jscpd.json
covers pkg/cmd/internal Go only, and the patrol's own suite pins one
copy's behavior from a stubbed gh, not the identity of the copies. The
founding instance (#1543) is the search-then-select dedup block pasted
at four sites in two filter variants - and the sibling repos already
lived the failure mode (console-marketplace #1244: four copies drifted
between the two commits of one PR; console's five-site #25598).

These tests pin the gate's contract against synthetic workflow trees:
drifted pairs are reported, identical copies pass, variable-name
differences are not drift, quoted-literal differences ARE drift (the
founding class drifted inside a quoted jq program), echo/printf output
vocabulary is out of scope, assignments with command values are
compared, and the real tree's four dedup sites are rewired to the
tested select-tracker mode (the landing this suite's wiring guards).

This is a python3 unittest suite rather than a *.test.sh one because
the gate itself is Python: the SUT is imported directly for the unit
cases, the same shape console's port runs. run_shell_tests.sh
discovers only *.test.sh, so this suite is wired into build-test.yml
by name beside the shell discovery (the drift-gate step below the
"Run shell tests" step).

Run: python3 scripts/__tests__/check-workflow-inline-drift.test.py
"""
import importlib.util
import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SUT = os.path.join(HERE, "..", "check_workflow_inline_drift.py")
REPO_ROOT = os.path.normpath(os.path.join(HERE, "..", ".."))


def _load_gate():
    spec = importlib.util.spec_from_file_location(
        "check_workflow_inline_drift", SUT
    )
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def _write(root, relpath, content):
    path = os.path.join(root, relpath)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(content)
    return path


GATE = _load_gate()

# The founding shape: the search-then-select dedup block the four
# alerting sites pasted (issue #1543).
DEDUP_BLOCK = """          LABEL="workflow-failure"
          SEARCH_TITLE="Some stable tracker title"
          export SEARCH_TITLE

          EXISTING=$(gh issue list \\
            --repo "$REPOSITORY" \\
            --state open \\
            --label "$LABEL" \\
            --search "in:title \\"${SEARCH_TITLE}\\"" \\
            --json number,title \\
            --jq '.[] | select(.title == env.SEARCH_TITLE) | .number' \\
          )
"""

# The same block with a drifted jq warning tail (the #1244 shape: the
# drift was inside the quoted jq program).
DEDUP_BLOCK_DRIFTED = """          LABEL="workflow-failure"
          SEARCH_TITLE="Some stable tracker title"
          export SEARCH_TITLE

          EXISTING=$(gh issue list \\
            --repo "$REPOSITORY" \\
            --state open \\
            --label "$LABEL" \\
            --search "in:title \\"${SEARCH_TITLE}\\"" \\
            --json number,title \\
            --jq '.[] | select(.title == env.SEARCH_TITLE) | .number | add_a_new_arm' \\
          )
"""

# A workflow whose run block carries one paste of the dedup block.
WORKFLOW_A = """name: A
on: [push]
jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - name: Check for existing open issue
        env:
          REPOSITORY: kubestellar/kubestellar-mcp
        run: |
""" + DEDUP_BLOCK

# The same workflow with a different site-specific variable NAME for
# the label (main-broken's INCIDENT_LABEL shape).
WORKFLOW_A_RENAMED = """name: A
on: [push]
jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - name: Check for existing incident
        env:
          REPOSITORY: kubestellar/kubestellar-mcp
        run: |
""" + DEDUP_BLOCK.replace('"$LABEL"', '"$INCIDENT_LABEL"')


def _workflow_with_body(body):
    return (
        "name: W\non: [push]\njobs:\n  build:\n    runs-on: ubuntu-latest\n"
        "    steps:\n      - name: Step one\n        run: |\n" + body
    )


def _workflow_two_steps(first_body, second_body):
    """One workflow, one job, two named steps, one run block each."""
    return (
        "name: W\non: [push]\njobs:\n  build:\n    runs-on: ubuntu-latest\n"
        "    steps:\n"
        "      - name: Step one\n        run: |\n" + first_body
        + "      - name: Step two\n        run: |\n" + second_body
    )


# The landing's site labels must name the step each run block lives in
# even when the block is followed by ANOTHER step: a steps list's
# blocks are separated by the next step's `- name:` line, which the
# block scan must re-examine, not skip past (the off-by-one this
# regression case pins: every step after a multi-line run block was
# labeled with the FIRST block's step name, so a firing gate sent the
# reader to the wrong place in the file).
WORKFLOW_TWO_STEPS = """name: T
on: [push]
jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - name: First step
        run: |
""" + DEDUP_BLOCK + """      - name: Second step
        run: |
""" + DEDUP_BLOCK_DRIFTED


# One run block carrying TWO same-shaped, textually divergent
# statements: sibling commands of one step, not copies at two sites
# (the docs #7892 / console #25633 audited shape - a step reported as
# drifted against itself; console measured 23 of its 60 warning pairs
# as exactly this).
SELF_PAIR_WORKFLOW = """name: S
on: [push]
jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - name: One step two arms
        run: |
""" + DEDUP_BLOCK + DEDUP_BLOCK_DRIFTED


# The same step NAME pasted into TWO DIFFERENT JOBS of one workflow,
# drifted between the jobs: copies at two genuinely different sites -
# the founding drift class - which the label-equality skip suppressed
# because both blocks carried the identical site label
# ``cross-job-pair.yml: Commit tuning config`` (the console sibling's
# review shape: auto-qa-tuner.yml's three ``Commit tuning config``
# steps in daily-feedback/weekly-analysis/cncf-intelligence).
CROSS_JOB_PAIR_WORKFLOW = """name: CJ
on: [push]
jobs:
  daily:
    runs-on: ubuntu-latest
    steps:
      - name: Commit tuning config
        run: |
""" + DEDUP_BLOCK + """  weekly:
    runs-on: ubuntu-latest
    steps:
      - name: Commit tuning config
        run: |
""" + DEDUP_BLOCK_DRIFTED


def _workflow_with_one_line_run(name, command):
    return (
        "name: W\non: [push]\njobs:\n  build:\n    runs-on: ubuntu-latest\n"
        "    steps:\n      - name: " + name + "\n        run: " + command + "\n"
    )


class GateUnitTests(unittest.TestCase):
    """check_all() against synthetic trees."""

    def test_drifted_pair_is_reported(self):
        # The founding class: same shape, divergent text -> one
        # violation naming both sites.
        with tempfile.TemporaryDirectory() as root:
            _write(root, ".github/workflows/a.yml", WORKFLOW_A)
            _write(
                root,
                ".github/workflows/b.yml",
                _workflow_with_body(DEDUP_BLOCK_DRIFTED),
            )
            violations = GATE.check_all(GATE.Path(root))
            self.assertEqual(len(violations), 1)
            site_a, site_b, _ta, _tb = violations[0]
            # the pair's member order is not part of the contract;
            # both files must be named
            self.assertIn("a.yml", site_a + site_b)
            self.assertIn("b.yml", site_a + site_b)

    def test_identical_copies_pass(self):
        # Identical pastes are the ratchet holding, not a miss.
        with tempfile.TemporaryDirectory() as root:
            _write(root, ".github/workflows/a.yml", WORKFLOW_A)
            _write(
                root,
                ".github/workflows/b.yml",
                _workflow_with_body(DEDUP_BLOCK),
            )
            self.assertEqual(GATE.check_all(GATE.Path(root)), [])

    def test_variable_name_difference_is_not_drift(self):
        # main-broken's $INCIDENT_LABEL vs $LABEL: a variable NAME
        # difference in a pasted block is not behavioral drift.
        with tempfile.TemporaryDirectory() as root:
            _write(root, ".github/workflows/a.yml", WORKFLOW_A)
            _write(
                root, ".github/workflows/b.yml",
                _workflow_with_body(
                    DEDUP_BLOCK.replace('"$LABEL"', '"$INCIDENT_LABEL"')
                ),
            )
            self.assertEqual(GATE.check_all(GATE.Path(root)), [])

    def test_quoted_literal_difference_is_drift(self):
        # The #1244 founding drift: inside a quoted literal. The
        # identity key masks BOTH quote forms' contents, so a pair
        # drifted inside its quoted jq program (single-quoted, the
        # founding shape) or its search argument (double-quoted) shares
        # a key while the comparison text differs -> reported.
        for drifted in (
            # single-quoted drift: the jq program's tail (the exact
            # #1244 shape - and the shape the marketplace port missed,
            # its key masked double quotes only)
            DEDUP_BLOCK.replace(
                "select(.title == env.SEARCH_TITLE) | .number",
                "select(.title == env.SEARCH_TITLE) | .number | extra",
            ),
            # double-quoted drift: the search qualifier
            DEDUP_BLOCK.replace("in:title", "in:title,body"),
        ):
            with tempfile.TemporaryDirectory() as root:
                _write(root, ".github/workflows/a.yml", WORKFLOW_A)
                _write(
                    root, ".github/workflows/b.yml",
                    _workflow_with_body(drifted),
                )
                violations = GATE.check_all(GATE.Path(root))
                self.assertEqual(
                    len(violations), 1,
                    f"a quoted-literal drift must form a reported pair: "
                    f"{drifted[:80]}",
                )

    def test_echo_output_vocabulary_is_out_of_scope(self):
        # The console calibration: long echo lines are messages, not
        # pasted logic (125 of 178 raw pairs were this family).
        with tempfile.TemporaryDirectory() as root:
            _write(
                root, ".github/workflows/a.yml",
                _workflow_with_body(
                    '          echo " - Magic numbers: use named constants '
                    '(e.g., const RETRY_DELAY_MS = 5000)"\n'
                ),
            )
            _write(
                root, ".github/workflows/b.yml",
                _workflow_with_body(
                    '          echo " - No-op assertions: fix the test, '
                    "don't weaken the assertion\"\n"
                ),
            )
            self.assertEqual(GATE.check_all(GATE.Path(root)), [])

    def test_short_statements_are_below_the_floor(self):
        # A two-token line is the language, not a copy.
        with tempfile.TemporaryDirectory() as root:
            _write(
                root, ".github/workflows/a.yml",
                _workflow_with_body("          set -euo pipefail\n"),
            )
            _write(
                root, ".github/workflows/b.yml",
                _workflow_with_body("          set -euo pipefail\n"),
            )
            self.assertEqual(GATE.check_all(GATE.Path(root)), [])

    def test_plain_value_assignment_is_plumbing(self):
        # LABEL=workflow-failure is per-site plumbing, not a command.
        with tempfile.TemporaryDirectory() as root:
            _write(
                root, ".github/workflows/a.yml",
                _workflow_with_body("          LABEL=workflow-failure\n"),
            )
            _write(
                root, ".github/workflows/b.yml",
                _workflow_with_body("          LABEL=incident\n"),
            )
            self.assertEqual(GATE.check_all(GATE.Path(root)), [])

    def test_missing_workflow_dir_scans_clean(self):
        with tempfile.TemporaryDirectory() as root:
            self.assertEqual(GATE.check_all(GATE.Path(root)), [])

    def test_comment_lines_do_not_participate(self):
        with tempfile.TemporaryDirectory() as root:
            _write(
                root, ".github/workflows/a.yml",
                _workflow_with_body(
                    "          # this comment line is long enough to "
                    "look like a statement if comments were compared\n"
                ),
            )
            _write(
                root, ".github/workflows/b.yml",
                _workflow_with_body(
                    "          # and this one differs from it in text "
                    "entirely but comments are never compared here\n"
                ),
            )
            self.assertEqual(GATE.check_all(GATE.Path(root)), [])

    def test_site_label_names_the_step(self):
        # A violation must name both sites well enough to find them:
        # file plus step name.
        with tempfile.TemporaryDirectory() as root:
            _write(root, ".github/workflows/a.yml", WORKFLOW_A)
            _write(
                root, ".github/workflows/b.yml",
                _workflow_with_body(DEDUP_BLOCK_DRIFTED),
            )
            violations = GATE.check_all(GATE.Path(root))
            site_a, site_b, _ta, _tb = violations[0]
            self.assertIn("Check for existing", site_a + site_b)

    def test_site_label_names_the_step_after_a_run_block(self):
        # The off-by-one regression: the block scan used to advance past
        # the line its body loop broke on - the next step's `- name:`
        # line in a normal steps list - so every step after a
        # multi-line run block inherited the FIRST block's step name
        # and a firing violation named the wrong place in the file.
        # The synthetic trees above end with their run block, so no
        # following `- name:` line existed to be skipped: this case
        # puts a second step AFTER the drifted block.
        with tempfile.TemporaryDirectory() as root:
            _write(root, ".github/workflows/t.yml", WORKFLOW_TWO_STEPS)
            sites = [
                site
                for site, _block_id, _body in GATE._iter_run_blocks(
                    GATE.Path(root) / ".github" / "workflows" / "t.yml"
                )
            ]
            self.assertEqual(
                sites,
                [
                    "t.yml: build/First step",
                    "t.yml: build/Second step",
                ],
                "each run block must carry its own step's name, not the "
                "first block's",
            )
            # and the violation that pair produces still names both
            # steps, so the gate's reader is sent to the right places.
            violations = GATE.check_all(GATE.Path(root))
            self.assertEqual(len(violations), 1)
            site_a, site_b, _ta, _tb = violations[0]
            self.assertEqual(
                sorted([site_a, site_b]),
                ["t.yml: build/First step", "t.yml: build/Second step"],
            )

    def test_one_line_run_steps_are_compared(self):
        # A pasted block can be written as a one-line
        # `run: cmd1 && cmd2 ...` step rather than a block scalar; the
        # gate's scan must collect it (not only `run: |` bodies) so a
        # 12-token-plus one-line paste is not invisible to the gate.
        one_liner = (
            "scripts/startup_failure_patrol.sh select-tracker "
            '--repo "$REPOSITORY" --state open '
            '--label "workflow-failure" --json number,title --jq \'.[]\''
        )
        drifted = one_liner.replace('"workflow-failure"', '"alert-canary"')
        with tempfile.TemporaryDirectory() as root:
            _write(
                root, ".github/workflows/a.yml",
                _workflow_with_one_line_run("Leg one", one_liner),
            )
            _write(
                root, ".github/workflows/b.yml",
                _workflow_with_one_line_run("Leg two", drifted),
            )
            violations = GATE.check_all(GATE.Path(root))
            self.assertEqual(
                len(violations), 1,
                "a quoted-literal drift in a one-line run step must be "
                "reported, not invisible to the gate",
            )
            site_a, site_b, _ta, _tb = violations[0]
            self.assertEqual(
                sorted([site_a, site_b]),
                ["a.yml: build/Leg one", "b.yml: build/Leg two"],
            )

    def test_identical_one_line_run_steps_pass(self):
        # The ratchet holds for one-line runs too: identical copies are
        # not a violation, and the tree's real one-liners (`run: go
        # build ./...` and kin, all below the token floor) stay silent.
        one_liner = (
            "scripts/startup_failure_patrol.sh select-tracker "
            '--repo "$REPOSITORY" --state open '
            '--label "workflow-failure" --json number,title --jq \'.[]\''
        )
        with tempfile.TemporaryDirectory() as root:
            _write(
                root, ".github/workflows/a.yml",
                _workflow_with_one_line_run("Leg one", one_liner),
            )
            _write(
                root, ".github/workflows/b.yml",
                _workflow_with_one_line_run("Leg two", one_liner),
            )
            self.assertEqual(GATE.check_all(GATE.Path(root)), [])

    def test_a_step_cannot_drift_against_itself(self):
        # The docs #7892 / console #25683 site-attribution fix: two
        # same-shaped statements inside ONE run block are sibling
        # commands of one step, not copies at two sites. The drift
        # class is copies at DIFFERENT sites; a same-site pair is
        # noise that buries the real pairs (console's audit measured
        # 23 of its 60 warning pairs as exactly this shape). Red on
        # the pre-fix gate: the pair loop reported the step with
        # itself.
        with tempfile.TemporaryDirectory() as root:
            _write(root, ".github/workflows/s.yml", SELF_PAIR_WORKFLOW)
            self.assertEqual(GATE.check_all(GATE.Path(root)), [])

    def test_cross_job_same_name_steps_do_drift(self):
        # The sibling skip must compare run-block identity, not site
        # labels: two run blocks in DIFFERENT jobs sharing a - name:
        # are copies at two sites (the founding drift class), but the
        # label-equality skip suppressed their pair because both
        # labels read ``cross-job-pair.yml: Commit tuning config``.
        # Red on the pre-identity gate: the skip removed the pair and
        # check_all returned [].
        with tempfile.TemporaryDirectory() as root:
            _write(root, ".github/workflows/cj.yml", CROSS_JOB_PAIR_WORKFLOW)
            pairs = GATE.check_all(GATE.Path(root))
            self.assertEqual(len(pairs), 1, pairs)
            site_a, site_b, _text_a, _text_b = pairs[0]
            # The two jobs' copies now carry DISAMBIGUATED labels
            # (this port's job component): a maintainer reading the
            # warning is sent to the job whose copy to open, where the
            # pre-port form read as a bare self-pair.
            self.assertEqual(
                sorted([site_a, site_b]),
                [
                    "cj.yml: daily/Commit tuning config",
                    "cj.yml: weekly/Commit tuning config",
                ],
            )
            self.assertNotEqual(site_a, site_b)

    def test_sibling_pair_plus_later_copy_still_reports_the_cross_block_pair(self):
        # The PR #1550 review finding on the identity skip's landing: it
        # compared only each text variant's FIRST site's run block, so a
        # run block carrying sibling variants A and B (the shape the
        # skip exists for) alongside a later run block carrying a copy
        # of one of them was skipped entirely - both variants' first
        # occurrences sat in the one sibling block, and the real
        # cross-block pair (the later copy vs the sibling block's other
        # variant: same identity key, divergent text, different run
        # blocks, exactly this gate's drifted-copy definition) was
        # permanently unreported. Reproduced at head with this shape:
        # 0 violations where one real pair exists, both block orderings
        # (a drifted twin pasted into the same step as its canonical
        # form stayed invisible while the canonical form also existed
        # at a later step); console #25684's second fix closed the same
        # defect on the port this gate came from. The skip must hold
        # for EVERY site combination of the two variants, so any single
        # cross-block pairing between the two lists is reported and the
        # skip fires only on a PURE sibling pair. Red on the pre-fix
        # gate: the sibling-block-first orderings returned [].
        variant_a = (
            "          gh label create \"label-one\" --color \"ff0000\" "
            "--description \"First description here long enough\" "
            "--repo \"$REPOSITORY\" 2>/dev/null || true\n"
        )
        variant_b = (
            "          gh label create \"label-two\" --color \"00ff00\" "
            "--description \"Second description here long enough\" "
            "--repo \"$REPOSITORY\" 2>/dev/null || true\n"
        )
        for copy_label, copied in (
            ("variant A", variant_a),
            ("variant B", variant_b),
        ):
            for first_block, second_block in (
                # the sibling pair first, the copy in a later block
                (variant_a + variant_b, copied),
                # the copy first, the sibling pair in a later block
                (copied, variant_a + variant_b),
            ):
                with tempfile.TemporaryDirectory() as root:
                    _write(
                        root, ".github/workflows/a.yml",
                        _workflow_two_steps(first_block, second_block),
                    )
                    violations = GATE.check_all(GATE.Path(root))
                    self.assertEqual(
                        len(violations), 1,
                        f"a sibling pair plus a copy of {copy_label} in a "
                        f"different run block must report the cross-block "
                        f"pair, not silence it",
                    )
                    site_a, site_b, _ta, _tb = violations[0]
                    # the pair must name the two DIFFERENT steps, so a
                    # maintainer reading the warning is sent to both
                    # blocks, not to the sibling block alone.
                    self.assertIn("Step one", site_a + site_b)
                    self.assertIn("Step two", site_a + site_b)
                    self.assertNotEqual(site_a, site_b)
        # The skip itself still holds where it exists: a PURE sibling
        # pair (both variants in one run block, no other block
        # carrying either) stays silent - this is the noise the skip
        # exists to remove, and the every-combination rule must not
        # reintroduce it.
        with tempfile.TemporaryDirectory() as root:
            _write(
                root, ".github/workflows/a.yml",
                _workflow_two_steps(
                    variant_a + variant_b, "          true\n"
                ),
            )
            self.assertEqual(GATE.check_all(GATE.Path(root)), [])

    def test_compiled_lock_files_are_out_of_scope(self):
        # gh-aw compiled *.lock.yml artifacts are regenerated from
        # their sources: a divergence between two locks is a compiler
        # or source difference, never hand drift, and reporting it
        # sends a maintainer to edit a file whose header forbids
        # editing (docs #7892's exclusion; this tree carries none
        # today). Red on the pre-fix gate: the *.yml glob matched
        # *.lock.yml too.
        with tempfile.TemporaryDirectory() as root:
            _write(root, ".github/workflows/a.lock.yml", WORKFLOW_A)
            _write(
                root,
                ".github/workflows/b.lock.yml",
                _workflow_with_body(DEDUP_BLOCK_DRIFTED),
            )
            self.assertEqual(GATE.check_all(GATE.Path(root)), [])

    def test_hand_authored_yml_still_scanned_beside_locks(self):
        # The lock-file filter must not swallow the hand-authored
        # files: the founding drifted pair still reports when a
        # compiled lock file sits in the same directory.
        with tempfile.TemporaryDirectory() as root:
            _write(root, ".github/workflows/a.yml", WORKFLOW_A)
            _write(
                root,
                ".github/workflows/b.yml",
                _workflow_with_body(DEDUP_BLOCK_DRIFTED),
            )
            _write(root, ".github/workflows/c.lock.yml", WORKFLOW_A)
            violations = GATE.check_all(GATE.Path(root))
            self.assertEqual(len(violations), 1)

    def test_site_labels_carry_the_job_component(self):
        # The reviewer's residual finding on PR #1550: the site label
        # was ``file: step`` with no job component, so a warning
        # naming a step name repeated across jobs (build-test.yml
        # repeats ``Set up Go`` across two jobs and ``Checkout``
        # across five) read as ``cj.yml: Set up Go and cj.yml: Set up
        # Go`` - unfindable, and it reads as a self-pair. The label
        # now names the job each repeated step lives in, matching the
        # port siblings (docs #7903, console-marketplace #1296) and
        # the console reference (console #25684's 6afcca90/b0e65ea
        # lineage). Red on the pre-port gate: the sites came back
        # job-less.
        with tempfile.TemporaryDirectory() as root:
            _write(root, ".github/workflows/t.yml", WORKFLOW_TWO_STEPS)
            sites = [
                site
                for site, _block_id, _body in GATE._iter_run_blocks(
                    GATE.Path(root) / ".github" / "workflows" / "t.yml"
                )
            ]
            for site in sites:
                self.assertRegex(
                    site, r"^t\.yml: build/",
                    "every site label in a jobs: workflow must name the "
                    "job before the step: " + site,
                )

    def test_two_space_keys_outside_jobs_are_not_job_names(self):
        # The job component's guard: a 2-space key under a top-level
        # section OTHER than jobs: (env:, defaults:) must never be
        # taken for a job name - a run block under it would be
        # mislabeled with an env key. The workflow below carries a
        # top-level env: block; the drift pair it contains still
        # reports with the plain (job-less until jobs:) form, not
        # ``some_var/...``.
        workflow = (
            "name: W\non: [push]\n"
            "env:\n  some_var: value\n"
            "jobs:\n  build:\n    runs-on: ubuntu-latest\n"
            "    steps:\n      - name: Step one\n        run: |\n"
            + DEDUP_BLOCK
            + "      - name: Step two\n        run: |\n"
            + DEDUP_BLOCK_DRIFTED
        )
        with tempfile.TemporaryDirectory() as root:
            _write(root, ".github/workflows/e.yml", workflow)
            violations = GATE.check_all(GATE.Path(root))
            self.assertEqual(len(violations), 1)
            for site in (violations[0][0], violations[0][1]):
                self.assertNotIn(
                    "some_var", site,
                    "a 2-space key under top-level env: must not be "
                    "mistaken for a job name: " + site,
                )
                self.assertIn("build/", site)


class GateCLITests(unittest.TestCase):
    """The CLI surface, exit codes and the WARNING_ONLY landing."""

    def _run(self, root, env_extra=None):
        env = dict(os.environ)
        if env_extra:
            env.update(env_extra)
        return subprocess.run(
            [sys.executable, SUT, "--root", root],
            capture_output=True,
            text=True,
            env=env,
        )

    def test_real_tree_exits_zero(self):
        # The landing state: this repository's tree measures ZERO
        # divergent pairs (measured 2026-12-10, immediately after the
        # four-site rewiring), so the gate prints its clean OK line
        # and exits 0. The warning-only ceiling (the #1200
        # warning-first ruling shape) still guards any future pair:
        # warnings print as ::warning:: and the exit stays 0 - so the
        # tree's first divergent pair makes the gate print
        # ::warning:: lines BEFORE its trailing "OK (warning-only)"
        # summary, and the stdout may start with either shape. Pinning
        # a bare startswith("OK") here would red the build-test job on
        # exactly the event the gate exists to surface, silently
        # flipping the warning-only landing into enforcement.
        res = self._run(REPO_ROOT)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertTrue(
            res.stdout.startswith(("OK", "::warning::")),
            f"unexpected gate output: {res.stdout!r}",
        )

    def test_real_tree_clean_or_warnings_only(self):
        # This tree measured ZERO divergent pairs on landing day
        # (2026-12-10, immediately after the four-site rewiring): the
        # gate prints its OK line with no ::warning:: at all. The
        # contract this pins: whatever the tree reports, warnings are
        # ::warning:: and never ::error:: (the warning-only landing),
        # and the exit code is 0 either way.
        res = self._run(REPO_ROOT)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertNotIn("::error::", res.stdout)

    def test_warning_only_gate_never_emits_errors(self):
        with tempfile.TemporaryDirectory() as root:
            _write(root, ".github/workflows/a.yml", WORKFLOW_A)
            _write(
                root, ".github/workflows/b.yml",
                _workflow_with_body(DEDUP_BLOCK_DRIFTED),
            )
            res = self._run(root)
            # warning-only: drifted pairs exit 0 with ::warning::
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertIn("::warning::", res.stdout)
            self.assertNotIn("::error::", res.stdout)

    def test_usage_error_exits_two(self):
        res = subprocess.run(
            [sys.executable, SUT, "--unknown-flag"],
            capture_output=True,
            text=True,
        )
        self.assertEqual(res.returncode, 2)


class LandingInvariants(unittest.TestCase):
    """Properties the landing itself must hold."""

    def test_warning_only_is_set_on_landing(self):
        # The ratchet only tightens: the warning-only landing state is
        # itself pinned, so flipping to enforcement is a deliberate
        # change this test catches.
        self.assertTrue(GATE.WARNING_ONLY)

    def test_min_statement_tokens_is_twelve(self):
        # The floor is pinned: raising it silently loosens the gate,
        # lowering it fires on shell vocabulary.
        self.assertEqual(GATE.MIN_STATEMENT_TOKENS, 12)

    def test_the_calibration_comment_matches_the_live_measurement(self):
        # The WARNING_ONLY comment must not carry a stale pair count
        # (#1584): the gate measures ZERO drifted pairs on the merged
        # tree (the founding four sites were rewired in the same PR
        # that landed the gate), so a comment still claiming the
        # warning-only state holds live drift visible misinforms the
        # maintainer judging the enforcement flip. Pin both halves:
        # the real tree measures zero pairs, and the comment says so
        # rather than citing the pre-landing 53.
        with open(SUT, "r", encoding="utf-8") as fh:
            source = fh.read()
        self.assertIn(
            "zero drifted pairs",
            source,
            "the WARNING_ONLY calibration comment must state the live "
            "(zero-pair) measurement, not the pre-landing 53 (#1584)",
        )
        self.assertNotIn(
            "53\n# pairs the calibrated gate reports on today's tree",
            source,
            "the calibration comment must not claim today's tree "
            "still reports the pre-landing 53 pairs (#1584)",
        )
        # The live measurement itself: the gate's own check_all on the
        # real repo tree must report no violations, so a drift landing
        # between the comment's claim and a suite run is caught here
        # and not only in CI's gate step.
        violations = GATE.check_all(GATE.Path(REPO_ROOT))
        self.assertEqual(
            violations,
            [],
            "the calibration comment claims a zero-pair tree but the "
            "gate measures drifted pairs on it: fix the tree (or the "
            "comment) before the enforcement flip (#1584)",
        )

    def test_the_founding_four_sites_were_rewired_to_the_mode(self):
        # The #1543 landing on the real tree: all four dedup sites
        # now invoke the tested select-tracker mode instead of pasting
        # the block inline (the rewiring landed with this suite's
        # wiring). The ratchet this pins: no workflow carries either
        # filter variant of the inline jq shape anymore, and every
        # site the original four-site census named (the patrol's
        # open-issue check and the canary's three legs) invokes the
        # mode. A new fifth copy of the inline shape failing the
        # first half of this test is exactly the regression the gate
        # exists for.
        workflow_dir = GATE.Path(REPO_ROOT) / ".github" / "workflows"
        inline_sites = []
        mode_sites = []
        expected_sites = (
            "startup-failure-patrol.yml",
            "alert-canary.yml",
        )
        for workflow in sorted(workflow_dir.glob("*.yml")):
            text = workflow.read_text(encoding="utf-8")
            # Both filter variants of the pasted block: the --search
            # form the patrol and the canary's liveness leg pasted,
            # and the --label form the canary's two other legs
            # pasted.
            if "select(.title == $t)" in text:
                inline_sites.append(workflow.name)
            if "startup_failure_patrol.sh select-tracker" in text:
                mode_sites.append(workflow.name)
        self.assertEqual(
            inline_sites, [],
            f"the inline search-then-select dedup shape is back: "
            f"{inline_sites} - rewire the site(s) to the "
            f"select-tracker mode (issue #1543)",
        )
        for expected in expected_sites:
            self.assertIn(
                expected, mode_sites,
                f"{expected} no longer invokes the select-tracker "
                f"mode - the rewiring regressed (issue #1543)",
            )
        # alert-canary.yml carries three sites (the patrol-liveness
        # leg, the notify-failure leg, and the staleness leg).
        canary_invocations = (
            workflow_dir / "alert-canary.yml"
        ).read_text(encoding="utf-8").count(
            "startup_failure_patrol.sh select-tracker"
        )
        self.assertGreaterEqual(
            canary_invocations, 3,
            f"alert-canary.yml carries only "
            f"{canary_invocations} select-tracker invocation(s); a "
            f"canary leg lost its dedup",
        )


if __name__ == "__main__":
    unittest.main(verbosity=2)
