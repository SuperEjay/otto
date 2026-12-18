#!/usr/bin/env bash
# The leak gate (#174): workflow words and environment details never leave the
# machine. Source after config.sh; don't run it. pipeline-instructions.md has
# the written rules ("Workflow words stay in .work/", "Posting to ClickUp and
# GitLab"); this is where they are enforced.
#
# Two groups of extended regular expressions (grep -E), case-sensitive:
#   workflow   the built-in list below, plus LEAK_WORKFLOW_PATTERNS from .agent.env
#   env        the built-in list below, plus LEAK_ENV_PATTERNS from .agent.env
# Each extra key holds one pattern per line. The built-ins can't be removed:
# a false hit is let through with the user's waiver.
#
# Where each group is checked:
#   a push (the ship gate)   workflow words in the branch's added lines and new
#                            file names (merge-base with origin/$BASE_BRANCH to
#                            HEAD), its commit messages and the branch name.
#                            Environment details are fine in code: config
#                            defaults and tests need them.
#   posted text              both groups: the MR title and description, thread
#                            replies, review threads, ClickUp comments and
#                            attached text files (clickup.sh attach, #182).
#                            The text is posted as scanned: Otto adds no
#                            prefix (#206). A review thread's
#                            "**<severity> · <category>**" header goes on
#                            after the scan.
#
#   leak_patterns <group>...      the patterns of those groups, one per line
#   leak_scan_text <where> <group>...
#                                 the hits in the text on stdin
#   leak_scan_push                the hits in what pushing the current branch
#                                 would publish. Status 2 (and why, on stderr)
#                                 when there's no merge-base to scan from.
#   leak_check_push <task>        leak_scan_push, less what the user waived at
#                                 HEAD. Status 1 with the hits and what to do on
#                                 stderr when any are left.
#   leak_check_post <task> <label> <file>
#                                 the same for text about to be posted.
#
# A hit is one "<where><TAB><pattern><TAB><the line>" line. <where> is
# "<file>:<line>", "file name", "commit <short sha>", "branch name" or
# "<label>:<line>" for posted text.
#
# The waiver: the user runs waive-leak.sh <task> '<pattern>' "<reason>", which
# writes the key "leak:<pattern>" to the task's waivers (waiver-lib.sh). It lets
# that pattern through for the task, at that commit only.
# shellcheck disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/waiver-lib.sh"

_LEAK_WORKFLOW='\bAC-[0-9]
\bCR-[0-9]
\bS-[0-9]
\bD-[0-9]
\.work/
plan\.md
requirements\.md
verification\.md
code-review\.md
tech-debt\.md
evidence\.md
mr\.md
review\.json
AGENTS\.md
\.agent\.md
\b[Ii]mplementer\b
\b[Vv]erifier\b
\b[Ss]hipper\b
\b[Rr]eview-responder\b
\b[Gg]ap-checker\b
fix\(review\)'

_LEAK_ENV='localhost:
127\.0\.0\.1
/home/
/Users/
/tmp/
pk_[A-Za-z0-9]'

leak_patterns() {
  local g
  for g in $*; do
    case "$g" in
      workflow) printf '%s\n%s\n' "$_LEAK_WORKFLOW" "${LEAK_WORKFLOW_PATTERNS:-}" ;;
      env)      printf '%s\n%s\n' "$_LEAK_ENV" "${LEAK_ENV_PATTERNS:-}" ;;
    esac
  done | grep -v '^[[:space:]]*$' || true
}

# _leak_scan_records <records> <group>...: the hits in a file of
# "<where><TAB><text>" lines, in the order of the lines.
_leak_scan_records() {
  local rec="$1" pat; shift
  cut -f2- "$rec" > "$rec.text"
  while IFS= read -r pat; do
    grep -nE -e "$pat" "$rec.text" | cut -d: -f1 > "$rec.hits" || true
    [ -s "$rec.hits" ] || continue
    PAT="$pat" awk -F'\t' 'BEGIN { OFS = "\t" }
      FILENAME == ARGV[1] { hit[$1] = 1; next }
      FNR in hit { where = $1; sub(/^[^\t]*\t/, ""); print FNR, where, ENVIRON["PAT"], $0 }' "$rec.hits" "$rec"
  done < <(leak_patterns "$@") | sort -t "$(printf '\t')" -k1,1n -s | cut -f2-
  rm -f "$rec.text" "$rec.hits"
}

leak_scan_text() {
  local where="$1" rec; shift
  rec="$(mktemp)"
  WHERE="$where" awk '{ print ENVIRON["WHERE"] ":" NR "\t" $0 }' > "$rec"
  _leak_scan_records "$rec" "$@"
  rm -f "$rec"
}

