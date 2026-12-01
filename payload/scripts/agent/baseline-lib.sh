#!/usr/bin/env bash
# Failing tests that already fail on the base branch (#162, ADR 0008).
# Source it; don't run it. baseline_parse and baseline_compare need nothing
# else sourced; baseline_check needs config.sh.
#
#   baseline_check <task> <check>...
#                                 run-checks.sh's step after a full run where
#                                 only these test checks failed (their output in
#                                 .work/<task>/logs/<check>.log). Runs them again
#                                 on the merge-base with origin/$BASE_BRANCH in
#                                 a temporary worktree (baseline_worktree, gone
#                                 afterwards, also after a failure), with the
#                                 main checkout's untracked .env and
#                                 .env.testing and its dependencies (deps-lib.sh).
#                                 Logs: logs/baseline.log, logs/baseline-<check>.log.
#                                 Prints one PRE-EXISTING, NEW, TOUCHED or
#                                 UNKNOWN line per failing test. Status 0 when
#                                 every failure is pre-existing, with their
#                                 number in BASELINE_PREEXISTING; 1 otherwise,
#                                 also when it can't compare (no test names, no
#                                 merge-base, setup failed, the base run crashed),
#                                 which points to the waiver.
#
#   baseline_parse <log> [root]   the failing tests in a test run's output, one
#                                 "<file><TAB><name>" line each, sorted, no
#                                 repeats. Reads Jest, Vitest, PHPUnit and Pest
#                                 (also php artisan test) output. <file> is made
#                                 relative to <root> when it starts with it, and
#                                 is empty when the output doesn't say which file
#                                 the test is in. Prints nothing when no test
#                                 name can be read.
#   baseline_compare <branch> <base> <changed>
#                                 sorts each failure in <branch> (a
#                                 baseline_parse list) into one of:
#                                   pre-existing  also in <base>, file unchanged
#                                   new           not in <base>
#                                   touched       its file is in <changed> (the
#                                                 files the branch changed), so it
#                                                 counts as the branch's own even
#                                                 when it also fails on base
#                                   unknown       no file was read, so it can't
#                                                 be checked against <changed>
#                                 as "<kind><TAB><file><TAB><name>" lines.

# Jest: "FAIL <file>" heads each file's failures, "  ● Suite › name" each test.
_baseline_jest() {
  awk '
    /^(FAIL|PASS) / {
      file = ""
      if ($1 == "FAIL") for (i = 2; i <= NF; i++) if ($i ~ /\.[cm]?[jt]sx?$/) { file = $i; break }
      next
    }
    /^Test Suites:/ { file = "" }
    file != "" && /^  ● / {
      name = $0; sub(/^  ● /, "", name)
      if (name == "Test suite failed to run") name = "(test file failed to run)"
      print file "\t" name
    }' "$1"
}

# Vitest: " FAIL  <file> > Suite > name", or " FAIL  <file> [ <file> ]" for a
# file that failed to load. A project label "|name| " may come first.
_baseline_vitest() {
  awk '
    /^ FAIL  / {
      line = $0; sub(/^ FAIL  /, "", line); sub(/^\|[^|]*\| /, "", line)
      i = index(line, " > ")
      if (i > 0) { print substr(line, 1, i - 1) "\t" substr(line, i + 3) }
      else { sub(/ \[.*\]$/, "", line); print line "\t(test file failed to run)" }
    }' "$1"
}

# PHPUnit: "N) Class::method" under "There was/were N failure(s)/error(s):",
# its file the first "<path>/Class.php:<line>" line below it (a trace may
# list other files first). Risky, skipped and other sections are skipped.
_baseline_phpunit() {
  awk '
    function flush() { if (name != "") print file "\t" name; name = "" }
    /^There (was|were) [0-9]+ (failure|error)s?:$/ { flush(); on = 1; next }
    /^There (was|were) / || /^(FAILURES!|ERRORS!|OK)/ { flush(); on = 0; next }
    on && /^[0-9]+\) / {
      flush(); name = $0; sub(/^[0-9]+\) /, "", name)
      base = name; sub(/::.*/, "", base); sub(/ with data set .*/, "", base); sub(/.*\\/, "", base)
      file = ""; next
    }
    on && name != "" && file == "" && base != "" {
      line = $0; sub(/[ \t]+$/, "", line)
      if (line ~ ("(^|/)" base "\\.php:[0-9]+$")) { file = line; sub(/:[0-9]+$/, "", file) }
    }
    END { flush() }' "$1"
}

