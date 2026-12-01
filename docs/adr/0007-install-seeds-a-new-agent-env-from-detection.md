---
status: accepted (2026-12-01, after the .agent.env auto-fill grilling; #157)
---

# Install seeds a new .agent.env from detection

With #155 and #156, `doctor.sh` detects a project's `BASE_BRANCH` and its commands per stack, but only prints them to paste. A fresh install still copied `.agent.env.example`, which holds Node defaults, so a Laravel or Statamic project started with a config that failed the first ship gate: `npm run lint` on a project with no `package.json` lint script, `main` on a repo whose default branch is `develop`. Someone had to rewrite every check command, the evidence start command and the base branch by hand. #131 had settled on "recommend only, never write config"; this replaces that rule for one case.

## Decisions

- **Seed only on creation.** When `install.sh` creates `.agent.env` (no file there yet), it copies the example and replaces each detected key's value: `BASE_BRANCH` (`detect_base_branch`), `INSTALL_CMD`, `LINT_CMD`, `TYPECHECK_CMD`, `UNIT_CMD`, `INTEGRATION_CMD`, `EVIDENCE_START_CMD` and `EVIDENCE_BASE_URL` (`stack_seed` in `stacks.sh`). Every other line of the example, comments included, is kept.
- **An existing `.agent.env` is never touched**, by install or `--update`. Doctor keeps printing the lines to paste for it.
- **Detected beats recommended.** A tool the project has wins over one the table recommends: Laravel with PHPUnit gets the PHPUnit commands, though Pest is recommended.
- **A command for a missing tool is never written.** A check with only a recommendation is written `KEY=""` under `# not detected: recommended <tool> (<install command>), then set this`. A check with nothing detected and nothing to recommend (an unknown stack included) is written empty under `# not detected: set this by hand`. An empty check prints `SKIP` in `run-checks.sh`, so a seeded file never fails a check on a tool that isn't there.
- **`E2E_CMD` is never written.** ADR 0005 stands: e2e is detected at run time.
- **Doctor stays read-only.** It still writes nothing. The table is read by one function, `stack_scan`, for both doctor's lines and install's values.

## Considered options

- **Keep recommend-only:** every non-Node project starts with a config that fails, and the fix is retyping what the installer already knew.
- **Also fill in an existing `.agent.env` (on `--update`):** would overwrite a team's choices, or need a merge that can't tell a deliberate value from a stale default.
- **Write the recommended tool's command anyway:** the first run fails on a tool nobody installed, which is the problem this fixes.
- **Leave the Node defaults for an unknown stack:** they'd fail the same way. Empty and skipped is honest.

## Consequences

- **A seeded value can go stale** when the project changes (a new test runner, a renamed script). Doctor's lines show the detected command next to yours, as for any `.agent.env`.
- **Doctor's lines on a just-seeded file say "set in .agent.env"** for each seeded key, so its recommendations no longer show there; the `# not detected` comments in the file carry them.
- **The installer's next step 1 says "check .agent.env"**, not "fill in".
