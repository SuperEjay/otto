#!/usr/bin/env bash
# Usage: review-signals.sh <task-id> [--full]
#        review-signals.sh <task-id> --mark-reviewed
#
# Collects cheap, mechanical review signals into .work/<task-id>/review-signals.md,
# so the code reviewer reads a short report plus targeted diffs instead of
# scanning everything. Signals are leads, not verdicts.
#
# The first run covers the whole branch (merge-base with origin/BASE_BRANCH..HEAD).
# After --mark-reviewed, later runs cover only commits since that review (a
# "delta" review of the fixes), unless the target branch was merged in since:
# then the whole branch again. --full forces the whole branch too.
#
# For an MR review (task mr-<iid>, ADR 0003) it works in the review worktree:
# the MR's head against its target branch (origin/<target>), then the commits
# since the last review. --mark-reviewed records the MR's head. Lockfiles and
# generated files (MR_REVIEW_SKIP_PATTERN) don't count in an MR review, as in
# the router's focus stop. The range is the review range (review-lib.sh).
set -uo pipefail
source "$(dirname "$0")/config.sh"
source "$(dirname "$0")/review-lib.sh"

TASK="${1:?usage: review-signals.sh <task-id> [--full|--mark-reviewed]}"
MODE="${2:-}"
REVIEWED_SHA="$(state_reviewed_sha "$TASK")" || exit 1
OUT="$(task_dir "$TASK")/review-signals.md"   # absolute: it's written after the cd below
TARGET="$(review_target "$TASK")" || exit 1; WHAT="branch"; MR=""
if state_is_review "$TASK"; then
  WT="$(review_worktree "$TASK")"
  cd "$WT" 2>/dev/null || { echo "No review worktree for $TASK. Run /review-mr ${TASK#mr-} first." >&2; exit 1; }
  WHAT="MR"; MR=1
fi

if [ "$MODE" = "--mark-reviewed" ]; then
  state_set_reviewed_sha "$TASK" "$(git rev-parse HEAD)" || exit 1
  echo "Marked $(git rev-parse --short HEAD) as reviewed."
  exit 0
fi

: "${REVIEW_TEST_PATTERN:=(\.|_)(test|spec)\.|/__tests__/|/tests?/|/e2e/}"
: "${REVIEW_MIGRATION_PATTERN:=migration|migrate|schema\.(sql|prisma)}"
: "${REVIEW_LARGE_FILE_LINES:=400}"
: "${REVIEW_MAX_PER_FLAG:=15}"

# A delta only when the reviewed head is still in this history and the target
# wasn't merged in since: after a force-push, a rebase or such a merge, the
# whole branch is reviewed again.
if ! read -r BASE KIND <<<"$(review_base "$TASK" "$MODE")" || [ -z "$BASE" ]; then
  if [ -n "$MR" ]; then
    echo "Can't work out the review range: origin/$TARGET (its target branch) can't be read here. Run /review-mr ${TASK#mr-} again to fetch it." >&2
  else
    echo "Can't work out the review range: origin/$TARGET can't be read here. Run git fetch origin, then try again." >&2
  fi
  exit 1
fi
if [ "$KIND" = delta ]; then
  SCOPE="delta since last review ($(git rev-parse --short "$BASE"))"
else
  SCOPE="full $WHAT vs origin/$TARGET"
fi

RANGE="$BASE..HEAD"

