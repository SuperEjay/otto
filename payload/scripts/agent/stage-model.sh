#!/usr/bin/env bash
# Prints the model the team set in .agent.env for a stage's group, or nothing:
# the stage then follows the model picker (ADR 0012). The orchestrator names
# what this prints on its subagent call. The name isn't checked: a script can't
# tell which models the Copilot plan has.
# Usage: scripts/agent/stage-model.sh <agent>
set -euo pipefail
# shellcheck disable=SC1091
source "$(dirname "$0")/config.sh"

case "${1:-}" in
  requirements|planner)                             model="$MODEL_DEEP" ;;
  implementer|evidence|review-responder)            model="$MODEL_BUILD" ;;
  verifier|reviewer)                                model="$MODEL_CHECK" ;;
  shipper)                                          model="$MODEL_CHEAP" ;;
  *) echo "Usage: scripts/agent/stage-model.sh <stage agent>. Not a stage agent: '${1:-}'" >&2; exit 1 ;;
esac
model="${model%$'\r'}"
[ -z "$model" ] || printf '%s\n' "$model"
