---
name: tasks
description: "List the pipeline's tasks in progress, one line each: stage, branch, MR, and what's waiting on the user. Read-only and offline. Use only when the user runs /tasks."
disable-model-invocation: true
---
# Tasks in progress

1. Run `scripts/agent/tasks.sh`. It reads only `.work/` and git: no ClickUp or GitLab call, and it changes nothing.
2. Show its output in a code block, exactly as it prints them, one line per task. Then end your turn. Don't run anything else, don't start an auto run and don't act on what's waiting: this works the same in any agent.

Each line is `<id> · <stage> · <branch> · MR !<iid> · <next> · waiting on you: <what>`, without the parts that don't apply. It can't tell whether an MR is merged (that needs GitLab): `scripts/agent/doctor.sh` lists the finished tasks.