# PATHS: in an MR review, the files that count (review_files); empty: all.
PATHS=(); SKIPPED=0
if [ -n "$MR" ]; then
  while IFS= read -r f; do [ -n "$f" ] && PATHS+=("$f"); done <<<"$(review_files "$TASK" "$MODE")"
  SKIPPED=$(( $(git diff --name-only "$RANGE" | grep -c .) - ${#PATHS[@]} ))
fi
# rdiff <git diff options>: git diff over the range, only the files that count.
rdiff() {
  if [ "${#PATHS[@]}" -gt 0 ]; then GIT_LITERAL_PATHSPECS=1 git diff "$@" "$RANGE" -- "${PATHS[@]}"; else git diff "$@" "$RANGE"; fi
}
NOT_COUNTED=""
[ "$SKIPPED" -gt 0 ] && NOT_COUNTED="Not counted: $SKIPPED lockfiles/generated files (MR_REVIEW_SKIP_PATTERN)."

if [ -z "$(git diff --name-only "$RANGE")" ] || { [ -n "$MR" ] && [ "${#PATHS[@]}" -eq 0 ]; }; then
  printf '# Review signals: %s\n\nNo changes in %s (%s).\n' "$TASK" "$RANGE" "$SCOPE" > "$OUT"
  [ -n "$NOT_COUNTED" ] && printf '\n%s\n' "$NOT_COUNTED" >> "$OUT"
  echo "No changes to review in $SCOPE."
  exit 0
fi

# Added lines as "file:line:content", from a zero-context diff.
added_lines() {
  rdiff -U0 --no-color | awk '
    /^\+\+\+ b\// { file = substr($0, 7); next }
    /^\+\+\+ /    { file = ""; next }
    /^@@/         { if (match($0, /\+[0-9]+/)) ln = substr($0, RSTART + 1, RLENGTH - 1) + 0; next }
    /^\+/         { if (file != "") print file ":" ln ":" substr($0, 2); ln++; next }'
}

flag() {   # flag "<title>" "<regex>" [exclude-tests]
  local hits
  hits="$(added_lines | grep -E -- "$2" || true)"
  if [ "${3:-}" = "exclude-tests" ]; then hits="$(printf '%s\n' "$hits" | grep -vE "^[^:]*($REVIEW_TEST_PATTERN)" || true)"; fi
  hits="$(printf '%s\n' "$hits" | sed '/^$/d')"
  [ -z "$hits" ] && return
  local n; n="$(printf '%s\n' "$hits" | wc -l | tr -d ' ')"
  echo "### $1 ($n)"
  printf '%s\n' "$hits" | head -n "$REVIEW_MAX_PER_FLAG" | cut -c1-200 | sed 's/^/- /'
  [ "$n" -gt "$REVIEW_MAX_PER_FLAG" ] && echo "- … $((n - REVIEW_MAX_PER_FLAG)) more"
  echo
}

{
  echo "# Review signals: $TASK"
  echo
  echo "Scope: $SCOPE · \`$(git rev-parse --short "$BASE")..$(git rev-parse --short HEAD)\` · $(rdiff --shortstat | sed 's/^ //')"
  echo
  [ -n "$NOT_COUNTED" ] && { echo "$NOT_COUNTED"; echo; }
  echo "## Changed files (most churn first)"
  echo
  echo "| File | + | − | Lines now | Notes |"
  echo "|---|---|---|---|---|"
  rdiff --numstat | sort -k1,1nr -k2,2nr | while read -r add del path; do
    notes=""; lines="-"
    if [ -f "$path" ]; then
      lines="$(wc -l < "$path" | tr -d ' ')"
      [ "$lines" -ge "$REVIEW_LARGE_FILE_LINES" ] && notes="large file"
    else
      notes="deleted"
    fi
    echo "$path" | grep -qE "$REVIEW_TEST_PATTERN" && notes="${notes:+$notes, }test"
    echo "$path" | grep -qiE "$REVIEW_MIGRATION_PATTERN" && notes="${notes:+$notes, }**migration**"
    echo "| \`$path\` | $add | $del | $lines | $notes |"
  done
  echo

  echo "## Source changed without a matching test change"
  echo
  changed="$(rdiff --name-only --diff-filter=AM)"
  tests="$(printf '%s\n' "$changed" | grep -E "$REVIEW_TEST_PATTERN" || true)"
  untested=0
  while read -r f; do
    [ -z "$f" ] && continue
    echo "$f" | grep -qE "$REVIEW_TEST_PATTERN" && continue
    case "$f" in *.md|*.json|*.yml|*.yaml|*.lock|*.css|*.scss|*.svg|*.png) continue ;; esac
    stem="$(basename "$f")"; stem="${stem%%.*}"
    if ! printf '%s\n' "$tests" | grep -q -- "$stem"; then
      echo "- \`$f\`"; untested=$((untested + 1))
    fi
  done <<<"$changed"
  [ "$untested" -eq 0 ] && echo "_None: every changed source file has a test change with a matching name._"
  echo

  echo "## Red flags in added lines"
  echo
  flags="$(
    flag "Leftover TODO / FIXME / HACK" '(TODO|FIXME|HACK|XXX)'
    flag "Debug output" '(console\.(log|debug|trace)|debugger;|print\(|var_dump|dd\()' exclude-tests
    flag "Focused or skipped tests" '(\.only\(|\.skip\(|\bxit\(|\bxdescribe\(|\bfit\(|\bfdescribe\()'
    flag "Type or lint suppressions" '(@ts-ignore|@ts-expect-error|@ts-nocheck|eslint-disable|: any\b|as any\b|# type: ignore|noqa)'
    flag "Possible secret or credential" '(([Pp]ass(word|wd)|[Ss]ecret|[Aa][Pp][Ii][_-]?[Kk][Ee][Yy]|[Aa]ccess[_-]?[Tt]oken|[Pp]rivate[_-]?[Kk]ey|[Cc]lient[_-]?[Ss]ecret)["'"'"']?[[:space:]]*[:=][[:space:]]*["'"'"'][^"'"'"']{6,}|(sk|pk|rk)_(live|test)_[A-Za-z0-9]{8,}|AKIA[0-9A-Z]{16}|gh[pousr]_[A-Za-z0-9]{20,}|glpat-[A-Za-z0-9_-]{20,})'
    flag "Hard-coded URL or host" '(https?://[a-zA-Z0-9.-]+(:[0-9]+)?)' exclude-tests
    flag "Swallowed errors" '(catch[[:space:]]*(\([^)]*\))?[[:space:]]*\{[[:space:]]*\}|except:[[:space:]]*pass|\.catch\(\(\)[[:space:]]*=>[[:space:]]*(\{\}|null|undefined)\))'
    flag "Timing hacks" '(setTimeout\(|sleep\(|waitForTimeout\()'
  )"
  if [ -n "$flags" ]; then printf '%s\n\n' "$flags"; else echo "_None found._"; echo; fi

  if rdiff --name-only | grep -qE '(^|/)package\.json$'; then
    echo "## Dependency changes (package.json)"
    echo
    git diff -U0 --no-color "$RANGE" -- '*package.json' | grep -E '^[+-][[:space:]]+"[^"]+":[[:space:]]*"[^"]*",?$' \
      | grep -vE '"(version|name|description|main|types)"' | sed 's/^/    /' \
      || echo "_package.json changed, but not in a format this script parses. Check \`git diff -- package.json\`._"
    echo
  fi

  if command -v npx >/dev/null 2>&1 && [ -d node_modules/jscpd ]; then
    echo "## Duplication (jscpd, changed files only)"
    echo
    files="$(rdiff --name-only --diff-filter=AM | grep -E '\.(ts|tsx|js|jsx)$' | grep -vE "$REVIEW_TEST_PATTERN" | tr '\n' ' ')"
    if [ -n "$files" ]; then
      # shellcheck disable=SC2086
      npx jscpd --silent --reporters consoleFull --min-lines 8 $files 2>/dev/null | grep -E '^(Clone found|  -)' | head -n 20 | sed 's/^/    /' || true
    fi
    echo
  fi
} > "$OUT"

echo "Review signals ($SCOPE): ${OUT#"$REPO_ROOT"/} ($(wc -l < "$OUT" | tr -d ' ') lines)"
