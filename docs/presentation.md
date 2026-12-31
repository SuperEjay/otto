# From ClickUp task to reviewed merge request

How Otto delivers and reviews work, as of v2.10.1. This
is the team presentation written out as a document, one section per slide. The
speaker notes are under each slide's **Notes**.

Status as of 2026-12-31.

---

## 1. What it is: Copilot agents that each do one step of delivery

You install it into your own project. It runs in your VS Code, on your Copilot
plan and your own ClickUp and GitLab accounts.

| You decide | It never merges | Nothing to host |
|---|---|---|
| It stops only where a decision is yours: requirements, a risky plan, unclear findings, before the push. | Merging the MR stays with you and your team, every time. | No server and no MCP. ClickUp goes through its REST API, GitLab through `glab`. |

<details><summary>Notes</summary>

Instead of one big chat session, delivery is split into stages, and each stage is
its own Copilot agent with one job. A pipeline agent, the orchestrator, runs them
in order as subagents. You stay in charge of every decision that matters, it
never merges anything, and there's nothing to host: it only runs scripts in your
terminal.

</details>

---

## 2. The delivery route: one command takes a task to an open MR

```mermaid
flowchart TD
    A["1 · You start<br/><b>/start-task</b><br/>Branch, work folder, ClickUp task,<br/>or adopt your own MR"]
    B["2 · Can stop<br/><b>requirements</b><br/>Writes the requirements and open questions"]
    C["3 · Can stop<br/><b>planner</b><br/>Small slices, with the files each one touches"]
    D["4 · Runs on its own<br/><b>implementer ⇄ verifier</b><br/>One slice per run, then lint, types and tests"]
    E["5 · Can stop<br/><b>reviewer</b><br/>Each finding: fix, tech debt or skip"]
    F["6 · Runs on its own<br/><b>evidence</b><br/>A screenshot or note per criterion"]
    G["7 · Can stop<br/><b>shipper</b><br/>You approve evidence; it pushes and opens the MR"]
    H["8 · It ends<br/><b>MR open</b><br/>Merging is yours, never the pipeline's"]
    I["After Duo reviews: <b>/fetch-review</b><br/>review-responder fixes (Duo suggestions applied as written),<br/>verifier re-verifies, then it pushes and replies"]

    A --> B --> C --> D --> E --> F --> G --> H --> I
    D -- "fail" --> D
    E -- "quick fix" --> D
    I -- "next Duo review" --> I

    classDef start fill:#f0e5d2,stroke:#8e8276,stroke-width:2px,color:#1c1410
    classDef stop fill:#fbe5d3,stroke:#c2410c,stroke-width:3px,color:#1c1410
    classDef auto fill:#ffffff,stroke:#4d7c0f,stroke-width:3px,color:#1c1410
    class A,H start
    class B,C,E,G,I stop
    class D,F auto
```

Orange boxes **can stop** and wait for you; green boxes **run on their own**.

<details><summary>Notes</summary>

You pick the pipeline agent and run `/start-task` with the ClickUp id, or
`/start-task <id> --mr <iid>` to adopt an MR you started by hand. Requirements reads the whole task, including comments and attachments, and lists
open questions. The planner cuts the work into small slices. The implementer
builds one slice per run and the verifier runs our own lint, type check and
tests; failures loop back. A project without Playwright skips e2e and records
it as a gap. The reviewer does an in-depth review, and for each
finding you decide: fix it, park it as tech debt, or skip it. Evidence captures
a screenshot per acceptance criterion. The shipper writes the MR description,
and once you approve the evidence it pushes and opens the MR. After Duo reviews
the MR, `/fetch-review` starts the response loop.

</details>

---

## 3. Where you decide: the auto run stops only for decisions that are yours

| Stop | When it waits for you |
|---|---|
| Requirements | Always: answer its open questions, or approve |
| Plan | A Stop flag in the plan, or more than 6 slices |
| Review | An unclear finding, or a fix sent back to requirements or planner |
| Pre-ship | Always: you tick the evidence and approve it |
| Duo | Threads that ask you something, or fixes to push |

Any stage also stops if it stalls (changed nothing) or uses up its fix rounds
(`MAX_AUTO_FIX_ROUNDS`).

<details><summary>Notes</summary>

Two stops always happen: approving the requirements, and approving the evidence
before anything is pushed. The others only fire when there's something genuinely
ambiguous. The two safety stops mean it can never spin.

