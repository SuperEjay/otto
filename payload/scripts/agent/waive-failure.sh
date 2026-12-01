#!/usr/bin/env bash
# Usage: waive-failure.sh <task-id> <check-or-test> "<reason>"
#
# YOU run this, in your own terminal, when a failing test blocks the ship gate
# and you know it isn't this branch's doing, but Otto can't prove it by running
# the base branch (#163, ADR 0008). run-checks.sh prints the exact command when
# it can't compare.
#
# <check-or-test> is one of:
#   unit, integration or e2e   every failure in that check. The only choice
#                              when run-checks.sh couldn't read any test names.
#   a test's label             exactly as run-checks.sh printed it after
#                              "<check>: ", e.g. "tests/CartTest.php > it totals",
#                              or just the name when it printed no file.
# lint and types can't be waived: they always block.
#
# The waiver is for the current commit only: any new commit cancels it, as
# with evidence approval. Waiving the same thing again at the same commit
# replaces its reason. Then run run-checks.sh <task-id> all again (or let the
# verifier): a waived failure prints WAIVED and lands in verification.md and
# the MR description with your reason. Agents are not allowed to run this.
set -euo pipefail
source "$(dirname "$0")/config.sh"
source "$(dirname "$0")/baseline-lib.sh"

usage='usage: waive-failure.sh <task-id> <check-or-test> "<reason>"'
TASK="${1:?$usage}"; KEY="${2:?$usage}"; REASON="${3:-}"
if [ -z "${REASON//[[:space:]]/}" ]; then
  echo "A reason is required: it goes into verification.md and the MR description. $usage" >&2; exit 1
fi
case "$KEY" in
  lint|types) echo "$KEY can't be waived: lint and type errors always block (ADR 0008)." >&2; exit 1 ;;
esac
case "$KEY" in
  *$'\t'*|*$'\n'*) echo "The test name has a tab or a line break in it, so it can't be waived by name. Waive its whole check instead." >&2; exit 1 ;;
esac
if state_is_review "$TASK"; then
  echo "$TASK is an MR review: nothing is verified or shipped there, so there's nothing to waive." >&2; exit 1
fi
if branch="$(state_branch "$TASK" 2>/dev/null)"; then
  current="$(git -C "$REPO_ROOT" branch --show-current)"
  [ "$current" = "$branch" ] || { echo "On branch ${current:-(detached)}, expected $branch. A waiver is for the task branch's HEAD: switch to it first." >&2; exit 1; }
fi
if [ ! -t 0 ]; then
  echo "This step needs a person: run it yourself in a terminal." >&2
  exit 1
fi

waiver_add "$TASK" "$KEY" "$REASON"
echo "Waived for $TASK at $(git -C "$REPO_ROOT" rev-parse --short HEAD): $KEY"
echo "  Reason: $(printf '%s' "$REASON" | tr '\t\n' '  ')"
echo "It counts until the next commit. Run scripts/agent/run-checks.sh $TASK all again (or let the verifier)."
