---
status: accepted (2026-12-07, after the requirements-first /start-task grilling, Q1–Q20; #201, #202)
---

# Requirements before the branch, and branch-only tasks

`/start-task` needed a slug, `--branch` or `--mr` before it did anything, so the route was picked before anyone had read the task. For some tasks you only know after reading them whether the work needs a new branch, a branch you already have, your own open MR, or only a starting branch for work you'll do by hand.

## The rule

**A task with no branch may fetch and analyse requirements, and nothing else.** No plan, no build, no push, no MR and no ClickUp write until its route is applied and the branch exists.

_Amended 2026-12-18 (#205):_ one ClickUp write is allowed on every route, a bare id and `--branch-only` included: `start-task.sh` runs `clickup.sh start`, which moves the task forward to `CLICKUP_START_STATUS` and assigns it to you. Starting work is the moment the board should show it. Every other ClickUp write (comment, status, attach) is still refused until the branch exists, and a branch-only task still makes no other.

## Decisions

- **Starting with only the id.** `/start-task <id>` writes a task state whose `BRANCH` is empty (`task-state.sh`'s `state_branchless`), touches nothing in git, fetches the task with `clickup.sh fetch` (which never needed a branch), and hands over to the requirements agent. With a slug, `--branch` or `--mr`, nothing changes and there's no route step.
- **A route** is how a task gets its branch, written as `/start-task`'s arguments after the task id. requirements.md's `## Route` section proposes exactly one, on a `Route:` line, with the reason on a `Why:` line:
  - a new branch and the whole delivery: `<slug>`,
  - an existing branch: `--branch <branch>` (ADR 0004),
  - your own open MR: `--mr <iid>` (ADR 0004),
  - a new branch only: `--branch-only [name]`, a branch-only task (#202, see below): a name with a `/` is used as given, a slug makes `<BRANCH_PREFIX>/<id>-<slug>`, and nothing makes `<BRANCH_PREFIX>/<id>`.

  A branch name the task gives wins over `BRANCH_PREFIX`.
- **The route is picked at the requirements stop.** Approving requirements.md approves its route; replying with another route sends it to the requirements agent, which rewrites the section, and the stop comes back. The router refuses approval while the `Route:` line isn't one of the shapes above, because the orchestrator runs it.
- **Applying a route reuses `start-task.sh`.** Run with the route on a task whose state has no branch, it makes or adopts the branch with every check it already has (uncommitted changes, a diverged branch, an MR that isn't yours, the base branch) and fills `BRANCH` in. In an auto run the router prints `route <args>` once the stop is approved, and the orchestrator runs `scripts/agent/start-task.sh <id> <args>`; if it refuses, the user sees its message and replies `continue` once it's fixed. In manual mode the requirements agent's **Next:** line gives the exact `/start-task` command.
- **Nothing past requirements without a branch.** While `BRANCH` is empty the router never sends the run to the planner or a later stage. `push-branch.sh`, `create-mr.sh` and `upload-evidence.sh` refuse through `state_branch`, which names the missing route, and `clickup.sh` refuses every write (fetch still works).

## Why the requirements stop, not the plan stop

The planner needs the branch. An adopted branch's planner credits the commits already on it, from `adopted-commits.md`, which `start-task.sh` writes while adopting. Picking the route at the plan stop would mean planning without knowing what the branch already holds, then planning again. The requirements stop is also where the user already reads the whole task, so the route is decided with the same information, in one approval.

## Why a teammate's MR isn't a route

A route ends in the delivery stages, which commit and push to the branch. A teammate's MR is reviewed, never changed: that's `/review-mr` (ADR 0003), and `--mr` already refuses an MR that isn't yours (ADR 0004). When a task points at a teammate's MR, the requirements agent proposes the route for the task's own work and raises the MR as an open question.

## Branch-only tasks (#202)

A **branch-only task** makes its branch from `origin/<BASE_BRANCH>`, pushes it once, and ends: the user does the work by hand. That push skips the ship gate: there's nothing to verify, review or approve. It is safe only because the branch's tip must equal `origin/<BASE_BRANCH>` at that moment, so the push publishes no commit that isn't already on the base branch. Any other tip goes through the ship gate as usual.

- `start-task.sh <id> --branch-only [name]` refuses the base branch, a branch that already exists (here or on origin) at another commit, and uncommitted changes. It pushes with `git push -u origin <branch>`, never forced, itself, so the guard's "ask" covers it like any other publish.
- The task state records `BRANCH_ONLY=yes`. There's no ClickUp write, the skill ends after the push, and the router prints `end` for such a task, whether it was started with `--branch-only` or got it as its route.
- `/start-task <id> --branch <that branch>` later adopts it as usual and clears `BRANCH_ONLY`. "One branch per task" still holds.
- `cleanup-task.sh` treats it as finished at once: it removes `.work/<id>/` and keeps the branch.

## Considered options

- **Ask for the route in the skill before requirements:** that's the old behaviour, and the reason for this change.
- **Pick the route at the plan stop:** rejected, see above.
- **A separate route stop after the requirements stop:** one more stop for a decision the user can make while reading the same file.
- **A new script to apply the route:** `start-task.sh` already has every check, and a second way in would drift from it.

## Consequences

- **A task state may have an empty `BRANCH`.** Readers that need the branch go through `state_branch` and get one message naming the missing route; `cleanup-task.sh --force` cleans such a task up without a branch to keep.
- **The router has a new verb, `route`,** which the orchestrator handles by running `start-task.sh`. It's the only script the orchestrator runs outside a skill.
- **A dirty tree no longer stops a bare start**: nothing is switched or committed until the route is applied, and that's when it's refused.
