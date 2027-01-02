#!/usr/bin/env bash
# Tests the run record (scripts/agent/run-record-lib.sh, #241) through its
# functions, with made-up fingerprints: no git history or stage files. Each
# case is one call of the router: load, ask or change, maybe save.
# Usage: tests/test-run-record.sh     (exit 0 = all passed)
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
pass=0; fail=0
check() { if eval "$2"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $1"; sed 's/^/      /' "$T/out.txt" "$F" 2>/dev/null; fi; }

F="$T/work/T1/status.md"; LOG="$T/work/T1/run.log"
# rec <code>: run <code> in a new shell with T1's record loaded, as one router
# call does. $out has what it printed, $rc its status.
rec() {
  out="$(MAX_AUTO_FIX_ROUNDS=2 WORK="$T/work" bash -c 'set -uo pipefail
    task_dir() { echo "$WORK/$1"; }
    source "$1"; run_load T1; eval "$2"' _ "$ROOT/payload/scripts/agent/run-record-lib.sh" "$1" 2>&1)"; rc=$?
  printf '%s\n' "$out" > "$T/out.txt"
}
fresh() { rm -rf "$T/work"; }
STOP='run_save_decision plan stop plan fp1 "stop plan Review it." abc1234'
RUN='run_save_decision build run implementer "" "run implementer Go." abc1234'

# ---------- no record yet, and nothing written without a save ----------
fresh
rec 'run_waiting T1';                      check "no record: nothing is waiting"            '[ $rc -eq 1 ] && [ -z "$out" ]'
rec 'run_approved plan fp1';               check "no record: nothing is approved"           '[ $rc -eq 1 ]'
rec 'run_plan_accepted';                   check "no record: no accepted plan"              '[ $rc -eq 0 ] && [ -z "$out" ]'
rec 'run_count_fix k1; run_accept_plan p; run_repeats "run x" i; run_reset_fixes; run_use_approval plan fp1'
check "changes without a save write nothing" '[ ! -e "$T/work" ] && [ -z "$out" ]'

# ---------- the files' formats (ADR 0002) ----------
fresh; rec "$STOP"
check "a stop: status.md, line by line" '[ "$(cat "$F")" = "# Auto run status: T1
Written by scripts/agent/next-stage.sh. Don'"'"'t edit it.

Stage: plan
Last decision: stop plan Review it.
Last run: 
Last run inputs: 
Pending stop: plan fp1
Fix round: 0/2
Fix key: 
Plan accepted: " ]'
check "a stop: its run log line" 'grep -qxE "[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z stop plan round=0/2 head=abc1234" "$LOG"'
check "no temporary file is left" '[ "$(ls "$T/work/T1" | tr "\n" " ")" = "run.log status.md " ]'
rec 'run_save_decision done end "" "" "end Done." abc1234'
check "an end: a - for its name, and the log only grows" '[ "$(wc -l < "$LOG" | tr -d " ")" = 2 ] && tail -n1 "$LOG" | grep -q " end - round=0/2 head=abc1234$"'

# ---------- the waiting stop ----------
fresh; rec "$STOP"
rec 'run_waiting T1';                      check "a stop is waiting, with its fingerprint"  '[ $rc -eq 0 ] && [ "$out" = "plan fp1" ]'
rec "$RUN"; rec 'run_waiting T1';          check "after a run, nothing is waiting"          '[ $rc -eq 1 ] && [ -z "$out" ]'
rec 'run_save_decision plan stop plan "" "stop plan No flags." abc1234'; rec 'run_waiting T1'
check "a stop no approval passes waits too, with no fingerprint" '[ $rc -eq 0 ] && [ "$out" = "plan " ]'

# ---------- approvals ----------
fresh; rec "$STOP"; rec 'run_save_approval plan plan fp1 abc1234'
check "an approval: its line, the last decision kept, and logged" 'grep -qx "Approved plan: fp1" "$F" && grep -qx "Last decision: stop plan Review it." "$F" && tail -n1 "$LOG" | grep -q " approve plan round=0/2 head=abc1234$"'
check "an approved stop: its Pending stop line stays, empty (#240)" 'grep -qx "Pending stop: " "$F"'
rec 'run_waiting T1';                      check "an approved stop no longer waits (#240)"  '[ $rc -eq 1 ] && [ -z "$out" ]'
rec 'run_approved plan fp1';               check "approved at its fingerprint"              '[ $rc -eq 0 ]'
rec 'run_approved plan fp2';               check "not at another one"                       '[ $rc -eq 1 ]'
rec 'run_approved pla fp1';                check "not for another stop"                     '[ $rc -eq 1 ]'
rec 'run_approved plan ""';                check "never at an empty fingerprint"            '[ $rc -eq 1 ]'
rec "$STOP"; rec 'run_waiting T1';         check "shown again at the approved fingerprint, it waits again" '[ $rc -eq 0 ] && [ "$out" = "plan fp1" ]'
rec "$RUN"; rec 'run_approved plan fp1';   check "an approval outlives later decisions"     '[ $rc -eq 0 ]'
rec 'run_save_approval ship pre-ship fp9 abc1234'; rec 'run_save_approval plan plan fp2 abc1234'
check "approving again replaces that stop's line only" '[ "$(grep "^Approved " "$F")" = "Approved pre-ship: fp9
Approved plan: fp2" ]'

# ---------- an approval that works once ----------
rec "run_use_approval plan fp1 || echo no; $RUN"
check "a wrong fingerprint uses nothing up" '[ "$out" = no ] && grep -qx "Approved plan: fp2" "$F"'
rec "run_use_approval plan fp2 && echo yes; $RUN"
check "used once, it's gone, and the others stay" '[ "$out" = yes ] && [ "$(grep "^Approved " "$F")" = "Approved pre-ship: fp9" ]'
rec 'run_use_approval plan fp2';           check "it doesn't work a second time"            '[ $rc -eq 1 ]'
rec "run_use_approval pre-ship fp9; $RUN"; check "the last approval gone: no Approved line" '! grep -q "^Approved" "$F"'

# ---------- the accepted plan ----------
rec "run_accept_plan 'p1 r1'; $RUN"; rec 'run_plan_accepted'
check "the accepted plan is remembered" '[ "$out" = "p1 r1" ]'
rec "$RUN"; rec 'run_plan_accepted';       check "and kept by later decisions"              '[ "$out" = "p1 r1" ]'

# ---------- fix rounds ----------
fresh
rec "run_count_fix k1; $RUN";              check "a fix counts a round"                     'grep -qx "Fix round: 1/2" "$F" && grep -qx "Fix key: k1" "$F" && tail -n1 "$LOG" | grep -q "round=1/2"'
rec "run_count_fix k1; $RUN";              check "the same key isn't counted twice"         '[ $rc -eq 0 ] && grep -qx "Fix round: 1/2" "$F"'
rec "run_count_fix k2; $RUN";              check "another key is"                           'grep -qx "Fix round: 2/2" "$F"'
rec 'run_count_fix k2';                    check "at the limit, the counted key still passes" '[ $rc -eq 0 ]'
rec "run_count_fix k3 || echo limit; $RUN"
check "a new key at the limit: refused, nothing counted" '[ "$out" = limit ] && grep -qx "Fix round: 2/2" "$F" && grep -qx "Fix key: k2" "$F"'
rec "run_reset_fixes; $RUN";               check "a reset: from 0, the last key kept"       'grep -qx "Fix round: 0/2" "$F" && grep -qx "Fix key: k2" "$F"'
rec "run_count_fix k3; $RUN";              check "and the next fix is round 1"              'grep -qx "Fix round: 1/2" "$F"'

# ---------- the same run again ----------
fresh
rec "run_repeats 'run a' i1; echo \$?; $RUN"; check "a first run repeats nothing"           '[ "$out" = 1 ] && grep -qx "Last run: run a" "$F" && grep -qx "Last run inputs: i1" "$F"'
rec 'run_repeats "run a" i1';              check "the same run and inputs: a repeat"        '[ $rc -eq 0 ]'
rec 'run_repeats "run a" i2';              check "other inputs: not a repeat"               '[ $rc -eq 1 ]'
rec 'run_repeats "run b" i1';              check "another run: not a repeat"                '[ $rc -eq 1 ]'
rec "$STOP"; rec 'run_repeats "run a" i1'; check "a stop in between keeps the last run"     '[ $rc -eq 0 ]'

# ---------- a damaged file is data, never code ----------
mkdir -p "$T/work/T1"; printf 'junk\nFix round: 1/2\nPending stop: plan old\nPending stop: review new\nApproved plan: a\nApproved plan: $(touch %s/ran)\nFix key: k1' "$T" > "$F"
rec 'run_waiting T1';                      check "a repeated key: the last line wins"       '[ "$out" = "review new" ]'
rec 'run_approved plan a';                 check "a repeated approval: the last line wins"  '[ $rc -eq 1 ]'
rec "$RUN";                                check "nothing in it is run"                     '[ ! -e "$T/ran" ]'
check "a last line with no newline is read, and lines it doesn't know go" 'grep -qx "Fix key: k1" "$F" && ! grep -q junk "$F"'
printf 'Fix round: 1/2\n' > "$F"
rec "run_count_fix k9; $RUN";              check "missing keys are empty ones"              '[ $rc -eq 0 ] && grep -qx "Fix round: 2/2" "$F" && [ -z "$(sed -n "s/^Last run: //p" "$F")" ]'

# ---------- the record has one owner ----------
# outsiders <scripts folder>: code outside run-record-lib.sh that names the
# record's files, or outside the router that calls more than run_waiting. The
# guard only lists the files as protected paths. Comments don't count.
outsiders() {
  (cd "$1" && find . -name '*.sh' ! -name run-record-lib.sh | sort | while IFS= read -r f; do
    [ "$f" = ./hooks/pre-tool-guard.sh ] || grep -nE 'status\.md|run\.log' "$f" | grep -vE '^[0-9]+:[[:space:]]*#' | sed "s#^#$f:#"
    [ "$f" = ./next-stage.sh ] || grep -nE "(^|[^A-Za-z0-9_])($CHANGERS)([^A-Za-z0-9_]|\$)" "$f" | grep -vE '^[0-9]+:[[:space:]]*#' | sed "s#^#$f:#"
  done)
}
CHANGERS="$(sed -nE 's/^(run_[a-z_]+)\(\).*/\1/p' "$ROOT/payload/scripts/agent/run-record-lib.sh" | grep -vx run_waiting | tr '\n' '|')"; CHANGERS="${CHANGERS%|}"
check "the check knows the record's functions" '[[ "|$CHANGERS|" == *"|run_load|"*"|run_save_approval|"* ]] && [[ "|$CHANGERS|" != *"|run_waiting|"* ]]'
outsiders "$ROOT/payload/scripts/agent" > "$T/out.txt"
check "only run-record-lib.sh reads or writes status.md and run.log, and only the router changes them" '[ ! -s "$T/out.txt" ]'
cp -r "$ROOT/payload/scripts/agent" "$T/mut"
echo 'grep -q "^Pending stop" "$DIR/status.md"' >> "$T/mut/tasks.sh"; echo '  run_save_approval plan plan x y' >> "$T/mut/commit.sh"
outsiders "$T/mut" > "$T/out.txt"
check "a script that does either is caught" '[ "$(cut -d: -f1 "$T/out.txt" | tr "\n" " ")" = "./commit.sh ./tasks.sh " ]'

echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
