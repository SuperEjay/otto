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
#     ## <path>    one per file: its diff in a ```diff block (a longer fence
#                  when the diff has a run of backticks, so it can't close it)
#   Returns 1, writing nothing, when the target branch can't be read.

changes_write() {
  local base target tmp="$2.tmp"
  base="$(review_base "$1" --full)" || return 1
  base="${base%% *}"
  target="$(review_target "$1")"
  {
    printf '# Changes: %s\n' "$1"
    printf 'Branch `%s` against `origin/%s` (from `%s`) at `%s`. Written by scripts/agent/next-stage.sh each time it shows the pre-ship stop. Local only: never posted.\n' \
      "$(git rev-parse --abbrev-ref HEAD)" "$target" "$(git rev-parse --short "$base")" "$(git rev-parse --short HEAD)"
    printf '\n## Commits\n'
    git log --reverse --format='- `%h` %s' "$base..HEAD"
    printf '\n## Files\n'
    git diff --stat=200 -M "$base" HEAD | _changes_fenced ""
    git diff -M "$base" HEAD | awk '
      function flush(   i, n, f) {
        if (!k) return
        n = 3; if (ticks >= n) n = ticks + 1
        f = ""; for (i = 0; i < n; i++) f = f "`"
        print ""; print "## " name; print f "diff"
        for (i = 1; i <= k; i++) print buf[i]
        print f; k = 0; ticks = 0
      }
      function longest(s,   m) {
        while (match(s, /`+/)) { if (RLENGTH > m) m = RLENGTH; s = substr(s, RSTART + RLENGTH) }
        return m
      }
      /^diff --git / { flush(); name = $0; sub(/^.* b\//, "", name) }
      { buf[++k] = $0; t = longest($0); if (t > ticks) ticks = t }
      END { flush() }'
  } > "$tmp" || { rm -f "$tmp"; return 1; }
  mv "$tmp" "$2"
}

# _changes_fenced <lang>: stdin in a fenced block, its fence longer than any run
# of backticks inside.
_changes_fenced() {
  awk -v lang="$1" '
    { buf[++k] = $0; s = $0
      while (match(s, /`+/)) { if (RLENGTH > m) m = RLENGTH; s = substr(s, RSTART + RLENGTH) } }
    END { n = 3; if (m >= n) n = m + 1; f = ""; for (i = 0; i < n; i++) f = f "`"
          print f lang; for (i = 1; i <= k; i++) print buf[i]; print f }'
}
