---
name: sync
description: "Merge the base branch into a pipeline task's branch, finish that merge once the user resolved its conflicts, or cancel it with --abort, then, in the pipeline agent, continue the auto run so it's verified again. Use only when the user runs /sync."
argument-hint: "<clickup-task-id> [--abort]"
disable-model-invocation: true
---
# Sync a task's branch with the base branch

The user gave a task id, and maybe `--abort` after it. If the task id is missing, ask for it and stop.

1. Run `scripts/agent/sync-task.sh <task-id> [--abort]`, with `--abort` only when the user typed it after the task id. Never add `--abort` yourself: it throws away the conflicts they resolved. If it fails, pass on its message and end your turn here, without step 2. Conflicts count as a failure: the message lists the files and says how to finish. That isn't an auto-run stop: even as the **pipeline** agent, show no `⏸ DECISION NEEDED` block and don't run `next-stage.sh`.
   Never resolve a conflict, stage a file or finish the merge for the user, even if they ask how: they resolve and stage the files themselves, then run `/sync <task-id>` again.
2. Pass on its message. If it cancelled a merge or said the branch is already up to date, end your turn here.
   If you are the **pipeline** agent, continue the auto run for `<task-id>`: follow your loop now. The router has the merge verified, and asks the user before it's pushed.
   Otherwise reply with exactly this, filled in, and stop:
   > Merged `<n>` commit(s) from the base branch. Nothing is pushed yet.
   > **Next:** pick the **verifier** agent and say `Re-verify <task-id>`.

Never push: after the checks pass, the pipeline does that through its own stop.
