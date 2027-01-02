# ClickUp → GitLab agent pipeline (GitHub Copilot custom agents)

```
Auto run: the pipeline agent runs each stage as a subagent, in the order
scripts/agent/next-stage.sh decides, and stops at ⏸. Manual mode: pick each agent
from its "Next:" line.

              /start-task <id> [<slug> | --branch <branch> | --mr <iid>]
                    │       (--branch-only [name]: push a starting branch, then stop)
                    │
                    ▼
              requirements ······················ ⏸ requirements: answer it, or approve
                    │                               (only the id: approve its route too)
                    ▼
              start-task.sh applies the route (only the id: no branch until here)
                    │
                    ▼
              planner ··························· ⏸ plan: a Stop flag, or over 6 slices
                    │
                    ▼
  ┌──────┬───► implementer (one slice per run)
  │      │          │
  │ fail │          ▼
  │      └──── verifier ── records verified-head
  │                 │ PASS
  │ quick fix       ▼
  └─────────── reviewer ························· ⏸ review: an unclear finding, or a fix
                    │ └─► tech-debt.md (local)       sent back to requirements or planner
                    ▼ settled
              evidence
                    │
                    ▼
              shipper: writes mr.md ············· ⏸ pre-ship: YOU review changes.md and
                    │                               evidence.md, reply approve
                    ▼
              shipper: ship gate, push, MR, approved evidence to ClickUp
                    │
                    ▼
              ■ end: MR open. After Duo reviews it: /fetch-review <id>
                    │
                    ▼
  ┌──────────► review-responder: triage, commit fixes
  │                 │
  │                 ▼
  │           verifier: re-verify
  │                 │
  │                 ▼
  │           review-responder: push, reply ····· ⏸ duo: ASK threads, or fixes to push
  │                 │
  │                 ▼
  └─────────── ■ end: round answered. After the next Duo review: /fetch-review <id>

/sync <id> (ADR 0013): merges origin/<BASE_BRANCH> into the task's branch.
  Before the MR: the run goes back to the verifier, and on from there.
  MR open:  verifier: re-verify ─► shipper: push ·· ⏸ sync: commits not on the MR yet ─► ■ end

MR review (ADR 0003): a read-only review of an existing MR, in a review worktree.

              /review-mr <iid> [clickup-id]
                    │
                    ▼
              requirements: the spec ············ ⏸ spec: no ClickUp task found
                    │
                    ▼  ·································· ⏸ focus: more than MR_REVIEW_MAX_FILES files
              verifier: checks (failures are findings)
                    │
                    ▼
              reviewer ·························· ⏸ findings: post, debt or skip each one
                    │
                    ▼
              reviewer: posts the ones marked post, each confirmed by you
                    │
                    ▼
              ■ end. After the author pushes: /review-mr <iid>

⏸ An auto run waits for your reply here; in manual mode, you decide as you go. Any stage can
  also stop: stalled (it changed nothing), fix-limit (MAX_AUTO_FIX_ROUNDS used).
```

**Only verified code is pushed.** When `run-checks.sh <id> all` passes on a
tree with no uncommitted changes, it records that commit in
`.work/<id>/verified-head`. `create-mr.sh` and `push-branch.sh` refuse to push
any other commit, so a commit added after verification can't slip out. A new
MR also needs the evidence approved at that same commit. All three rules (right
branch, verified commit, evidence approved at it) are the **ship gate**, in one
file: `scripts/agent/ship-gate.sh`. The one push outside it is a branch-only
task's new branch (see below), which is refused unless its tip is exactly
`origin/<BASE_BRANCH>`, so it publishes no commit of its own.

**Tests that already fail on the base branch** don't block the task (ADR 0008).
When only `unit`, `integration` or `e2e` fail in a full run, `run-checks.sh`
runs those checks again on the merge-base with `origin/<BASE_BRANCH>`, in a
temporary worktree in `.git/pipeline-baselines/<id>` (removed afterwards). It
reuses your `node_modules/` and `vendor/` there when the lockfiles match
(`INSTALL_CMD` otherwise; see "Dependencies" under MR review) and copies your
untracked `.env` and `.env.testing`.
Then it compares failing test names (Jest, Vitest, PHPUnit and Pest output):

- A test that fails on both, in a file this branch didn't change, is a
  **pre-existing failure**. When every failure is one, the run still prints
  `VERIFIED <sha> (N pre-existing failures, see verification.md)`. The
  verifier lists each one under `## Gaps` as `- pre-existing: …`, so you see
  them at the pre-ship stop, and the MR description lists them too.
- A new failure, or one in a test file this branch changed, blocks as before.
- When it can't compare (no test names in the output, no `origin/<BASE_BRANCH>`,
  the install or the base run fails), or a failure's file isn't in the output,
  it blocks, and the message prints the exact waiver command to run.

**Waiving a failure.** When you know a failure isn't this branch's doing but
Otto can't prove it, waive it yourself, in your own terminal (agents are
denied):

```bash
scripts/agent/waive-failure.sh <task-id> <check-or-test> "<reason>"
```

`<check-or-test>` is `unit`, `integration` or `e2e` for every failure in that
check (the only choice when no test names could be read), or one test's label
exactly as `run-checks.sh` printed it after `<check>: `, such as
`"tests/Feature/MailTest.php > it sends"`. `lint` and `types` can't be waived.
A reason is required. The waiver is for the current commit only: any new
commit cancels it. Then run `run-checks.sh <id> all` again: each waived test
prints `WAIVED … (<reason>)`, the base branch isn't run when everything is
waived, and the run prints `VERIFIED <sha> (N waived, see verification.md)`.
The verifier lists each one as `- waived: …` under `## Gaps`, and the MR's
"Pre-existing failures" section lists it with your reason. Waivers are kept in
`.work/<id>/waivers`.

`lint` and `types` are never compared, and an MR review never runs this. The
logs are `.work/<id>/logs/baseline.log` and `logs/baseline-<check>.log`.

