#!/usr/bin/env bash
# Usage: run-checks.sh <task-id> [fast|all|lint|types|unit|integration|e2e]...
#   fast = lint types unit (the default)    all = lint types unit integration e2e
#
# When a run covers every check, passes, and the tree has no uncommitted
# changes, it records HEAD in .work/<task-id>/verified-head. create-mr.sh and
# push-branch.sh only push that exact commit. A failing full run clears it.
#
# When only test checks (unit, integration, e2e) fail in a full run, they run
# again on the merge-base with origin/$BASE_BRANCH in a temporary worktree
# (baseline-lib.sh, ADR 0008). When every failing test also fails there, and
# the branch didn't change its file, the run counts as passed and prints one
# PRE-EXISTING line per test. Exit 0 then. A failure the user waived at HEAD
# with waive-failure.sh (#163) prints WAIVED and passes too.
#
# The full output of each check goes to .work/<task-id>/logs/<check>.log.
# Only one line per check plus the failing lines is printed, so an agent's
# context gets the verdict instead of thousands of lines of test output.
# Exit code: 0 all passed, 1 something failed, 2 bad arguments.
#
# In an MR review (ADR 0003) the checks run in the review worktree, on the MR's
# head, and nothing is recorded: it prints "CHECKED <sha>", the commit checked.
set -uo pipefail
source "$(dirname "$0")/config.sh"
source "$(dirname "$0")/ship-gate.sh"
source "$(dirname "$0")/deps-lib.sh"
source "$(dirname "$0")/baseline-lib.sh"

TASK="${1:?usage: run-checks.sh <task-id> [checks...]}"
shift
if [ $# -eq 0 ]; then set -- fast; fi
LOGS="$(task_dir "$TASK")/logs"
mkdir -p "$LOGS"
CHECK_DIR="$REPO_ROOT"; REVIEW=false
if state_is_review "$TASK"; then CHECK_DIR="$(review_worktree "$TASK")"; REVIEW=true; fi

expand() {
  case "$1" in
    fast) echo lint types unit ;;
    all)  echo lint types unit integration e2e ;;
    *)    echo "$1" ;;
  esac
}

strip_ansi() { sed -E 's/\x1B\[[0-9;]*[A-Za-z]//g'; }

FAIL_PATTERN='(FAIL|✗|✕|×|[Ee]rror|AssertionError|Expected|Received|failed|panicked|Traceback)'

overall=0
ran=" "
failed_tests=""     # unit, integration, e2e: compared with the base branch (ADR 0008)
other_failed=false  # lint, types, or an unknown check: never compared
for group in "$@"; do
  for check in $(expand "$group"); do
    ran="$ran$check "
    if ! cmd="$(check_cmd "$check")"; then
      echo "ERROR unknown check: $check"; overall=2; other_failed=true; continue
    fi
    if [ -z "$cmd" ]; then
      echo "SKIP  $check (no command configured)"; continue
    fi

    log="$LOGS/$check.log"
    start=$(date +%s)
    (cd "$CHECK_DIR" && CI=1 NO_COLOR=1 FORCE_COLOR=0 bash -c "$cmd") 2>&1 | strip_ansi > "$log"
    code=${PIPESTATUS[0]}
    secs=$(( $(date +%s) - start ))

    if [ "$code" -eq 0 ]; then
      echo "PASS  $check (${secs}s)"
    else
      [ "$overall" -eq 0 ] && overall=1
      case "$check" in unit|integration|e2e) failed_tests="$failed_tests $check" ;; *) other_failed=true ;; esac
      echo "FAIL  $check (exit $code, ${secs}s). Full log: ${log#"$REPO_ROOT"/}"
      hits="$(grep -nE "$FAIL_PATTERN" "$log" | head -n "$FAIL_TAIL_LINES")"
      if [ -n "$hits" ]; then
        printf '%s\n' "$hits" | cut -c1-240 | sed 's/^/      /'
      else
        tail -n "$FAIL_TAIL_LINES" "$log" | cut -c1-240 | sed 's/^/      /'
      fi
    fi
  done
done

full=true
for c in lint types unit integration e2e; do case "$ran" in *" $c "*) ;; *) full=false ;; esac; done
if $REVIEW; then echo "CHECKED $(git -C "$CHECK_DIR" rev-parse HEAD)"
elif $full; then
  # Only test checks failed: run them again on the base branch. When every
  # failure is pre-existing there or waived by the user, the run counts as
  # passed (ADR 0008, #163).
  pre=0; waived=0
  if [ "$overall" -eq 1 ] && ! $other_failed && [ -n "$failed_tests" ]; then
    # shellcheck disable=SC2086
    if baseline_check "$TASK" $failed_tests; then overall=0; pre="$BASELINE_PREEXISTING"; waived="$BASELINE_WAIVED"; fi
  fi
  gate_record_run "$TASK" "$overall" "$pre" "$waived"
fi
exit "$overall"
