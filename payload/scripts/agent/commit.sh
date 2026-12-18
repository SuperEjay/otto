#!/usr/bin/env bash
# Usage: commit.sh <task-id> <message-file> -- <file>...
#
# The one way agents commit (#210): the implementer (slices and review fixes)
# and the review-responder. It stages exactly the files given, commits them
# with the message file, then reads the commit's message back. Something else
# may have added a Co-authored-by trailer (VS Code's git.addAICoAuthor setting
# does, for agent commits). Otto's commits are the user's, so any
# Co-authored-by line, whatever the name and case, is taken out at once by
# amending that commit (same files, same parent, the rest of the message
# byte for byte). Nothing else is recorded yet at that point (no router
# fingerprint, no verified commit), so nothing goes stale.
#
# Refuses, committing nothing, when the current branch isn't the task's
# branch, the message file is empty or missing, or no files are given. Exits 1
# when a trailer comes back after the amend: the commit stays, and the
# message says what to change. Commits you make by hand never go through it.
set -euo pipefail
source "$(dirname "$0")/config.sh"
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

# message: HEAD's message exactly as stored (all after the header's blank line).
message() { git cat-file commit HEAD | sed '1,/^$/d'; }
TRAILER='^co-authored-by:'
if message | grep -qi "$TRAILER"; then
  clean="$(mktemp)"; trap 'rm -f "$clean"' EXIT
  { message | grep -vi "$TRAILER" || true; } > "$clean"
  # The tree was checked by the commit above, so the amend skips pre-commit.
  git commit --quiet --amend --no-verify -F "$clean"
  if message | grep -qi "$TRAILER"; then
    echo "The commit $(git rev-parse --short HEAD) still has a Co-authored-by line after taking it out: something adds it on every commit." >&2
    echo "In VS Code, add \"git.addAICoAuthor\": \"off\" to your user settings.json (scripts/agent/doctor.sh shows where), then run commit.sh again for the next commit." >&2
    exit 1
  fi
fi
echo "Committed $(git rev-parse --short HEAD): $(git log -1 --format=%s)"
