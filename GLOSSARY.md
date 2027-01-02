# Otto

A pipeline of Copilot agents that takes a ClickUp task from requirements to a reviewed GitLab merge request, with the user approving every step that publishes anything.

## Language

### Shipping

**Ship gate**:
The check a commit must pass before the pipeline pushes it: the task's branch is checked out, HEAD is the verified commit, and for a new merge request, evidence was approved at that same commit.
_Avoid_: push guard, push check

**Verified commit**:
The commit that last passed a full run of the checks on a clean tree with no failure this branch introduced or touched: every failing test, if any, is a pre-existing failure or covered by a waiver. It is the only commit the pipeline will push.
_Avoid_: green commit, checked commit

**Pre-existing failure**:
A failing test that also fails on the merge-base with the base branch, in a test file the branch didn't change (ADR 0008). It doesn't keep a commit from being the verified commit; it is listed in verification.md's Gaps and the merge request instead.
_Avoid_: known failure, flaky test, baseline failure

**Waiver**:
The user's decision, made with `waive-failure.sh` and a reason, that a failing test or a whole test check isn't this branch's doing (#163), or, made with `waive-leak.sh`, that a leak gate pattern is meant to be in the task's pushes and posts (#174). It counts only at the commit it was made on. A waived failure doesn't keep that commit from being the verified commit; it is listed in verification.md's Gaps and the merge request with its reason.
_Avoid_: exemption, override, skip

**Evidence approval**:
The user's sign-off on a specific set of evidence files at a specific commit, recorded in `evidence/APPROVED`. In an auto run it is the user's reply at the pre-ship stop (`approve`, or `approve without AC-2` to leave items out, ADR 0011); in manual mode, `approve-evidence.sh` in their own terminal. It becomes invalid if any approved file or the manifest changes, or HEAD moves.
_Avoid_: evidence sign-off, approval stamp

### Running a task

**Auto run**:
One pass of a task through the pipeline where stages follow each other without the user choosing the next agent, until the next stop.
_Avoid_: autopilot, continuous mode, YOLO mode

**Orchestrator**:
The agent that drives an auto run. It starts each stage agent as the router decides, shows the user each stop, and is the only agent that talks to the user during the run. It changes no files itself.
_Avoid_: coordinator, conductor, main agent

**Router**:
The script that decides, from a task's files, which stage of an auto run comes next, or that the run stops or ends. It alone changes the run record, which holds the user's approvals of stops.
_Avoid_: dispatcher, scheduler

**Stop**:
A point in an auto run where the pipeline waits for a human decision. Only an explicit approval moves the run on.
_Avoid_: checkpoint, pause, gate (a gate is enforced by scripts; see Ship gate)

**Auto-decision**:
A decision the pipeline made on the user's behalf during an auto run under a rule the user agreed to, recorded so the user can review it before shipping.
_Avoid_: default, implicit approval

**Task state**:
The scripts' record of a task in `.work/<id>/state.env`: its kind (delivery or MR review), its branch (empty until its route is applied, ADR 0010), merge request and Duo review round, and for an MR review its ClickUp task and target branch instead of a branch and round. Scripts read and write it only through `task-state.sh`; it is data, never run as code.
_Avoid_: state file, task env

**Task shape**:
What a task is, as one word its task state answers (`state_shape`): `review` (an MR review), `branch-only` (a branch-only task), `branchless` (a delivery task whose route isn't applied yet) or `branch` (a delivery task with its branch), checked in that order. Scripts switch on the word instead of asking the task state's predicates in turn.
_Avoid_: task type, mode

**Run record**:
What the router remembers about an auto run between calls, in `.work/<id>/status.md`: the pending stop, approvals, fix rounds, the accepted plan and the last run. Only the router changes it, through `run-record-lib.sh`; other scripts may ask it which stop is waiting.
_Avoid_: run status, run state (see Task state)

**Run log**:
The run record's history, in `.work/<id>/run.log`: one line for each decision the router prints and each approval it records, only ever appended. Only the router writes it, through `run-record-lib.sh`; it is not one of the inputs that tell a stalled stage.
_Avoid_: history, audit log, trace

**Adopted task**:
A delivery task started on a branch the user already has, with `/start-task <clickup-id> --branch <branch>` or, for their own open MR, `--mr <iid>` (ADR 0004), given up front or as the route approved at the requirements stop. It runs the whole delivery route on top of the existing commits; the MR is recorded only when the shipper updates it.
_Avoid_: imported task, takeover

**Route**:
How a delivery task gets its branch, written as `/start-task`'s arguments after the task id: a new branch for the whole delivery (`<slug>`), an existing branch (`--branch`), the user's own open MR (`--mr`), or a new branch only (`--branch-only`, a branch-only task). Given up front, or, after `/start-task <id>` with only the id, proposed in requirements.md's `## Route` section and approved at the requirements stop (ADR 0010). Until it is applied the task has no branch, and may only fetch and analyse requirements. A teammate's MR is never a route: that's an MR review.
_Avoid_: path, mode, start type

**Branch-only task**:
A task whose route is `--branch-only [name]` (`BRANCH_ONLY=yes` in its task state): its branch is made from `origin/<BASE_BRANCH>` and pushed once, and the user does the work by hand. The router runs none of its stages, and `/cleanup` treats it as finished at once, keeping the branch. That push skips the ship gate, which is safe only because the branch's tip equals `origin/<BASE_BRANCH>` (ADR 0010).
_Avoid_: empty branch, starter branch

**MR review**:
The pipeline's second route: a read-only review of an existing merge request, usually a teammate's, against its spec, started with `/review-mr <iid> [clickup-id]`. It finds bugs, technical debt and improvements, and posts only the findings the user picks. It never changes the MR's code.
_Avoid_: verifier, MR verification, PR review

**Duo round**:
One fetch's set of Duo threads that are new or have a new note since the last round, counted against `MAX_REVIEW_ROUNDS`. Fetching the same threads again is the same round. Threads you answered last are left out until someone writes after you. Only `duo-round-lib.sh` knows its formats: `review.json`, the seen set in task state, and `review-triage.md`.
_Avoid_: review cycle, iteration

**Triage**:
The review-responder's verdict on each thread of a Duo round, FIX, PUSH BACK or ASK, written to `review-triage.md` from the template in its instructions. The router reads the round, whether replies were posted, and the ASK threads from it.
_Avoid_: classification, sorting

**Sync**:
Merging `origin/<BASE_BRANCH>` into a task's branch with `/sync <id>`, then having the result verified again (ADR 0013). Never a rebase, and never a push of its own. With conflicts, the merge stays in progress until the user resolves them and runs `/sync <id>` again. Only `sync-lib.sh` knows its record, `.work/<id>/sync.md`. With the MR open, the **sync stop** is where the user approves pushing the commits that aren't on it yet, from a sync or made by hand.
_Avoid_: update (that's the installer's), rebase, catch-up

**Forge**:
The code host the pipeline asks about merge requests and their threads: GitLab, through `glab`. Only `forge-lib.sh` talks to it; scripts get plain facts from it (an MR's state, author, branches; whether it can be reviewed or adopted) and word their own refusals. ADR 0002 names this seam and builds no second forge.
_Avoid_: GitLab client, glab wrapper

**Scratch checkout**:
A detached git worktree of the repo, kept in its git folder where the project's test runner and linter don't see it, with the main checkout's untracked `.env` files and its dependencies (linked when the lockfiles match, installed otherwise). There are two kinds: a review worktree and the base run's temporary worktree (ADR 0008). Only `scratch-lib.sh` opens and removes them, and a removal never follows the dependency links into the main checkout.
_Avoid_: temp checkout, clone

**Review worktree**:
The scratch checkout an MR review checks the MR's head out into, so the user's own branch and uncommitted work are never touched. Agents may read it but not change it.
_Avoid_: review checkout, sandbox

**Review range**:
What a review covers: the whole branch or MR from where it left its target branch (`origin/<target>`), or on a re-review only the commits since the reviewed head. If the target branch was merged in since then, or the reviewed head is gone from the history, a re-review covers the whole branch or MR again. Lockfiles and generated files (`MR_REVIEW_SKIP_PATTERN`) don't count in an MR review. When the target branch can't be read, there is no range: the review stops with an error, never as "no changes". Only `review-lib.sh` works it out; the reviewer's signals and the router's focus stop both use it.
_Avoid_: diff, review scope, delta

**Finding**:
One numbered item (`CR-<n>`) in a task's `code-review.md`: a problem the reviewer found, with the user's Decision on it and the pipeline's bookkeeping lines (Route, Thread, Status, Replied). Both routes have them; only `findings-lib.sh` reads or changes them.
_Avoid_: comment, issue, note

**Manual mode**:
Running a task by picking each stage agent yourself and following its **Next:** line, instead of an auto run. It is the fallback when an auto run can't be used.
_Avoid_: stage-by-stage mode, step mode

**Project standards**:
A project team's own written standards for its code: `CODING_STANDARDS.md`, `CONTRIBUTING.md` and `docs/standards/*.md`. The planner, implementer and reviewer read them, and they win over Otto's general defaults, never over the guard hook or the approval gates. Otto never writes them. Unlike personal rules, they're committed and shared by the team.
_Avoid_: coding guidelines, style guide, house rules

### Guard

**Protected path**:
A file or folder that belongs to the user or to the pipeline's own scripts, which agents may not change (and, for secrets, may not read).
_Avoid_: locked file, guarded path

### Installing

**Pipeline file**:
A file the installer owns in the user's project, such as an agent, skill, hook or pipeline script; an update replaces it unless the user changed it. Many pipeline files are protected paths, but not all (the guide isn't), and not every protected path is a pipeline file (secrets, `.agent.env`). The guard's tests list every pipeline file left unprotected, and why.
_Avoid_: managed file, installed file

**Personal rules**:
One person's own agent rules, kept in one master file (`OTTO_PERSONAL_RULES`, or `~/.config/otto/AGENTS.md`) and copied into each project as `.github/instructions/personal.instructions.md` on install, update, `/start-task` and `/review-mr`. The copy is always git-excluded and always overwritten, so only the master is edited (ADR 0009). They override the pipeline rules, except the guard hook and the approval gates.
_Avoid_: personal AGENTS.md, personal instructions file
