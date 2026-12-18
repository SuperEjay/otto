---
name: start-task
description: "Start a ClickUp task in the delivery pipeline: set up the work folder (and the branch, once its route is known), fetch the task, then hand over to the requirements agent or, in the pipeline agent, start the auto run. Use only when the user runs /start-task."
argument-hint: "<clickup-task-id | task-url> [<short-slug> | --mr <iid> | --branch <branch> | --branch-only [name]]"
disable-model-invocation: true
---
# Start a task

The user gave a ClickUp task id, or the task's URL (`https://app.clickup.com/t/86c1abcde`, or `.../t/<team-id>/DEV-123` for a custom id, #208), and maybe a route for it:
- a short kebab-case slug (e.g. `86c1abcde invoice-export`): a new branch for the whole delivery,
- `--branch <branch>` or `--mr <iid>` (their own open MR), to fix work they started outside the pipeline (ADR 0004), e.g. `86c1abcde --mr 142`,
- `--branch-only [name]`: only a starting branch, which they build on by hand (#202), e.g. `86c1abcde --branch-only release/2.0`. A name with a `/` is used as given, a slug makes `<BRANCH_PREFIX>/<task-id>-<slug>`, and nothing makes `<BRANCH_PREFIX>/<task-id>`. The script creates the branch from `origin/<BASE_BRANCH>` and pushes it; nothing else happens for the task,
- nothing: the route isn't known yet. The requirements agent reads the task first and proposes one in `requirements.md`; the branch is made only once the user approves it (ADR 0010).

Pass what they gave on to the script exactly as given, with a URL in single quotes (`scripts/agent/start-task.sh 'https://app.clickup.com/t/86c1abcde' invoice-export`): a `?` or `&` in it would break the command otherwise. If the task id is missing, ask for it and stop.

Given a URL, the script prints `ClickUp task id: <id> (from the URL)` first. From then on, `<task-id>` below is that id, never the URL: in every later command and in your reply. A URL it doesn't know is refused with the accepted forms: pass that on and end your turn.

1. Run `scripts/agent/start-task.sh <task-id>` with the route they gave, if any (`<slug>`, `--mr <iid>`, `--branch <branch>` or `--branch-only [name]`). If it fails (for example, uncommitted changes), pass on its message and end your turn here. It also moves the ClickUp task to `CLICKUP_START_STATUS` and assigns it to the user; a warning about that doesn't stop the start: pass it on and carry on.
   With `--branch-only`, the branch is now created and pushed, and that's all: whichever agent you are, reply with the script's last line and end your turn. No ClickUp fetch, no auto run, no requirements.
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
