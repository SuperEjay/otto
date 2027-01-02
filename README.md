# Otto

Turn a ClickUp task into a reviewed GitLab merge request with GitHub Copilot in
VS Code, or review a teammate's MR against its ClickUp task. You install it into
your own project. It adds a set of Copilot agents,
each doing one step of delivery, and scripts and hooks that keep them inside
safe limits. You stay in charge of every decision that matters.

## What it does

Pick the **pipeline** agent, give it a ClickUp task id with
`/start-task <id> <slug>`, and it runs each stage for you as an **auto run**,
stopping only where a decision is yours:

1. **Read the task** (description, comments, attachments, linked docs) and write
   the requirements, with open questions for you to answer. `/start-task` also
   moves the ClickUp task to "in progress" and assigns it to you
   (`CLICKUP_START_STATUS`; forward only, never a done task).
2. **Plan** the work in small slices, listing the files each one touches.
3. **Build** one slice at a time, then **verify** it with your project's own
   lint, type check and tests. No Playwright in the project? e2e is skipped and
   recorded as a gap, not a failure (ADR 0005). A test that already fails on
   your base branch, in a file the task didn't change, is a gap too (ADR 0008).
4. **Review** the code in depth. For each finding you decide: fix it, park it as
   tech debt (kept on your machine) or skip it.
5. **Capture evidence:** a screenshot (with Playwright) or a short note for
   each acceptance criterion, which you check and approve.
6. **Ship:** push the verified commit, open the MR, and post one
   plain-language comment on the ClickUp task (what changed, the scenarios
   tested, each with a link to its screenshot, and the MR link), which you
   review before the push.
7. **Answer GitLab Duo's review:** triage its comments, fix (a Duo
   `suggestion` block is applied exactly as written), re-verify, push and reply.