# Pest / Collision: "  FAILED  Class > description", maybe an exception class
# on the right, its file the first "<path>/Class.php:<line>" below it.
_baseline_pest() {
  awk '
    function flush() { if (name != "") print file "\t" name; name = "" }
    /^ +FAILED  / {
      flush(); name = $0; sub(/^ +FAILED  /, "", name); sub(/  +.*$/, "", name); sub(/ +$/, "", name)
      base = name; sub(/ > .*/, "", base); sub(/.*\\/, "", base)
      file = ""; next
    }
    /^  Tests: / { flush(); next }
    name != "" && file == "" && base != "" {
      n = split($0, w, /[ \t]+/)
      for (i = 1; i <= n; i++) if (w[i] ~ ("(^|/)" base "\\.php:[0-9]+$")) { file = w[i]; sub(/:[0-9]+$/, "", file); break }
    }
    END { flush() }' "$1"
}

baseline_parse() {
  local log="$1" root="${2:-}"
  [ -f "$log" ] || return 0
  { _baseline_jest "$log"; _baseline_vitest "$log"; _baseline_phpunit "$log"; _baseline_pest "$log"; } |
    awk -F'\t' -v root="$root" 'BEGIN { OFS = "\t" }
      { f = $1
        if (root != "" && index(f, root "/") == 1) f = substr(f, length(root) + 2)
        sub(/^\.\//, "", f)
        $1 = f; print }' |
    LC_ALL=C sort -u
}

baseline_compare() {
  awk -F'\t' '
    FILENAME == ARGV[1] { base[$0] = 1; next }
    FILENAME == ARGV[2] { if ($0 != "") changed[$0] = 1; next }
    function touched(f,   c, lf, lc) {
      for (c in changed) {
        if (c == f) return 1
        lf = length(f); lc = length(c)
        if (lf > lc && substr(f, lf - lc) == "/" c) return 1
        if (lc > lf && substr(c, lc - lf) == "/" f) return 1
      }
      return 0
    }
    $0 == "" { next }
    $1 == ""     { print "unknown\t" $0; next }
    touched($1)  { print "touched\t" $0; next }
    ($0 in base) { print "pre-existing\t" $0; next }
                 { print "new\t" $0 }' "$2" "$3" "$1"
}

# _baseline_remove <worktree>: the base worktree and git's record of it.
# Neither follows the node_modules or vendor link into the main checkout.
_baseline_remove() {
  git -C "$REPO_ROOT" worktree remove --force "$1" > /dev/null 2>&1
  rm -rf "$1"
  git -C "$REPO_ROOT" worktree prune
}

BASELINE_WAIVER="If they aren't this branch's doing, the user can waive them with scripts/agent/waive-failure.sh (the user runs it, not an agent)."

baseline_check() {
  local task="$1"; shift
  local logs out wt mb="" short base="$BASE_BRANCH" check cmd blog code why="" deps res kind file name label
  local US=$'\037'
  BASELINE_PREEXISTING=0
  logs="$(task_dir "$task")/logs"; mkdir -p "$logs"
  out="$logs/baseline.log"; : > "$out"
  wt="$(baseline_worktree "$task")"

  for check in "$@"; do
    if [ -z "$(baseline_parse "$logs/$check.log" "$REPO_ROOT")" ]; then why="no test names could be read from the $check output"; break; fi
  done
  if [ -z "$why" ] && ! mb="$(git -C "$REPO_ROOT" merge-base HEAD "origin/$base" 2>> "$out")"; then
    why="no merge-base with origin/$base (fetch it?)"
  fi
  if [ -z "$why" ]; then
    short="$(git -C "$REPO_ROOT" rev-parse --short "$mb")"
    echo "BASELINE  $(printf '%s' "$*" | tr ' ' ',') failed: running again on $base at $short, to find the failures that were already there. Log: ${out#"$REPO_ROOT"/}"
    echo "merge-base with origin/$base: $mb" >> "$out"
    _baseline_remove "$wt"
    # shellcheck disable=SC2064
    trap "_baseline_remove '$wt'" EXIT
    mkdir -p "$(dirname "$wt")"
    if ! git -C "$REPO_ROOT" worktree add --quiet --detach "$wt" "$mb" >> "$out" 2>&1; then
      why="couldn't create the base worktree (see ${out#"$REPO_ROOT"/})"
    else
      for file in .env .env.testing; do
        if [ -f "$REPO_ROOT/$file" ] && ! git -C "$wt" ls-files --error-unmatch -- "$file" > /dev/null 2>&1; then cp "$REPO_ROOT/$file" "$wt/$file"; fi
      done
      if deps="$(deps_prepare "$wt" "$out.install")"; then
        echo "Dependencies: $deps" >> "$out"
      else
        why="INSTALL_CMD failed in the base worktree, which has other lockfiles (see ${out#"$REPO_ROOT"/})"
      fi
      if [ -f "$out.install" ]; then cat "$out.install" >> "$out"; rm -f "$out.install"; fi
    fi
  fi
  if [ -z "$why" ]; then
    for check in "$@"; do
      cmd="$(check_cmd "$check")"; blog="$logs/baseline-$check.log"
      (cd "$wt" && CI=1 NO_COLOR=1 FORCE_COLOR=0 bash -c "$cmd") 2>&1 | sed -E 's/\x1B\[[0-9;]*[A-Za-z]//g' > "$blog"
      code=${PIPESTATUS[0]}
      echo "$check on $short: exit $code" >> "$out"
      if [ "$code" -ne 0 ] && [ -z "$(baseline_parse "$blog" "$wt")" ]; then
        why="$check crashed on $base before reporting a failing test (exit $code, see ${blog#"$REPO_ROOT"/})"; break
      fi
    done
  fi
  if [ -n "$mb" ] || [ -d "$wt" ]; then _baseline_remove "$wt"; fi
  trap - EXIT
  if [ -n "$why" ]; then
    echo "BASELINE  can't compare with $base: $why. These failures block as usual. $BASELINE_WAIVER"
    return 1
  fi

  res="$logs/baseline-result.txt"
  git -C "$REPO_ROOT" diff --name-only "$mb" > "$res.changed"
  for check in "$@"; do
    baseline_parse "$logs/$check.log" "$REPO_ROOT" > "$res.branch"
    baseline_parse "$logs/baseline-$check.log" "$wt" > "$res.base"
    baseline_compare "$res.branch" "$res.base" "$res.changed" | sed "s/^/$check	/"
  done | tr '\t' "$US" > "$res"
  rm -f "$res.changed" "$res.branch" "$res.base"

  local blocked=false unknown=false
  while IFS="$US" read -r check kind file name; do
    label="$check: ${file:+$file > }$name"
    case "$kind" in
      pre-existing) echo "PRE-EXISTING  $label (also fails on $base at $short)"; BASELINE_PREEXISTING=$((BASELINE_PREEXISTING + 1)) ;;
      new)          echo "NEW           $label (doesn't fail on $base)"; blocked=true ;;
      touched)      echo "TOUCHED       $label (its file changed on this branch)"; blocked=true ;;
      *)            echo "UNKNOWN       $label (the output doesn't say its file, so it can't be compared)"; blocked=true; unknown=true ;;
    esac
  done < "$res"
  if $unknown; then echo "BASELINE  can't compare every failure with $base. $BASELINE_WAIVER"; fi
  ! $blocked
}