</details>

---

## 4. The ship gate: only verified code is pushed

1. It's the task's own branch.
2. It's the exact commit the checks passed on, recorded as `verified-head`.
3. A new MR needs the evidence approved at that same commit.

All three rules live in one script, `scripts/agent/ship-gate.sh`. A commit added
after verification can't slip out. From v2.7, a test that already fails on the
base branch, or one you waive, doesn't block.

<details><summary>Notes</summary>

When the full check suite passes on a clean tree, that commit is recorded as
`verified-head`. The push and MR scripts refuse to push any other commit, so a
commit added after verification can't be pushed until it's verified again. All
of it sits in one file, so it's easy to audit. Since v2.7, verified means no
failure this branch introduced or touched: a test that also fails on the base
branch, in a file the branch didn't change, is let through and listed in the
MR, and so is a failure you waive yourself, with a reason, for that one commit.

</details>

---

## 5. Guardrails: rules the agents can't talk their way past

| | |
|---|---|
| **A guard on every tool call** | A hook blocks secrets, destructive git, raw pushes, edits to the pipeline, and approvals or waivers that are yours. |
| **Publishing needs you** | Anything that publishes outside your machine asks for your confirmation first. |
| **Tech debt stays local** | Parked findings go to `.work/<task>/tech-debt.md` and are sent nowhere unless you choose. |
| **Token-conscious** | Condensed test output, a file handoff between stages, and re-reviews of new commits only. |

<details><summary>Notes</summary>

The guardrails are enforced by scripts and hooks, not by asking the model nicely.
A hook runs before every agent tool call.

</details>

---

## 6. Models: your picker chooses, your team can override

No agent pins a model: each stage follows the model picker (Copilot Fusion or
Auto), so a new model needs no release. A team can hold a group of stages to
one model in `.agent.env`:

| Setting | Stages | Why set it |
|---|---|---|
| `MODEL_DEEP` | requirements, planner | Misreading the ticket or the design is the costliest mistake |
| `MODEL_BUILD` | implementer, evidence, review-responder | Most tokens are spent here |
| `MODEL_CHECK` | verifier, reviewer | Another model family grades the code more independently |
| `MODEL_CHEAP` | shipper | Mechanical work |

Never pick a fast or priority mode (several times the cost).

---

## 7. Added in v2.1: review a teammate's MR with one command

```mermaid
flowchart TD
    A["1 · You start<br/><b>/review-mr #lt;iid#gt;</b><br/>Checks the MR out in its own worktree"]
    B["2 · Can stop<br/><b>spec</b><br/>Finds the ClickUp spec, or asks you"]
    C["3 · Can stop<br/><b>focus</b><br/>Asks where to look on very large MRs"]
    D["4 · Runs on its own<br/><b>checks</b><br/>Your lint, types and tests; failures are findings"]
    E["5 · Runs on its own<br/><b>reviewer</b><br/>Reviews the diff against the spec"]
    F["6 · Can stop<br/><b>findings</b><br/>You mark each: post, tech debt or skip"]
    G["7 · You confirm each<br/><b>post</b><br/>Posts each marked finding on the MR"]
    H["8 · It ends<br/><b>review done</b>"]
    R["Runs on its own<br/><b>re-review</b><br/>New commits only; marks findings verified or open,<br/>replies on verified threads, never resolves them"]

    A --> B --> C --> D --> E --> F --> G --> H
    H -- "author pushes,<br/>/review-mr #lt;iid#gt; again" --> R
    R --> H

    classDef start fill:#f0e5d2,stroke:#8e8276,stroke-width:2px,color:#1c1410
    classDef stop fill:#fbe5d3,stroke:#c2410c,stroke-width:3px,color:#1c1410
    classDef auto fill:#ffffff,stroke:#4d7c0f,stroke-width:3px,color:#1c1410
    class A,H start
    class B,C,F stop
    class D,E,G,R auto
```

Run `/review-mr 142` for MR !142. Once it's merged or closed, `/cleanup mr-142`
removes the worktree. Focus stops only when the MR has more than
`MR_REVIEW_MAX_FILES` files.

<details><summary>Notes</summary>

