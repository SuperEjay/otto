#!/usr/bin/env bash
# The user's waivers: one file, one format (#163, #174). Source after config.sh;
# don't run it.
#
# .work/<task>/waivers holds one "<sha><TAB><key><TAB><reason><TAB><UTC time>"
# line per waiver. Only lines for HEAD count, so a new commit cancels them. The
# hook guard keeps agents from writing it; only the user's scripts grant
# waivers: waive-failure.sh (key: a check or a test's label) and waive-leak.sh
# (key: "leak:<pattern>"). Each checks its own keys, then calls waiver_grant.
#
#   waiver_grant <task> <key> <reason>
#                                 the user's step (#183). Refuses, with why on
#                                 stderr and status 1: a blank reason, a
#                                 checkout other than the task's branch (when
#                                 it has one), or no terminal on stdin (an
#                                 agent). Otherwise waiver_add, then prints
#                                 what was waived, the reason, and that it
#                                 lasts until the next commit.
#   waiver_add <task> <key> <reason>
#                                 <key> waived at HEAD, replacing an earlier
#                                 waiver of the same key at HEAD. No checks:
#                                 call waiver_grant.
#   waivers_at_head <task>        the waivers that count now, "<key><TAB><reason>".
waiver_file() { echo "$(task_dir "$1")/waivers"; }

waiver_add() {
  local f head reason
  f="$(waiver_file "$1")"; head="$(git -C "$REPO_ROOT" rev-parse HEAD)"
  reason="$(printf '%s' "$3" | tr '\t\n' '  ')"
  mkdir -p "$(dirname "$f")"
  if [ -f "$f" ]; then
    HEAD_SHA="$head" KEY="$2" awk -F'\t' '!($1 == ENVIRON["HEAD_SHA"] && $2 == ENVIRON["KEY"])' "$f" > "$f.tmp"
  else
    : > "$f.tmp"
  fi
  printf '%s\t%s\t%s\t%s\n' "$head" "$2" "$reason" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$f.tmp"
  mv "$f.tmp" "$f"
}

waiver_grant() {
  local task="$1" key="$2" reason="${3:-}" branch current
  if [ -z "${reason//[[:space:]]/}" ]; then
    echo "A reason is required: it's kept with the waiver." >&2; return 1
  fi
  if branch="$(state_branch "$task" 2>/dev/null)"; then
    current="$(git -C "$REPO_ROOT" branch --show-current)"
    if [ "$current" != "$branch" ]; then
      echo "On branch ${current:-(detached)}, expected $branch. A waiver is for the task branch's HEAD: switch to it first." >&2; return 1
    fi
  fi
  if [ ! -t 0 ]; then
    echo "This step needs a person: run it yourself in a terminal." >&2; return 1
  fi
  waiver_add "$task" "$key" "$reason"
  echo "Waived for $task at $(git -C "$REPO_ROOT" rev-parse --short HEAD): $key"
  echo "  Reason: $(printf '%s' "$reason" | tr '\t\n' '  ')"
  echo "It counts until the next commit."
}

waivers_at_head() {
  local f; f="$(waiver_file "$1")"
  [ -f "$f" ] || return 0
  HEAD_SHA="$(git -C "$REPO_ROOT" rev-parse HEAD)" awk -F'\t' 'BEGIN { OFS = "\t" } $1 == ENVIRON["HEAD_SHA"] { print $2, $3 }' "$f"
}
