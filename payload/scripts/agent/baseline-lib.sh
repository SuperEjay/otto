#!/usr/bin/env bash
# Failing tests that already fail on the base branch (#162, ADR 0008).
# Source it; don't run it. baseline_parse, baseline_compare, baseline_triage
# and baseline_verdict read only the files they're given and need nothing
# else sourced; baseline_check needs config.sh.
#
#   baseline_check <task> <check>...
#                                 run-checks.sh's step after a full run where
#                                 only these test checks failed (their output in
#                                 .work/<task>/logs/<check>.log). The user's
#                                 waivers at HEAD come first (#163,
#                                 baseline_triage); when every failure is waived
#                                 the base isn't run. The rest run again on the
#                                 merge-base with origin/$BASE_BRANCH in a
#                                 temporary worktree (baseline_worktree, gone
#                                 afterwards, also after a failure), with the
#                                 main checkout's untracked .env and
#                                 .env.testing and its dependencies (deps-lib.sh).
#                                 Logs: logs/baseline.log, logs/baseline-<check>.log.
#                                 Then baseline_verdict's lines. Status 0 when
#                                 every failure is pre-existing or waived, with
#                                 their numbers in BASELINE_PREEXISTING and
#                                 BASELINE_WAIVED; 1 otherwise, also when it can't
#                                 compare (no test names, no merge-base, setup
#                                 failed, the base run crashed).
#
#   baseline_triage <waivers> <logs> <root> <plan> <check>...
#                                 applies the user's waivers (a waivers_at_head
#                                 file) to each check's failing tests in
#                                 <logs>/<check>.log: prints a WAIVED line for
#                                 each waived test, or for a waived check with no
#                                 test names. Writes <plan>, in check order, with
#                                 what's left: "compare<TAB><check><TAB><file>
#                                 <TAB><name>" lines, and "nonames<TAB><check>"
#                                 for a check whose output had no test names.
#   baseline_verdict <task> <base> <plan> --why <reason>
#   baseline_verdict <task> <base> <plan> <short> <base-failures> <changed>
#                                 the lines for a <plan>. With --why: it can't
#                                 compare, and prints the waive-failure.sh command
#                                 for each check (status 1). Otherwise one
#                                 PRE-EXISTING, NEW, TOUCHED or UNKNOWN line per
#                                 compared test, from <base-failures> ("<check>
#                                 <TAB><file><TAB><name>" lines from the base run)
#                                 and <changed> (the files the branch changed),
#                                 and the command for each UNKNOWN one. Status 0
#                                 when every test is pre-existing.
#
#   waiver_add, waivers_at_head   from waiver-lib.sh: the user's waivers at
#                                 HEAD (a check, or a test's label).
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
# Neither follows the node_modules link, or vendor/'s package links, into the
# main checkout.
_baseline_remove() {
  git -C "$REPO_ROOT" worktree remove --force "$1" > /dev/null 2>&1
  rm -rf "$1"
  git -C "$REPO_ROOT" worktree prune
}

# ---------- waivers (#163): waiver_add and waivers_at_head ----------
# shellcheck disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/waiver-lib.sh"

# _baseline_waiver <waivers> <key>: the reason <key> is waived, status 1 when it isn't.
_baseline_waiver() {
  KEY="$2" awk -F'\t' '$1 == ENVIRON["KEY"] { r = $2; found = 1 } END { if (found) print r; exit !found }' "$1"
}

# _baseline_split <waivers> <parsed>: each failing test as "waived<TAB><file><TAB><name><TAB><reason>"
# when its label ("<file> > <name>", or "<name>" with no file) is waived, else "keep<TAB><file><TAB><name>".
_baseline_split() {
  awk -F'\t' 'BEGIN { OFS = "\t" }
    FILENAME == ARGV[1] { w[$1] = $2; next }
    $0 == "" { next }
    { label = ($1 == "") ? $2 : ($1 " > " $2)
      if (label in w) print "waived", $1, $2, w[label]; else print "keep", $1, $2 }' "$1" "$2"
}

# _baseline_waive_cmd <task> <key>: the command line the user runs, <key> quoted for the shell.
_baseline_waive_cmd() {
  local key
  case "$2" in
    *[!A-Za-z0-9_./:-]*|'') key="'$(printf '%s' "$2" | sed "s/'/'\\\\''/g")'" ;;
    *) key="$2" ;;
  esac
  printf '  scripts/agent/waive-failure.sh %s %s "<reason>"\n' "$1" "$key"
}

