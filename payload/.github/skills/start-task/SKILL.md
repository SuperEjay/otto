---
name: start-task
description: "Start a ClickUp task in the delivery pipeline: set up the work folder (and the branch, once its route is known), fetch the task, then hand over to the requirements agent or, in the pipeline agent, start the auto run. Use only when the user runs /start-task."
argument-hint: "<clickup-task-id> [<short-slug> | --mr <iid> | --branch <branch>]"
disable-model-invocation: true
---
# Start a task

The user gave a ClickUp task id, and maybe a route for it:
- a short kebab-case slug (e.g. `86c1abcde invoice-export`): a new branch for the whole delivery,
- `--branch <branch>` or `--mr <iid>` (their own open MR), to fix work they started outside the pipeline (ADR 0004), e.g. `86c1abcde --mr 142`,
- nothing: the route isn't known yet. The requirements agent reads the task first and proposes one in `requirements.md`; the branch is made only once the user approves it (ADR 0010).

Pass what they gave on to the script exactly as given. If the task id is missing, ask for it and stop.

1. Run `scripts/agent/start-task.sh <task-id>` with the route they gave, if any (`<slug>`, `--mr <iid>` or `--branch <branch>`). If it fails (for example, uncommitted changes), pass on its message and end your turn here.
2. If `.work/<task-id>/requirements.md` already exists, the user has just applied its route: skip this step. Otherwise run `scripts/agent/clickup.sh fetch <task-id>`. If it fails (token, access, wrong id), pass on its message and end your turn here.
3. If you are the **pipeline** agent, start the auto run for `<task-id>`: follow your loop now.
   If you are the **requirements** agent, continue with your normal steps now.
   Otherwise reply with exactly one of these, filled in, and stop:
   - With a route, and no requirements.md yet:
     > Task `<task-id>` is set up on branch `<branch>` and fetched to `.work/<task-id>/clickup/task.md`.
     > **Next:** pick the **requirements** agent and say `Analyse <task-id>`.
   - With only the task id:
     > Task `<task-id>` is fetched to `.work/<task-id>/clickup/task.md`. It has no branch yet: the requirements agent proposes its route.
     > **Next:** pick the **requirements** agent and say `Analyse <task-id>`.
   - With a route applied to an existing requirements.md:
     > Task `<task-id>` is now on branch `<branch>`.
     > **Next:** pick the **planner** agent and say `Plan <task-id>`.

Don't analyse requirements yourself unless you are the requirements agent: that agent runs on the model chosen for that job. With only a task id, you don't pick the route either: the requirements agent proposes it and the user approves it.
