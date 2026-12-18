#!/usr/bin/env bash
# changes.md (#211): the branch's code, for the user to review at the pre-ship
# stop, written by next-stage.sh each time it shows that stop. It's made from
# HEAD, which the stop's fingerprint already covers, so it isn't part of the
# fingerprint, and it's local only: never posted, so the leak gate doesn't
# read it. Sourced by next-stage.sh, after config.sh and review-lib.sh; runs
# git in the current directory.
#
#   changes_write <task> <file>   writes <file>:
#     ## Commits   one line per commit since the branch left origin/<target>,
#                  oldest first: "- `<short sha>` <subject>"
#     ## Files     git diff --stat for the whole branch
#     ## <path>    one per file: its diff in a ```diff block
#   Each block's fence is longer than any run of backticks inside it, so a
#   diff can't close it. When the target branch can't be read or git fails,
#   <file> says so instead, and it returns 1.

changes_write() {
  local base target tmp="$2.tmp"
  target="$(review_target "$1")"
  if base="$(review_base "$1" --full)" && _changes_body "$1" "${base%% *}" "$target" > "$tmp"; then
    mv "$tmp" "$2"; return 0
  fi
  rm -f "$tmp"
  printf "# Changes: %s\nThe diff against origin/%s (the base branch) can't be written here. Run git fetch origin, then scripts/agent/next-stage.sh %s.\n" \
    "$1" "$target" "$1" > "$2"
  return 1
}

# _changes_body <task> <base sha> <target>: changes.md on stdout; 1 if git fails.
_changes_body() {
  printf '# Changes: %s\n' "$1"
  printf 'Branch `%s` against `origin/%s` (from `%s`) at `%s`. Written by scripts/agent/next-stage.sh each time it shows the pre-ship stop. Local only: never posted.\n' \
    "$(git rev-parse --abbrev-ref HEAD)" "$3" "$(git rev-parse --short "$2")" "$(git rev-parse --short HEAD)" || return 1
  printf '\n## Commits\n'
  git log --reverse --format='- `%h` %s' "$2..HEAD" || return 1
  printf '\n## Files\n'
  git diff --stat=200 -M "$2" HEAD | _changes_fence whole || return 1
  git -c core.quotePath=false diff -M "$2" HEAD | _changes_fence per-file || return 1
}

# _changes_fence <whole|per-file>: stdin in fenced blocks. whole: one plain
# block. per-file: a "## <path>" heading and a ```diff block per "diff --git"
# section; the path is the new one ("rename to", "+++ b/"), or for a change in
# place the half of "a/<p> b/<p>" both sides share.
_changes_fence() {
  awk -v mode="$1" '
    function flush(   i, m, s, f) {
      if (!k) return
      m = 2
      for (i = 1; i <= k; i++) { s = buf[i]; while (match(s, /`+/)) { if (RLENGTH > m) m = RLENGTH; s = substr(s, RSTART + RLENGTH) } }
      f = ""; for (i = 0; i <= m; i++) f = f "`"
      if (mode == "per-file") { print ""; print "## " name; print f "diff" } else print f
      for (i = 1; i <= k; i++) print buf[i]
      print f; k = 0
    }
    mode == "per-file" && /^diff --git a\// {
      flush(); rest = substr($0, 14); n = (length(rest) - 3) / 2; name = rest
      if (n == int(n) && substr(rest, n + 1, 3) == " b/" && substr(rest, 1, n) == substr(rest, n + 4)) name = substr(rest, 1, n)
    }
    mode == "per-file" && k < 4 && /^rename to / { name = substr($0, 11) }
    mode == "per-file" && /^\+\+\+ b\// && !hunk { name = substr($0, 7); sub(/\t$/, "", name) }   # git ends a path with a space in it with a tab
    mode == "per-file" && /^@@ / { hunk = 1 }
    mode == "per-file" && /^diff --git / { hunk = 0 }
    { buf[++k] = $0 }
    END { flush() }'
}
