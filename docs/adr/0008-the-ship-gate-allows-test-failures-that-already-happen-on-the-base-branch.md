---
status: accepted (2026-12-01, after the dirty-tree and base-branch-failures grilling; #162)
---

# The ship gate allows test failures that already happen on the base branch

On a Statamic project, one test was already failing on the base branch before the task started. The tests the ticket wrote were all green. `run-checks.sh` only knew pass or fail for each check, so the failing check meant no `VERIFIED`: the verifier reported FAIL, and the reviewer turned it into a blocker. The implementer, verifier and reviewer then looped on a failure the ticket couldn't fix. The ship gate exists to catch regressions, so a failure may only pass when Otto has shown it isn't this branch's, or when the user waives it (#163).

## Decisions

- **Only test checks are compared.** `unit`, `integration` and `e2e`. `lint` and `types` keep blocking as they did, and when either fails, nothing is compared.
- **Only when needed.** The comparison runs only when a test check fails in a full run (`run-checks.sh <task> all`) of a delivery task. A passing run does nothing extra. MR reviews (`mr-<iid>`) never run it.
- **On the merge-base, in a temporary worktree.** The failing checks run again on `git merge-base HEAD origin/$BASE_BRANCH`, in `<git-common-dir>/pipeline-baselines/<task>`, next to the review worktrees. Dependencies are set up as for an MR review (now `scratch-lib.sh`, shared): when the lockfiles, `composer.lock` included, match, `node_modules/` is a link to the main checkout's, and `INSTALL_CMD` runs otherwise. Untracked `.env` and `.env.testing` are copied from the main checkout. The worktree is removed afterwards, after a failure too. Logs: `.work/<task>/logs/baseline.log` and `logs/baseline-<check>.log`.
- **`vendor/` is never one link (#168).** Composer's autoloader and `vendor/bin`'s proxies find the project root from their own path with symlinks resolved, so through a linked `vendor/` the base run's tests would load the task branch's app code from the main checkout, and a regression would read as pre-existing. The worktree gets its own `vendor/` instead: each package folder is a link to the main checkout's (the lockfiles match, so they're the same), while `vendor/composer/`, `vendor/bin/` and the loose files are copied. Running `composer dump-autoload` through a link was ruled out: it rewrites the main checkout's autoloader.
- **Per test, by file and name.** `baseline-lib.sh` reads failing tests from Jest, Vitest, PHPUnit and Pest output as `<file><TAB><name>`, with the file relative to the checkout it ran in. A failing test is **pre-existing** when the same file and name also fail on the base run **and** the branch didn't change that file (`git diff --name-only <merge-base>`). A failure in a test file the branch changed always blocks.
- **Can't compare, so block.** No test names in either run, a failure whose file the output doesn't give, no `origin/$BASE_BRANCH`, a failed worktree or install, or a base run that crashes before any test: the failures block as before, and the message points to the waiver.
- **The user's waiver (#163).** `scripts/agent/waive-failure.sh <task> <check-or-test> "<reason>"`, run only by the user (the guard denies agents, and the waiver file `.work/<task>/waivers`), waives a whole test check or one test by its exact label, at HEAD only: a new commit cancels it. `lint` and `types` can't be waived. A waived failure prints `WAIVED`, isn't compared (the base isn't run when everything is waived), counts toward `VERIFIED` like a pre-existing one, and becomes a `- waived: <test>: <reason>` Gap line and an MR line with its reason. Any failing test can be waived, but the blocking message prints the command only when Otto can't compare.
- **Only pre-existing failures left:** `gate_record_run` records `VERIFIED` and prints `VERIFIED <sha> (N pre-existing failures, see verification.md)`. The verifier writes `Result: PASS` and one `- pre-existing: …` line per failure under `## Gaps`, which the pre-ship stop counts. The reviewer doesn't raise them, and the shipper adds a "Pre-existing failures" section to the MR description. There is no new approval step: the user sees them at the pre-ship stop.

## Considered options

- **Scoped runs** (run only the tests the ticket touched): rejected. A change can break a test it never touched, and the full suite exists to catch that.
- **Comparing per check** (the check fails on both, so let it through): rejected. It can't see a new failure inside a check that already fails.
- **A baseline taken at /start-task**: rejected. It costs a full extra run on every task, also the ones that pass.
- **Matching by test name alone**: not chosen. Jest's names don't include the file, so two files could share a name; the file is also what the "branch changed it" rule needs.

## Consequences

- **`VERIFIED` no longer means "everything green".** It means "no failure that this branch introduced or touched". The glossary's Verified commit says so.
- **A failing full run can take twice as long**, since the failing test checks run again on the base. Only runs that fail pay this.
- **A test that moves to another file counts as new**, since the file is part of the match. That blocks rather than letting a failure through.
- **A runner whose output Otto can't read** blocks as before and needs the waiver. A new runner means a new parser in `baseline-lib.sh` and a real output sample in `tests/fixtures/baseline/`.
