---
status: proposed (2026-12-29, after the model selection grilling; accepted only when the test below passes)
---

# Stages follow the model picker unless the team overrides them

Every agent file pins a model on its `model:` line, and the orchestrator names that model on each subagent call (ADR 0001). Models now change faster than Otto releases: each new one an organisation allows means editing agent files, and `install.sh --update` then keeps those edited files back.

Copilot can choose for us. Auto routes by task complexity, and Copilot Fusion takes its place in the picker where the account can run it. Neither is documented as a value for an agent's `model:` line, so the way to get either into a stage is to leave the stage's model unset.

## The rule

**By default a stage runs on whatever the model picker gives it. A team can override that for a group of stages in `.agent.env`.** A new model then needs no Otto release.

## Decisions

- **No pins.** Otto's agent files have no `model:` line.
- **Overrides by kind of work.** `.agent.env` takes one optional model name for each group. The orchestrator names it on each subagent call in the group. Blank, the default, means no model is named.

  | Group | Agents |
  |---|---|
  | `deep` | requirements, planner |
  | `build` | implementer, evidence, review-responder |
  | `check` | verifier, reviewer |
  | `cheap` | shipper |

- **The orchestrator and the gap-checker follow the picker.** Neither is started by a subagent call (the user picks them), so no override reaches them.
- **One reader.** The orchestrator asks `scripts/agent/stage-model.sh <agent>` for the name before each call.
- **An independent check is a goal, not a guarantee.** The docs recommend setting `check` to a different model family from the one that writes the code. `doctor.sh` says when it's blank.
- **Names are passed as written.** A script can't tell whether a name is available, so `doctor.sh` lists the overrides and says it can't verify them.
- **Auto run only.** A stage picked by hand in manual mode uses the picker.
- **Upgrades.** Agent files the user didn't change lose their pins with `install.sh --update`. `doctor.sh` warns about a `model:` line left in an edited one. Old names aren't copied into `.agent.env`.

## The test before this is accepted

Run it by hand on a paid Copilot plan, in the Copilot harness, together with the v3 spike (#151). Check the models in the chat's subagent details:

1. Is Fusion in the picker?
2. With no `model:` line and Fusion or Auto picked, is each subagent routed for its own task?
3. Is a model named on the subagent call applied, including one that costs more than the orchestrator's?

If only 2 fails, the pins still go: stages share the chat's model, the docs say so, and overrides are how to split them. If 3 fails, the overrides don't work and this design is revisited.

## Considered options

- **Keep the pins:** predictable cost and quality, at the price of an edit for every new model.
- **No pins and no overrides:** nothing to maintain, but a team can't hold a stage to a model for cost or for an independent check.
- **Overrides in each agent file's `model:` line:** as now. A new model means editing several files, which `--update` then keeps back.
- **A fallback list on each `model:` line:** VS Code accepts an ordered list, but a newer model still has to be added by hand.

## Consequences

- Cost and quality per stage are no longer fixed by Otto. They follow the picker and the admins' model policy.
- The verifier and reviewer may run on the same model family as the implementer unless `check` is set.
- When accepted, this replaces ADR 0001's "Orchestrator model" and "Stage models", and its warning against Auto. The orchestrator's warning, `payload/pipeline-instructions.md`, `doctor.sh`, `install.sh`'s next steps, the docs and the tests that expect pinned names change with it.

## Sources (checked 2026-12-29)

- **Auto model selection in VS Code:** https://code.visualstudio.com/docs/agent-customization/automatic-model-selection
- **Copilot Fusion:** https://docs.github.com/en/copilot/concepts/models/copilot-fusion
- **Custom agent file reference:** https://code.visualstudio.com/docs/agents/reference/custom-agent-file-reference
- **Subagents:** https://code.visualstudio.com/docs/agents/run/subagents