BASELINE_WAIVER="If they aren't this branch's doing, the user can waive them, at this commit, with the command below (the user runs it, not an agent). A single test can be waived instead of a whole check: give its label as printed after \"<check>: \"."

# _baseline_checks <plan> <kind>: the checks with <kind> lines in the plan, in
# order, each once.
_baseline_checks() {
  KIND="$2" awk -F'\t' '$1 == ENVIRON["KIND"] && !seen[$2]++ { print $2 }' "$1"
}

baseline_triage() {
  local waivers="$1" logs="$2" root="$3" plan="$4"; shift 4
  local US=$'\037' check parsed reason kind file name
  : > "$plan"
  for check in "$@"; do
    parsed="$(baseline_parse "$logs/$check.log" "$root")"
    if reason="$(_baseline_waiver "$waivers" "$check")"; then
      if [ -z "$parsed" ]; then
        echo "WAIVED        $check: (the whole check) ($reason)"
      else
        while IFS="$US" read -r file name; do
          echo "WAIVED        $check: ${file:+$file > }$name ($reason)"
        done < <(printf '%s\n' "$parsed" | tr '\t' "$US")
      fi
      continue
    fi
    if [ -z "$parsed" ]; then printf 'nonames\t%s\n' "$check" >> "$plan"; continue; fi
    while IFS="$US" read -r kind file name reason; do
      if [ "$kind" = waived ]; then
        echo "WAIVED        $check: ${file:+$file > }$name ($reason)"
      else
        printf 'compare\t%s\t%s\t%s\n' "$check" "$file" "$name" >> "$plan"
      fi
    done < <(printf '%s\n' "$parsed" | _baseline_split "$waivers" - | tr '\t' "$US")
  done
  return 0
}

baseline_verdict() {
  local task="$1" base="$2" plan="$3"; shift 3
  local US=$'\037' check kind file name label cmds="" blocked=false
  if [ "${1:-}" = --why ]; then
    echo "BASELINE  can't compare with $base: $2. These failures block as usual. $BASELINE_WAIVER"
    while IFS= read -r check; do
      _baseline_waive_cmd "$task" "$check"
    done < <(_baseline_checks "$plan" nonames; _baseline_checks "$plan" compare)
    return 1
  fi
  local short="$1" basefail="$2" changed="$3" tmp
  tmp="$(mktemp -d)"
  while IFS= read -r check; do
    CHECK="$check" awk -F'\t' 'BEGIN { OFS = "\t" } $1 == "compare" && $2 == ENVIRON["CHECK"] { print $3, $4 }' "$plan" > "$tmp/branch"
    CHECK="$check" awk -F'\t' 'BEGIN { OFS = "\t" } $1 == ENVIRON["CHECK"] { print $2, $3 }' "$basefail" > "$tmp/base"
    baseline_compare "$tmp/branch" "$tmp/base" "$changed" | CHECK="$check" awk '{ print ENVIRON["CHECK"] "\t" $0 }'
  done < <(_baseline_checks "$plan" compare) | tr '\t' "$US" > "$tmp/result"
  while IFS="$US" read -r check kind file name; do
    label="$check: ${file:+$file > }$name"
    case "$kind" in
      pre-existing) echo "PRE-EXISTING  $label (also fails on $base at $short)" ;;
      new)          echo "NEW           $label (doesn't fail on $base)"; blocked=true ;;
      touched)      echo "TOUCHED       $label (its file changed on this branch)"; blocked=true ;;
      *)            echo "UNKNOWN       $label (the output doesn't say its file, so it can't be compared)"; blocked=true
                    cmds="$cmds$(_baseline_waive_cmd "$task" "$name")"$'\n' ;;
    esac
  done < "$tmp/result"
  rm -rf "$tmp"
  if [ -n "$cmds" ]; then
    echo "BASELINE  can't compare every failure with $base. $BASELINE_WAIVER"
    printf '%s' "$cmds"
  fi
  ! $blocked
}

