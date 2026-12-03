#!/usr/bin/env bash
# The user's waivers: one file, one format (#163, #174). Source after config.sh;
# don't run it.
#
# .work/<task>/waivers holds one "<sha><TAB><key><TAB><reason><TAB><UTC time>"
# line per waiver. Only lines for HEAD count, so a new commit cancels them. The
# hook guard keeps agents from writing it; only the user's scripts call
# waiver_add: waive-failure.sh (key: a check or a test's label) and
# waive-leak.sh (key: "leak:<pattern>").
#
#   waiver_add <task> <key> <reason>
#                                 <key> waived at HEAD, replacing an earlier
#                                 waiver of the same key at HEAD.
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

waivers_at_head() {
  local f; f="$(waiver_file "$1")"
  [ -f "$f" ] || return 0
  HEAD_SHA="$(git -C "$REPO_ROOT" rev-parse HEAD)" awk -F'\t' 'BEGIN { OFS = "\t" } $1 == ENVIRON["HEAD_SHA"] { print $2, $3 }' "$f"
}
