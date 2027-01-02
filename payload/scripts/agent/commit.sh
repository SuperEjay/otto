#!/usr/bin/env bash
# Usage: commit.sh <task-id> <message-file> -- <file>...
#
# The one way agents commit (#210): the implementer (slices and review fixes)
# and the review-responder. It stages exactly the files given, commits them
# with the message file, then takes out any Co-authored-by line something else
# added (commit-lib.sh, shared with sync-task.sh). Nothing else is recorded yet
# at that point (no router fingerprint, no verified commit), so nothing goes stale.
#
# Refuses, committing nothing, when the current branch isn't the task's
# branch, the message file is empty or missing, or no files are given. Exits 1
# when a trailer comes back after the amend: the commit stays, and the
# message says what to change. Commits you make by hand never go through it.
set -euo pipefail
source "$(dirname "$0")/config.sh"
source "$(dirname "$0")/commit-lib.sh"
require git

USAGE="usage: commit.sh <task-id> <message-file> -- <file>..."
[ $# -ge 4 ] && [ "$3" = -- ] || { echo "$USAGE" >&2; exit 1; }
TASK="$1"; MSG="$2"; shift 3
[ -s "$MSG" ] || { echo "The commit message file is empty or missing: $MSG. Write the message to a file first." >&2; exit 1; }

branch="$(state_branch "$TASK")" || exit 1
current="$(git symbolic-ref --quiet --short HEAD || true)"
if [ "$current" != "$branch" ]; then
  echo "You're on ${current:-a detached HEAD}, not $TASK's branch $branch. Nothing committed: switch to $branch first." >&2
  exit 1
fi

git add -- "$@"
git commit --quiet -F "$MSG" -- "$@"

commit_strip_coauthors || exit 1
echo "Committed $(git rev-parse --short HEAD): $(git log -1 --format=%s)"
