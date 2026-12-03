---
status: accepted (2026-12-03, after the personal rules and test data grilling; #175)
---

# Otto keeps a copy of your personal rules and overwrites it

Users keep personal agent rules (their MR and ClickUp formats, screenshot workarounds, their own preferences) in a git-excluded `AGENTS.md` that they copy into every project by hand. Changing one rule means editing every copy, and the copies drift apart. The general rules moved into `pipeline-instructions.md` (#172). What's left is personal, and it needs one master file that Otto copies into each project.

## Decisions

- **The master file** is the path in `OTTO_PERSONAL_RULES`, an environment variable that `.agent.env` can also set (`.agent.env` wins, as for every setting). It can be in a synced folder, such as OneDrive under `/mnt/c/...`. When it's unset, Otto uses `~/.config/otto/AGENTS.md`.
- **The copy** is `.github/instructions/personal.instructions.md`. It has `applyTo: "**"` front matter and the header line "Copied from <master> by Otto; edit the master, this file is overwritten." It sits next to `agent-pipeline.instructions.md`, so it reaches the same agents (and subagents, if any) the pipeline rules reach.
- **When it's copied:** on install, `--update`, `/start-task` (`start-task.sh`) and `/review-mr` (`start-review.sh`). The copy is always overwritten. It never gets a `.new` file and isn't in the manifest's change tracking. The code is `scripts/agent/personal-rules-lib.sh`.
- **Always git-excluded,** in shared mode too. The copy's path goes into `.git/info/exclude`, never `.gitignore`, because the file belongs to one person.
- **Precedence:** `pipeline-instructions.md` says "Personal rules (`personal.instructions.md`) override these, except the guard hook and the approval gates." An agent that runs a subagent pastes the personal rules that apply into the subagent's prompt.
- **A missing master:**
  - Set but not there (OneDrive offline, a typo): Otto warns with the path it tried and keeps any existing copy. It never deletes the copy.
  - Never set, and no fallback file: Otto writes nothing and says nothing.
- **Uninstall** removes the copy and its exclude line. It never touches the master.
- **`doctor.sh`** says which master is in use, or that there's none. When a root `AGENTS.md` is git-excluded, it warns: "your personal rules now come from <master>; delete AGENTS.md here once you've moved anything project-specific." Otto never changes or deletes that file.

## Considered options

- **A symlink to the master:** rejected. A link into `/mnt/c` can break for Windows-side tools, and OneDrive can replace the file with a placeholder.
- **Copying only on install and `--update`:** rejected. The copy goes stale between updates.
- **VS Code user-level instructions only:** rejected. They're outside Otto, so doctor can't see them, and they don't come with a project's install.

## Consequences

- **The master is the only file you edit.** An edit to the copy is lost at the next task start.
- **An edit to the master reaches a project at its next install, update, `/start-task` or `/review-mr`,** not immediately.
- **Personal rules can loosen the pipeline rules,** but not the guard hook or the approval gates: those are enforced by scripts, not instructions.
