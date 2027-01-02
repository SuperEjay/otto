#!/usr/bin/env bash
# Otto's commits are the user's (#210): what commit.sh and sync-task.sh share
# to keep Co-authored-by lines out of them. Source it; don't run it. It runs
# git in the current directory.
#
#   commit_strip_coauthors   HEAD was just made by a pipeline script. Something
#                            else may have added a Co-authored-by trailer (VS
#                            Code's git.addAICoAuthor setting does, for agent
#                            commits). Any Co-authored-by line, whatever the
#                            name and case, is taken out by amending that commit
#                            (same files, same parents, so a merge stays a
#                            merge, the rest of the message byte for byte).
#                            Status 1, with what to change on stderr, when a
#                            trailer comes back after the amend: the commit stays.
# Call it before anything records the commit (a router fingerprint, the
# verified commit), so nothing goes stale.

# _commit_message: HEAD's message exactly as stored (all after the header's blank line).
_commit_message() { git cat-file commit HEAD | sed '1,/^$/d'; }

commit_strip_coauthors() {
  local trailer='^co-authored-by:' clean rc=0
  _commit_message | grep -i "$trailer" > /dev/null || return 0
  clean="$(mktemp)"
  { _commit_message | grep -vi "$trailer" || true; } > "$clean"
  # The tree was checked by the commit itself, so the amend skips pre-commit.
  git commit --quiet --amend --no-verify -F "$clean" || rc=1
  rm -f "$clean"
  [ "$rc" -eq 0 ] || return 1
  _commit_message | grep -i "$trailer" > /dev/null || return 0
  echo "The commit $(git rev-parse --short HEAD) still has a Co-authored-by line after taking it out: something adds it on every commit." >&2
  echo "In VS Code, add \"git.addAICoAuthor\": \"off\" to your user settings.json (scripts/agent/doctor.sh shows where), before the next commit." >&2
  return 1
}
