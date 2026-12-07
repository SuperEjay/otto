# Changelog

## Unreleased

### Upgrading

Run `install.sh --update` and merge each `<file>.new` it reports: the `requirements` and `pipeline` agents and the `/start-task` skill changed, and so did `start-task.sh`, `task-state.sh`, `next-stage.sh`, `clickup.sh`, `upload-evidence.sh` and `cleanup-task.sh`. Tasks already started keep their branch and run as before.

### Changes

- **`/start-task <id>` with only the task id: requirements first, then the route** (#201, ADR 0010). When you don't know yet whether the work needs a new branch, your existing branch or your own open MR, start with only the id. The task gets its work folder and ClickUp fetch, but no branch. The requirements agent adds a `## Route` section to requirements.md with one proposed route and why (a branch the task names wins over `BRANCH_PREFIX`). Approving the requirements stop approves the route, or reply with another. The orchestrator then applies it with `start-task.sh`, so the usual checks (uncommitted changes, a diverged branch, an MR that isn't yours, the base branch) run at that point; in manual mode the requirements agent's **Next:** line gives the exact `/start-task` command. Until the branch exists, the task may only fetch and analyse requirements: the router won't go past the requirements stop, `push-branch.sh`, `create-mr.sh` and `upload-evidence.sh` refuse it, and so does every `clickup.sh` write. With a slug, `--branch` or `--mr`, nothing changes. The branch-only route (`--branch-only`) comes with #202.

## v2.8.0

**Your rules, your standards, and nothing that shouldn't leave the machine.** Workflow words (AC and CR ids, `.work/` file names, stage names) and environment details (`localhost:`, home paths, tokens) are now refused before a push or a post, with a waiver for the ones you mean. Keep your own agent rules in one master file that Otto copies into each project. The planner, implementer and reviewer read your project's coding standards, and tests own their data. Under the hood, the architecture reviews tightened the guard, the review range, the base-branch comparison and the worktrees, and an MR review's checks now get your `.env`.

**Not yet tried for real** (only checked with the tests):
- The leak gate on a real task: a push and an MR whose text is clean, and a refusal you then waive with `waive-leak.sh`.
- Personal rules from a synced folder (OneDrive) on WSL, and the agents following them in an auto run.
- An MR review's integration checks with your `.env` on a Laravel project.
- From v2.7.x, still: the base-branch comparison and `waive-failure.sh` on a real project, and test 5b (an app-code regression on a Laravel task branch must show `NEW`).

### Upgrading to v2.8.0

1. From v2.7.1 (or earlier, see the earlier upgrade notes first), run `install.sh --update` from v2.8.0: `curl -fsSL https://raw.githubusercontent.com/SuperEjay/otto/v2.8.0/install.sh | bash -s -- --update`.
2. Merge each `<file>.new` it reports. Eight of the ten agents changed (all but `requirements` and `gap-checker`: the general rules, project standards, tests owning their data, the leak gate), and so did the pipeline instructions and the guard. New scripts: `leak-lib.sh`, `waive-leak.sh`, `waiver-lib.sh`, `personal-rules-lib.sh`, `review-lib.sh` and `scratch-lib.sh`. `deps-lib.sh` is removed if you hadn't changed it.
3. New, optional `.agent.env` settings: `LEAK_WORKFLOW_PATTERNS`, `LEAK_ENV_PATTERNS` and `OTTO_PERSONAL_RULES` (see `.agent.env.example`). Your existing `.agent.env` isn't touched. To use personal rules, set `OTTO_PERSONAL_RULES` or put your rules in `~/.config/otto/AGENTS.md`, and move them out of a git-excluded `AGENTS.md` at the project's root (doctor warns about one).
4. Commit the updated pipeline files (with `--local`, there's nothing to commit), fully quit and reopen VS Code.

A task in progress whose commits or branch name carry an AC or CR id will be refused at its next push. Reword those commits, or run `scripts/agent/waive-leak.sh <id> '<pattern>' "<reason>"` yourself. An MR review started on v2.7.x gets your `.env` on its next `/review-mr` run.

### Changes

- **Agents keep workflow words out of what they commit and post** (#172). The general rules that users kept in their own AGENTS.md are now in `pipeline-instructions.md`: workflow words (AC and CR ids, `.work/` file names, stage names) never appear in code, tests, commits, the MR or ClickUp; agent-generated files are never committed, and files are staged by explicit path; "prove it's needed before building"; merging the base branch; temporary dependencies; tests named by behaviour and Conventional Commits; and the posting rules (draft first, no customer data, secrets or raw output). Commits no longer carry AC or CR ids or `fix(review)`, the MR lists what's covered by behaviour instead of by AC id, and evidence files are named by what they show, since that name is uploaded to ClickUp. AC ids stay in the local files.
- **Tests own their data** (#173). A new general rule: a test asserts only on data it creates (factories, fixtures, entries made in the test, fakes), never on data people or other systems change, such as Statamic's `content/`, a database seeded from production, `.env`-driven config, live APIs or editor-maintained translations. The planner gives each test a `Data:` source in plan.md, the implementer follows it, and the reviewer and `/review-mr` report a test that reads data it didn't create. `stacks.sh` detects `statamic/cms` in `composer.json`: `doctor.sh` prints a hint naming `content/` and `resources/blueprints/`, and the planner and reviewer read it from `bash scripts/agent/stacks.sh hints`.
- **The leak gate: pushes and posts with workflow words or environment details are refused** (#174). The rule from #172 is now enforced, not just written. Before a push (`push-branch.sh`, `create-mr.sh`), the ship gate checks the branch's added lines, new file names, commit messages and branch name for workflow words (AC, CR, S and D ids, `.work/` and its file names, `AGENTS.md`, agent files, stage names, `fix(review)`). Everything Otto posts (the MR title and description, thread replies, review threads, ClickUp comments, uploaded text evidence) is checked for workflow words and environment details (`localhost:`, `127.0.0.1`, `/home/`, `/Users/`, `/tmp/`, `pk_` tokens). A refusal names the place, the pattern and the line, and sends nothing. Otto's own `[pipeline]` and `[pipeline review] CR-n` prefixes are added after the check. Add your own patterns with the new `LEAK_WORKFLOW_PATTERNS` and `LEAK_ENV_PATTERNS` settings. When a hit is meant to be there, you let that pattern through at the current commit with the new `waive-leak.sh` (the guard denies agents); it shares `.work/<id>/waivers` with `waive-failure.sh`. The evidence comment on ClickUp now lists each item's caption without its AC id.
- **Personal rules: one master file, copied into each project** (#175, ADR 0009). Keep your own agent rules in one file, at the path in the new `OTTO_PERSONAL_RULES` setting (your shell profile or `.agent.env`; a synced folder such as OneDrive works), or in `~/.config/otto/AGENTS.md`. Install, `--update`, `/start-task` and `/review-mr` copy it to `.github/instructions/personal.instructions.md`, which applies to every chat, is always in `.git/info/exclude` (in shared mode too), isn't in the manifest, and is overwritten each time: edit the master. A master that's set but missing warns with its path and keeps the last copy; with none configured, nothing happens. `--uninstall` removes the copy and its exclude line, never the master. `doctor.sh` shows which master is in use, and warns when a git-excluded `AGENTS.md` is still at the project's root. `pipeline-instructions.md` says personal rules override the pipeline's, except the guard hook and the approval gates, and the orchestrator adds the ones that apply to each stage's prompt.
- **Agents read your project's standards, and docs move with behaviour** (#176). The planner, implementer and reviewer now read the project's own `CODING_STANDARDS.md`, `CONTRIBUTING.md` and `docs/standards/*.md` when they exist, so code meets them before review instead of after it; the reviewer reports code that breaks one, and `/review-mr` reads them from the review worktree. A documented project standard wins over Otto's general defaults, never over the guard hook or the approval gates. Otto never creates or changes these files. `doctor.sh` lists the standards files it finds, or says there are none. A new documentation rule in `pipeline-instructions.md`: when a change alters behaviour a user or developer depends on (a route, a config key, an env var, a command, a public function's contract), the README, docblock or CHANGELOG entry that describes it is updated in the same branch, with no docs nobody asked for. The reviewer's checklist reports "behaviour changed, docs didn't" as a finding.
- **`clickup.sh attach` checks text files with the leak gate** (#182). Attaching a text file to a ClickUp task, which agents can do directly after you confirm, is now checked for workflow words and environment details like every other post. One hit refuses the whole call before anything is uploaded; binary files such as screenshots aren't scanned, and `waive-leak.sh` lets a pattern through as before. `upload-evidence.sh` leaves the file checks to `attach`.
- **One waiver step for both waive scripts** (#183). `waive-leak.sh` and `waive-failure.sh` now share `waiver_grant` in `waiver-lib.sh`: the blank-reason, task-branch and terminal checks (the terminal check is what keeps agents from waiving) and the "Waived for …" lines live in one place. Each script keeps its own key rules and next step; what you see doesn't change.
- **test-forge's missing-tool checks test what they claim** (#184). The "no glab" and "no jq" cases took away `cat` too, so the fake GitLab answered 404 and the "no jq" case passed even if `forge-lib.sh` stopped needing jq; the test also printed "cat: command not found". The restricted PATH now applies only to the forge function under test, it keeps the utilities the fake needs, and each case checks that it failed for want of the missing tool.
- **The guard protects the `/cleanup` skill and the install manifest** (#188). Agents could change `.github/skills/cleanup/` (added in #132 without a guard entry) and `.github/agent-pipeline.manifest`, whose fingerprints `--update` uses to tell your edits from untouched files. Both are now pipeline config, denied from the shell and edit tools; reading the manifest is still fine. `test-guard.sh` now checks every file the installer copies is protected, apart from a short list of named exceptions (the guide and `.agent.env.example`), so a new skill, agent or script can't ship without a guard entry.
- **Review signals no longer say "No changes" when the target branch is missing** (#191). When `origin/<target>` couldn't be read, `review-signals.sh` reported "No changes to review" and the reviewer reviewed nothing. It now fails, writes no report, and says to run `/review-mr` again (or `git fetch origin` for your own branch). The reviewer's signals and the router's focus stop now share one review range (`review-lib.sh`), so in an MR review lockfiles and generated files (`MR_REVIEW_SKIP_PATTERN`) stay out of the churn table, the untested-source list and the red flags as they already did in the focus count, with a "Not counted" line saying how many were left out. Reviews of your own branch still list them.
- **Internal: the base-branch comparison is split into testable pieces** (#193). `baseline_check` in `baseline-lib.sh` now joins three pieces: `baseline_triage` (your waivers), `_baseline_run_base` (the worktree and the base run) and `baseline_verdict` (the `PRE-EXISTING`/`NEW`/`TOUCHED`/`UNKNOWN` lines and the status). The waiver and verdict cases are tested on plain files instead of full runs in a scratch repo. `run-checks.sh` and the base run share one `check_run` in `config.sh`. What you see doesn't change; `logs/baseline-result.txt` is no longer written.
- **An MR review's checks get your `.env`** (#195). The review worktree now gets your untracked `.env` and `.env.testing`, as the base-branch run already did, so an integration check that needs them no longer fails for reasons that have nothing to do with the MR. They're copied again on each `/review-mr` run, so an edit is picked up, and an MR that tracks its own `.env` keeps it.
- **Internal: one module opens and removes the scratch worktrees** (#195). `scratch-lib.sh` (`scratch_open`, `scratch_remove`) now owns the review worktree and the base-branch run's worktree, with their `.env` files and dependencies; `deps-lib.sh` is folded into it and removed (`--update` deletes it if you hadn't changed it). Both kinds are removed the same way, and a leftover folder that isn't a worktree any more (after a half-failed removal, say) is replaced instead of making `/review-mr` fail.
- **Internal: a test that every post runs the leak gate first** (#197). `test-leak.sh` now fails when a script posts text through the forge (an MR's title and description, a reply, a review thread) without `leak_check_post` before it, when a new `forge-lib.sh` function writes to GitLab without being marked as carrying text or not, or when a script other than `clickup.sh` runs `curl`. Nothing you see changes.
- **`--uninstall` and `--update` remove the pipeline's empty folders, worked out from the manifest** (#189). The installer used to remove empty folders from two lists kept by hand, so a new folder could be left behind (`.github/skills/cleanup/` was added to them late). Now it takes the folders of the files it just removed, from the manifest on `--uninstall` and from the files dropped in this version on `--update`, and removes each one once it's empty, walking up through its parents. A folder holding your own files is kept. One change: an empty `scripts/` or `.github/` left after `--uninstall` is now removed too.

## v2.7.1

**A Laravel base-branch run and MR review test the right code.** In v2.7.0, on a Laravel project, the base-branch run and an MR review loaded the app's classes from your checkout, so a regression in app code could be called `PRE-EXISTING` and ship as `VERIFIED` (#168). Laravel projects on v2.7.0 should update. Node projects weren't affected.

**Not yet tried for real** (only checked with the tests, which stand in for PHP):
- The fix on a real Laravel project: a deliberate regression in app code on a task branch must show `NEW` after `run-checks.sh <id> all`.
- From v2.7.0, still: the base-branch comparison and `waive-failure.sh` on a real project, and the seeded `.agent.env` and base-branch detection on a fresh install.

### Upgrading to v2.7.1

1. From v2.7.0 (or earlier, see the earlier upgrade notes first), run `install.sh --update` from v2.7.1: `curl -fsSL https://raw.githubusercontent.com/SuperEjay/otto/v2.7.1/install.sh | bash -s -- --update`.
2. Only `scripts/agent/deps-lib.sh`, `scripts/agent/baseline-lib.sh`, `scripts/agent/start-review.sh` and `docs/agent-pipeline.md` changed. If you'd changed one of them, merge its `.new` file. No agent or skill changed.
3. No new `.agent.env` settings.
4. Commit the updated pipeline files (with `--local`, there's nothing to commit). No need to restart VS Code: the scripts are read on each run.
5. On a Laravel project, run `scripts/agent/run-checks.sh <id> all` again on any task whose `VERIFIED` line listed pre-existing failures. An MR review started on v2.7.0 sets up its `vendor/` again on its next `start-review.sh` run.

### Changes

- **A Laravel base-branch run and MR review use their own app code.** Since v2.7.0, `vendor/` in the base worktree and the MR review worktree was a link to your checkout's (#168). Composer's autoloader finds the project from its own path with symlinks resolved, so the app's classes loaded from your checkout: in the base-branch run, a regression in app code also failed "on the base" and was let through as `PRE-EXISTING`, and an MR review tested your checkout's code instead of the MR's. Now `vendor/` there is a folder of its own: each package folder is a link to yours, and `vendor/composer/`, `vendor/bin/` and `vendor/autoload.php` are copies. Before an install (a lockfile differs) the package links are removed, so it never writes into your checkout. `node_modules/` is still one link. If you ran v2.7.0 on a Laravel project, run `run-checks.sh <id> all` again on any task whose `VERIFIED` line listed pre-existing failures.

## v2.7.0

**Otto, and fewer things that block for no good reason.** The pipeline is now called Otto and lives at `SuperEjay/otto`. A test that already fails on the base branch no longer blocks shipping, and when Otto can't prove that, you can waive the failure yourself with a reason. A fresh install writes a `.agent.env` with the commands detected for your project, and doctor detects your base branch. `/start-task` says which files make the tree dirty and how to set them aside.

**Not yet tried for real** (only checked with the tests):
- The base-branch comparison and `waive-failure.sh` on a real project. The PHPUnit and Pest parsers have only seen sample output from those projects' own test fixtures. The first real check is a failing run on a Laravel/Statamic project.
- The seeded `.agent.env` and the base-branch detection on a fresh install in a real Node or Laravel project.
- From v2.6.x, still: the MR assignee and `/cleanup` against a real GitLab, a full auto run in a project without Playwright, and the gap-checker agent in VS Code.

### Upgrading to v2.7.0

1. From v2.6.1 (or earlier, see the earlier upgrade notes first), run `install.sh --update` from v2.7.0: `curl -fsSL https://raw.githubusercontent.com/SuperEjay/otto/v2.7.0/install.sh | bash -s -- --update`. The old `copilot-delivery-pipeline` URLs still redirect.
2. Merge each `<file>.new` it reports. The `verifier`, `reviewer` and `shipper` agents changed (pre-existing and waived failures), and so did the pipeline instructions (agents never waive a failure). New scripts: `base-branch.sh`, `baseline-lib.sh`, `deps-lib.sh` and `waive-failure.sh`.
3. No new `.agent.env` settings, and your existing `.agent.env` isn't touched. To see what doctor would now detect (`BASE_BRANCH`, test commands from your `package.json` scripts or `composer.json`), run `scripts/agent/doctor.sh`.
4. Commit the updated pipeline files (with `--local`, there's nothing to commit), fully quit and reopen VS Code.

Tasks in progress carry on. A task's next full `run-checks.sh <id> all` compares failing tests with the base branch.

### Changes

- **Waive a failure Otto can't compare.** When the base-branch comparison can't run, or can't read a failure's name or file, the failure blocked with no way through, even when you knew it was there before (#163). The new `scripts/agent/waive-failure.sh <id> <check-or-test> "<reason>"`, which only you run in your own terminal, waives a whole `unit`, `integration` or `e2e` check, or one test by the exact label `run-checks.sh` printed. `lint` and `types` can't be waived, and a reason is required. A waiver counts only at the current commit: any new commit cancels it. A full run then prints `WAIVED … (<reason>)` for each one, skips the base run when every failure is waived, and records `VERIFIED <sha> (N waived, see verification.md)`. The verifier lists them as `- waived:` gaps (counted at the pre-ship stop), the reviewer doesn't raise them, and the MR's "Pre-existing failures" section lists them with your reasons. The can't-compare message now prints the exact command. The guard denies agents the script and the waiver file, `.work/<id>/waivers`.
- **Renamed to Otto.** The repo moves to `SuperEjay/otto`, and the README's install and update commands and the installer's default `PIPELINE_REPO` now point there. GitHub redirects the old `copilot-delivery-pipeline` URLs, so commands from older releases keep working. Nothing changes in an installed project: the `pipeline` agent, `.github/agent-pipeline.manifest` and `docs/agent-pipeline.md` keep their names.
- **Doctor's test tooling reads your scripts.** `stacks.sh` now detects commands from `package.json` scripts and `composer.json` instead of `vendor/bin` files, so a fresh clone gets the right lines (#155). Node uses the lockfile's package manager (pnpm, yarn, bun or npm) and prints only the checks you have a script for. Laravel finds Pest, PHPUnit, Pint and PHPStan/Larastan in `composer.json`, and adds `--testsuite=Unit`/`Feature` only when `phpunit.xml` defines that suite. It also suggests `EVIDENCE_START_CMD` and `EVIDENCE_BASE_URL` (Vite's port 5173, or `php artisan serve` on 8000, after `npm run build` when there's a build script). New probe types `script:`, `composer:` and `contains:`, and a `{pm}` placeholder, are described at the top of `stacks.sh`. Still recommend-only: nothing is written to `.agent.env`.
- **Doctor detects your base branch.** `BASE_BRANCH` was always `main` until you edited `.agent.env`, so a project whose default branch is `master` or `develop` branched from the wrong one (#156). Doctor, and so the installer's output, now prints `BASE_BRANCH="<branch>"` from origin's default branch (`origin/HEAD`, else `git ls-remote --symref origin HEAD`, else `main`), and WARNs when the `BASE_BRANCH` you set isn't on origin, naming origin's default branch. The detection is in the new `scripts/agent/base-branch.sh`. Nothing is written to `.agent.env`.
- **Install fills in a new `.agent.env`.** A fresh install copied `.agent.env.example`, which holds Node defaults, so a Laravel project failed its first ship gate until someone rewrote every command (#157, ADR 0007). When the installer creates `.agent.env`, it now writes the detected `BASE_BRANCH`, `INSTALL_CMD`, lint, typecheck, unit and integration commands, and `EVIDENCE_START_CMD`/`EVIDENCE_BASE_URL`, and keeps the rest of the example. A command it can't detect is written empty, so that check is skipped, under `# not detected: recommended <tool> (<install command>), then set this` or `# not detected: set this by hand`. An unknown stack gets the check commands empty, not the Node defaults. `E2E_CMD` is never written (ADR 0005). It prints `created .agent.env from detection (<stack>)` and the skipped checks. An existing `.agent.env` is never touched, by install or `--update`.
- **`/start-task` says which files are dirty.** It refused a dirty tree with only "Commit or stash them first", even when the one change was the `.gitignore` block a shared install had just rewritten (#161). It still refuses any change to a tracked file, staged or not, since the task would commit it and the ship gate won't record `VERIFIED` over it. The message now lists each file as staged or modified, prints `git stash push -- <those files>` and a reminder to `git stash pop` once you're back on your branch, and, when `.gitignore` is one of them, says to commit it on its own first. With a staged delete or rename, whose old path `git stash push --` can't name, it prints a plain `git stash push`, which sets aside the same tracked changes. A shared install (not `--local`) that changed `.gitignore` now warns `.gitignore changed: commit it before your first /start-task`, and says nothing when the block was already up to date.
- **Tests that already fail on the base branch don't block shipping.** A test that was already failing before the task started kept the task from shipping, and the implementer, verifier and reviewer looped on a failure the ticket couldn't fix (#162, ADR 0008). When only `unit`, `integration` or `e2e` fail in a full `run-checks.sh <id> all`, those checks now run again on the merge-base with `origin/$BASE_BRANCH`, in a temporary worktree under `.git/pipeline-baselines/` that is removed afterwards. Failing tests are read from Jest, Vitest, PHPUnit and Pest output (new `scripts/agent/baseline-lib.sh`). A test that fails on both, in a file the branch didn't change, is a pre-existing failure. When every failure is one, the run prints `VERIFIED <sha> (N pre-existing failures, see verification.md)`. The verifier lists them as `- pre-existing:` gaps (counted at the pre-ship stop), the reviewer doesn't raise them, and the MR description gets a "Pre-existing failures" section. Some failures still block as before: a new one, one in a test file the branch changed, or a run that can't be compared (no test names, no `origin/$BASE_BRANCH`, a failed install, a crashed base run). The can't-compare message points to the waiver (#163). `lint` and `types` are never compared, and MR reviews are unchanged. So `VERIFIED` now means "no failure this branch introduced or touched", not "everything green".
- **An MR review links `vendor/` too.** The review worktree's dependency setup moved to the new `scripts/agent/deps-lib.sh`, shared with the base-branch run. It now checks `composer.lock` along with the npm, yarn, pnpm and bun lockfiles, and links `vendor/` beside `node_modules/` when they all match.

## v2.6.1

**The MR is assigned to you.** MRs the pipeline opened had no assignee. `create-mr.sh` now assigns the person running the pipeline (the `glab` user), and assigns an existing MR only when nobody is assigned.

**Not yet tried for real:**
- The assignee call against a real GitLab (`glab api -X PUT …/merge_requests/<iid> -f assignee_id=<id>`): only checked with the tests' fake glab.
- From v2.6.0, still: `/cleanup` against a real GitLab, a full auto run in a project without Playwright, and the gap-checker agent in VS Code.

### Upgrading to v2.6.1

1. From v2.6.0 (or earlier, see the earlier upgrade notes first), run `install.sh --update` from v2.6.1: `curl -fsSL https://raw.githubusercontent.com/SuperEjay/copilot-delivery-pipeline/v2.6.1/install.sh | bash -s -- --update`.
2. Only `scripts/agent/create-mr.sh`, `scripts/agent/forge-lib.sh` and `docs/agent-pipeline.md` changed. If you'd changed one of them, merge its `.new` file. No agent or skill changed.
3. No new `.agent.env` settings.
4. Commit the updated pipeline files (with `--local`, there's nothing to commit). No need to restart VS Code: the scripts are read on each run.

### Changes

- **The MR is assigned to you (#150).** `create-mr.sh` used to open MRs with no assignee. It now assigns the `glab` user, the person running the pipeline. When it updates an existing MR (a re-ship, or an MR adopted with `--mr`), it assigns you only if nobody is assigned, and never replaces an assignee. If assigning fails, the MR is still created or updated, with a warning. No new setting.

## v2.6.0

**Back to the v2.4.0 flow, and the planner saves its plan in an auto run.** In an auto run the planner, running as a subagent, said it had no file-writing tool and didn't save `plan.md`. It now has the shell, and every stage agent writes its files through the shell when it has no file-editing tool. While that was tested, the v2.5.0 changes that move a task on by itself were undone: the run stops at requirements again, and `/start-task` and `/fetch-review` end by telling you which stage agent to pick. `/cleanup`, doctor's finished-task list and the test tooling per stack stay.

**Tried for real:** the planner fix, in an auto run on a second device (pick **pipeline**, say `Continue <task-id>`): `plan.md` was saved.

**Not yet tried for real:**
- `/cleanup` and `/cleanup --finished` against a real GitLab: only checked with the tests' fake glab.
- From v2.4.0, still: a full auto run in a project without Playwright, and the gap-checker agent in VS Code.

**Known risk:** with #144 undone, `/review-mr`'s "pick the **pipeline** agent and say `Run`" can make a default agent start pipeline as a subagent if you don't switch agents first. Pick **pipeline** in the agent picker before saying `Run`.

### Upgrading to v2.6.0

1. From v2.5.0 (or earlier, see the earlier upgrade notes first), run `install.sh --update` from v2.6.0: `curl -fsSL https://raw.githubusercontent.com/SuperEjay/copilot-delivery-pipeline/v2.6.0/install.sh | bash -s -- --update`.
2. Merge each `<file>.new` it reports: `pipeline.agent.md`, the eight stage agents (shell fallback; the planner also gets `execute`), and the `start-task`, `fetch-review` and `review-mr` skills. Take the new version of each.
3. No new `.agent.env` settings.
4. Commit the updated pipeline files (with `--local`, there's nothing to commit), fully quit and reopen VS Code.

Tasks in progress carry on. An auto run now always stops after the requirements agent, even with no open questions; approve it to go on to the planner.

### Changes

- **Reverted to the v2.4.0 flow:** the planner couldn't save `plan.md` in an auto run, so the changes since v2.4.0 that move a task on by itself are undone. Undone: the skills' hand-off to the **pipeline** agent (#129; `/start-task` and `/fetch-review` end with the stage agent to pick again), the deferred requirements stop (#130, ADR 0006 removed: the run always stops at requirements), and `disable-model-invocation` on the pipeline agent (#144). Kept: the planner fix (#145: in an auto run the planner couldn't save `plan.md` as a subagent; it now has `execute`, and every stage agent writes its files through the shell when it has no file-editing tool), `/cleanup` and doctor's finished-task list (#132, #139, #140), the test tooling per stack (#131) and the faster install tests (#133). Upgrading: merge the `.new` files for `pipeline.agent.md`, the eight stage agents (shell fallback), `/start-task`, `/fetch-review` and `/review-mr`.

## v2.5.0

**Finished tasks clean up, and fewer stops.** `/cleanup` removes a task's branch, work folder or review worktree once its MR is merged or closed, and doctor lists each finished task with the command to run. An auto run whose requirements have no open questions goes on to the planner and stops once, at the plan, for both. The skills hand you to the **pipeline** agent instead of into manual mode, and doctor shows the test commands and tools for a Node or Laravel project.

**Not yet tried for real:**
- `/cleanup` and `/cleanup --finished` against a real GitLab: only checked with the tests' fake glab.
- The combined requirements-and-plan stop (ADR 0006) in a real auto run: checked through the router tests and the agent files.
- From v2.4.0, still: a full auto run in a project without Playwright, and the gap-checker agent in VS Code.

### Upgrading to v2.5.0

1. From v2.4.0 (or earlier, see the earlier upgrade notes first), run `install.sh --update` from v2.5.0: `curl -fsSL https://raw.githubusercontent.com/SuperEjay/copilot-delivery-pipeline/v2.5.0/install.sh | bash -s -- --update`.
2. Merge each `<file>.new` it reports. `pipeline.agent.md` and `requirements.agent.md` changed (the combined plan stop), and so did the `start-task`, `fetch-review` and `review-mr` skills. The `cleanup` skill is new.
3. No new `.agent.env` settings. Doctor's new "test tooling" section only suggests lines to paste.
4. Commit the updated pipeline files (with `--local`, there's nothing to commit), fully quit and reopen VS Code. `/cleanup` should now be offered in the chat.
5. **Changed:** `/review-mr <iid> --done` now needs the MR merged or closed (or `/cleanup mr-<iid> --force`), and it deletes `.work/mr-<iid>/` too.

Tasks in progress carry on. A task waiting at a `requirements` stop with no open questions now goes on to the planner on its next run.

### Changes

- **Test tooling per stack** (#131). `doctor.sh`, and so the end of every install and `--update`, prints a "test tooling" section: ready-to-paste `.agent.env` lines for each check of a Node or Laravel project, and the tool to install where one is missing (Laravel: Pest, else PHPUnit, Pint, Larastan, and the Pest browser plugin for e2e with Playwright as the alternative). It only recommends: nothing is written to `.agent.env` or installed. A command `.agent.env` sets to other than the example's value wins. The stacks are one table in `scripts/agent/stacks.sh`; another stack gets a one-line "set the commands by hand".
- **`/cleanup` removes what a finished task leaves behind** (#132). Once a task's MR is merged or closed, `/cleanup <id>` (new skill, new `scripts/agent/cleanup-task.sh`) deletes its `.work/<id>/` folder and, when merged, its local branch (even after a squash merge); a closed MR's branch is kept, with the `git branch -D` command printed. The remote is never touched. It refuses while the MR is open, without an MR (`--force` for a task you abandoned), when glab can't tell the MR's state, on the task's branch, with uncommitted changes, or while `tech-debt.md` has parked debt (listed; `--drop-debt` goes ahead). `/cleanup --finished` sweeps every finished task and prints a summary. `doctor.sh` now lists every finished task (not only review worktrees) with its `/cleanup` command, `/fetch-review` on a merged or closed MR points to `/cleanup`, and the guard asks before an agent runs a cleanup.
  - **Changed:** `/review-mr <iid> --done` is now the same cleanup: it needs the MR merged or closed (or `/cleanup mr-<iid> --force`), and it deletes `.work/mr-<iid>/` too instead of keeping it.
- **`cleanup-task.sh --finished --list`** (#140). It prints `<task> <iid> <state>` for each task with an MR and changes nothing; `unknown` when glab can't read the MR. `doctor.sh` now gets its list of finished tasks from it instead of reading `.work/` itself, so what counts as a task and its MR lives in one place. Doctor's output is unchanged; when glab isn't logged in, the list still asks GitLab and doctor ignores the answers.
- **Internal: `forge_mr_state`** (#139). `forge-lib.sh` gives an MR's state on its own, and fails with nothing on stdout when glab or jq is missing or glab fails. `doctor.sh`, `cleanup-task.sh` and `fetch-duo-review.sh` use it instead of reading the state field from `forge_mr`'s line themselves. No change in behaviour.
- **No open questions, no early stop** (#130, ADR 0006). When requirements.md has no list items under `## Open questions`, an auto run no longer stops after the requirements agent: it goes on to the planner, and the `plan` stop then shows requirements.md and plan.md together. Approving it approves both. With a question open, the `requirements` stop comes first as before. A requirements.md without the `## Open questions` section is a stop no approval passes. Feedback at the `plan` stop about the acceptance criteria, scope or assumptions goes to the requirements agent; anything else to the planner. `next-stage.sh`, `pipeline.agent.md` and `requirements.agent.md` changed.
- **`/start-task` and `/fetch-review` point to the pipeline agent** (#129). Run in any agent other than **pipeline** or the stage agent that goes on by itself (**requirements**, **review-responder**), they still set up the task or fetch the review, then say "pick the **pipeline** agent and say `Run <task-id>`" (or `Continue <task-id>`) instead of sending you into manual mode. Manual mode now starts by picking the stage agent first; the guide's table says so. `start-task/SKILL.md` and `fetch-review/SKILL.md` changed.

- **Pinned models are confirmed on a paid plan** (#67). On a paid Copilot plan, with a model other than Auto picked, each stage of a real auto run ran on its pinned model. The guide's "Pinned models in an auto run", ADR 0001 and ADR 0002 now say so. Docs only.

## v2.4.0

**UI work without Playwright, start to finish.** In a project without Playwright, a UI acceptance criterion whose logic is unit- or integration-tested now passes with a recorded gap instead of failing, evidence falls back to text (plus any screenshots you save yourself), and the pre-ship stop says how many gaps there are. Before approving, you can have the new **gap-checker** agent walk those criteria in VS Code's built-in browser. The #113 spike settled why that's a separate agent you pick yourself: VS Code doesn't give subagents the browser tools, so nothing in the auto run can drive a browser (ADR 0005).

**Not yet tried for real:**
- A full auto run in a project without Playwright: the `PASS (gap)` grading, Text evidence and the gap count at the pre-ship stop have only been checked through the agent files and the router tests.
- The gap-checker agent in VS Code. The spike proved the browser tools themselves, not this agent's instructions.
- Pinned models are still unverified on a paid plan (#67). gap-checker is pinned to Claude Sonnet 5.5; on Copilot Free it runs on Auto.

### Upgrading to v2.4.0

1. From v2.3.0 (or earlier, see the earlier upgrade notes first), run `install.sh --update` from v2.4.0: `curl -fsSL https://raw.githubusercontent.com/SuperEjay/copilot-delivery-pipeline/v2.4.0/install.sh | bash -s -- --update`.
2. Merge each `<file>.new` it reports. `verifier.agent.md` and `evidence.agent.md` changed (grading and evidence without Playwright). `gap-checker.agent.md` is new.
3. No new `.agent.env` settings. gap-checker opens `EVIDENCE_BASE_URL`, so set it if your app isn't on `http://localhost:3000`.
4. Commit the updated pipeline files (with `--local`, there's nothing to commit), fully quit and reopen VS Code. **gap-checker** should now be in the agent picker.

Tasks in progress carry on.

### Changes

- **UI acceptance criteria and evidence work without Playwright** (#114, ADR 0005). With e2e skipped, the verifier grades a UI AC whose logic is covered by unit or integration tests `PASS (gap)` instead of FAIL, and lists it under Gaps; an AC no test covers at all still fails. The pre-ship stop says how many gaps `verification.md` lists. `capture-evidence.sh` exits 3 without Playwright, and the evidence agent writes Text evidence for screenshot ACs; PNGs you save in `evidence/` yourself are listed and approved like any other file. The #113 spike found VS Code's browser tools aren't available to subagents, so there are no live browser checks.
- **Check the gaps in VS Code's browser** (#123). A new **gap-checker** agent, which you pick yourself at the pre-ship stop, walks each `PASS (gap)` AC in VS Code's built-in browser (no Playwright) and writes `.work/<id>/gap-checks.md`: `looks right`, `looks wrong` or `couldn't check`, with what it saw. It changes nothing else and never counts toward `VERIFIED` (ADR 0005). When there are gaps and no Playwright, the pre-ship stop points to it. It can't run inside the auto run, because VS Code doesn't give subagents the browser tools (#113).

## v2.3.0

**No Playwright, no blocker.** A project without Playwright now gets through the full delivery pipeline: e2e is skipped and recorded as a gap instead of failing the verifier and blocking the push (ADR 0005). Local installs also keep every agent skill out of git, not just the two the installer adds.

**Not yet tried for real:**
- A full auto run in a project without Playwright. The verifier's Gaps line and the reviewer's view of it have only been checked through the agent files, not with a real model.
- The evidence stage still needs Playwright for screenshots. Without it, screenshot ACs can't be captured yet (#114, after the #113 spike).

### Upgrading to v2.3.0

1. From v2.2.0 (or earlier, see the earlier upgrade notes first), run `install.sh --update` from v2.3.0: `curl -fsSL https://raw.githubusercontent.com/SuperEjay/copilot-delivery-pipeline/v2.3.0/install.sh | bash -s -- --update`.
2. Merge each `<file>.new` it reports. `verifier.agent.md` changed (skipped checks go under Gaps).
3. **If your project has no Playwright, remove the `E2E_CMD="npx playwright test …"` line from `.agent.env`.** An explicit `E2E_CMD` still wins, so that line keeps e2e failing. `scripts/agent/doctor.sh` warns about it.
4. With `--local`, the update replaces the ponytail/caveman lines in `.git/info/exclude` with `/.agents/`. Skills you'd committed under `.agents/` stay tracked; the installer prints how to untrack them.
5. Commit the updated pipeline files (with `--local`, there's nothing to commit), fully quit and reopen VS Code.

Tasks in progress carry on.

### Changes

- **e2e is skipped, not failed, when the project has no Playwright** (#112, ADR 0005). `E2E_CMD` now defaults to Playwright only when `package.json` has `@playwright/test`; otherwise `run-checks.sh` prints `SKIP  e2e`, `all` can still print `VERIFIED`, and the verifier lists the skip under Gaps. An explicit `E2E_CMD` (even empty) still wins. `.agent.env.example` no longer sets `E2E_CMD`. `doctor.sh` reports when e2e will be skipped, and warns when `E2E_CMD` runs Playwright in a project without it: remove that line from your `.agent.env` to get the new default.
- **`--local` keeps the whole `.agents/` folder out of git** (#115). It used to ignore only the ponytail and caveman skills, so any other skill added with `npx skills add` showed up as untracked. `--update` replaces the old lines. If skills under `.agents/` are already committed, the installer says they stay tracked and how to untrack them. Shared installs are unchanged.

## v2.2.0

**Adopt your own work, and fewer Duo round-trips.** `/start-task <clickup-id> --mr <iid>` or `--branch <branch>` puts work you began outside the pipeline through the whole delivery route (ADR 0004). A Duo `suggestion` block is applied by a script instead of being rewritten. Threads you already answered aren't triaged again, and the pipeline's replies are tagged `**[pipeline]**`. Under the hood, one module now owns GitLab (`forge-lib.sh`) and one owns a Duo round's formats (`duo-round-lib.sh`). The review-responder writes `review-triage.md` from a template, and the router reads it strictly.

**Not yet tried for real:**
- Everything that talks to GitLab has run only against a fake `glab`: `/start-task --mr`, `create-mr.sh`, replies and resolves, `/review-mr`'s posted threads, and `/fetch-review`.
- A Duo round in an auto run with a real model. Check that the review-responder's `review-triage.md` follows the template: a verdict like `**FIX**` or `Fix` stops the run until the file is fixed.
- `apply-suggestion.sh` on macOS's own bash 3.2 (only checked statically).
- Pinned models are still unverified on a paid plan (#67).

### Upgrading to v2.2.0

1. From v2.1.0 (or v2.0.0, or any v1.2.x, see "Upgrading to v2" first), run `install.sh --update` from v2.2.0: `curl -fsSL https://raw.githubusercontent.com/SuperEjay/copilot-delivery-pipeline/v2.2.0/install.sh | bash -s -- --update`.
2. Merge each `<file>.new` it reports. **`review-responder.agent.md` matters most:** its new `review-triage.md template` is what the router now reads, and without it a Duo round stops as unreadable. The planner, shipper and reviewer agents and the `start-task` skill changed too (adopting a branch or MR).
3. No new `.agent.env` settings.
4. Commit the updated pipeline files (with `--local`, there's nothing to commit), fully quit and reopen VS Code.

Tasks in progress carry on. A task in the middle of a Duo round keeps its round as long as its open Duo threads are the same ones as at its last fetch. Its next round records `REVIEW_SEEN` in place of `REVIEW_IDS`.

### Changes

- **Suggestions are applied, not rewritten** (#95). When a review thread the review-responder triages FIX carries a GitLab ```` ```suggestion ```` block, it runs the new `scripts/agent/apply-suggestion.sh <task-id> <thread-id>` instead of writing its own fix. It saves tokens and lands exactly what the reviewer asked for. The script puts the lines in place in the working tree and commits nothing; the checks, the verifier and the push gate run as before. It applies the block where the reviewer's lines still are, at the same line numbers or, if they moved, where they appear exactly once. It refuses (exit 3, nothing written) when they changed, when the comment offers several blocks (alternatives), or when the thread is on a removed line. Then the fix is made by hand. Threads applied as they are get the reply "Applied the suggestion in <sha>." Triage is unchanged: a suggestion doesn't make a thread FIX. Never use GitLab's **Apply suggestion** button: it commits on the remote and skips the tests.
- `review.json` now keeps each thread's `new_line` and `head_sha` (the commit the comment was made on).
- **Threads you already answered aren't triaged again** (#98). `/fetch-review` leaves out a thread when its last note is yours: a pipeline reply (a PUSH BACK, say), one you typed in GitLab, or a thread you started. It prints how many it skipped. When Duo or a teammate writes after you, the thread comes back. A new round starts only when a thread is new or has a new note since the last round, so a fetch with nothing new prints `Nothing new since round <n>` and uses up no round, even at `MAX_REVIEW_ROUNDS`. Open ASK threads with no new replies keep ASK without the review-responder reading their code again. The fetch now looks up your user with `glab api user`, and fails if it can't.
- **Replies are marked as the pipeline's** (#98). `reply-thread.sh` starts every reply it posts, on Duo threads and on `/review-mr` re-reviews, with `**[pipeline]**`, so teammates can tell it from one you wrote. Replies you type yourself are unchanged.
- **Adopt your own branch or MR** (ADR 0004, #96). `/start-task <clickup-id> --mr <iid>` or `/start-task <clickup-id> --branch <branch>` starts a delivery task on work you began outside the pipeline, so the pipeline can review and fix it before your teammates look. The branch keeps its name and commits, and the whole route runs on top of them. The planner reads the new `adopted-commits.md` and ticks the slices your commits already cover. At ship, the shipper updates your MR instead of creating one, keeping your title and description above its own sections. `--mr` refuses a teammate's MR (use `/review-mr`), one that isn't open, a fork MR and one targeting a branch other than `BASE_BRANCH`. A branch that diverged from origin is refused; one behind origin is fast-forwarded; one behind `BASE_BRANCH` is only reported, never rebased. New task state: `ADOPTED` (`state_adopted`, `state_set_adopted`). New `tests/test-start-task.sh`.
- `start-task.sh` now refuses to put a task on a different branch from the one it already has, instead of silently keeping the old one.
- Fixes from a code review of the three changes above:
  - `apply-suggestion.sh` runs on macOS's bash 3.2 again: it used `mapfile`, which bash 3.2 doesn't have. A new `tests/test-portability.sh` fails when any pipeline script uses a bash 4+ feature.
  - `apply-suggestion.sh` accepts a closing fence longer than the opening one, as Markdown does.
  - `/start-task <id> --branch <BASE_BRANCH>` is refused: the pipeline never works on the base branch.
  - `start-task.sh` stops with a message when it can't reach origin to look up the branch, instead of treating the branch as one only you have.
  - `/fetch-review` prints `Nothing new since round <n>` whenever no round starts, also when ASK threads are still waiting. The review-responder stops there if it has already triaged that round.
  - The planner's "the branch was adopted" note is now in every planner prompt for an adopted task, not only the first plan.

### Under the hood

- **One forge module talks to GitLab** (#103). The new `scripts/agent/forge-lib.sh` is the only code that runs `glab`, apart from `doctor.sh`'s `glab auth status`. It covers who you are, an MR's facts and summary, its threads, whether it can be reviewed or adopted, and the writes: create or update an MR, reply, resolve and post a thread. `start-review.sh`, `start-task.sh --mr`, `fetch-duo-review.sh`, `doctor.sh`, `create-mr.sh`, `reply-thread.sh` and `post-review-thread.sh` use it. Behaviour and messages are unchanged, with two exceptions: `/review-mr` and `--mr` now also refuse an MR GitLab returns without a state or target branch, and a failed GitLab write now says which step failed. `tests/test-portability.sh` fails when another script runs `glab`, and `tests/test-guard.sh` checks that sourcing the library is denied. The tests share one fake glab (`tests/lib/fake-glab/glab`) that answers from files and logs each write, in place of their own argv-matching stubs. New `tests/test-forge.sh`.
- Follow-ups to the forge module:
  - `/start-task <id> --mr <iid>` asks GitLab twice (who you are, and the MR with its title and description) instead of four times, using the new `forge_mr <iid> --with-text`.
  - `tests/test-portability.sh` now also catches a `glab` call on the same line as a message, such as `x="$(glab api …)"; echo done` or `echo "$(glab api …)"`. Before, it skipped any line containing `echo`, `printf` or `result`.
- **One Duo round module** (#106). The new `scripts/agent/duo-round-lib.sh` is the only code that knows a Duo round's formats:
  - which threads go into `review.json`
  - the round rule and its seen set
  - `review-triage.md`

  `fetch-duo-review.sh`, the router and `apply-suggestion.sh` use it.
  - The review-responder now writes `review-triage.md` from a template in its instructions: a `Round:` line and a `| Thread | File:line | Verdict | Reason | Commit |` table.
  - The router reads ASK threads from the Verdict column only. It stops with a message when a verdict isn't exactly `FIX`, `PUSH BACK` or `ASK`, or when `Round:` is missing. It used to count an `ASK` in any column and ignore an unknown verdict.
  - Task state keeps the round's seen set readably, as `REVIEW_SEEN=<thread>:<last note>,…`, in place of `REVIEW_IDS` checksums. A task already in a Duo round on v2.1.0 keeps its round when you upgrade, as long as its open Duo threads are the same ones as at its last fetch (any other set counts as a new round, as v2.1.0 counted it).
  - `fetch-duo-review.sh` refuses an option other than `--force`.
  - New `tests/test-duo-round.sh`.
- The router asks the ship gate for the verified commit (`gate_verified`) instead of reading `.work/<id>/verified-head` itself, so only `ship-gate.sh` knows where that commit is kept. `tests/test-gates.sh` fails when another script reads the file. Behaviour is unchanged.

## v2.1.0

A second route: **MR review** (ADR 0003). `/review-mr <iid>` reviews an MR that already exists, usually a teammate's, against its ClickUp spec, read-only, and posts only the findings you pick, each one after you confirm it. Also: the optional skills install on a first install again, and `install.sh --local` keeps the pipeline out of git.

**Not yet tried for real:** `/review-mr` on a live GitLab MR (placing a thread on a diff line is the least proven part: when it can't, the finding goes up as a general thread naming the file and line), and, with `--local`, Copilot loading `.github/instructions/agent-pipeline.instructions.md`. Pinned models are still unverified on a paid plan (#67).

### Upgrading to v2.1.0

1. From v2.0.0 (or any v1.2.x, see "Upgrading to v2" first), run `install.sh --update` from v2.1.0: `curl -fsSL https://raw.githubusercontent.com/SuperEjay/copilot-delivery-pipeline/v2.1.0/install.sh | bash -s -- --update`.
2. Merge each `<file>.new` it reports. The requirements, verifier and reviewer agents have a new "In an MR review" section: an MR review stops with a message while one of them lacks it. Delivery tasks aren't affected.
3. The installer lists the new settings your `.agent.env` doesn't set: `INSTALL_CMD`, `MR_REVIEW_MAX_FILES`, `MR_REVIEW_SKIP_PATTERN`. Copy any you want from `.agent.env.example`; the defaults work without them.
4. Commit the updated pipeline files (with `--local`, there's nothing to commit), fully quit and reopen VS Code, and check that `/review-mr` appears when you type `/`.

Tasks in progress carry on: a `state.env` without `KIND` reads as delivery.

### Changes

- **MR review, part 1: starting a review** (ADR 0003, #79). `/review-mr <iid> [clickup-id]` on the pipeline agent runs the new `scripts/agent/start-review.sh`. It checks the MR with `glab` and refuses merged and closed MRs; drafts are fine. It fetches `refs/merge-requests/<iid>/head`, so fork MRs work too, and checks that commit out into a **review worktree** at `.git/pipeline-reviews/mr-<iid>`. Test runners and linters run in your checkout can't see it there. The work folder is `.work/mr-<iid>/`. Your branch and uncommitted work are never touched, so a dirty checkout doesn't block a review. Run it again to move the worktree to the MR's new head. The router's MR review route comes in a later change (#81).
- The task state has a kind: `state_kind` prints `DELIVERY` or `MR_REVIEW`. A `state.env` without `KIND`, from any earlier version, reads as delivery. An MR review's file has no branch (`state_branch` says so) and no Duo round. New: `state_init_review`, plus `state_clickup_id` and `state_set_clickup_id` for the ClickUp id given at the start. That id is kept across runs, and a new one replaces it.
- The hook guard protects `.github/skills/review-mr/` like the other pipeline skills. New `tests/test-start-review.sh`.
- **MR review, part 2: the router's second route** (ADR 0003, #81). `next-stage.sh mr-<iid>` picks the route from the task kind. It reads the review worktree's head, not your HEAD, in its checks, its approvals and the run log. The stages: spec (requirements) → checks (verifier, in the worktree) → review (reviewer) → findings stop → post (reviewer, only the findings marked post) → end. Checks that fail don't stop the review and start no fix round: they become findings. The new stops are listed below. The run log, `status.md`, approvals and the stalled stop work as in delivery. The agents' "In an MR review" modes come next (#83, #85, and the verifier's).
  - **spec**: only when `requirements.md` says `Spec source: none`. You can reply with a ClickUp id or the ACs, or approve reviewing against the MR description, a weak spec check.
  - **focus**: only when the MR changes more than `MR_REVIEW_MAX_FILES` files. That's a new setting, default 40. Files matching the new `MR_REVIEW_SKIP_PATTERN`, lockfiles and generated files by default, don't count. Your choice goes in `focus.md`. Approving without one reviews the files with the most churn.
  - **findings**: always. Approving it needs post, debt or skip on every finding. A posted finding gets a `- **Thread:**` line in `code-review.md`, which doesn't bring this stop back.
- `start-review.sh` also stores the MR's target branch (`state_target_branch`) and fetches it: the router counts the MR's files from there. New `scripts/agent/set-review-spec.sh <iid> <clickup-id>` stores the ClickUp id you give at the spec stop and changes nothing else. The requirements agent runs it.
- **MR review, part 3: dependencies and checks in the review worktree** (ADR 0003, #80). When the worktree's lockfiles match your checkout's, `start-review.sh` links its `node_modules` to yours. When the MR changes a lockfile, it runs the new `INSTALL_CMD` setting (default `npm ci`) in the worktree instead. It installs once per lockfile version and logs to `.work/mr-<iid>/logs/install.log`. A failed install stops the review with the log's last lines. With `INSTALL_CMD` empty, nothing is installed.
- `run-checks.sh <task-id>` runs an MR review's checks in its review worktree: the task kind picks the folder, so a review's checks can't run on your HEAD by mistake. It records no verified commit there and prints `CHECKED <sha>` with the commit it checked. Delivery tasks run as before.
- **MR review, part 4: the verifier's MR review mode** (ADR 0003, #90). `verifier.agent.md` has an "In an MR review" section. It runs `run-checks.sh mr-<iid> all` once, in the review worktree, and writes `verification.md` with `Commit:` set to the checked MR head. Each failing check is listed with its failing lines, for the reviewer to turn into a high-severity finding. It adds no tests, changes and commits nothing, and leaves the acceptance criteria to the reviewer. The router's new `REVIEW_AGENTS` lists the agents with an MR review mode. An MR review stops with a message, before deciding anything, when one of them lacks its section. Delivery tasks aren't affected.
- **MR review, part 5: reading the MR's discussion** (ADR 0003, #82). For an MR review, `fetch-duo-review.sh mr-<iid>` writes `.work/mr-<iid>/threads.json` with every author's open threads: unresolved ones and plain comments, not system notes. Each keeps its replies and position, for the reviewer to read before writing findings. `DUO_USERNAMES` doesn't filter them, and no review round is counted or used up. A delivery task's Duo fetch is unchanged.
- **MR review, part 6: the spec, from ClickUp first** (ADR 0003, #83). `requirements.agent.md` has an "In an MR review" section, and the router's `REVIEW_AGENTS` now includes it.
  - **Where it looks:** the ClickUp id in the task state, then the MR's branch, title and description, then its commit messages (`CU-<id>`, `#<id>`). It never guesses.
  - **What it writes:** `requirements.md` always has a `Spec source:` line: `ClickUp <id>`, `MR description (weak)`, `ACs from the user` or `none`. `none` brings the spec stop. Gaps in the spec go under `## Spec gaps`, for the reviewer to raise as `spec-gap` findings. There are no open questions.
  - **New `.work/mr-<iid>/mr.json`:** `start-review.sh` saves the MR's title, description, branches and commit messages there, so the lookup reads one file.
  - **`clickup.sh` in an MR review:** `clickup.sh fetch mr-<iid>` fetches the stored ClickUp id into the review's own folder. `comment`, `status` and `attach` are refused for an MR review, and nothing is sent.
- **MR review, part 7: posting findings, and read-only enforced** (ADR 0003, #84).
  - **New `scripts/agent/post-review-thread.sh <iid> <CR-n>`** posts one finding marked post as its own MR thread, starting with `**[pipeline review] CR-n · <severity> · <category>**`. When the finding's `file:line` is in the MR's diff (an added line, or an unchanged line in a hunk), the thread sits on that line. Otherwise it's a general thread that names the location. The thread id goes back under the finding as `- **Thread:** <id>`.
  - **What it refuses:** a finding not marked post, one already posted, and an MR that moved on since the review. In that last case, run `/review-mr <iid>` again first.
  - **The hook guard asks you to confirm every post.**
  - **The guard keeps an MR review read-only.** The review worktree (`.git/pipeline-reviews/`) is a new protected kind, `review`: agents may read it and name it, but not change it. A git commit or push that names the worktree is denied, and so is one run from inside it. From inside it, so is a write to any file. `clickup.sh comment|status|attach` and `upload-evidence.sh` for an `mr-<iid>` task are denied, not just confirmed. The rest of your checkout is unaffected.
- **MR review, part 8: cleanup** (ADR 0003, #87). `/review-mr <iid> --done` (`start-review.sh <iid> --done`) removes the review worktree and the dependencies installed in it. It keeps `.work/mr-<iid>/`, and it needs no `glab`, so it works after the MR is merged. A worktree that linked to your `node_modules` loses only the link. `doctor.sh` WARNs about each review worktree whose MR is merged or closed, with its `--done` command. When it can't tell an MR's state, or `glab` isn't logged in, it prints an INFO line instead.
- **MR review, part 9: the review** (ADR 0003, #85). `reviewer.agent.md` has an "In an MR review" section, and the router's `REVIEW_AGENTS` now lists all three agents with an MR review mode.
  - **What it reads first:** the MR's open threads (`fetch-duo-review.sh mr-<iid>`). A point already raised goes under `## Already raised`, with "+1, see thread" only when there's new evidence.
  - **What it checks:** the diff against the spec. Failed checks become blocker or major findings, and spec gaps become `spec-gap` findings. It keeps to the focus you picked.
  - **What it decides:** post, debt or skip for each finding, with no fix and no route. It keeps `tech-debt.md` matching the debt decisions. It posts only what you approved, one finding at a time, and a post you decline becomes skip.
  - **The template:** the MR review `code-review.md` template has `- **Decision:** post | debt | skip`.
  - **`review-signals.sh mr-<iid>`** works in the review worktree. It compares the MR's head against its target branch, or on a later run covers only the commits since the last review. `--mark-reviewed` records the MR's head.
- **MR review, part 10: re-review after the author pushes** (ADR 0003, #86). Run `/review-mr <iid>` again: the worktree moves to the new head. With no new commits, the run ends at once. With new commits:
  - **What's reviewed:** the focus stop counts only the files changed since the last review. The reviewer reviews only the new code, with new CR numbers.
  - **Posted findings:** the reviewer marks each one `Status: verified` or `open`. Decisions already made aren't reopened.
  - **Replies:** after any new posts, the router has the reviewer reply on each verified finding's thread through `reply-thread.sh`, and you confirm each reply. `- **Replied:** yes|declined` is recorded and doesn't bring the findings stop back. The end line counts the verified findings.
  - **Never resolves a thread:** `reply-thread.sh mr-<iid> … --resolve` is refused by the script and the guard, and the guard asks you to confirm every reply on an MR review's thread.
- **MR review: fixes from the code review.**
  - **`review-signals.sh` checks ancestry for a delta.** It reviews only the commits since the last review when the reviewed head is still in the MR's history. After a force-push or rebase it reviews the whole MR again, instead of a range that would pull in the target branch's changes.
  - **The focus stop no longer passes silently.** When the MR's target branch can't be read, the router stops at `focus` (no approval passes it) and says to run `/review-mr <iid>` again, instead of counting 0 files.
  - **The guide says which ClickUp writes the guard denies** in an MR review: only for an `mr-<iid>` task id. A write naming the ClickUp id itself still only asks you to confirm.
  - **The README's Development list names the two new test files.**
- **One reader for findings.** The new `scripts/agent/findings-lib.sh` is the only code that reads or changes the findings in `code-review.md`. The router's two routes and `post-review-thread.sh` each had their own parser, with different rules; they use it now. New `tests/test-findings.sh` checks it against the reviewer agent's own templates.
  - **A choice list is undecided.** A finding left with the template's `post | debt | skip` (or `fix | debt | skip`) stops for you as undecided. Before, it read as post (or fix).
  - **`_pending_` is empty everywhere.** `post-review-thread.sh` refused a finding whose Thread line was `_pending_` as "already posted", while the router sent the reviewer to post it. Posting now replaces that line with the thread id.
  - **A finding ends at the next `##` or `###` heading.** A `# ` line inside it, such as a shell comment in a code block, doesn't end it. A `**Status:**` line in a later section, such as "Already raised", no longer counts as the last finding's. A field counts only at the start of a `- ` line or after ` · `, not quoted mid-sentence.
- **New `state_is_review <task>`** in `task-state.sh`: it succeeds, silently, only for an MR review, and a missing `state.env` counts as not one. The seven scripts that pick their MR review behaviour from the task kind use it, in place of three different checks. `set-review-spec.sh` gives one message for a missing review and for a delivery task: "No MR review of !<iid> yet".
- **The guard protects the review worktree with a separate git folder too.** Its protected entry is now `pipeline-reviews/mr-*/` under any git folder, not only `.git/pipeline-reviews/`; a project folder of your own named `pipeline-reviews/` stays editable. With `git init --separate-git-dir` (a git folder like `repo.git`), the worktree is at `repo.git/pipeline-reviews/mr-<iid>`, and agents could change it. The guard, doctor and start-review tests now take the path from `review_worktree`, so a rename in `config.sh` that the guard or doctor misses fails them.
- **Docs: the MR review route** (ADR 0003, #88).
  - **README:** a "Review a teammate's MR" section.
  - **Guide:** `docs/agent-pipeline.md` has a new section, "MR review (a teammate's MR)": how it starts, the stages and their three stops, posting, re-review, read-only enforcement, `--done`, and the settings `INSTALL_CMD`, `MR_REVIEW_MAX_FILES` and `MR_REVIEW_SKIP_PATTERN`. Its file list and its hooks table include the review skill, scripts and guard rules.
  - **Agent rules:** the rules every agent gets (`copilot-instructions.md`) say an MR review is read-only.
  - **Tests:** `tests/test-orchestrator.sh` checks that the docs cover the route. Several test helpers no longer pipe into `grep -q`, which with `pipefail` could fail at random.
- **Fix: the ponytail and caveman skills failed on a first install.** Run by a person (not an agent), `skills add` stopped at its "Select skills" prompt and, with no terminal on stdin, installed nothing, so the installer warned `ponytail install failed` and `caveman install failed`. The installer now passes `skills add` its own `-y`, and a failure's warning gives the command to run later. New check in `tests/test-install.sh`.
- **README:** covers the MR review route throughout: the intro, `glab`'s requirement, `/review-mr` in the post-install check and the first steps, and where the optional skills go (`.agents/skills/`, `skills-lock.json`) and how to commit them. The guide's setup check lists `/review-mr` too.
- **New `install.sh --local`: keep the pipeline out of git.** The pipeline's exact paths, the optional skills and the usual `.work/`, `.agent.env` lines go in a `BEGIN/END agent-pipeline` block in `.git/info/exclude`, never committed. The rules go in their own file, `.github/instructions/agent-pipeline.instructions.md` (`applyTo: "**"`), so neither `copilot-instructions.md` nor `.gitignore` changes and the tree stays clean for `start-task.sh` and the ship gate. The manifest records `# local`, so `--update` stays local, and `--uninstall` removes the file and the block. `--update --local` on a committed install prints the `git rm --cached` command and flags a leftover rules block. A first install asks about it, defaulting to no (`--yes` keeps the shared default). The hook guard protects the new rules file. README: "Keep the pipeline out of git".

## v2.0.0

The auto run is the main path, with manual mode as the fallback (ADR 0002), ahead of VS Code removing the Local harness in February 2027. Tried first as the pre-releases v2.0.0-rc.1 and v2.0.0-rc.2.

**Pinned models are still unverified.** ADR 0002 planned a check on a paid Copilot plan before this release; v2.0.0 went out without it (issue #67 keeps it as a follow-up). On a plan where they don't hold, each stage runs on the session's model: the run still works, at a different cost. See "Pinned models in an auto run" in `docs/agent-pipeline.md`.

### Upgrading to v2

1. Be on v1.2.0 or later. From an older install, update to v1.2.2 first: `curl -fsSL https://raw.githubusercontent.com/SuperEjay/copilot-delivery-pipeline/v1.2.2/install.sh | bash -s -- --update`. `--update` refuses anything older, even with `--force`.
2. Run `install.sh --update` from v2.0.0: `curl -fsSL https://raw.githubusercontent.com/SuperEjay/copilot-delivery-pipeline/v2.0.0/install.sh | bash -s -- --update`.
3. Merge each `<file>.new` it reports into the file you changed. In an agent file, drop the `handoffs:` block: the agents have none now.
4. If you changed a pipeline script, check it doesn't call `load_state` or `set_state`. They now stop the script; use the `state_*` functions in `scripts/agent/task-state.sh` (listed below).
5. On Windows, move to WSL: Git Bash is unsupported.
6. Run `scripts/agent/doctor.sh` and fix every FAIL.

Tasks you started on v1.2.x carry on: their `.work/<id>/` files are read as before. From v2.0.0-rc.1 or rc.2, step 2 is all there is.

### Changes

- **Breaking: the stage agents have no handoffs** (ADR 0002). The `handoffs:` buttons only ever showed in the Local harness, which VS Code removes in February 2027, and never in Copilot (Agent Host) sessions. In manual mode, move on with each agent's **Next:** line, as before; the agents' steps that said "use the handoff" now point to the matching **Next:** line. If you changed an agent file, `--update` keeps yours and writes the new one next to it as `<file>.new`: drop its `handoffs:` block when you merge. `tests/test-agents.sh` now fails on any stage agent with a `handoffs:` block.
- **Breaking: `load_state` and `set_state` are removed** (ADR 0002), deprecated since v1.2.0. No pipeline script calls them. If a script you changed still does, switch it to the `state_*` functions in `scripts/agent/task-state.sh`: `state_branch`, `state_mr_iid`, `state_review_round`, `state_review_ids` and `state_reviewed_sha` to read; `state_init`, `state_set_mr_iid`, `state_set_review` and `state_set_reviewed_sha` to write. A call to either name now stops the script with exit code 1 and a message saying so. It doesn't rely on bash's "command not found", which wouldn't stop a script without `set -e`, such as `review-signals.sh` or `run-checks.sh`, so it would run on with empty values.
- **Breaking: `--update` accepts v1.2.0 and later only** (ADR 0002). It reads the installed version from the first line of `.github/agent-pipeline.manifest`. For an older install, or one whose version it can't read, it stops before downloading or changing anything and says to update to v1.2.2 first (`curl -fsSL https://raw.githubusercontent.com/SuperEjay/copilot-delivery-pipeline/v1.2.2/install.sh | bash -s -- --update`), then run the update again. `--force` doesn't skip this. A fresh install isn't affected.
- **A task started on v1.2.x carries on after the update.** Its `.work/<id>/` files are read as before. `tests/test-next-stage.sh` runs v1.2.2's own router up to an approved requirements stop, then the current one, which moves on to the planner.
- `next-stage.sh` no longer has a separate check for a task started before auto run. A `plan.md` with no `## Stop flags` heading is now the same plan stop as one missing a line: it names the missing line, and the planner adds it.
- `tests/test-install.sh` installs the real v1.1.0, v1.2.0, v1.2.1 and v1.2.2 releases with their own installers and updates each with the current one: v1.1.0 (with and without `--force`) and a manifest with no readable version are refused without changing a file, and each v1.2.x updates. The checks on kept files and `.new` copies now run on a v1.2.2 install instead of v1.1.0.
- **The run log.** `next-stage.sh` appends one line to `.work/<id>/run.log` for each decision it prints and each approval it records: `<UTC time> <run|stop|end|approve> <agent or stop id, - for end> round=<n>/<max> head=<short HEAD>` (ADR 0002). A refused approval adds nothing. The file isn't one of the run's inputs, so writing it never hides a stalled stage. A task started on v1.2.x has no run log yet; it starts with the next decision. The hook guard protects it like `status.md`: agents may read it, but edit tools and shell writes are denied. A product file named `run.log` elsewhere stays editable.
- **`install.sh` run by a relative path installs from its clone.** Run as `./install.sh /path/to/project`, it looked for its clone only after moving into the project, where `./install.sh` no longer pointed anywhere. So it downloaded the release named in the script from GitHub instead of using the clone's `payload/`, or failed with no network. It now finds its clone first. An absolute path, such as the README's `/tmp/cdp/install.sh .`, and `curl … | bash` work as before.
- **`scripts/agent/doctor.sh` checks a setup and changes nothing.** One line per check, PASS, WARN, FAIL or INFO: the required tools (`git`, `curl`, `jq`, `glab`, `node`, `npx`) and the optional ones, `glab` logged in, `CLICKUP_API_TOKEN` exported and its value in no tracked file and not in `.agent.env`, settings `.agent.env` doesn't set, CRLF line endings in `scripts/agent/`, the hook guard blocking a test `git push` (and `PIPELINE_GUARD=off`), VS Code 1.106 or later, and Windows with Git Bash. It exits 1 on any FAIL and never prints the token. Pinned models can't be checked by a script, so it says how to check them by hand. The installer runs it at the end, in place of its own tool list and guard test; a FAIL there doesn't fail the install. New `tests/test-doctor.sh`.
- Docs: the README and `docs/agent-pipeline.md` lead with the auto run. The guide's sections are now "Daily use: auto run" and "Manual mode (fallback)" (were "Hands-off: auto run" and "Daily use: stage by stage"). Windows with Git Bash is marked unsupported, WSL is the supported way, and the alert settings are optional.
- **`curl … | bash` runs the whole installer again.** Piped from curl, the installer reads its own script from stdin, and `npx skills add` (for the optional skills, which `--yes` turns on) read the rest of it, so everything after the skills step silently never ran: in v2.0.0-rc.1 that was the `doctor.sh` check and the "Done. Next steps" lines. `npx` and `doctor.sh` now get no stdin. `tests/test-install.sh` pipes the installer into bash with an `npx` and a `glab` that read stdin, and checks it reaches the end.

## v1.2.2

Docs: a clearer README and an up-to-date pipeline diagram. To upgrade from v1.2.1, run `install.sh --update`; there are no other steps.

- **Docs: install and update steps for each platform.** The README lists what the pipeline needs and how to install it on macOS, Linux, Windows with WSL (recommended) and Windows with Git Bash (unverified: the hook guard may not run there). It has a step-by-step first-time install and a walkthrough for updating an existing install to a new version. On Windows, add `*.sh text eol=lf` to `.gitattributes` so bash doesn't fail on CRLF line endings.
- Docs: the pipeline diagram at the top of `docs/agent-pipeline.md` shows the auto run: the pipeline agent, `next-stage.sh`, each stop, and the Duo round loop.

## v1.2.1

A fix to the pre-ship stop, and docs and code cleanups. To upgrade from v1.2.0, run `install.sh --update`; there are no other steps.

- **The pre-ship approval covers `auto-decisions.md`.** The pre-ship stop asks you to review it, but a change to it after you approved didn't bring the stop back, so the shipper could ship on decisions you never saw. It's now part of the stop's checksum, and of the inputs that tell a stalled stage from one that has new work. A task already approved at pre-ship gets the stop once more after the update.
- Docs: `--update` replaces everything between the `BEGIN/END agent-pipeline` markers in `.gitignore` and `.github/copilot-instructions.md`, so a line you add inside them is lost. The README and `docs/agent-pipeline.md` now say to keep your own lines outside the markers.
- Cleanups in `scripts/agent/next-stage.sh`, with no behaviour change: the six-slice plan limit is one constant (`MAX_PLAN_SLICES`), the stage agents are one list (`STAGE_AGENTS`), one parser reads `Key:` lines, and some names are clearer. If you changed `next-stage.sh`, `--update` writes the new version next to it as `next-stage.sh.new` to merge.

## v1.2.0

Auto run: pick the **pipeline** agent and `/start-task`, and the stages run one after another, stopping only where a human decision is needed. The guard is hardened, and installs from v1.1.0 have an upgrade path. Stage-by-stage use is unchanged.

### Upgrading from v1.1.0

1. Run `install.sh --update`.
2. Merge each `<file>.new` it reports into the file you changed (or re-run with `--force` to take the new version; yours is kept as `.bak`). An auto run needs every stage agent's `## In an auto run` section, and `next-stage.sh` names any agent file that lacks it.
3. Finish tasks you started before the update stage by stage. Their `plan.md` has no `## Stop flags`, so `next-stage.sh` won't run them.
4. Optional: add `MAX_AUTO_FIX_ROUNDS` (default 2) to `.agent.env`. `--update` lists every setting in `.agent.env.example` that your `.agent.env` doesn't set, and never writes the file.

### Changes

- **The guard catches `>|` and `>&file` redirects.** `echo x >| scripts/agent/config.sh` (clobber) and `cat a >&scripts/agent/config.sh` (csh-style) got past the shell check for pipeline config and task state (`.work/<id>/status.md`, `state.env`), because the command was split at `;`, `|` and `&` before the redirect was matched, cutting the redirect in half. Redirects are now matched on the whole command.
- The hook guard now blocks agents from changing pipeline config through the shell too (redirects, `sed -i`, `cp`, `mv`, `rm`, `chmod`, `tee`, inline `python -c` and similar), not only through edit tools. Before this, a shell command could rewrite or switch off the guard itself.
- New `tests/test-guard.sh`: a table of tool calls and the decision the guard must make for each.
- **Only verified code is pushed.** `run-checks.sh <id> all` records the commit it passed on a clean tree in `.work/<id>/verified-head`, and `create-mr.sh` and `push-branch.sh` refuse to push anything else. Before this, the shipper only checked that `verification.md` said PASS, so a commit added after verification could ship unverified.
- **Evidence is tied to a commit.** `approve-evidence.sh` records the full commit, and `upload-evidence.sh` (and so a new MR) refuses if HEAD has moved on since. Existing approvals with a short sha still work.
- **Duo fixes are verified before they're pushed.** The review-responder commits fixes and hands over to the verifier; it pushes and replies on the threads only after the verifier passes (`Push and reply <id>`).
- **Re-fetching a Duo review doesn't use up a round.** `fetch-duo-review.sh` counts a new round only when the set of threads changes.
- The verifier now commits its new tests first and runs `run-checks.sh all` last.
- New `tests/test-gates.sh` covers the push gates and round counting.
- The ship gate's rules (right branch, verified commit, evidence approved at that commit) now live in one module, `scripts/agent/ship-gate.sh`, and the evidence approval record is written and checked only in `evidence-lib.sh`. No behaviour change: `create-mr.sh` and `push-branch.sh` call the gate, `run-checks.sh` records verification through it, and `tests/test-gates.sh` tests the rules against the gate directly.
- **One protected-path table in the hook guard.** Every protected path (secrets, the verified-commit and evidence records, pipeline config) is listed once, and the shell and edit-tool checks both use it. `pre-tool-guard.sh --list-protected` prints it, and `tests/test-guard.sh` checks every entry from it. The shell check now starts a match at a path segment like the edit check does, so names that only contain a protected path (`my.agent.env`, `vendor/myscripts/agent/`, `.npmrc.example`) are no longer blocked from the shell.
- **The guard catches Windows paths.** Edit and read tools that pass `C:\repo\scripts\agent\x.sh`-style paths were not matched against protected paths; backslashes are now treated as `/`.
- **The guard ignores case for protected paths**, so `Scripts/Agent/x.sh` or `.AGENT.ENV` on macOS and Windows are blocked like their lower-case names.
- **state.env is read, never run.** New `scripts/agent/task-state.sh` reads `.work/<id>/state.env` through one reader per key (`state_branch`, `state_mr_iid`, `state_review_round`, `state_review_ids`, `state_reviewed_sha`). It parses the file instead of sourcing it, so a branch name like `feature/T1-$(cmd)` is just text, and a line like `BASE_BRANCH=x` or `MAX_REVIEW_ROUNDS=99` no longer overrides `.agent.env`. Writes go through it too (`state_init`, `state_set_mr_iid`, `state_set_review`, `state_set_reviewed_sha`), which refuse a value containing a newline, so the file's layout lives in one place. Every script reads and writes the file only through it; `push-branch.sh` no longer depends on `$BRANCH` leaking out of the ship gate. A missing MR or branch gives the same message from every script. Existing state.env files read as before. `load_state` and `set_state` are deprecated but still work, now parsing too, so a script you changed (which `--update` keeps) can't run code from state.env either; they go in a later release. New `tests/test-task-state.sh`, and `tests/test-gates.sh` checks the scripts end to end.
- **Agents can't change state.env.** The hook guard has a new `state` kind of protected path: agents can read `.work/<id>/state.env` (from the shell too), but edit tools and shell writes are denied, so an agent can't reset `REVIEW_ROUND` to get past `MAX_REVIEW_ROUNDS` or change the task's branch. The entry is any path segment named `state.env`, so an app file with that name is protected too.
- **Agents can't source the pipeline's scripts.** `bash -c 'source scripts/agent/config.sh; source scripts/agent/ship-gate.sh; gate_record_run T1 0'` recorded HEAD as the verified commit without running any checks, and `approval_write` or the task-state writers could be called the same way, because the command never named a protected file. The guard now denies `source` or `.` of anything under `scripts/agent/`.
- **The auto run's router.** New `scripts/agent/next-stage.sh <id>` decides what an auto run does next from the files in `.work/<id>/`, the task state, HEAD and the verified commit, and prints one line: `run <agent> <prompt>`, `stop <stop-id> <reason>` or `end <reason>`. It encodes the stop rules of ADR 0001: requirements always stop; the plan stops only on a Stop flag or more than 6 slices (otherwise it's recorded in `auto-decisions.md`); code review stops only for findings without a decision or routed to requirements or re-plan; fix loops stop after `MAX_AUTO_FIX_ROUNDS` (new, default 2); one pre-ship stop covers the evidence, `mr.md` and the push; an open MR ends the run; a Duo round stops only for ASK threads and the push. `next-stage.sh <id> approve` records an explicit approval, tied to a checksum of what the stop was about, so a change afterwards brings the stop back. A stage that ran and changed nothing stops the run instead of looping. The script keeps `.work/<id>/status.md`. The orchestrator calls it (below).
- The planner writes a `## Stop flags` section in plan.md, the verifier writes the HEAD it checked on a FAIL too, the evidence manifest has a `Commit:` line, and review-triage.md has `Round:` and `Replied: yes` lines, so `next-stage.sh` can read where a task stands.
- New `tests/test-next-stage.sh`.
- **Stage agents know an auto run.** Each of the eight agents has an **In an auto run** section, used only when the prompt starts with `AUTO RUN`. In that section the agent never asks the user and writes its questions and decisions into its `.work/` files. When it can't finish, it returns `**Result:** blocked: <why>` (the run then stops), and it always ends with a `**Result:**` line instead of `**Next:**`. The reviewer sets each Decision from its Recommend and logs it to `auto-decisions.md`. It leaves a finding `_pending_` for the user when the recommendation is unclear, or when it's a blocker recommended debt or skip. The planner records blocking questions as Requirement gaps instead of stopping. The shipper runs twice: once to write `mr.md`, then to ship after the pre-ship stop. The review-responder commits Duo fixes without waiting for an OK and leaves ASK threads for the duo stop. Every agent sets `include-custom-instructions: true`, so `copilot-instructions.md` reaches it as a subagent. Manual use and the handoffs are unchanged. New `tests/test-agents.sh` checks the agent files.
- **The orchestrator.** New `pipeline` agent (`.github/agents/pipeline.agent.md`, GPT-6 Luna) drives an auto run: pick it and run `/start-task`, and it follows `next-stage.sh`, running each stage agent as a subagent by name with the prompt word for word and the stage's model named on every call. At a stop it shows a `⏸ DECISION NEEDED` block with the reason, the last stage's **Result:** line and the replies it accepts. Only a reply that is nothing but an approval runs `next-stage.sh <id> approve`; anything else goes to the stage the stop is about as feedback. `/fetch-review`, `Run <id>` or `Continue <id>` resume a run. It changes no files, and warns once that Auto in the model picker cancels pinned models. `/start-task` and `/fetch-review` hand over to it when it's picked. The guard denies `next-stage.sh` from a subagent, so a stage can't approve a stop itself. New `tests/test-orchestrator.sh`.
- **`/start-task` and `/fetch-review` stop on any script failure** before handing over, passing the script's message on, so the pipeline agent never runs the loop on stale files. `/fetch-review <id> --force` now passes `--force` on (only when you typed it) to get past `MAX_REVIEW_ROUNDS`. The round limit is not a stop: the pipeline agent shows the message, with no decision block. Both skills' descriptions mention the auto run.
- **Agents can't forge a stop approval.** `next-stage.sh` keeps approvals in `.work/<id>/status.md` as `Approved <stop-id>: <checksum>` lines, and an agent could add one with an edit tool or a shell redirect. The hook guard now protects `.work/<id>/status.md` like `state.env`: agents may read it, but edit tools and shell writes are denied, and `next-stage.sh` stays its only writer. Protected-path entries can now use `*` for one path segment (`.work/*/status.md`), so only that file is protected: a product file such as `docs/status.md` stays editable. Paths are squashed before matching, so `.work//T-1/status.md`, `/./` or `<dir>/..` don't get past any protected path.
- **Docs: the auto run.** `docs/agent-pipeline.md` has a "Hands-off: auto run" section: starting with **pipeline** and `/start-task`, each stop and what to reply, `status.md`, `auto-decisions.md`, `MAX_AUTO_FIX_ROUNDS`, resuming, the warning against Auto in the model picker, and optional alert settings for `.vscode/settings.json`. Pinned models and the alerts are unverified (ADR 0001). The stage-by-stage flow is still documented.
- **The guard splits commands the same way on macOS.** It used to split a command at `;`, `|` and `&` with `sed`, writing `\n` in the replacement. BSD/macOS sed may write a literal `n` for that, which leaves the command whole. A subagent's `cat x; scripts/agent/next-stage.sh T-1 approve` then looked like a single `cat` that only reads, so the subagent could approve a stop, and harmless commands like `rm -rf .work/T-1/tmp && scripts/agent/run-checks.sh T-1 test` were denied. The split is now done in bash, without sed. `tests/test-guard.sh` runs these cases against a fake sed that behaves like BSD sed.
- **`--update` writes `<file>.new` next to a file you changed.** It still keeps your version, and now puts the new one beside it to merge, refreshed on each update and deleted by `--force` (or once your file matches it). `*.new` is in the managed `.gitignore` block, and `--update` now refreshes that block, so an older install gets the lines added since.
- **`--update` lists settings your `.agent.env` doesn't set** that `.agent.env.example` has, such as `MAX_AUTO_FIX_ROUNDS`. It never writes `.agent.env`.
- **`next-stage.sh` checks first that the task can use an auto run.** It exits 1, with no stop, when a stage agent file is missing or has no `## In an auto run` section (naming the file, and its `.new` if there is one), or when `plan.md` has no `## Stop flags` heading (a task started before auto run: finish it stage by stage). Before this, both ended in a plan stop that no approval could pass. A `## Stop flags` heading missing a line is still that stop.
- `tests/test-install.sh` updates a real v1.1.0 install (`git archive a7f97a2`) with the current installer, and skips that case when the commit isn't in the clone.

## v1.1.0

Works with Copilot (Agent Host) sessions, the default in current VS Code.

- `/start-task` and `/fetch-review` are now **agent skills** (`.github/skills/`) instead of prompt files, which only the Local harness loads (Copilot harness sessions, including those in Agent Host, use skills for slash commands). `--update` removes the old prompt files.
- Every agent ends its reply with a **Next:** line naming the next agent to pick and what to say, because handoffs are not supported in Copilot harness sessions, including those in Agent Host. The buttons stay for Local-harness sessions.
- The requirements agent can start from just a task id (`Analyse <id>`) and make the slug itself.
- The hook guard also protects the pipeline's own skills from agent edits.

## v1.0.0

First release.

- **Agents:** requirements, planner, implementer, verifier, reviewer, evidence, shipper, review-responder, each with a pinned model.
- **Integrations:** ClickUp via its REST API (`clickup.sh`), with no MCP needed; GitLab MRs and GitLab Duo review loop via `glab`.
- **Your checkpoints:** screenshot evidence with a user-only approval gate (SHA-256 fingerprints); code review with fix routing (quick, re-plan or requirements) and local-only tech debt.
- **Hooks:** a pre-tool guard (asks before anything publishes; blocks secrets, destructive git, raw pushes and test commands, and pipeline edits) and a post-edit formatter.
- **Installer:** install, update (keeps your changes), force, uninstall.