The same pipeline can now review an MR that already exists. It checks the MR out
into a separate worktree, finds the ClickUp spec (and asks you if it can't), and
on a very large MR asks where to focus. It runs our checks, where failures
become findings, then reviews the diff against the spec. You decide per finding,
and you confirm each post. After the author pushes, running it again reviews only
the new commits.

</details>

---

## 8. Safe to point at someone else's MR

| | |
|---|---|
| **Your work is untouched** | The MR runs in a separate review worktree. Your branch and uncommitted changes stay as they are. |
| **Read-only on the MR** | The review never changes the MR's code. The guard protects the review worktree. |
| **Nothing posts unasked** | A finding reaches the MR only when you mark it post and confirm it. |
| **Threads stay human** | It replies on threads the author fixed, and never resolves them. That stays with people. |

The design is in [ADR 0003](adr/0003-mr-review-a-second-route.md).

---

## 9. New in v2.2 to v2.4: fewer blockers, less rework

| | |
|---|---|
| **Adopt your own work** (v2.2) | `/start-task <id> --mr <iid>` or `--branch <branch>` runs an MR you started by hand through the whole route ([ADR 0004](adr/0004-a-task-can-adopt-an-existing-branch-or-mr.md)). |
| **Duo suggestions applied, not rewritten** (v2.2) | A script applies a Duo `suggestion` block exactly as written, and refuses if the lines changed. |
| **No Playwright, no blocker** (v2.3, v2.4) | Without Playwright, e2e is skipped, and a UI criterion whose logic is unit- or integration-tested passes with a recorded gap; evidence falls back to text ([ADR 0005](adr/0005-a-live-browser-check-never-feeds-the-ship-gate.md)). |
| **Check the gaps** (v2.4) | Pick the **gap-checker** agent at the pre-ship stop: it walks those criteria in VS Code's built-in browser and writes down what it saw. |

<details><summary>Notes</summary>

Changes since v2.1. You can hand the pipeline work you began yourself: it
adopts your branch or MR, credits the commits already there, and fixes the rest.
Duo's suggestion blocks are applied by a script, which saves tokens and lands
exactly what the reviewer asked for. Projects without Playwright no longer get
stuck: e2e is skipped, a UI criterion whose logic is tested below e2e passes with
a recorded gap, evidence falls back to text plus any screenshots you save, and
the pre-ship stop says how many gaps there are. Before approving, you can pick
the gap-checker agent to walk those criteria in VS Code's browser. It has to be
an agent you pick: we tested it, and VS Code doesn't give subagents the browser
tools. A browser check never counts as a test, so the ship gate still only
trusts repeatable checks. Smaller: a local install keeps all your agent skills
out of git.

</details>

---

## 10. New in v2.5 and v2.6: less to tidy, and the plan gets saved

| | |
|---|---|
| **Clean up finished tasks** | Once an MR is merged or closed, `/cleanup <id>` removes its branch (merged only), its `.work/` folder and, for an MR review, its worktree. `/cleanup --finished` does them all. |
| **Test tooling per stack** | Doctor shows ready-to-paste test commands, and the tools to install, for a Node or Laravel project. |
| **The planner saves its plan** | v2.6: in an auto run, a stage agent with no file-editing tool writes its files through the shell. |
| **Back to the v2.4 stops** | v2.6: the run stops at requirements again, and `/start-task` and `/fetch-review` name the stage agent to pick. |

<details><summary>Notes</summary>

Cleanup refuses while the MR is open, with uncommitted changes, or while parked
tech debt is still undecided, so nothing is lost silently; doctor lists every
finished task with its `/cleanup` command. Doctor's test tooling only
recommends; it never writes your settings. v2.6 fixes the planner saving its
plan in an auto run, tried on a real run, and undoes v2.5's combined plan stop
and hand-off to the pipeline agent.

</details>

---

## 11. New in v2.7: Otto, and failures that aren't yours don't block

| | |
|---|---|
| **Renamed to Otto** | The repo is now `SuperEjay/otto`. Old links redirect; installed files keep their names. |
| **Old failures don't block** | A test that also fails on the base branch, in a file the branch didn't change, is let through and listed in the MR ([ADR 0008](adr/0008-the-ship-gate-allows-test-failures-that-already-happen-on-the-base-branch.md)). |
| **You can waive a failure** | When Otto can't compare, you run `waive-failure.sh` with a reason. It counts for that commit only, and agents can't run it. |
| **Smarter setup** | Install fills in a new `.agent.env` from detection ([ADR 0007](adr/0007-install-seeds-a-new-agent-env-from-detection.md)), doctor finds your base branch, and `/start-task` names the files that make the tree dirty. |

<details><summary>Notes</summary>

A test that was already failing before the task started used to block shipping,
and the agents looped on a failure the ticket couldn't fix. Now, when only test
checks fail in a full run, Otto runs them again on the base branch in a
temporary worktree. A new failure, or one in a test file the branch changed,
still blocks, and lint and types are never compared. The base-branch comparison
and the waiver haven't been tried on a real project yet; a Laravel project is
the first real check.

</details>

---

## 12. How it's built: test-first, decided in the open

| 2,896 | 11 | 18 |
|---|---|---|
| automated checks across 26 test scripts, all passing on main | architecture decision records: the [auto run](adr/0001-auto-run-through-an-orchestrator-and-subagents.md), [making it the main path](adr/0002-v2-auto-run-is-the-main-path.md), [MR review](adr/0003-mr-review-a-second-route.md), [adopting a branch or MR](adr/0004-a-task-can-adopt-an-existing-branch-or-mr.md), [live checks never feed the ship gate](adr/0005-a-live-browser-check-never-feeds-the-ship-gate.md), [install seeds `.agent.env` from detection](adr/0007-install-seeds-a-new-agent-env-from-detection.md), [base-branch failures don't block shipping](adr/0008-the-ship-gate-allows-test-failures-that-already-happen-on-the-base-branch.md), [Otto keeps a copy of your personal rules](adr/0009-otto-keeps-a-copy-of-your-personal-rules-and-overwrites-it.md), [requirements before the branch](adr/0010-requirements-before-the-branch-and-branch-only-tasks.md), [evidence approved by your reply](adr/0011-evidence-is-approved-by-the-users-reply-at-the-pre-ship-stop.md), and [stages follow the model picker](adr/0012-stages-follow-the-model-picker-unless-the-team-overrides-them.md) (proposed) | releases so far, from v1.0.0 to v2.10.0, each tagged on GitHub |

Every change lands on its own branch, test first, with each new test proven to
fail before the fix.

---

## 13. Where it stands: v2.10.1 is out; v3 moves to the Copilot harness

| Status | What |
|---|---|
| ✅ **Done** | v2.1.0 to v2.10.1 released: MR review, adopting your own work, applied suggestions, UI work without Playwright, gap checks, and cleanup of finished tasks. v2.6.0 fixes the planner saving its plan in an auto run (tried on a real run) and goes back to the v2.4.0 stops. v2.6.1 assigns the MR to you. v2.7.0 renames it to Otto, lets tests that already fail on the base branch through (or ones you waive), and fills in `.agent.env` on install. v2.7.1 makes a Laravel base-branch run and MR review load their own app code, not your checkout's. v2.8.0 refuses pushes and posts that carry workflow words or environment details (the leak gate), copies your personal rules into each project, has the agents read your project's coding standards, and makes tests own their data. v2.9.0 starts a task from only its ClickUp id or URL with requirements first, shows you the code at the pre-ship stop and takes your evidence approval as a reply, writes one plain ClickUp comment, moves the ClickUp status forward on start, ship and cleanup, and adds `/tasks`. v2.10.0 drops the pinned models, so each stage follows your model picker unless `.agent.env` holds it to one. `/review-mr` has been tried on a real GitLab MR, and it works. Pinned models are confirmed on a paid plan (#67). |
| 🔶 **In progress** | First real runs: the unpinned stages and model overrides (#151), a v2.9.0 task from its URL through the pre-ship reply and `/cleanup`, the leak gate and personal rules on a real task, base-branch failures and the waiver on a Laravel project, a task in a project without Playwright, and gap-checker in VS Code. |
| ➡️ **Next** | `/cleanup` on real tasks, and the v3 spike (#151): VS Code is removing the Local harness the auto run uses in February 2027, so v3 moves to the Copilot harness, aiming for mid-January 2027. |

---

## 14. What I'd like from the team: help prove it on real work

1. **An MR to review.** `/review-mr` works on real GitLab: point it at your open MRs and tell me what it missed.
2. **A small task.** Run one ticket through the delivery route, ideally in a project where a test already fails on main, or one without Playwright, try the gap-checker agent at the pre-ship stop, run `/cleanup` once its MR is merged, and note where it stopped.
3. **Your feedback.** Which stops are worth keeping, and which can go.

Questions?
