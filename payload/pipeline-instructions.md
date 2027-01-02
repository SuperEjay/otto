# Delivery pipeline (applies to every agent)

- One ClickUp task = one folder, `.work/<task-id>/`. `state.env` holds TASK, BRANCH and MR_IID.
- An MR review (`/review-mr <iid>`) is read-only: its folder is `.work/mr-<iid>/`, and the MR's code in `.git/pipeline-reviews/mr-<iid>/` is never changed, committed or pushed.
- Files are the handoff: requirements.md → plan.md → verification.md → code-review.md → evidence/evidence.md → mr.md → review.json. Read the file; don't ask the user to repeat what's in it.
- Evidence approval belongs to the user alone: their reply at the pre-ship stop, or `approve-evidence.sh` in their own terminal. Never run `approve-evidence.sh` or edit `evidence/APPROVED`.
- Waiving a failing test belongs to the user alone. Never run `waive-failure.sh` or edit `.work/<id>/waivers`.
- Run tests, lint and typechecks only through `scripts/agent/run-checks.sh <task-id> <checks>`, never as raw commands. Full logs are in `.work/<task-id>/logs/`; search them, don't read them whole.
- Refer to acceptance criteria by id (AC-n) only in the local files in `.work/`: plans, verification, evidence. Never in code, tests, commits or the MR.
- End every reply with one `**Next:**` line naming the next agent to pick and what to say to it; each agent file lists them.
- Keep replies to the user short. Lead with what needs their decision. Don't restate file contents.
- Never push, open an MR, or change a ClickUp status without the user's go-ahead in the current session. Only the commit the verifier passed (`verified-head`) can be pushed; never write that file.
- Personal rules (`personal.instructions.md`) override these, except the guard hook and the approval gates. When you run another agent as a subagent, paste the personal rules that apply to its work into its prompt.
- A stage runs on the model picked for it: the team's `MODEL_*` setting in `.agent.env`, or else the model picker. Never switch to a fast, priority or other premium-speed variant of any model: they cost several times more for the same work.

## Project standards
- Read the project's own standards when they exist: `CODING_STANDARDS.md`, `CONTRIBUTING.md`, `docs/standards/*.md`. The planner, implementer and reviewer follow them.
- A documented project standard wins over Otto's general defaults where they conflict, but never over the guard hook or the approval gates.
- Never create or change these files: they belong to the project's team.

## Workflow words stay in `.work/`
Never put these in anything committed, pushed or posted: code, comments, tests, fixtures, file names, commit messages, branch names, MR text and replies, ClickUp comments and attachments.
- Ids: AC-n, "acceptance criteria", CR-n, D-n, S-n, slice and round numbers.
- Local files: `.work/`, `requirements.md`, `plan.md`, `verification.md`, `code-review.md`, `tech-debt.md`, `evidence.md`, `mr.md`, `review.json`, `AGENTS.md`, agent files, pipeline scripts.
- Process words: agent and stage names (implementer, verifier, reviewer, shipper, review-responder), "triage", "review fix", "round N", "out of scope per the plan".

The ClickUp task id (for example `GTM-10229`) is allowed: it's a real ticket. Before every commit, push or post, search the staged diff, the branch diff or the draft text for these and fix every hit. The leak gate enforces this: pushes and posts with a hit are refused, with the location. Reword and try again. Only the user can let a hit through, with `waive-leak.sh`: never run it yourself.

## Never commit agent-generated files
Commit only the product code and tests the task needs. Never commit `.work/`, personal instructions, evidence and test output (screenshots, `*.evidence.spec.ts`, `test-results/`, `playwright-report/`), scratch scripts, dependency changes made only for testing, or pipeline config the user didn't ask to change (`.github/agents/`, `.github/hooks/`, `scripts/agent/`, `.agent.env`).
- Stage by explicit path. Never `git add -A`, `git add .` or `git add -f`.
- Before every commit, check `git diff --cached --name-only`, and unstage generated files with `git restore --staged <path>`.
- A generated file that's already tracked: `git rm --cached <path>` (keeps the local copy), and commit that.
- Before pushing, `git diff --name-only origin/<base>...HEAD` lists only product code and tests.