`<id>` can also be the task's URL, copied from ClickUp
(`/start-task 'https://app.clickup.com/t/86c1abcde' <slug>`): the id is taken
out of it (#208).

Already started the work by hand? `/start-task <id> --mr <iid>` (your own open
MR) or `--branch <branch>` adopts it and runs it through the same stages
(ADR 0004).

Not sure yet which branch the work belongs on? `/start-task <id>` with only the
task id reads the requirements first. They propose a route (a new branch, an
existing branch, your own MR or a starting branch only), you approve it at the
requirements stop, and only then is the branch made (ADR 0010).

Only need a branch to build on by hand? `/start-task <id> --branch-only [name]`
creates it from the base branch, pushes it, and does nothing more (#202).

Several tasks in flight, or back from a break? `/tasks` prints one line per
task: its stage, branch and MR, and what's waiting on you. It reads only
`.work/` and git, so it's instant and works offline (#209).

Branch behind, or the MR has conflicts? `/sync <id>` merges the base branch into
the task's branch and has the result verified before it asks to push. You
resolve any conflicts; agents never do (ADR 0013).

It never merges the MR: that stays with you and your team. Once it's merged,
`/cleanup <id>` removes the task's branch and work folder, and can move the
ClickUp task to done (`CLICKUP_DONE_STATUS`, empty by default). When an auto run
can't be used (say, a VS Code update breaks subagents), fall back to
manual mode: pick each stage agent yourself, following the **Next:** line at
the end of its reply. Everything runs in your VS Code, using your
Copilot plan and your own ClickUp and GitLab accounts. There's no server to host.

## Review a teammate's MR

The pipeline can also review an MR that already exists. Pick the **pipeline**
agent and run `/review-mr <iid>`, where `<iid>` is the MR's number: the `142` in
`!142`. Add the ClickUp task id after it if the MR doesn't name its task. It
checks the MR out into a separate worktree (your branch and uncommitted work
are never touched), finds its spec in ClickUp, runs your checks, and reviews the
diff against the spec. You decide per finding: post it on the MR, park it as
tech debt, or skip it. You confirm each post, and the review never changes the
MR's code. After the author pushes, run `/review-mr <iid>` again to review only
what's new. When you're done, `/review-mr <iid> --done` removes the worktree.
See
[MR review (a teammate's MR)](payload/docs/agent-pipeline.md#mr-review-a-teammates-mr).

## Why use it

- **Auto run:** the `pipeline` agent runs the stages for you as subagents,
  stopping only where a decision is yours (requirements, a risky plan, unclear
  review findings, before the push). Before the push, you review the code
  (`changes.md`, every commit and diff), the evidence and the MR text in one
  stop, and can reply with a code change. One reply, `approve` (or
  `approve without AC-2` to leave an item out), approves the evidence and
  confirms the push. See
  [Daily use: auto run](payload/docs/agent-pipeline.md#daily-use-auto-run).
- **No MCP needed:** ClickUp goes through its REST API, GitLab through `glab`.
- **Enforced rules:** a hook guards every agent tool call. Publishing and
  cleanup need your confirmation, from whatever folder an agent runs the script;
  secrets, destructive git, raw pushes and edits to the pipeline itself are
  blocked.
- **Token-conscious:** condensed test output, a file-based handoff between
  stages, re-reviews of new commits only, the model picker's choice per stage (or your own, per group), and optional
  ponytail and caveman skills.
- **Tech debt stays local:** the reviewer parks it in `.work/<task>/tech-debt.md`
  for you to decide on. Nothing is sent anywhere unless you choose to.

New here? Start with [Requirements](#requirements), then
[First-time install](#first-time-install). Already installed? See
[Updating an existing install](#updating-an-existing-install). The full guide
(setup, the auto run, manual mode, models, hooks, evidence approval, code review) is installed
into your project as [`docs/agent-pipeline.md`](payload/docs/agent-pipeline.md).

## Requirements

| What | Why |
|---|---|
| VS Code 1.106+ with GitHub Copilot | Runs the agents, skills and hooks. Hooks are a preview feature, and your organization may restrict them. |
| `bash` | Every pipeline script. macOS's own bash 3.2 is enough. |
| `git` | Branches, commits and the ship gate |
| `glab`, logged in to your GitLab | MRs, the GitLab Duo review loop and MR reviews |
| `jq` | The hook guard (on every agent tool call), ClickUp and GitLab data |
| `curl` | The ClickUp API, and the one-line install |
| Node.js (current LTS) with `npx` | The optional skills, and Playwright if your project uses it (e2e tests and evidence screenshots). Without Playwright, e2e is skipped. |
| Optional: `pdftotext` (Poppler) and `pandoc` | ClickUp PDF and Word attachments saved as text the agents can read |
| Optional: `jscpd` in your project | Duplication signals for the reviewer |

You also need a GitLab project and a ClickUp account that can create a
personal API token.

**Windows and line endings:** Git for Windows can check out `.sh` files with
CRLF line endings (`core.autocrlf=true`), and bash then fails with
`$'\r': command not found`. Before you commit the pipeline files, add this line
to your project's `.gitattributes` so every teammate gets LF:

```
*.sh text eol=lf
```

## Install the dependencies

Pick your platform. Each one ends with the same check.

### macOS

1. Install [Homebrew](https://brew.sh) if you don't have it.
2. Install the tools. `git` and `curl` come with the Xcode command line tools.

   ```bash
   xcode-select --install
   brew install jq glab node
   brew install poppler pandoc   # optional
   ```

### Linux

Install `git`, `curl`, `jq`, `glab` and Node.js with your package manager:

- **Debian, Ubuntu:**

  ```bash
  sudo apt update
  sudo apt install git curl jq
  sudo apt install poppler-utils pandoc   # optional
  ```

  `glab` has no official apt package: install it with
  [Homebrew on Linux](https://brew.sh) (`brew install glab`) or another option from
  [glab's install page](https://gitlab.com/gitlab-org/cli/-/blob/main/docs/installation_options.md).
  Distribution `node` packages are often old: install the current LTS from
  [nodejs.org](https://nodejs.org) or with `nvm`.
- **Fedora:** `sudo dnf install git curl jq glab nodejs poppler-utils pandoc`
- **Arch:** `sudo pacman -S git curl jq glab nodejs npm poppler pandoc`

Playwright's browsers need system libraries on Linux. When you set up evidence,
use `npx playwright install --with-deps chromium`.

### Windows with WSL

The supported way on Windows, and the setup the auto run was tested on: VS
Code runs on Windows, and everything else (Copilot's agents, the hooks, the
terminal) runs inside Linux.

1. In PowerShell as administrator, run `wsl --install`, then restart. You get
   Ubuntu.
2. Install [VS Code](https://code.visualstudio.com) on Windows, and its **WSL**
   extension (`ms-vscode-remote.remote-wsl`).
3. In the Ubuntu terminal, install the tools as for Debian/Ubuntu under
   [Linux](#linux): `git`, `curl`, `jq`, `glab` and `node`.
4. Keep your project in the Linux file system (for example `~/projects/app`),
   not under `/mnt/c/`. It's much faster, and Windows Git never touches its line
   endings. Clone it there with the Linux `git`.
5. Open it from the Ubuntu terminal with `code .`. The status bar shows
   **WSL: Ubuntu**. Do every step below in that window's terminal.

### Windows with Git Bash

**Unsupported:** nobody has run the pipeline this way, and it isn't tested. Use
[WSL](#windows-with-wsl). The hook file (`.github/hooks/pipeline-guard.json`)
has only a `bash` command, and it isn't known whether VS Code on Windows runs
it. If it doesn't, the guard is off and nothing stops an agent from pushing or
reading secrets. `scripts/agent/doctor.sh` fails on Git Bash for this reason. The notes below are kept for anyone who tries it anyway.

1. In PowerShell, install the tools: `git`, `jq`, `glab` and Node.js (`node`).
   Git for Windows also brings Git Bash and `curl`.

   ```powershell
   winget install --id Git.Git -e
   winget install jqlang.jq
   winget install glab.glab
   winget install OpenJS.NodeJS.LTS
   winget install JohnMacFarlane.Pandoc   # optional
   ```

2. In VS Code, make Git Bash the default terminal: Command Palette →
   **Terminal: Select Default Profile** → **Git Bash**. The agents run the
   pipeline's scripts in that terminal.
3. Open a new Git Bash terminal, so it sees the tools you just installed.
4. Add the `.gitattributes` line from [Requirements](#requirements) to your project.

### Check the tools

In the terminal you'll use (Git Bash, or the WSL terminal on Windows):

```bash
git --version; curl --version | head -n1; jq --version; glab --version; node --version
```

Each prints a version. Then log in to GitLab with `glab auth login`. For a
self-managed GitLab, add `--hostname gitlab.example.com`.

## First-time install

1. Open a terminal at your project's root (a git repository). Start from a
   clean tree, on a new branch:

   ```bash
   git status
   git switch -c chore/agent-pipeline
   ```

2. Run the installer. Either option installs the same files.

   ```bash
   # Option A: clone, read, run (recommended)
   git clone -c core.autocrlf=false --branch v2.10.3 https://github.com/SuperEjay/otto.git /tmp/otto
   /tmp/otto/install.sh .

   # Option B: one line, pinned to a release
   curl -fsSL https://raw.githubusercontent.com/SuperEjay/otto/v2.10.3/install.sh | bash
   ```

3. Read the installer's output. It ends by running `scripts/agent/doctor.sh`,
   which prints one line per check: PASS, WARN, FAIL or INFO. The guard's line
   should read `PASS  hook guard works (a test 'git push' was blocked)`. A FAIL
   for the token or `.agent.env` is expected now: the next step fixes it. Run
   `scripts/agent/doctor.sh` again after setup, until it shows no FAIL.
   If it warns about `git.addAICoAuthor`, add `"git.addAICoAuthor": "off"` to
   your VS Code user settings, so VS Code adds no `Co-authored-by` trailer to
   the agents' commits (Otto takes it out of its own commits either way).
4. Configure the pipeline, following steps 4 to 10 of the guide's
   [Setup](payload/docs/agent-pipeline.md#setup-about-15-minutes):
   - check `.agent.env`. The installer created it with `BASE_BRANCH` (origin's
     default branch) and the commands it detected for a Node or Laravel
     project. A command it couldn't find is empty, so that check is skipped,
     under a `# not detected` comment naming the tool to install, if any. Set
     those yourself. It installs nothing, and never writes an existing
     `.agent.env` (ADR 0007).
   - `export CLICKUP_API_TOKEN="pk_..."` in your shell profile (`~/.zshrc` on
     macOS, `~/.bashrc` on Linux, WSL and Git Bash), never in the repo
   - `CLICKUP_TEAM_ID` and `DUO_USERNAMES` in `.agent.env`
   - optional: your personal agent rules in one master file, outside the
     project: set `OTTO_PERSONAL_RULES` to its path (or use
     `~/.config/otto/AGENTS.md`). Otto copies it, git-excluded, into
     `.github/instructions/personal.instructions.md` on install, `--update`,
     `/start-task` and `/review-mr`, and overwrites the copy each time, so you
     edit only the master. It replaces a hand-copied, git-excluded
     `AGENTS.md`. See
     [Setup](payload/docs/agent-pipeline.md#setup-about-15-minutes), step 4
   - optional: Playwright and the evidence settings, for screenshots. Without
     Playwright in the project, e2e is skipped and listed as a gap; leave
     `E2E_CMD` out of `.agent.env` to get that default
5. Optional: hold a group of stages to one model with `MODEL_*` in
   `.agent.env`; otherwise every stage follows your model picker. See
   [Models](payload/docs/agent-pipeline.md#models).
6. Commit the pipeline files, so your teammates get the same agents and hooks.
   `.agent.env` is gitignored and stays on your machine. (Installed with
   `--local`? Skip this step: there's nothing to commit. See
   [Keep the pipeline out of git](#keep-the-pipeline-out-of-git).)

   ```bash
   git add .github scripts/agent docs/agent-pipeline.md .agent.env.example .gitignore .gitattributes
   git commit -m "Add the agent pipeline"
   ```

   Leave `.gitattributes` out if you didn't create one. If you installed the
   ponytail and caveman skills, add `.agents/skills skills-lock.json` too.
7. Fully quit and reopen VS Code, then check:
   - the agents (requirements … review-responder, **pipeline** and
     **gap-checker**) are in the Copilot Chat agent picker
   - `/start-task`, `/fetch-review` and `/review-mr` appear when you type `/`
   - asking any agent to run `git push` is refused, with the guard's reason
8. Pick **pipeline** and start your first task with
   `/start-task <clickup-id> <short-slug>`: see
   [Daily use: auto run](payload/docs/agent-pipeline.md#daily-use-auto-run). To
   go stage by stage instead, pick **requirements** first: see
   [Manual mode](payload/docs/agent-pipeline.md#manual-mode-fallback). To review
   a teammate's MR, pick **pipeline** and run `/review-mr <iid>`: see
   [Review a teammate's MR](#review-a-teammates-mr). To have the pipeline fix
   your own hand-made MR, run `/start-task <clickup-id> --mr <iid>` (ADR 0004).

## Updating an existing install

1. See which version you have:

   ```bash
   head -n1 .github/agent-pipeline.manifest
   ```

   It prints `# agent-pipeline <version> installed <date>`. Compare it with the
   [latest release](https://github.com/SuperEjay/otto/releases/latest).
   **v2 updates only from v1.2.0 or later.** On anything older, update to v1.2.2
   first, then come back to step 3:

   ```bash
   curl -fsSL https://raw.githubusercontent.com/SuperEjay/otto/v1.2.2/install.sh | bash -s -- --update
   ```

2. Start from a clean tree, on a new branch, and finish or park any task that's
   mid-stage if the CHANGELOG asks you to (step 5).

   ```bash
   git status
   git switch -c chore/agent-pipeline-update
   ```

3. Run the new version's installer with `--update`:

   ```bash
   # Option A: from a clone (clone it again as in First-time install if /tmp/otto is gone)
   git -C /tmp/otto fetch --tags && git -C /tmp/otto checkout v2.10.3
   /tmp/otto/install.sh --update .

   # Option B: one line
   curl -fsSL https://raw.githubusercontent.com/SuperEjay/otto/v2.10.3/install.sh | bash -s -- --update
   ```

4. Merge each `.new` file. When you'd changed a pipeline file, the installer
   keeps yours and writes the new version next to it as `<file>.new`, and says
   so in its output. To list them:

   ```bash
   find . -name '*.new' -not -path './node_modules/*'
   ```

   Merge each one into your file, then delete the `.new`. Or take every new
   version with `install.sh --update --force` (yours are saved as `.bak`). An
   auto run won't start while an agent file lacks the new version's sections.
5. Follow the upgrade steps in the [CHANGELOG](CHANGELOG.md) for every version
   after the one you had, oldest first. From v1.2.x, see
   [Upgrading to v2](CHANGELOG.md#upgrading-to-v2): in short, drop the
   `handoffs:` block from any agent file you merge, stop calling `load_state` or
   `set_state` in scripts you changed, and use WSL on Windows.
6. If the output lists settings your `.agent.env` doesn't set, copy the ones you
   want from `.agent.env.example`. An update never changes your `.agent.env`.
7. Check the `doctor.sh` lines at the end of the output: fix any FAIL, then run
   `scripts/agent/doctor.sh` until there's none. Commit the updated pipeline
   files (the same `git add` as in First-time install), and fully quit and
   reopen VS Code.

## Installer options

| Command | What it does |
|---|---|
| `install.sh [dir]` | Install into a project |
| `install.sh --update [dir]` | Update to this version. Files you changed are kept, with the new version next to each as `<file>.new` to merge. |
| `install.sh --update --force [dir]` | Update and replace changed files (your versions saved as `.bak`) |
| `install.sh --uninstall [dir]` | Remove the pipeline. Keeps `.agent.env` and `.work/`. |
| `install.sh --with-skills` | Also install the ponytail and caveman skills for Copilot, into `.agents/skills/` (needs `npx`). A first install asks about them anyway, unless `--yes`. |
| `install.sh --local [dir]` | Keep the pipeline out of git, on this machine only. See [Keep the pipeline out of git](#keep-the-pipeline-out-of-git). A first install asks about it too, unless `--yes`. |
| `install.sh --yes` | No questions asked |
| `install.sh --version <tag>` | When run through curl: download that release instead of the script's own |

Through curl, pass options after `bash -s --`, for example
`curl -fsSL <install.sh URL> | bash -s -- --update`.

**What the installer touches:**
- **Pipeline files** (listed with fingerprints in `.github/agent-pipeline.manifest`):
  - `.github/agents/`, `.github/skills/`, `.github/hooks/`
  - `scripts/agent/`
  - `docs/agent-pipeline.md`, `.agent.env.example`
- **Optional skills** (`--with-skills`, or yes to the question): the `skills`
  CLI writes ponytail and caveman into `.agents/skills/` and records them in
  `skills-lock.json`. They're not in the manifest, so `--update` and
  `--uninstall` leave them alone. If one fails, install it later with
  `npx -y skills add DietrichGebert/ponytail -a github-copilot -y` (or
  `JuliusBrussee/caveman`).
- **Your existing files:** it never overwrites them. Rules go into
  `.github/copilot-instructions.md` and ignores into `.gitignore`, each inside
  `BEGIN/END agent-pipeline` markers. `--update` replaces everything between
  the markers, so put your own rules and ignores outside them. `.agent.env` is
  created only if missing.

### Keep the pipeline out of git

By default you commit the pipeline, so the whole team shares the same agents
and hooks. To use it only yourself, without adding anything to the project's
history, install with `--local`:

```bash
/tmp/otto/install.sh --local .
```

Through curl: `curl -fsSL <install.sh URL> | bash -s -- --local`.

- **Ignored on your machine only:** every pipeline file (`scripts/agent/`, the
  pipeline's files in `.github/`, `docs/agent-pipeline.md`, the manifest) plus
  the whole `.agents/` folder, where `npx skills add` puts every skill, and
  `skills-lock.json`, `.work/`, `.agent.env` and the rest go in a
  `BEGIN/END agent-pipeline` block in `.git/info/exclude`. It works like
  `.gitignore` but is never committed. Only the pipeline's exact paths are
  ignored, so your project's own files in `scripts/` or `.github/` stay tracked.
- **No tracked file changes:** the rules go in their own file,
  `.github/instructions/agent-pipeline.instructions.md` (applied to every chat),
  instead of `.github/copilot-instructions.md`, and `.gitignore` isn't touched.
  `git status` stays clean, so `/start-task` and the ship gate run as usual.
- **Updates stay local:** `--update` reads the mode from the manifest, so you
  don't pass `--local` again. `--uninstall` removes the rules file and the
  block.
- **Switching a shared install to local:** run `install.sh --update --local .`.
  Ignoring doesn't untrack committed files, so the installer prints the
  `git rm --cached` command that takes them out of git (they stay on disk). It
  does the same for skills already committed under `.agents/`, and
  also says if `copilot-instructions.md` still has the pipeline block for you to
  remove.

## Development

```bash
tests/test-install.sh     # installs into a scratch repo, then updates, forces and uninstalls
tests/test-guard.sh       # checks the hook guard's allow / deny / ask decision for each tool call
tests/test-gates.sh       # checks that only the verified commit can be pushed (fake glab, local remote)
tests/test-task-state.sh  # checks that .work/<id>/state.env is read as data and written in one format
tests/test-next-stage.sh  # checks the auto run's router: the next stage or stop for fixture .work/ folders
tests/test-run-record.sh  # checks the run record (run-record-lib.sh): approvals, fix rounds, repeated runs, and the status.md and run.log formats
tests/test-agents.sh      # checks the stage agents: subagent frontmatter, no handoffs, the "In an auto run" sections
tests/test-orchestrator.sh  # checks the orchestrator (pipeline agent) against the router's verbs and stop ids
tests/test-commit.sh      # checks commit.sh: only the files given, and any Co-authored-by trailer taken out with the message otherwise unchanged
tests/test-doctor.sh      # checks doctor.sh: each PASS, WARN and FAIL, with fake tools on PATH, the test tooling per stack, and that it changes nothing
tests/test-start-review.sh  # checks the start of an MR review: which MRs, the review worktree, dependencies, ClickUp, --done
tests/test-post-review.sh   # checks posting an MR review's findings (diff or general threads), replies and review signals
tests/test-findings.sh      # checks reading and changing code-review.md findings, against the reviewer agent's own templates
tests/test-apply-suggestion.sh  # checks applying a review thread's suggestion block: moved lines, stale lines, refusals
tests/test-start-task.sh    # checks starting a task, adopting your own branch or MR (--branch, --mr), a start with only the id, and --branch-only
tests/test-portability.sh   # checks the scripts use nothing newer than macOS's bash 3.2
tests/test-forge.sh         # checks forge-lib.sh, the only code that runs glab, against the shared fake glab (tests/lib/fake-glab)
tests/test-duo-round.sh     # checks duo-round-lib.sh: review.json, the round rule, and review-triage.md against the review-responder's template
tests/test-cleanup-task.sh  # checks cleaning up a finished task: merged, closed, branch-only, refusals, parked debt, MR reviews, --finished (and --list), the ClickUp done status
tests/test-tasks.sh         # checks /tasks: one line per task with its stage and what's waiting on you, read-only and offline
tests/test-sync-task.sh     # checks /sync: up to date, clean, conflicts then finish or --abort, every refusal, and that it never pushes
tests/test-baseline.sh      # checks pre-existing failures: the test output parsers on real samples, the base-branch run in a scratch repo, and waive-failure.sh
tests/test-leak.sh          # checks the leak gate's scan (leak-lib.sh): each pattern, added lines only, commits, branch name, posted text, extra patterns and waive-leak.sh, and that every post runs it first
tests/test-review-lib.sh    # checks the review range (review-lib.sh): full, delta, force-push, the target merged in, --full, the skip pattern, an unreadable target
tests/test-scratch.sh       # checks the scratch checkouts (scratch-lib.sh): open, move, the .env copies, dependencies, a leftover folder, removal that never follows the links
tests/test-stage-model.sh   # checks stage-model.sh: each agent's group, empty settings and agents with no group
tests/test-route.sh         # checks the route grammar (route-lib.sh): each route, the branch it names, and the refusals the router and /start-task share
```

The pipeline itself lives in `payload/`. Bump `VERSION`, tag a release
(`git tag v2.x.y`), and push the tag so the curl install can find it.