leak_scan_push() {
  local base branch rec c short
  if ! base="$(git -C "$REPO_ROOT" merge-base HEAD "origin/$BASE_BRANCH" 2>/dev/null)"; then
    echo "Can't find where this branch left origin/$BASE_BRANCH (git fetch origin $BASE_BRANCH?), so it can't be checked for workflow words. Not pushing." >&2
    return 2
  fi
  rec="$(mktemp)"
  {
    # The added lines, "<file>:<line>": only lines a hunk counts as added.
    git -C "$REPO_ROOT" -c core.quotePath=false diff --no-color --no-ext-diff --src-prefix=a/ --dst-prefix=b/ -U0 "$base" HEAD |
      awk '
        /^@@/ { split($2, o, ","); split($3, n, ","); ln = substr(n[1], 2) + 0
                del = (o[2] == "") ? 1 : o[2] + 0; add = (n[2] == "") ? 1 : n[2] + 0; next }
        add > 0 || del > 0 {
          c = substr($0, 1, 1)
          if (c == "+") { print file ":" ln "\t" substr($0, 2); ln++; add-- }
          else if (c == "-") del--
          next }
        /^\+\+\+ / { file = $0; sub(/^\+\+\+ (b\/)?/, "", file) }'
    git -C "$REPO_ROOT" -c core.quotePath=false diff --name-only --diff-filter=AR "$base" HEAD | awk '{ print "file name\t" $0 }'
    for c in $(git -C "$REPO_ROOT" rev-list --reverse "$base..HEAD"); do
      short="$(git -C "$REPO_ROOT" rev-parse --short "$c")"
      git -C "$REPO_ROOT" log -1 --format=%B "$c" | SHORT="$short" awk 'NF { print "commit " ENVIRON["SHORT"] "\t" $0 }'
    done
    branch="$(git -C "$REPO_ROOT" branch --show-current)"
    [ -z "$branch" ] || printf 'branch name\t%s\n' "$branch"
  } > "$rec"
  _leak_scan_records "$rec" workflow
  rm -f "$rec"
}

# _leak_unwaived <task>: the hits on stdin, less the patterns waived at HEAD.
_leak_unwaived() {
  local waived
  waived="$(waivers_at_head "$1" | awk -F'\t' 'index($1, "leak:") == 1 { print substr($1, 6) }')"
  WAIVED="$waived" awk -F'\t' '
    BEGIN { n = split(ENVIRON["WAIVED"], w, "\n"); for (i = 1; i <= n; i++) if (w[i] != "") ok[w[i]] = 1 }
    $0 != "" && !($2 in ok)'
}

# _leak_report <task> <hits>: the hits, then how to fix or waive each pattern.
_leak_report() {
  local task="$1" hits="$2" pat
  printf '%s\n' "$hits" | awk -F'\t' '{ t = $3; if (length(t) > 120) t = substr(t, 1, 117) "..."; printf "  %s  %s  %s\n", $1, $2, t }' >&2
  echo "If one of them is meant to be there, ask the user. Only they can let a pattern through, for this commit only:" >&2
  printf '%s\n' "$hits" | cut -f2 | awk '!seen[$0]++' | while IFS= read -r pat; do
    printf "  scripts/agent/waive-leak.sh %s '%s' \"<reason>\"\n" "$task" "${pat//\'/\'\\\'\'}" >&2
  done
}

leak_check_push() {
  local hits
  hits="$(leak_scan_push)" || return 1
  hits="$(printf '%s\n' "$hits" | _leak_unwaived "$1")"
  [ -n "$hits" ] || return 0
  echo "Not pushing: workflow words would leave the machine (pipeline-instructions.md, \"Workflow words stay in .work/\"):" >&2
  _leak_report "$1" "$hits"
  echo "Otherwise fix each one: reword the line or rename the file, reword the commit message (git commit --amend, or git rebase -i for an older one), then run scripts/agent/run-checks.sh $1 all again. A branch name only the user can change." >&2
  return 1
}

leak_check_post() {
  local task="$1" label="$2" file="$3" hits
  hits="$(leak_scan_text "$label" workflow env < "$file" | _leak_unwaived "$task")"
  [ -n "$hits" ] || return 0
  echo "Not posting $label: it has workflow words or environment details (pipeline-instructions.md, \"Workflow words stay in .work/\" and \"Posting to ClickUp and GitLab\"):" >&2
  _leak_report "$task" "$hits"
  echo "Otherwise reword the text and post again." >&2
  return 1
}
