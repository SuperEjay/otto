#!/usr/bin/env bash
# Usage: waive-leak.sh <task-id> '<pattern>' "<reason>"
#
# YOU run this, in your own terminal, when the leak gate (#174, leak-lib.sh)
# refuses a push or a post over something that is meant to be there: a product
# word that looks like a workflow word, or an example URL the MR description
# has to show. The refusal prints the exact command, with the pattern in single
# quotes.
#
# The waiver lets that one pattern through for the task (its pushes and its
# posts), at the current commit only: any new commit cancels it, as with
# waive-failure.sh, and it goes in the same waivers file (waiver-lib.sh).
# Waiving the same pattern again at the same commit replaces its reason.
# Agents are not allowed to run this.
set -euo pipefail
source "$(dirname "$0")/config.sh"
source "$(dirname "$0")/leak-lib.sh"

usage="usage: waive-leak.sh <task-id> '<pattern>' \"<reason>\""
TASK="${1:?$usage}"; PAT="${2:?$usage}"; REASON="${3:-}"
if [ -z "${REASON//[[:space:]]/}" ]; then
  echo "A reason is required: it's kept with the waiver. $usage" >&2; exit 1
fi
if ! leak_patterns workflow env | grep -qxF -- "$PAT"; then
  echo "'$PAT' is not one of the leak gate's patterns. Copy it from the command the refusal printed." >&2; exit 1
fi
if branch="$(state_branch "$TASK" 2>/dev/null)"; then
  current="$(git -C "$REPO_ROOT" branch --show-current)"
  [ "$current" = "$branch" ] || { echo "On branch ${current:-(detached)}, expected $branch. A waiver is for the task branch's HEAD: switch to it first." >&2; exit 1; }
fi
if [ ! -t 0 ]; then
  echo "This step needs a person: run it yourself in a terminal." >&2
  exit 1
fi

waiver_add "$TASK" "leak:$PAT" "$REASON"
echo "Waived for $TASK at $(git -C "$REPO_ROOT" rev-parse --short HEAD): $PAT"
echo "  Reason: $(printf '%s' "$REASON" | tr '\t\n' '  ')"
echo "It counts until the next commit. Push or post again."