# _baseline_run_base <task> <mb> <check>...: runs the checks again on <mb> in
# the base worktree, with the main checkout's untracked .env and .env.testing
# and its dependencies, into logs/baseline-<check>.log. The worktree is gone
# afterwards, also after a failure. Status 1 when it couldn't run them all,
# with the reason in logs/baseline-why.txt. It sets an EXIT trap, so call it
# in the current shell, not in $(...).
_baseline_run_base() {
  local task="$1" mb="$2"; shift 2
  local logs out wt short why="" file deps check blog code
  logs="$(task_dir "$task")/logs"; out="$logs/baseline.log"
  wt="$(baseline_worktree "$task")"
  short="$(git -C "$REPO_ROOT" rev-parse --short "$mb")"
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
  if [ -z "$why" ]; then
    for check in "$@"; do
      blog="$logs/baseline-$check.log"
      check_run "$wt" "$check" "$blog"; code=$?
      echo "$check on $short: exit $code" >> "$out"
      if [ "$code" -ne 0 ] && [ -z "$(baseline_parse "$blog" "$wt")" ]; then
        why="$check crashed on $BASE_BRANCH before reporting a failing test (exit $code, see ${blog#"$REPO_ROOT"/})"; break
      fi
    done
  fi
  _baseline_remove "$wt"
  trap - EXIT
  [ -n "$why" ] || return 0
  printf '%s\n' "$why" > "$logs/baseline-why.txt"
  return 1
}

# _baseline_show <lines>: prints them, and adds their WAIVED and PRE-EXISTING
# lines to BASELINE_WAIVED and BASELINE_PREEXISTING.
_baseline_show() {
  [ -n "$1" ] || return 0
  printf '%s\n' "$1"
  BASELINE_WAIVED=$((BASELINE_WAIVED + $(printf '%s\n' "$1" | grep -c '^WAIVED ')))
  BASELINE_PREEXISTING=$((BASELINE_PREEXISTING + $(printf '%s\n' "$1" | grep -c '^PRE-EXISTING ')))
}

baseline_check() {
  local task="$1"; shift
  local logs out plan waivers basefail changed wt mb short base="$BASE_BRANCH" check checks why="" lines status
  BASELINE_PREEXISTING=0; BASELINE_WAIVED=0
  logs="$(task_dir "$task")/logs"; mkdir -p "$logs"
  out="$logs/baseline.log"; : > "$out"
  plan="$logs/baseline-plan.txt"; basefail="$logs/baseline-base-failures.txt"; changed="$logs/baseline-changed.txt"
  waivers="$logs/waivers-at-head.txt"; waivers_at_head "$task" > "$waivers"

  # The user's waivers first (#163). Only what's left is compared, so the
  # base isn't run at all when every failure is waived.
  lines="$(baseline_triage "$waivers" "$logs" "$REPO_ROOT" "$plan" "$@")"
  _baseline_show "$lines"
  if [ ! -s "$plan" ]; then
    rm -f "$plan"
    echo "BASELINE  every failure is waived at this commit, so $base isn't run."
    return 0
  fi

  checks="$(_baseline_checks "$plan" compare)"
  check="$(_baseline_checks "$plan" nonames | head -n 1)"
  if [ -n "$check" ]; then
    why="no test names could be read from the $check output"
  elif ! mb="$(git -C "$REPO_ROOT" merge-base HEAD "origin/$base" 2>> "$out")"; then
    why="no merge-base with origin/$base (fetch it?)"
  else
    short="$(git -C "$REPO_ROOT" rev-parse --short "$mb")"
    echo "BASELINE  $(printf '%s' "$checks" | tr '\n' ',') failed: running again on $base at $short, to find the failures that were already there. Log: ${out#"$REPO_ROOT"/}"
    echo "merge-base with origin/$base: $mb" >> "$out"
    rm -f "$logs/baseline-why.txt"
    # shellcheck disable=SC2086
    if ! _baseline_run_base "$task" "$mb" $checks; then why="$(cat "$logs/baseline-why.txt")"; fi
  fi

  if [ -n "$why" ]; then
    lines="$(baseline_verdict "$task" "$base" "$plan" --why "$why")"; status=$?
  else
    wt="$(baseline_worktree "$task")"
    for check in $checks; do
      baseline_parse "$logs/baseline-$check.log" "$wt" | CHECK="$check" awk '{ print ENVIRON["CHECK"] "\t" $0 }'
    done > "$basefail"
    git -C "$REPO_ROOT" diff --name-only "$mb" > "$changed"
    lines="$(baseline_verdict "$task" "$base" "$plan" "$short" "$basefail" "$changed")"; status=$?
  fi
  rm -f "$plan" "$basefail" "$changed" "$logs/baseline-why.txt"
  _baseline_show "$lines"
  return "$status"
}
