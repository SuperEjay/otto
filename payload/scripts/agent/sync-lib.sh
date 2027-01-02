#!/usr/bin/env bash
# The record of a task's syncs (#247, GLOSSARY "Sync"): .work/<task-id>/sync.md,
# which merges of the base branch sync-task.sh started, and the files that had
# conflicts in each. Git forgets those files once they're staged. Only this file
# knows the format; sync-task.sh writes it, and next-stage.sh reads it for the
# sync stop and to say which merge is in progress. Source it after config.sh;
# don't run it. It runs git in the current directory: the task's checkout.
#
#   sync_merging                  the commit being merged into HEAD; status 1
#                                 when no merge is in progress
#   sync_ours <task>              status 0 when the merge in progress is the one
#                                 the task's last sync started
#   sync_begin <task>             record a merge of this commit into HEAD, before
#              <merged sha>       it starts
#   sync_add_conflicts <task>     add the file names on stdin to the last merge
#   sync_conflicts <task> <merged sha>
#                                 the files that had conflicts when that commit
#                                 was merged, one per line
#   sync_drop <task>              forget the last merge: cancelled, or never begun
#
# A merge is one "Merge: <merged sha> into <HEAD before it>" line, then a
# "- <file>" line for each conflict. It's found by the merge commit's second
# parent, so it holds however the merge was committed.

_sync_file() { echo "$(task_dir "$1")/sync.md"; }

sync_merging() { git rev-parse --quiet --verify MERGE_HEAD; }

sync_ours() {
  local merging file
  merging="$(sync_merging)" || return 1
  file="$(_sync_file "$1")"
  [ -f "$file" ] || return 1
  [ "$(grep '^Merge: ' "$file" | tail -n1)" = "Merge: $merging into $(git rev-parse HEAD)" ]
}

sync_begin() {
  local file; file="$(_sync_file "$1")"
  [ -f "$file" ] || printf '# Merges of the base branch: %s\nWritten by scripts/agent/sync-task.sh. Do not edit it.\n' "$1" > "$file"
  printf 'Merge: %s into %s\n' "$2" "$(git rev-parse HEAD)" >> "$file"
}

sync_add_conflicts() { sed 's/^/- /' >> "$(_sync_file "$1")"; }

sync_conflicts() {
  local file; file="$(_sync_file "$1")"
  [ -f "$file" ] || return 0
  awk -v m="Merge: $2 into " '
    /^Merge: / { on = (index($0, m) == 1); if (on) files = ""; next }
    on && /^- / { files = files substr($0, 3) "\n" }
    END { printf "%s", files }' "$file"
}

sync_drop() {
  local file; file="$(_sync_file "$1")"
  [ -f "$file" ] || return 0
  awk '{ line[NR] = $0 } /^Merge: / { last = NR }
       END { for (i = 1; i <= NR && (!last || i < last); i++) print line[i] }' "$file" > "$file.tmp"
  if grep '^Merge: ' "$file.tmp" > /dev/null; then mv "$file.tmp" "$file"; else rm -f "$file.tmp" "$file"; fi
}