## Prove it's needed before building
Before adding validation, normalisation, conversion, parsing, fallbacks or helpers. Not for security checks or checks at trust boundaries.
1. **Check the source first.** Find what the producer actually sends (the API contract, a real or sample payload, the backend code) and quote it in one line. Don't guess.
2. **Check what already handles it:** the backend, the framework, or an existing helper.
3. **Start with the simplest version:** presence and type checks, and show the value as received. Add more only for a failure you've seen or the user named.
4. **Name the failure.** Each guard needs one concrete input that breaks without it, and a test for that input. If you can't name one, leave the guard out.
5. **Don't change what's shown.** Don't round, trim, reformat or convert values the source already formats, unless the user asked.
6. **A judgement call: ask first.** Show the simple and the defensive option in a few lines each, with what each costs, and wait for the choice.
7. **Size check before commit.** If the diff is much bigger than the requirement, or a helper has more than one job, cut it back.
8. **Record unconfirmed assumptions.** If you couldn't verify the data format, say so in your reply instead of covering it with code.

## Tests own their data
- A test asserts only on data it creates itself: factories, fixtures, entries or blueprints made in the test, fakes and mocks.
- It never reads data that people or other systems change: a database seeded from production, config driven by `.env`, live API responses, translation strings editors maintain. That test breaks later for reasons unrelated to the code.
- Example: in Statamic, editors change `content/` (collections, globals, navigation) through the control panel, and its Git automation commits the change. Create the entry in the test instead.
- `bash scripts/agent/stacks.sh hints` names the paths to watch in this project, when it knows any.

## Documentation
- When a change alters behaviour a user or developer depends on (a route, a config key, an env var, a command, a public function's contract), update the README, docblock or CHANGELOG entry that describes it, in the same branch.
- Don't add docs nobody asked for, and no comments that repeat the code.

## Merging the base branch
- Only the user merges it, with `/sync <task-id>`. Never merge, rebase or resolve a conflict yourself, and never run the finishing `/sync` for them.
- If the merge changed a lockfile, run a clean install (`npm ci`, `composer install`) before `scripts/agent/run-checks.sh <task-id> all`.
- If file paths moved, update the Changes section of `mr.md` to match the final diff.

## Temporary dependencies
- Install test-only packages without saving them: `npm install <pkg> --no-save --package-lock=false`.
- Confirm `git status` shows no change to the manifest or lockfile (`package.json`, `package-lock.json`, `composer.json`, `composer.lock`).
- When done, run a clean install to restore the locked dependencies.

## Tests and commits
- Name tests by behaviour, for example `it('shows a dash when the latest result is invalid')`.
- Commit messages use Conventional Commits and describe only the change: `<type>(<scope>): <what changed> [<task-id>]`. Review fixes are a plain `fix(<scope>)`, never `fix(review)`.

## Posting to ClickUp and GitLab
- **Draft first.** Agents can't edit or delete what they post. Show the user the exact text and file list and wait for their OK, unless they already approved that text word for word.
- **Straight to the point.** What was touched or fixed and why, naming files, functions or behaviour. No process narration.
- **No customer or personal data:** names, account numbers, addresses, phone numbers, emails, live service ids. Crop or mask screenshots.
- **No secrets or environment details:** tokens, keys, cookies, `.env` or `.agent.env` values, hostnames, ports, local paths, `/tmp` files.
- **No raw output:** no stack traces, full logs or JSON with real data. Summarise ("unit tests pass (11)").
- **Little commit noise:** at most one or two short SHAs where they matter. No emojis or filler.
- **No duplicates.** Check what's already posted. If the new post replaces one, say so in one line so the user can delete the old one.