Each stage writes one file into `.work/<task-id>/`, and the next stage reads it.
**Moving between stages:** in an auto run, the **pipeline** agent does it for
you (see "Daily use: auto run"). In manual mode, the fallback, every agent ends
its reply with a **Next:** line naming the agent to pick and what to say, e.g.
*"Next: pick the **planner** agent and say 'Plan 86c1abcde'"* (see "Manual mode
(fallback)").

## What's in here

| Path | What it is |
|---|---|
| `.github/agents/*.agent.md` | The eight stage agents (requirements, planner, implementer, verifier, reviewer, evidence, shipper, review-responder) and `pipeline`, the orchestrator of an auto run |
| `.github/skills/start-task/SKILL.md` | `/start-task <id> <slug>` (or `--mr <iid>` / `--branch <branch>` to adopt your own work, only `<id>` to pick the route after requirements, or `--branch-only [name]` for a starting branch and nothing more): branch, work folder, ClickUp fetch, then on to requirements, or starts the auto run when **pipeline** is picked |
| `.github/skills/fetch-review/SKILL.md` | `/fetch-review <id> [--force]`: pull Duo's open threads, then on to review-responder, or resumes the auto run when **pipeline** is picked |
| `.github/skills/review-mr/SKILL.md` | `/review-mr <iid> [clickup-id]`: check out an existing MR for a read-only review and start its auto run when **pipeline** is picked; `/review-mr <iid> --done` cleans up (see "MR review (a teammate's MR)") |
| `.github/skills/tasks/SKILL.md` | `/tasks`: one line per task in `.work/`, with its stage, branch, MR and what's waiting on you; read-only and offline (see "Tasks in progress" under "Daily use: auto run") |
| `.github/skills/sync/SKILL.md` | `/sync <id> [--abort]`: merge the base branch into the task's branch, finish that merge after you resolved its conflicts, or cancel it; then continues the auto run when **pipeline** is picked (see "Syncing with the base branch" under "Daily use: auto run") |
| `.github/skills/cleanup/SKILL.md` | `/cleanup <id>` or `/cleanup --finished`: once a task's MR is merged or closed, removes its branch (merged only), its `.work/` folder and, for an MR review, its worktree (see "Cleanup" under "Daily use: auto run") |
| `.github/hooks/pipeline-guard.json` | Hooks: a guard before every agent tool call, and a formatter after each edit |
| `.github/copilot-instructions.md` | Six short rules every agent follows (kept short on purpose: it's sent with every request) |
| `scripts/agent/` | Deterministic steps: branch/folder setup, ClickUp fetch/comment/status/attach, condensed test runner, review signals, evidence capture/approve/upload, MR create/update, Duo fetch, applying a thread's suggestion block (`apply-suggestion.sh`), thread reply/resolve, MR review setup and posting (`start-review.sh`, `set-review-spec.sh`, `post-review-thread.sh`), merging the base branch in (`sync-task.sh`), cleaning up finished tasks (`cleanup-task.sh`), `doctor.sh`, which checks your setup, `stacks.sh`, its test tooling per stack and the paths no test may read (`stacks.sh hints`), and `base-branch.sh`, which detects origin's default branch |
| `.agent.env.example` | Your test commands, Duo username, round limit, ClickUp workspace and status, and the MR review settings |

**No MCP needed.** ClickUp goes through its REST API (`scripts/agent/clickup.sh`)
and GitLab through `glab`. The agents only run scripts in the terminal, so an
admin policy that blocks MCP servers doesn't affect any of this.

## Setup (about 15 minutes)

1. **Install** (from your project's root): run the installer from the pipeline
   repo. It copies the files, makes the scripts executable, merges the rules into
   `.github/copilot-instructions.md`, adds `.work/`, `.agent.env`, `.auth/`,
   `*.bak` and `*.new` to `.gitignore`, and creates `.agent.env`. Update later with
   `install.sh --update`; remove with `install.sh --uninstall`. The rules and
   ignores sit between `BEGIN/END agent-pipeline` markers, and `--update`
   replaces everything between them: put your own lines outside the markers.
   When it changed `.gitignore`, it warns: commit that before your first
   `/start-task`, which refuses a tree with uncommitted changes.
2. **Commit the pipeline files** so your teammates get the same agents and hooks.
   Or, to keep the pipeline to yourself, install with `install.sh --local`: see
   "Keep the pipeline out of git" in the README.
3. **Don't edit pipeline files casually.** `--update` keeps files you changed
   and writes the new version next to each as `<file>.new`; until you merge it,
   you miss its improvements, and an auto run won't start with an old agent
   file. Put project-specific settings in `.agent.env` instead.
4. **Configure:** open `.agent.env` and check it. The installer created it from
   `.agent.env.example` with `BASE_BRANCH` and your stack's commands detected
   (below). A command it couldn't detect is empty under a `# not detected`
   comment that names the tool to install, if any: set it, or leave it empty to
   skip that check. It does this only when it creates the file: an existing
   `.agent.env` is never changed (ADR 0007).
   e2e defaults to Playwright only when `package.json` has `@playwright/test`;
   without it, e2e is skipped (`SKIP` in `run-checks.sh`) and the verifier lists
   it under Gaps, so nothing blocks the push (ADR 0005). Set `E2E_CMD` to use
   another runner, or `E2E_CMD=` to always skip it.
   - **Which base branch:** `doctor.sh` (and the installer's output) prints
     `BASE_BRANCH="<branch>"`, origin's default branch: `origin/HEAD` if your
     clone has it, else `git ls-remote --symref origin HEAD`, else `main` (no
     origin, or offline). A new `.agent.env` gets it from the installer; in an
     existing one, paste it, or set another branch if your MRs target one
     (`develop`, say). Doctor warns (WARN, not FAIL) when the `BASE_BRANCH` you
     set isn't on origin, and names origin's default branch when that differs.
   - **Which commands:** `doctor.sh` (step 8, and the end of the installer's
     output) prints a "test tooling" section for your project's stack: an
     `.agent.env` line per check (evidence's `EVIDENCE_START_CMD` and
     `EVIDENCE_BASE_URL` included), and the tool to install where one is
     missing. It reads `package.json` scripts and `composer.json`, so it works
     on a fresh clone without `node_modules/` or `vendor/`.
     - **Node** (`package.json`): the package manager comes from the lockfile
       (pnpm, yarn, bun, else npm). It runs your `lint`, `typecheck` (or
       `type-check`, else `npx tsc --noEmit` with a `tsconfig.json`),
       `test:unit` (else `test`) and `test:integration` scripts, and starts
       evidence with `dev` (else `start`) on port 5173 with Vite, else 3000.
       A check with no script gets no line.
     - **Laravel** (`composer.json` and `artisan`): Pest, else PHPUnit, for
       unit and integration (Pest recommended), with `--testsuite=Unit` or
       `Feature` only when `phpunit.xml` defines that suite (no Unit suite:
       unit runs everything; no Feature suite: no integration line). Pint for
       lint, Larastan for types, and the Pest browser plugin for e2e, with
       Playwright as the alternative. Evidence runs `php artisan serve` on
       `http://127.0.0.1:8000`, after `npm run build` when there's a `build`
       script.

     The installer writes these lines into a new `.agent.env`, never a
     recommended tool's command (that check is left empty), and never
     `E2E_CMD`. Doctor itself never writes `.agent.env` or installs anything. A
     check whose `.agent.env` line differs from `.agent.env.example` shows your
     command instead. Another stack gets "set the commands in `.agent.env` by
     hand", and its new `.agent.env` has those commands empty.
   - A Pest browser-test `E2E_CMD` is yours to set: only Playwright is found by
     itself, because Pest has no documented way to run only its browser tests.
     Without Playwright specs, evidence falls back to text (ADR 0005).
   - The stacks are one table in `scripts/agent/stacks.sh`; adding a stack is a
     row per check, described at the top of that file.
   - **Your personal rules (optional, ADR 0009):** keep your own agent rules
     (MR and ClickUp formats, workarounds, preferences) in one master file
     outside the project, and set `OTTO_PERSONAL_RULES` to its path, in your
     shell profile or `.agent.env`. A synced folder works:
     `OTTO_PERSONAL_RULES="/mnt/c/Users/<you>/OneDrive/otto/AGENTS.md"`.
     Without it, Otto uses `~/.config/otto/AGENTS.md` if that exists. The
     installer, `--update`, `/start-task` and `/review-mr` copy it to
     `.github/instructions/personal.instructions.md` (applied to every chat),
     which is always in `.git/info/exclude`, never committed, and overwritten
     each time: edit the master, not the copy. Your rules override the
     pipeline's, except the guard hook and the approval gates. When the master
     is set but missing (OneDrive offline, a typo), Otto warns with the path
     and keeps the last copy. `--uninstall` removes the copy, never the master.
     `doctor.sh` shows which master is in use, and warns when an old
     git-excluded `AGENTS.md` is still at the project's root: move anything
     project-specific out of it, then delete it yourself.
5. **Install and log in to the CLIs:** `glab auth login` (point it at your GitLab
   host if it's self-managed), `jq` and `curl`. Optional: `pdftotext` (poppler)
   and `pandoc`, so PDF and Word attachments are also saved as text the agents
   can read.
6. **Connect ClickUp with a personal API token:**
   - In ClickUp: avatar → **Settings → Apps → API Token → Generate**. You get a
     token starting with `pk_`. It has the same access as your account.
   - Add it to your shell profile (`~/.zshrc` or `~/.bashrc`), **not** to the repo:
     `export CLICKUP_API_TOKEN="pk_..."`, then restart VS Code so its terminal
     picks it up. The script only sends it in a request header and never prints it.
   - Set `CLICKUP_TEAM_ID` in `.agent.env`: the first number in any ClickUp URL.
   - Test it: `scripts/agent/start-task.sh <task-id> test && scripts/agent/clickup.sh fetch <task-id>`,
     then open `.work/<task-id>/clickup/task.md`.
   - **Statuses:** `/start-task` moves the task to `CLICKUP_START_STATUS`
     (default `"in progress"`) and assigns it to you; the shipper moves it to
     `CLICKUP_REVIEW_STATUS` once the MR is open; `/cleanup` moves it to
     `CLICKUP_DONE_STATUS` (empty by default) once the MR is merged. Use each status's exact name
     in your ClickUp space. Empty leaves that step alone. Every move is forward
     only: it reads the list's status order, and a task already at or past the
     status, or done or closed, is left alone, so a re-ship never moves a task
     back from QA. It only ever adds you as an
     assignee. It runs on every route, `--branch-only` and a bare id included,
     but never for an MR review. A wrong name, a failed call or a missing token
     only warns, listing the list's real statuses for a wrong name. The branch
     is made either way. An `.agent.env` from before this setting doesn't have
     it: `doctor.sh` names each unset status setting with the line to add.
   - Personal API tokens are a separate setting from Copilot's MCP policy, but
     check your company allows them. If not, paste the task into the chat:
     the requirements agent works from a paste too.
7. **Find Duo's username:** open any MR Duo has reviewed, check the author name
   on its comment, and put it in `DUO_USERNAMES`.
8. **Check the setup:** run `scripts/agent/doctor.sh`. It checks the tools,
   your `glab` login, that `CLICKUP_API_TOKEN` is exported (and in no file),
   settings `.agent.env` doesn't set, which personal rules master is in use,
   which project standards files the agents read,
   line endings, the hook guard, your VS Code version and its
   `git.addAICoAuthor` setting (see "No Co-authored-by trailers"), one line each, whether `BASE_BRANCH` is on origin, then
   prints origin's default branch and the test tooling for your stack (step
   4), and changes nothing. Fix every FAIL. Run it again
   whenever something acts up, or when a teammate sets up.
9. **Fully quit and reopen VS Code.** The agents appear in the Copilot Chat
   agent picker, and `/start-task`, `/fetch-review` and `/review-mr` appear when you type `/`.
   They're agent skills, not prompt files, because prompt files only load in
   the Local harness; Copilot harness sessions, including Agent Host, use
   skills. If they're missing, check that VS Code is
   open on the project's root folder.
10. **Evidence screenshots (Playwright, optional):** without Playwright, e2e is
   skipped, UI ACs tested only below e2e pass with a gap, and screenshot ACs
   become text evidence. You can still add your own screenshots: see
   [Evidence approval](#evidence-approval-you-before-shipping).
   - If the repo doesn't have it yet: `npm i -D @playwright/test && npx playwright install chromium`.
   - Set `EVIDENCE_BASE_URL` and `EVIDENCE_START_CMD` in `.agent.env`.
   - If pages need a login, save a **test account's** session once:
     `npx playwright codegen --save-storage=.auth/evidence.json <your app URL>`,
     log in, close the window, and set `EVIDENCE_STORAGE_STATE`. Re-run it when the
     session expires.

### Models
No agent file pins a model, so every stage follows your **model picker**:
Copilot Fusion or Auto choose for you, within the models your admins allow. A
new model needs no Otto release (ADR 0012).

To hold a group of stages to one model in an auto run, set it in `.agent.env`,
with the name your picker shows. Empty means follow the picker.

| Setting | Stages | When to set it |
|---|---|---|
| `MODEL_DEEP` | requirements, planner | Misreading the ticket or the design is the costliest mistake |
| `MODEL_BUILD` | implementer, evidence, review-responder | Most tokens are spent here |
| `MODEL_CHECK` | verifier, reviewer | Recommended: a different model family from the one writing the code grades more independently |
| `MODEL_CHEAP` | shipper | The work is mostly mechanical |

The orchestrator asks `scripts/agent/stage-model.sh` before each stage and names
that model on the subagent call. It has no setting of its own, nor does the
gap-checker, which you pick yourself: both follow the picker. So does every
stage you run in manual mode.

**Names aren't checked.** A script can't tell which models your plan has.
`doctor.sh` lists the overrides you set and says when `MODEL_CHECK` is empty;
check which model each stage ran on in the chat's subagent details.

**No fast or priority modes.** Never pick or set a "fast mode", "priority" or
other premium-speed variant of a model. Fast variants cost several times more
than the standard model for the same work.

## Daily use: auto run

The way to run a task: the **pipeline** agent (the **orchestrator**) runs the
stages for you. It comes back to you only at a **stop**, where a decision is
yours. The design is in ADR 0001, and ADR 0002 makes it the main path. When an
auto run can't be used, see "Manual mode (fallback)" below.

### Start

1. Pick **pipeline** in the agent picker, and the model or router (Fusion, Auto)
   you want in the model picker.
2. Run `/start-task 86c1abcde invoice-export`. Instead of the id, you can paste
   the task's URL, `'https://app.clickup.com/t/86c1abcde'` (or
   `.../t/<team-id>/DEV-123` for a custom id), in single quotes when it has a
   `?` or `&`: the id is taken out of it, and only the id is used for the work
   folder, the state and the branch (#208). Any other URL is refused. The skill sets up the task, then
   hands over to the orchestrator. If a script fails (uncommitted changes, a
   ClickUp error), you get its message and the run doesn't start. For
   uncommitted changes, the message lists each tracked file as staged or
   modified and gives the `git stash push` line that sets them aside. A changed
   `.gitignore` should be committed on its own, before you start tasks.
3. The orchestrator runs each stage agent as a subagent and prints one
   `▶ <agent>: <result>` line per stage. `scripts/agent/next-stage.sh` decides
   what runs next and where to stop, from the files in `.work/<id>/`.

Answer every stop in that same chat.

**Fixing work you started by hand** (ADR 0004): run `/start-task 86c1abcde --mr 142`
for your own open MR, or `--branch <branch>` for a branch with no MR yet. The
task runs the same route on that branch: the planner ticks what your commits
already cover, the reviewer and fix loop work on it, and the shipper updates
your MR, keeping your title and description, and assigns it to you if nobody
is assigned. A teammate's MR is refused: use
`/review-mr` for that.

**Not sure of the route yet** (ADR 0010): run `/start-task 86c1abcde` with only
the task id. The task gets a work folder and its ClickUp fetch, but no branch.
The requirements agent proposes one route in `requirements.md`'s `## Route`
section, with the reason: a new branch (`<slug>`), an existing branch
(`--branch <branch>`, for example one the task names, which wins over
`BRANCH_PREFIX`), your own open MR (`--mr <iid>`) or a starting branch only
(`--branch-only [name]`, see below). Approving the requirements
stop approves that route; to take another, reply with it. The orchestrator
then runs `start-task.sh` with the route, so every check (uncommitted changes,
a diverged branch, an MR that isn't yours, the base branch) runs at that point.
Until the branch exists, the task only fetches and analyses requirements: the
router won't go past the requirements stop, and the push, MR and ClickUp write
scripts refuse it.

**Only a starting branch** (#202, ADR 0010): some tasks only need a branch that
you or your teammates build on by hand. Run `/start-task 86c1abcde --branch-only`
(or approve that route at the requirements stop):

- **The name:** a name with a `/` is used as given (`--branch-only release/2.0`),
  a slug makes `<BRANCH_PREFIX>/<id>-<slug>` (`--branch-only export-csv`), and
  nothing makes `<BRANCH_PREFIX>/<id>`.
- It creates the branch from `origin/<BASE_BRANCH>`, switches to it and pushes
  it with `git push -u origin <branch>`, never forced. The guard asks before an
  agent runs it.
- It refuses the base branch itself, a branch that already exists (here or on
  origin) at another commit, and uncommitted changes. The push skips the ship
  gate, which is safe only because the branch's tip must equal
  `origin/<BASE_BRANCH>`.
- **Nothing else:** no ClickUp write, no requirements, plan or MR. The skill ends
  after the push, and in an auto run the router prints `end`.
- To hand the branch to the pipeline later: `/start-task 86c1abcde --branch
  <branch>`, which adopts it as usual.
- `/cleanup 86c1abcde` (and `/cleanup --finished`) treats it as finished at
  once: it removes `.work/<id>/` and keeps the branch.

### Stops and what to reply

At a stop you see a `⏸ DECISION NEEDED` block with the reason, the files to
read, the last stage's **Result:** line and what replying does. Reply with:

- **`approve`** (or `approved`, `yes`, `go`, `go ahead`, `ship it`, `lgtm`, with
  nothing else) moves the run on. If the stop can't be approved yet (say, the
  evidence isn't approved at HEAD), you're told why and the stop stays.
- **Anything else** goes to the stage the stop is about as feedback, and the
  stop comes back with its answer. "Yes, but …" is feedback too.
- **`retry`** or **`continue`** checks again after you changed a file by hand.

An approval holds only for what you saw. If the file a stop is about changes
afterwards, the stop comes back.

| Stop | When | What to do |
|---|---|---|
| `requirements` | Always, once requirements.md is written | Answer its open questions, or approve it |
| `plan` | A Stop flag in plan.md (requirement gaps, migration, feature flag, other team) or more than 6 slices | Review plan.md, then approve or say what to change |
| `review` | A finding without a clear decision (including a blocker recommended debt or skip), or a fix routed to requirements or re-plan | Decide those findings in code-review.md |
| `fix-limit` | `MAX_AUTO_FIX_ROUNDS` fix rounds used and the work still needs fixing | Approve for more rounds, or say how to go on |
| `stalled` | A stage ran and changed nothing | Read its **Result:** line in the block. Approve to run it once more, or say how to go on. When it's the planner updating plan.md for changed requirements, approving keeps the plan as it is |
| `pre-ship` | Before the push | Review the code in changes.md, then evidence.md, mr.md and auto-decisions.md (see "Reviewing the code at pre-ship"). Reply `approve` to approve all the evidence and push, or `approve without AC-2, AC-4` to leave those items out of the upload (ADR 0011). This approval is your push confirmation. Or reply with a change to the code, the MR text or the evidence (`retake AC-2: <note>`). |
| `duo` | After a Duo round: ASK threads, or fixes not yet pushed | Review review-triage.md, then approve the push or answer the ASK threads |
| `sync` | The MR is open and the branch has verified commits that aren't on it yet: a `/sync` merge, or commits you made by hand | Check the commits it lists, and the files that had conflicts. Approving is your push confirmation. Or say what to change: the implementer does it, and the stop comes back |
| `spec` | MR review: no ClickUp task found for the MR | Reply with a ClickUp task id or the acceptance criteria, or approve reviewing against the MR description alone (the report says the spec check was weak) |
| `focus` | MR review: the MR changes more than `MR_REVIEW_MAX_FILES` files (lockfiles and generated files don't count) | Reply with what to review, or approve to review the files with the most churn |
| `findings` | MR review: always, once the review is written | Mark each finding in code-review.md post, debt or skip, then approve. Each post asks for your confirmation |
| `plan`, `review`, `duo`, `verify`, `evidence`, `spec`, `focus` | The reason says a file is missing a line the router reads: plan.md's Stop flags, code-review.md after a review, review-triage.md's `Round:` or a Verdict other than `FIX`, `PUSH BACK` or `ASK`, verification.md's `Result:` or `Commit:`, evidence.md's `Commit:`, requirements.md's `Spec source:` in an MR review. Or, for `focus`, the MR's target branch can't be read: run `/review-mr <iid>` again | No approval passes it. Say what's wrong and the stage writes the file again, or fix the file yourself and reply `retry` |

### Reviewing the code at pre-ship

Each slice is committed as it's built, so VS Code's Source Control view shows
nothing to review. The `pre-ship` stop is where you review the code, along with
the evidence and the MR text: no extra stop, and none per slice.

- **`.work/<id>/changes.md`**: written by `next-stage.sh` each time it shows
  the stop, so it always matches HEAD. It lists every commit on the branch
  (short sha and subject), the per-file stat against `origin/<BASE_BRANCH>`, and
  each file's diff in a `diff` block. Open its Markdown preview to read it like
  an MR. It's local only, never posted, and not part of what the stop's
  approval is tied to (HEAD already is).
- **In VS Code's own diff view**: open Source Control, then its Graph, right-click
  the branch's latest commit and pick **Compare with Merge Base**. Every changed
  file opens in one multi-file diff. VS Code has no command line for it.
- **To change the code**, reply with what to change ("rename total to
  grandTotal"). The orchestrator adds your words to code-review.md as a finding
  from you (`User request`, Decision `fix`, Route `quick`, Status `open`, with
  `add-user-finding.sh`). The implementer fixes it, then verify, review and
  evidence run again (HEAD moved), and the stop comes back with a fresh
  changes.md. It counts as a fix round.
- **To change the MR text**, reply about mr.md: the shipper rewrites it.
- **To change the ClickUp comment**, reply about clickup-comment.md: the
  shipper rewrites it too (see "The ClickUp comment").
- **To change the evidence**, reply about it ("retake AC-2: show the empty
  state"): the evidence agent does it, and the stop comes back.

When the orchestrator can't tell which of the three a reply is, it asks you.

**Approving** is one reply (ADR 0011): `approve` approves every evidence item
and confirms the push; `approve without AC-2, AC-4` approves the rest, and the
items left out aren't uploaded. The orchestrator runs `next-stage.sh <id>
approve [--without AC-2,AC-4]`, which records the evidence approval
(`evidence/APPROVED`) at HEAD and then the stop's approval. An id that isn't in
evidence.md is refused, and nothing is recorded. Anything that changes
afterwards (a commit, mr.md, clickup-comment.md, evidence.md, or an evidence
file) brings the stop back. VS Code still asks you to confirm the push itself.

The run ends when the MR is open, and again each time a Duo round is answered: run `/fetch-review <id>` after Duo's next review. It doesn't end while the branch has commits that aren't on the MR: those go through verify and the `sync` stop first. An MR review ends once its findings are posted.

### What the stages do in an auto run

Each stage agent knows it's in an auto run because the orchestrator's prompt
starts with `AUTO RUN`. Run by hand, the agents work as before. In an auto run:

- **No stage asks you anything.** Questions and decisions go into the stage's
  files in `.work/<id>/`, and the stop shows them to you.
- **A stage that can't finish** returns `**Result:** blocked: <why>`, and the
  run stops (`stalled`).
- **Requirements** leaves open questions in requirements.md for the
  `requirements` stop.
- **The planner** writes blocking questions as Requirement gaps under
  `## Stop flags`, instead of stopping.
- **The reviewer** sets each finding's decision to its recommendation and logs
  each one in `auto-decisions.md`. It leaves unclear findings for you.
- **The implementer** marks a quick fix that turned out bigger than its
  estimate as `re-plan`, so the `review` stop shows it to you.
- **The shipper** runs twice: once to write mr.md, and once to ship after you
  approve `pre-ship`. It also does the push after a `sync` stop. The MR it opens is assigned to you (the `glab` user). An
  existing MR with no assignee gets you too; someone already assigned is kept.
  If assigning fails, the ship still goes ahead with a warning.
- **The review-responder** triages Duo's threads and commits the fixes without
  waiting for an OK. ASK threads wait for the `duo` stop.
- **In an MR review,** the requirements agent, the verifier and the reviewer
  each follow their "In an MR review" section instead: see "MR review (a
  teammate's MR)".

### Files to check

- **`.work/<id>/status.md`:** where the run stands: `Stage:`, `Pending stop:`,
  `Fix round: <n>/<max>`, and an `Approved <stop>:` line per approval. Only
  `next-stage.sh` writes it. Agents may read it, and the guard denies them any
  change to it, so an agent can't approve a stop.
- **`.work/<id>/run.log`:** the **run log**: one line for each decision
  `next-stage.sh` prints and each stop you approve, oldest first, for example
  `2026-11-19T10:02:11Z stop requirements round=0/2 head=4f2a91c`. Each line has
  the time (UTC), `run`, `stop`, `end` or `approve`, the agent or stop (`-` for
  an end), the fix round and the commit. Read it to see how a run got where it
  is. Only `next-stage.sh` writes it, and agents can't change it. It has no
  token or model counts: Copilot doesn't give them to scripts.
- **`.work/<id>/changes.md`:** the branch's commits and diffs, written at the
  `pre-ship` stop for you to review the code. See "Reviewing the code at
  pre-ship".
- **`.work/<id>/sync.md`:** each merge `/sync` started and the files that had
  conflicts in it, which the `sync` stop names. Only `sync-task.sh` writes it.
- **`.work/<id>/auto-decisions.md`:** each **auto-decision**: what the pipeline
  decided for you, when, why and under which rule. A plan that went on without
  a stop has an entry, and so does each review finding the reviewer decided.
  Read it before you approve `pre-ship`.

### Fix rounds

A fix round is one return to the implementer: a verifier FAIL, or quick review
fixes (then verify and a delta review, or a full one if you merged the base
branch in since the last review). After `MAX_AUTO_FIX_ROUNDS` rounds in a
row (default 2), the run stops at `fix-limit`. Approving it allows that many
more. Rounds start over when a review settles, a Duo round starts, the run ends
with everything on the MR, or you approve `fix-limit` or `review`. Approving `stalled` keeps the count. Set it in `.agent.env`:

```
MAX_AUTO_FIX_ROUNDS=2
```

### Resuming

- **After Duo has reviewed:** pick **pipeline** and run
  `/fetch-review 86c1abcde`. It fetches the threads, then continues the run.
- **After `MAX_REVIEW_ROUNDS` Duo rounds,** the fetch stops with a message. That
  isn't a stop: there's no decision block. Run `/fetch-review 86c1abcde --force`
  to go on.
- **In a new chat, or after a break:** pick **pipeline** and say
  `Continue 86c1abcde` (or `Run 86c1abcde`).
- **The MR is merged or closed:** `/fetch-review` says so and points you to
  `/cleanup`.

### Syncing with the base branch

When a task's branch falls behind, or its MR has conflicts, pick **pipeline**
and run `/sync <id>` with the task's branch checked out. It fetches
`origin/<BASE_BRANCH>` and merges it in. It never rebases, because the pipeline
never force-pushes (ADR 0013), and it never pushes.

- **Already up to date:** it says so and changes nothing.
- **No conflicts:** it commits the merge, says how many commits came in, and the
  run continues.
- **Conflicts:** it lists the files and leaves the merge in progress. Resolve
  them yourself (agents never do), stage each with `git add`, then run
  `/sync <id>` again to finish. It refuses while a file is unresolved, unstaged
  or still has conflict markers.
- **`/sync <id> --abort`** cancels the merge and puts the branch back. What you
  resolved is lost, so the guard asks you first.

While a merge is in progress, `next-stage.sh` refuses to run, and `/tasks` says
so for that task.

**What happens next** depends on the MR:

- **Before the MR:** the commit changed, so the run verifies and reviews again
  (only your branch's own changes), captures the evidence again and shows
  `pre-ship` again.
- **MR open:** the run verifies the merge. A failed check goes to the
  implementer. Then the `sync` stop lists the commits to push and the files
  that had conflicts, and once you approve, the shipper pushes them. Commits
  you made by hand after the MR opened take the same way, with no `/sync`. In
  the middle of a Duo round, the merge goes out with that round's fixes, at the
  `duo` stop.

As after any new commit, waivers and the evidence approval no longer count.

It refuses, and changes nothing, with uncommitted changes to tracked files, on
another branch, when a merge it didn't start is in progress, when the branch is
behind or has diverged from its own `origin/<branch>`, when the MR is merged or
closed (or `glab` can't tell), and for an MR review, a branch-only task or a
task with no branch yet.

### Tasks in progress

With several tasks in flight, or after a break, run `/tasks` (any agent). It
prints one line per task in `.work/`:

```text
86c1abcde · ship · feature/86c1abcde-invoice-export · stopped at pre-ship · waiting on you: approve the evidence and the MR go-ahead
86c1fghij · duo · feature/86c1fghij-csv · MR !142 · run ended · waiting on you: Duo's review: /fetch-review 86c1fghij once Duo has commented, or /cleanup 86c1fghij once the MR is merged
mr-150 (review) · findings · review worktree · MR !150 · stopped at findings · waiting on you: post, park or skip each finding
```

- **Stage, next step and what's waiting on you:** the router's, in its own
  words, from `scripts/agent/next-stage.sh <id> --peek`, which decides
  exactly as in an auto run but writes nothing (no `status.md`, `run.log`,
  `auto-decisions.md` or `changes.md`). Each task is judged at its own
  branch's tip, so a task you're not on reads right too.
- **Branch:** its name, `no branch yet` before its route is applied,
  `branch-only <name>`, or `review worktree` for an MR review.
- **Waiting on you:** each stop says it (a stop whose file needs fixing
  says so): the stop it's at (the requirements and route, the plan,
  the evidence and the MR go-ahead, the Duo round, the push after a sync, a review's spec, focus or
  findings), or once the run ended: Duo's next review, a re-review, the
  cleanup, and parked debt in `tech-debt.md` to copy before `/cleanup`.
- **Local only:** `.work/` and git, no ClickUp or GitLab call, so it's
  instant and works offline. It can't tell whether an MR is merged:
  `scripts/agent/doctor.sh` lists the finished tasks.

### Cleanup

A task leaves its branch and `.work/<id>/` behind. Once its MR is merged or
closed, run `/cleanup <id>` (any agent):

- **Merged:** deletes the local branch (even after a squash merge) and
  `.work/<id>/`. With `CLICKUP_DONE_STATUS` set (empty by default), it first
  moves the ClickUp task forward to that status, by the same rules as the
  start status: a task already there or past it, or done or closed, is left
  alone. A failed move only warns, and the cleanup goes on. A closed MR,
  `--force`, a branch-only task and an MR review never touch ClickUp.
- **Closed:** deletes `.work/<id>/` and keeps the branch, printing the
  `git branch -D` command for when you're sure.
- It never touches the remote. For a closed MR whose remote branch is still
  there, it says so.
- It refuses, and changes nothing, while the MR is open, when the task has no
  MR, when glab can't tell the MR's state, when you're on the task's branch or
  have uncommitted changes, and when `tech-debt.md` still has parked debt (it
  lists it: copy it somewhere, then add `--drop-debt`). A task you abandoned
  before it got an MR: `/cleanup <id> --force` (the branch is kept).
- `/cleanup --finished` cleans every finished task, skips what it can't clean
  yet, and ends with a summary.
- A branch-only task is finished at once: `/cleanup` removes `.work/<id>/` and
  keeps its branch, here and on origin, even while you're on it.
- `scripts/agent/doctor.sh` lists every finished task with its `/cleanup`
  command. It gets them from `scripts/agent/cleanup-task.sh --finished --list`,
  which changes nothing and prints `<task> <iid> <state>` for each task with an
  MR (`unknown` when glab can't read it), and `<task> - branch-only` for each
  branch-only task. With `CLICKUP_DONE_STATUS` set, a merged delivery task's
  line ends with `(moves to "<status>" on ClickUp)`, and doctor's line for it
  says `/cleanup` also moves its ClickUp task there; nothing moves. The guard asks before an agent runs a cleanup.

### No Co-authored-by trailers

Otto's commits are yours, so they carry no `Co-authored-by` trailer. VS Code
(1.117 and later) adds `Co-authored-by: Copilot` to agent commits unless its
`git.addAICoAuthor` setting is `"off"`. Agents commit only through
`scripts/agent/commit.sh <id> <message-file> -- <files>` (#210). It stages
exactly the files given, commits, and if the commit's message has any
`Co-authored-by:` line (any name, any case), it amends that commit at once
with the lines taken out, before anything records the commit. `/sync` does the
same for its merge commit. If a trailer
comes back after that, it stops with a message. Commits you make yourself
never go through it.

To keep the trailer out of every commit, add this to your VS Code **user**
`settings.json`. `doctor.sh` checks it (on Linux, macOS, and under WSL in your
Windows profile) and prints this line if it's missing:

```json
"git.addAICoAuthor": "off"
```

### Optional settings (alerts)

A stop waits for you, so you may want an alert. These are optional, and
nothing in the pipeline depends on them. The installer doesn't touch
`.vscode/settings.json`. Add these yourself if you want them:

```json
{
  "chat.notifyWindowOnConfirmation": "always",
  "accessibility.signals.chatUserActionRequired": { "sound": "on" }
}
```

**Unverified:** the spike didn't confirm whether these fire in Agent Host. A
stop ends the orchestrator's turn; it isn't a confirm prompt, so these may
alert you only for the guard's confirm prompts, not at a stop.

## MR review (a teammate's MR)

The pipeline's second route (ADR 0003): a **read-only review of an MR that
already exists**, usually one a teammate wrote by hand or with another tool. It
reviews the MR against its spec and reports bugs, technical debt and
improvements. It posts only the findings you pick, and it never changes the
MR's code.

### Start

Pick **pipeline** and run `/review-mr <iid> [clickup-id]`. `<iid>` is the MR's
number in its project: the `142` in `!142`. Add the ClickUp task id when the MR
doesn't name its task. Open and draft MRs are fine, including MRs from a fork.
Merged and closed ones are refused.

`/review-mr` checks the MR's head out into a **review worktree** at
`.git/pipeline-reviews/mr-<iid>`. That's a separate checkout, so your branch and
uncommitted work are never touched, and a dirty tree doesn't block it. It sits
in the git folder, where your test runner and linter don't see it. Your
untracked `.env` and `.env.testing` are copied into it (again on each run, so an
edit is picked up), unless the MR tracks its own. Its work folder is
`.work/mr-<iid>/`.

Dependencies: when the MR's lockfiles match yours, the worktree's
`node_modules` is a link to your checkout's. Its `vendor` is a folder of its own:
the package folders in it are links to yours, and Composer's files
(`vendor/composer/`, `vendor/bin/`, `vendor/autoload.php`) are copies, so the
app's classes load from the worktree, not from your checkout. When the MR changes a lockfile,
`INSTALL_CMD` (default `npm ci`) installs them fresh in the worktree, once per
lockfile version.

An MR review can run while a delivery task is in progress, in a second chat.
They share nothing but the repository.

### The stages and stops

`next-stage.sh mr-<iid>` runs these, in this order:

1. **Spec** (requirements agent): it looks for the ClickUp task in this order:
   the id you passed, then the MR's branch, title and description, then its
   commit messages (`CU-<id>` or `#<id>`). It never guesses. When it finds
   nothing, the run stops at **`spec`**. Reply with a ClickUp id or the
   acceptance criteria, or approve reviewing against the MR description alone.
   In that case the report says the spec check was weak. Gaps in the spec
   become `spec-gap` findings, not questions.
2. **`focus`** stop, only when the MR changes more than `MR_REVIEW_MAX_FILES`
   files (default 40). Files matching `MR_REVIEW_SKIP_PATTERN`, lockfiles and
   generated files by default, don't count, here or in the review signals'
   churn table. Reply with what to review, or approve to review the files
   with the most churn.
3. **Checks** (verifier): your lint, type check and tests on the MR's head, in
   the worktree. A failure doesn't stop the review: it becomes a blocker or
   major finding.
4. **Review** (reviewer): the MR's open threads first, from people and Duo, so
   it doesn't repeat what's already raised. Then the diff against the spec,
   with the same checklist as delivery.
5. **`findings`** stop, always. In `.work/mr-<iid>/code-review.md`, each
   finding is marked **post**, **debt** (kept in `tech-debt.md`, on your
   machine only) or **skip**, from the reviewer's recommendation. Change any of
   them by replying, then approve.
6. **Post** (reviewer): each finding marked post becomes its own thread on the
   MR, through `scripts/agent/post-review-thread.sh`, and **you confirm every
   post**. A thread sits on the diff line when the finding's line is in the
   diff, and is general otherwise. It starts with `**<severity> · <category>**`
   and is posted under your GitLab account. The finding's CR-n id stays in
   `code-review.md`, with the thread's id. There's no summary comment.

The run then ends with the counts: posted, parked as debt, skipped.

### Re-review

After the author pushes, run `/review-mr <iid>` again. The worktree moves to
the new head. With no new commits, the run ends at once. Otherwise:
- **Only what's new is reviewed:** the commits since the last review. The focus
  stop counts only the files they change. When the author merged the target
  branch in since then, or force-pushed, the whole MR is reviewed again
  instead, without what the merge brought in.
- **Each posted finding is checked** and marked verified or still open. New
  findings get new CR numbers, and decisions already made aren't reopened.
- **Replies:** after the findings stop and any new posts, the reviewer replies
  on each verified finding's thread, and you confirm each reply.

It never resolves a thread: that stays with the author and the team.

### Read-only, enforced

The guard denies any change to the review worktree, any commit or push there,
and any ClickUp write for an `mr-<iid>` task. It denies ClickUp writes only for an `mr-<iid>` task id: the guard
keeps no record of which run is going on, so `clickup.sh comment <the ClickUp id>`
still only asks you to confirm, as it does in delivery. Decline it in an MR
review. (`clickup.sh` itself refuses every write for an `mr-<iid>` task.) The only things that leave your
machine are the findings and replies you confirmed. See "Hooks (enforced
rules)".

### Cleanup

The worktree is kept for re-reviews. When the MR is merged or closed, run
`/review-mr <iid> --done` (or `/cleanup mr-<iid>`, the same thing). It removes
the worktree and `.work/mr-<iid>/`; parked debt in its tech-debt.md is listed
first, as for any task. To drop a review of an MR that's still open, run
`/cleanup mr-<iid> --force`. `scripts/agent/doctor.sh` lists MR reviews whose MR
is merged or closed, with the `/cleanup` command for each.

### Settings

In `.agent.env`:

```
INSTALL_CMD="npm ci"          # installs dependencies when the MR changes a lockfile; empty = never
MR_REVIEW_MAX_FILES=40        # more changed files than this: the focus stop
MR_REVIEW_SKIP_PATTERN='…'    # files that don't count (extended regex; see .agent.env.example)
```

**On Copilot Free,** large MRs cost the most tokens: the focus stop caps them,
and a re-review looks only at new commits.

## Manual mode (fallback)

Use manual mode when an auto run can't be used: say a VS Code update breaks
subagents, or you want to drive one stage closely. You pick
each stage agent yourself and follow the **Next:** line at the end of its
reply. The usual path:

| Step | Pick agent / run | Say |
|---|---|---|
| 1 | `/start-task 86c1abcde invoice-export` | (sets up, then tells you to pick requirements) |
| 2 | **requirements** | `Analyse 86c1abcde`. Answer its questions, then say "approved". Started with only the id (`/start-task 86c1abcde`)? Its **Next:** line gives the `/start-task` command that applies the route it proposed. |
| 3 | **planner** | `Plan 86c1abcde`, then review `plan.md` |
| 4 | **implementer** | `Build 86c1abcde`, then `Next slice` until all slices are done |
| 5 | **verifier** | `Verify 86c1abcde`. FAIL goes back to the implementer. |
| 6 | **reviewer** | `Review 86c1abcde`. Decide per finding; fixes loop back (see "Code review and tech debt"). |
| 7 | **evidence** | `Capture evidence for 86c1abcde`, then review and run `approve-evidence.sh` (`--without AC-2,...` to leave items out) |
| 8 | **shipper** | `Ship 86c1abcde`. Confirm the push when VS Code asks. |
| 9 | `/fetch-review 86c1abcde` | When Duo has reviewed: hands over to review-responder |
| 10 | **review-responder** | `Triage 86c1abcde`, then approve the table. It commits the fixes without pushing. |
| 11 | **verifier**, then **review-responder** | `Re-verify 86c1abcde`, then `Push and reply 86c1abcde`. Confirm the push. |

To merge the base branch in, run `/sync 86c1abcde`, then pick the **verifier**
(`Re-verify 86c1abcde`). Once it passes: with the MR open, the **shipper**
(`Push 86c1abcde`); before the MR, go on from step 6.

After `MAX_REVIEW_ROUNDS` Duo rounds, the fetch script stops and leaves the
rest to you. Fetching the same set of threads again doesn't count as a new round. Picking a later agent too early is safe: each one checks that the
earlier stages are done, and tells you what's missing.

**Start a new chat for each stage** when you pick the next agent. The files
carry the context, so each agent starts small instead of dragging the whole
history along.

## Commits, names and posts (the general rules)

`pipeline-instructions.md` (in your `copilot-instructions.md` block, or with
`--local` in `.github/instructions/agent-pipeline.instructions.md`) holds the
rules every agent follows. The ones you'll notice:

- **Workflow words stay in `.work/`.** AC and CR ids, slice and round numbers,
  local file names (`plan.md`, `.work/`, `AGENTS.md`) and stage names never
  appear in code, tests, commits, branch names, the MR or ClickUp. The
  ClickUp task id is fine. AC ids are still used in the local files: plan,
  verification and the evidence manifest.
- **Commits** use Conventional Commits and describe only the change:
  `fix(export): keep the header row for an empty list [<task-id>]`. A fix from
  review is a plain `fix(<scope>)`, not `fix(review)`. Tests are named by
  behaviour.
- **Evidence files** are named by what they show (`export-button.png`), since
  the file name is what's uploaded to ClickUp. The MR lists what's covered by
  behaviour, not by AC id.
- **Never commit agent-generated files**, and stage by explicit path.
- **Prove it's needed before building** validation, fallbacks or helpers: check
  what the source really sends, start simple, and name the input each guard is for.
- **Tests own their data.** A test asserts only on data it creates itself
  (factories, fixtures, entries or blueprints made in the test, fakes). It never
  reads data that people or other systems change: a database seeded from
  production, `.env`-driven config, live APIs, translations editors maintain.
  Such a test passes today and breaks when someone edits the data. The planner
  gives each test a `Data:` source in plan.md, the implementer follows it, and
  the reviewer (and `/review-mr`) reports a test that reads data it didn't
  create. `bash scripts/agent/stacks.sh hints` names the paths to watch, and
  doctor prints them: on a Statamic project (`statamic/cms` in
  `composer.json`), `content/` and `resources/blueprints/`, which editors
  change through the control panel. No hook enforces this: a script can't tell
  a test that created its entry from one that didn't.
- **Your project's standards win.** The planner, implementer and reviewer read
  the project's own standards files when they exist: `CODING_STANDARDS.md`,
  `CONTRIBUTING.md` and `docs/standards/*.md`. The planner plans to them, the
  implementer writes code to them, and the reviewer (and `/review-mr`, from the
  review worktree) reports code that breaks one. Where a documented project
  standard conflicts with Otto's general defaults, the project standard wins;
  it never overrides the guard hook or the approval gates. Otto never creates
  or changes these files: they belong to your team. `doctor.sh` lists the ones
  it finds, or says there are none.
- **Docs move with behaviour.** When a change alters something a user or
  developer depends on (a route, a config key, an env var, a command, a public
  function's contract), the README, docblock or CHANGELOG entry that describes
  it is updated in the same branch. No docs nobody asked for, and no comments
  that repeat the code. The reviewer reports "behaviour changed, docs didn't"
  as a finding.
- **Posting:** the agent shows you the exact text first, with no customer data,
  secrets, local paths or raw logs.

### The leak gate (enforced)

Otto doesn't just ask the agents to keep workflow words and environment
details out: it refuses to push or post them (`scripts/agent/leak-lib.sh`).

- **Before a push** (`push-branch.sh`, and `create-mr.sh` through the ship
  gate): the branch's added lines and new file names (from where it left
  `origin/<BASE_BRANCH>`), its commit messages and its name are checked for
  **workflow words**: `AC-1`, `CR-1`, `S-1`, `D-1`, `.work/`, `plan.md`,
  `requirements.md`, `verification.md`, `code-review.md`, `tech-debt.md`,
  `evidence.md`, `mr.md`, `review.json`, `AGENTS.md`, `*.agent.md`, the stage
  names implementer, verifier, shipper, review-responder and gap-checker, and
  `fix(review)`. Removed lines aren't checked. Environment details are fine in
  code: config defaults and tests need them.
- **Before a post**: the MR title and description (`create-mr.sh`), thread
  replies (`reply-thread.sh`), review threads (`post-review-thread.sh`),
  ClickUp comments (`clickup.sh comment`, and the task's one comment, which
  `upload-evidence.sh` checks before it uploads anything) and every attached
  text file (`clickup.sh attach`) are checked for workflow words and **environment
  details**: `localhost:`, `127.0.0.1`, `/home/`, `/Users/`, `/tmp/` and
  `pk_` tokens. Replies are posted exactly as checked, with no prefix; a
  review thread gets only its `**<severity> · <category>**` header after the
  check. The evidence comment lists each item's
  caption, without its AC id.

A refusal lists each hit as `<where>  <pattern>  <line>` (a file and line, a
commit, the branch name, or the line of the text) and sends nothing. The agent
rewords it and tries again. Add your own patterns with `LEAK_WORKFLOW_PATTERNS`
and `LEAK_ENV_PATTERNS` in `.agent.env`, one per line; the built-ins always
apply. Planner, reviewer, pipeline and evidence aren't on the list, since
they're everyday words in product code: add them if your project never uses
them.

**Letting one through.** When a hit is meant to be there (a product word that
looks like an id, an example URL the MR has to show), waive it yourself, in
your own terminal (agents are denied). The refusal prints the command:

```bash
scripts/agent/waive-leak.sh <task-id> '<pattern>' "<reason>"
```

It lets that pattern through for the task's pushes and posts at the current
commit only: any new commit cancels it. It's kept with the failure waivers in
`.work/<id>/waivers`.

## Hooks (enforced rules)

`.github/hooks/pipeline-guard.json` runs `scripts/agent/hooks/pre-tool-guard.sh`
before **every** agent tool call. It turns the pipeline's rules from
instructions into enforcement:

| Decision | What |
|---|---|
| **Ask you** | Anything that publishes: `create-mr.sh`, `push-branch.sh`, `upload-evidence.sh`, `start-task.sh … --branch-only`, and `clickup.sh comment / status / attach / done`. In an MR review: each `post-review-thread.sh` (a finding posted on the MR) and each `reply-thread.sh mr-<iid>` reply. Cleaning up (`cleanup-task.sh`, `start-review.sh <iid> --done`), which deletes a task's branch, work folder or review worktree. Cancelling a merge (`sync-task.sh <id> --abort`), which throws away the conflicts you resolved. VS Code shows a confirm prompt, which is your final go-ahead. |
| **Deny** | Running `approve-evidence.sh`, `waive-failure.sh` or `waive-leak.sh`, or touching `evidence/APPROVED`, `evidence/UPLOADED`, `verified-head` or `.work/<id>/waivers` |
| **Deny** | Running `next-stage.sh` from a subagent, however it's spelled (quoted, through a variable or a glob, piped into a shell). Only the orchestrator runs the auto run's router, so a stage agent can't approve a stop itself. Reading it with `cat`, `grep` or `git diff` is fine. |
| **Deny** | Changing `.work/<id>/state.env` (the task state), `.work/<id>/status.md` (the auto run's record, including stop approvals) `.work/<id>/run.log` (the run log) or `.work/<id>/sync.md` (its syncs) through edit tools or the shell. Agents may read them; only the scripts write them. |
| **Deny** | Sourcing the pipeline's scripts (`source scripts/agent/config.sh`, `. scripts/agent/ship-gate.sh`…). Their functions would record a verified commit, approve evidence or change the task state without the scripts' checks. Agents run the scripts instead. |
| **Deny** | Reading or printing secrets: token variables, `printenv`/`env`, `.auth/` sessions, `~/.ssh`, `.netrc`, `.npmrc`, literal `pk_`/`glpat-` tokens. Searching inside those files with the text search tool (`rg`, `grep`) counts as reading them |
| **Deny** | Destructive git: force push, remote branch delete, `reset --hard`, `clean -f`, `branch -D`, `checkout -- .`, `--no-verify` |
| **Deny** | Raw `git push`, `glab` write commands, or direct ClickUp API calls (the scripts must be used) |
| **Deny** | In an MR review: changing the review worktree (`.git/pipeline-reviews/`) through edit tools or the shell, committing or pushing there, any ClickUp write for an `mr-<iid>` task, and `reply-thread.sh mr-<iid> … --resolve`. Agents may read the worktree. |
| **Deny** | Raw test, lint and typecheck commands (`npm test`, `npx vitest`, `npx playwright test`, `npx tsc`…), so output always goes through the condensed `run-checks.sh` |
| **Deny** | Agent changes to pipeline config, through edit tools or the shell: agent files, hooks, the pipeline's skills, `copilot-instructions.md` (or `agent-pipeline.instructions.md` with `--local`), `scripts/agent/`, `.agent.env`, the install manifest (`.github/agent-pipeline.manifest`, whose fingerprints `--update` trusts). Copying one of these files elsewhere (`cp scripts/agent/x.sh /tmp`) is refused too: the guard can't tell which way a copy goes. |

The agent sees the reason and adjusts. Every ask or deny is logged to
`.work/hooks.log`, so you can see what was blocked. **You** can still edit all
of these files by hand. The guard only applies to agent tool calls.

The second hook, `post-edit-format.sh`, runs `FORMAT_CMD` from `.agent.env`
(e.g. `npx prettier --write`) on every file an agent edits. It's off while
`FORMAT_CMD` is empty.

**Good to know:**
- **Protected paths are matched the same way everywhere.** The guard keeps one list (`scripts/agent/hooks/pre-tool-guard.sh --list-protected`), used for shell commands, edit tools (every file named in an `apply_patch` patch included) and searches alike, ignoring case and treating `\` as `/`.
- **A script that publishes or deletes asks however it's called:** after a `cd scripts/agent`, with doubled slashes, quoted, or inside `bash -c "…"`. The guard keeps one list of these calls (`scripts/agent/hooks/pre-tool-guard.sh --list-scripts`). It doesn't follow variables or globs: it's a backstop, not a sandbox. The ship gate still checks every `create-mr.sh` and `push-branch.sh` run.
- **Hooks are in preview** in VS Code, and your organization can restrict which
  hooks run. After setup, check they're active: ask any agent to run
  `git push`. It should be refused with the guard's reason.
- **If the guard script errors, the call is denied, not allowed** (Copilot's
  rule for `preToolUse`). A guard that can't run (missing `jq`, say) blocks
  agent tool calls until it's fixed. **Timeouts do let calls through**, so the
  guard is kept fast: under 0.1 s for an ordinary call, and under a second for a
  64 KB file written through a heredoc.
- **Emergency off switch:** start VS Code with `PIPELINE_GUARD=off` in its
  environment. Agents can't set this; it has to come from your shell.
- **Fast and priority modes can't be blocked by a hook** (hooks see tool calls,
  not which model is running). The guard denies agent edits to the agent files and
  `.agent.env`, so an agent can't set one for the pipeline. For the rest of Copilot, ask your admins to keep the
  fast-mode policies off. For Business and Enterprise they're off by default.

## Code review and tech debt (you decide)

After tests pass, the **reviewer** does a deep review before Duo or a teammate
sees the code. It covers correctness, error handling, async and concurrency,
security, performance, data and migrations, API contracts, test quality,
docs that didn't change with the behaviour, maintainability and debt, and
observability, and it checks the code against your project's standards files.

It starts from `review-signals.sh`, a cheap report of mechanical leads: churn
per file, source changed without a matching test change, new TODOs, debug
output, focused or skipped tests, lint and type suppressions, possible secrets,
hard-coded URLs, swallowed errors, timing hacks, dependency changes and
migrations. If the target branch can't be read, it stops with an error rather
than reporting no changes. Then it reads the diff file by file. Every finding in
`code-review.md` has a severity, a concrete failure scenario, a suggested fix,
an effort estimate and a recommendation. It also covers **pre-existing debt** in
the code the change touches.

**You decide per finding**: **fix**, **debt** or **skip**, or reply "accept recommendations".

**Where fixes restart.** The reviewer proposes a route for each fix and asks you
to confirm. It goes back only as far as the change needs:

| Route | When | Goes to |
|---|---|---|
| `quick` | Small (S), inside files the plan already touches, no behaviour change | implementer → verifier → delta review |
| `re-plan` | Bigger (M/L), new modules, interface or data changes, migrations | planner adds `R1, R2…` slices → build → verify → review |
| `requirements` | The right fix depends on behaviour the ticket doesn't define | requirements agent adds a question or AC → plan → … |

Done slices are never redone. Each re-review covers only the commits since
the last review, so later passes are cheap.

**Tech debt stays local.** Findings you mark **debt** go to
`.work/<id>/tech-debt.md` with `Status: parked`. They aren't sent to ClickUp,
GitLab or the MR. When you've decided:
- "pull CR-5 in": it gets a route and goes through the fix loop.
- "drop CR-5": it's marked dropped, with your reason.
- Anything you'd like tracked, you push to ClickUp yourself.

`.work/` is gitignored, so the file stays on your machine across sessions until
you delete it.

## Evidence approval (you, before shipping)

The evidence agent captures a screenshot for each UI acceptance criterion (or a
short text file for non-UI ones), then writes
`.work/<id>/evidence/evidence.md`: a plain list of items, each an id, a file
and a caption.

No Playwright in the project? Screenshot ACs are text instead, and the manifest
says so. To add your own screenshot, save the PNG in `.work/<id>/evidence/` and add
a line for it, like the others: `` - AC-2 · `confirm-dialog.png` · what it shows ``.
Name it by what it shows, never by AC id: the file name is what ClickUp gets.

**Checking the gaps yourself (no Playwright).** When `verification.md` lists
ACs as `PASS (gap)` (their logic is tested, but nothing tested them end to end),
the pre-ship stop points to the **gap-checker** agent. Start your app, pick
**gap-checker** yourself and say "Check the gaps for <id>". It walks each gap AC
in VS Code's built-in browser (no Playwright needed) and writes
`.work/<id>/gap-checks.md`: per AC, `looks right`, `looks wrong` or
`couldn't check`, with what it saw. It changes nothing else, and it never counts
toward `VERIFIED` (ADR 0005). It can't run inside the auto run: VS Code doesn't
give subagents the browser tools. Its screenshots stay in the chat; to keep one
as evidence, save it into `evidence/` yourself.

1. Open `evidence.md` and press `Ctrl/Cmd+Shift+V` for the Markdown preview,
   which shows the screenshots inline. For anything you want redone, tell the
   evidence agent "retake AC-2: <what to change>".
2. **In an auto run**, reply at the `pre-ship` stop: `approve` for everything,
   or `approve without AC-2, AC-4` to leave those items out (see "Reviewing the
   code at pre-ship"). There are no checkboxes and no terminal step.
3. **In manual mode**, run `scripts/agent/approve-evidence.sh <id>` in your own
   terminal, with `--without AC-2,AC-4` to leave items out. It shows what will
   and won't be uploaded and asks you to type `approve`. Then click
   **Evidence approved → prepare the MR**.

How the gate holds:
- The approval stores a SHA-256 fingerprint of each approved file and of the manifest.
- The shipper runs `upload-evidence.sh --check` first and stops if there's no
  approval, if anything changed after you approved it, or if new commits
  landed after you approved it.
- Re-capturing evidence deletes the old approval.
- Items you leave out aren't uploaded. They stay on your machine.
- In an auto run, the orchestrator records the approval only on your own reply
  at the `pre-ship` stop, at the same trust as the push confirmation it already
  was (ADR 0011). Stage agents can't run `next-stage.sh`, and no agent may run
  `approve-evidence.sh`, which refuses to run without a real terminal.

This is a guardrail against mistakes and drift, not a security boundary: an
agent with terminal access could in principle get around it. Keep an eye on
which commands you approve in the chat.

Screenshots go to your ClickUp task, so the agent masks personal data and uses
test accounts. Still check each one for customer data before you approve it.

## The ClickUp comment (you, at the pre-ship stop)

The people who read the ClickUp task often aren't technical, so each task gets
one comment in plain words (#213). With mr.md, the shipper writes
`.work/<id>/clickup-comment.md` from a fixed template:

```markdown
**Action Taken**
- <what changed, in words a product owner understands>

**Tested Scenarios**
- ✅ <scenario in plain words> ([screenshot](evidence/<file>))

Merge request: <mr-link>
```

It has no AC ids, file paths, code names or commands, and the leak gate checks
it. You review it at the `pre-ship` stop: it's part of what that approval is
tied to, so a change to it brings the stop back. The `evidence/<file>` links
open the screenshots in the Markdown preview.

When the shipper ships, `upload-evidence.sh`:
1. uploads the approved screenshots (png, jpg, jpeg, gif, webp) to the task.
   Text evidence isn't uploaded: it's in the MR's Evidence section, and in
   plain words under Tested Scenarios.
2. records each upload's URL in `evidence/UPLOADED`.
3. swaps each `evidence/<file>` link for its ClickUp URL. A screenshot you
   left out loses its link, but its scenario stays. `<mr-link>` becomes the MR's
   link.
4. posts the comment, once.

If an upload fails, or ClickUp returns no URL for a screenshot, no comment is
posted. Run it again: it reuses the URLs it saved, and uploads nothing twice.
Once the comment is posted, a re-run does nothing. The links aren't inline
images: ClickUp attaches files to the task, and its attachment URLs are private,
so an embedded image would show as broken. For a different tone or language,
put the instruction in your personal rules master (ADR 0009). There's no format
setting.

## What `clickup.sh fetch` pulls

One file, `.work/<id>/clickup/task.md`, containing: title, status, priority,
due date, assignees and tags; the description (as Markdown); non-empty custom
fields; checklists; subtasks with their descriptions; attachments (downloaded,
with PDF and Word files converted to text when the tools are installed);
comments oldest first, with threaded replies; and linked ClickUp Docs saved as
Markdown under `clickup/docs/`. The raw JSON is kept alongside it as a backup,
but agents are told to read only `task.md`.

## Token savers already built in

- **One condensed `task.md` instead of raw API JSON.** The ClickUp API's JSON is
  several times larger than the information in it.

- **`run-checks.sh` condenses test output.** The agent sees one line per check
  plus the failing lines. The full logs go to `.work/<id>/logs/`. On a big test
  suite, this is the largest single saving.
- **Files are the handoff, not chat history**, and the instructions tell agents
  not to restate file contents.
- **`plan.md` lists exact file paths for each slice**, so the implementer doesn't
  search the repo again on every slice.
- **`review.json` holds only unresolved threads, trimmed**, and the round cap
  stops endless back-and-forth with Duo.
- **Narrow tool lists per agent.** Every enabled tool's definition is sent with
  each request, and fewer tools also means fewer wrong turns.
- **Short always-on instructions.** Detail lives in the agents and skills, which
  load only when used.

## Recommended skills

### From mattpocock-skills (you already have these), by stage
| Stage | Skill | Why |
|---|---|---|
| Requirements | `grill-me`, `to-spec` | Pull out unstated requirements before any code exists |
| Requirements | `domain-modeling` | Builds `CONTEXT.md`. Agents reuse your terms instead of rediscovering them every task, which saves tokens repeatedly |
| Plan | `to-tickets`, `codebase-design` | Tracer-bullet slices and clean module seams |
| Build | `tdd`, `implement` | Test-first, so the verifier mostly confirms instead of discovering |
| Build (stuck) | `diagnosing-bugs` | A structured loop instead of guess-and-retry, which burns tokens |
| Review | `code-review` | Standards + Spec review against a base branch; the reviewer agent merges its findings |
| Review | `codebase-design` | Shared vocabulary (deep modules, seams) for maintainability findings |
| Ship | `pr` | MR descriptions |
| Any long session | `handoff` | Compacts a long chat into a file so you can continue in a fresh, small session |
| After the task | `retro` | Turns what went wrong into fixes to these agent files |
| Once per repo | `setup-pre-commit` | Lint, typecheck and tests on commit: catches problems without spending any tokens |
| Every month or so | `improve-codebase-architecture` | Deeper modules make every later task cheaper for agents to understand |

`git-guardrails-claude-code` relies on Claude Code hooks, so it doesn't apply to
Copilot. The instruction "never push without a go-ahead" is the equivalent here.

### For saving tokens
- **ponytail** (adopted for implementer, evidence and review-responder):
  `npx skills add DietrichGebert/ponytail -g`. Makes the agent reuse existing
  code, the standard library and the platform before writing new code, while
  keeping validation and security. The agent files say how to apply it.
  Expect real but smaller savings than the README's own numbers.
- **caveman** (adopted in **lite** mode for chat replies from requirements and
  review-responder only; files stay in full sentences) (`npx skills add JuliusBrussee/caveman -a github-copilot`). Makes
  the agent's prose replies terse while keeping code, commands and errors exact.
  It cuts **output** tokens only, so it pays off in chatty stages (requirements
  Q&A, triage, review replies) and much less when the output is mostly code.
  Start with `lite` mode. Its `caveman-compress` command can shrink instruction
  files, but check the result by hand before committing it: agent instructions
  need to stay unambiguous.
- **`handoff` + new chat per stage** (above). Long sessions get expensive
  because the whole history is re-sent with every request.
- **`domain-modeling` / `CONTEXT.md`** (above). A shared glossary is cheaper
  than rediscovering terms on every task.

### For e2e testing
- **webapp-testing** from `anthropics/skills`: drives Playwright scripts to test
  a running web app. It's useful for the verifier when an AC needs a real
  browser flow. Prefer committed Playwright specs run through `run-checks.sh e2e`
  over driving a browser live with an MCP tool: live browser snapshots are very
  token-heavy.
