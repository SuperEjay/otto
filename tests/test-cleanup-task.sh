#!/usr/bin/env bash
# Tests cleaning up a finished task (scripts/agent/cleanup-task.sh, #132) in a
# scratch repo with a local bare remote and the shared fake glab: only a merged
# or closed MR is cleaned up, a merged task's branch goes and a closed one's
# stays, parked debt is never lost silently, the remote is never touched, and
# --finished sweeps every task.
# Usage: tests/test-cleanup-task.sh     (exit 0 = all passed)
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
pass=0; fail=0
check() { if eval "$2"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $1"; sed 's/^/      /' "$T/out.txt" 2>/dev/null; fi; }
S=scripts/agent

# ---------- the shared fake glab: the forge's state in $STUB ----------
export STUB="$T/stub"; mkdir -p "$STUB"
export FAKE_FORGE="$STUB" PATH="$ROOT/tests/lib/fake-glab:$PATH"
echo me > "$STUB/me"
# mr <iid> <state>: the MR as GitLab returns it.
mr() { printf '{"iid":%s,"state":"%s","draft":false,"target_branch":"main","source_branch":"b","title":"t","description":"","web_url":"https://gitlab.test/mr/%s","author":{"username":"me"},"diff_refs":null}\n' "$1" "$2" "$1" > "$STUB/mr-$1.json"; }

# ---------- scratch repo ----------
git init -q --bare -b main "$T/remote.git"
git init -q -b main "$T/proj"; cd "$T/proj"
git config user.email t@t; git config user.name t
git remote add origin "$T/remote.git"
mkdir -p scripts; cp -r "$ROOT/payload/scripts/agent" scripts/
printf '.work/\n.agent.env\n' > .gitignore
echo one > a.txt; git add -A; git commit -qm init; git push -q origin main
: > .agent.env

st() { bash -c 'source scripts/agent/config.sh; "$@"' _ "$@"; }
# task <id> [iid]: a delivery task with a commit on its branch, pushed, back on
# main; with an iid, its MR recorded.
task() {
  $S/start-task.sh "$1" "slug-$(printf %s "$1" | tr A-Z a-z)" > /dev/null 2>&1   # a slug is lowercase (#226)
  echo "$1" > "f-$1.txt"; git add "f-$1.txt"; git commit -qm "$1"; git push -q origin HEAD
  mkdir -p ".work/$1/logs"; echo log > ".work/$1/logs/checks.log"
  git switch -q main
  [ -n "${2:-}" ] && st state_set_mr_iid "$1" "$2"
  return 0
}
branch_of() { st state_branch "$1"; }
has_branch() { git show-ref --verify --quiet "refs/heads/$1"; }
on_remote() { git ls-remote --exit-code --heads origin "$1" > /dev/null 2>&1; }
# review <iid>: an MR review's work folder and worktree, as start-review.sh leaves them.
review() {
  st state_init_review "mr-$1" "$1"; echo '{}' > ".work/mr-$1/mr.json"
  git worktree add -q --detach "$(st review_worktree "mr-$1")" HEAD
}
clean() { $S/cleanup-task.sh "$@" > "$T/out.txt" 2>&1; rc=$?; }
debt() { printf '# Tech debt parked during %s\n\n### CR-5 · major · Maintainability · `a.txt:1`\n- **What:** w\n- **Status:** %s\n' "$1" "$2" > ".work/$1/tech-debt.md"; }

# ---------- arguments ----------
clean
check "no task id: usage, status 1" '[ $rc -eq 1 ] && grep -q "usage: cleanup-task.sh" "$T/out.txt"'
clean ../x
check "a task id with a path in it is refused" '[ $rc -eq 1 ] && grep -q "not a task id" "$T/out.txt"'
clean NOPE
check "an unknown task is refused" '[ $rc -eq 1 ] && grep -q "No task NOPE" "$T/out.txt"'

# ---------- merged: the branch and the work folder go ----------
task T1 1; mr 1 merged; B1="$(branch_of T1)"
clean T1
check "merged: exit 0" '[ $rc -eq 0 ]'
check "merged: the local branch is deleted (squash-merged, so git branch -d would refuse)" '! has_branch "$B1"'
check "merged: the work folder is deleted" '[ ! -e .work/T1 ]'
check "merged: the remote is never touched" 'on_remote "$B1" && ! grep -qv "^api" "$STUB/calls.log"'
check "merged: says what it removed" 'grep -q "$B1" "$T/out.txt" && grep -q ".work/T1" "$T/out.txt"'

# ---------- closed: the work folder goes, the branch stays ----------
task T2 2; mr 2 closed; B2="$(branch_of T2)"
clean T2
check "closed: exit 0, the work folder is deleted" '[ $rc -eq 0 ] && [ ! -e .work/T2 ]'
check "closed: the local branch is kept, with the command to delete it" 'has_branch "$B2" && grep -qF "git branch -D $B2" "$T/out.txt"'
check "closed: notes that the remote branch still exists" 'grep -q "origin/$B2" "$T/out.txt"'

# ---------- refused: nothing changes ----------
task T3 3; mr 3 opened
clean T3
check "an open MR: refused, nothing changes" '[ $rc -eq 1 ] && grep -q "MR !3 is opened" "$T/out.txt" && [ -d .work/T3 ] && has_branch "$(branch_of T3)"'
task T4
clean T4
check "no MR yet: refused, pointing at --force" '[ $rc -eq 1 ] && grep -q "no MR" "$T/out.txt" && grep -q -- "--force" "$T/out.txt" && [ -d .work/T4 ]'
B4="$(branch_of T4)"; clean T4 --force
check "--force on a task with no MR: the work folder goes, the branch stays" '[ $rc -eq 0 ] && [ ! -e .work/T4 ] && has_branch "$B4"'
task T5 55
clean T5
check "the MR's state can't be read: refused, nothing changes" '[ $rc -eq 1 ] && grep -q "Can.t tell whether MR !55" "$T/out.txt" && [ -d .work/T5 ]'
task T6 6; mr 6 merged; git switch -q "$(branch_of T6)"
clean T6
check "on the task's branch: refused, nothing changes" '[ $rc -eq 1 ] && grep -q "switch to another branch" "$T/out.txt" && [ -d .work/T6 ]'
git switch -q main
echo dirty >> a.txt; clean T6
check "uncommitted changes: refused, nothing changes" '[ $rc -eq 1 ] && grep -q "uncommitted changes" "$T/out.txt" && [ -d .work/T6 ] && has_branch "$(branch_of T6)"'
git checkout -q -- a.txt

# ---------- parked debt is never lost silently ----------
task T7 7; mr 7 merged; debt T7 parked
clean T7
check "parked debt: refused, the entries printed" '[ $rc -eq 1 ] && grep -q "CR-5" "$T/out.txt" && grep -q -- "--drop-debt" "$T/out.txt" && [ -d .work/T7 ]'
clean T7 --drop-debt
check "--drop-debt: cleaned up" '[ $rc -eq 0 ] && [ ! -e .work/T7 ]'
task T8 8; mr 8 merged; debt T8 dropped
clean T8
check "debt that isn't parked doesn't stop it" '[ $rc -eq 0 ] && [ ! -e .work/T8 ]'

# ---------- an MR review: the worktree and the work folder go ----------
review 9; mr 9 merged; WT9="$(st review_worktree mr-9)"
clean mr-9
check "MR review, merged: the worktree and the work folder go" '[ $rc -eq 0 ] && [ ! -e "$WT9" ] && [ ! -e .work/mr-9 ] && ! git worktree list | grep -q "mr-9"'
review 10; mr 10 closed; WT10="$(st review_worktree mr-10)"
$S/start-review.sh 10 --done > "$T/out.txt" 2>&1; rc=$?
check "start-review.sh --done does the same" '[ $rc -eq 0 ] && [ ! -e "$WT10" ] && [ ! -e .work/mr-10 ]'
review 11; mr 11 opened
clean mr-11
check "MR review, open: refused" '[ $rc -eq 1 ] && [ -d .work/mr-11 ] && [ -e "$(st review_worktree mr-11)" ]'
clean mr-11 --force
check "MR review, open, --force: cleaned up" '[ $rc -eq 0 ] && [ ! -e .work/mr-11 ] && [ ! -e "$(st review_worktree mr-11)" ]'

# ---------- a task with no branch yet (#201, ADR 0010) ----------
$S/start-task.sh B1 > /dev/null 2>&1
clean B1
check "no branch, no MR: refused like any task without an MR" '[ $rc -eq 1 ] && grep -q "no MR yet" "$T/out.txt" && [ -d .work/B1 ]'
clean B1 --force
check "no branch, --force: the work folder goes, no branch to keep or name" '[ $rc -eq 0 ] && [ ! -e .work/B1 ] && ! grep -qi "unreadable\|branch" "$T/out.txt"'

# ---------- a branch-only task (#202): finished at once, its branch kept ----------
$S/start-task.sh O1 --branch-only > /dev/null 2>&1
echo mine > o.txt   # you work on the branch by hand: untracked, and you're on it
clean O1
check "a branch-only task: finished at once, no MR needed; its work folder goes" '[ $rc -eq 0 ] && [ ! -e .work/O1 ]'
check "a branch-only task: the branch is kept, here and on origin, and you stay on it" 'has_branch feature/O1 && on_remote feature/O1 && [ "$(git branch --show-current)" = feature/O1 ] && grep -q "Kept the branch feature/O1" "$T/out.txt" && [ -f o.txt ]'
rm -f o.txt; git switch -q main

# ---------- --finished: every task, skipping what it can't clean ----------
rm -rf .work/T3 .work/T4 .work/T5 .work/T6
task F1 21; mr 21 merged
task F2 22; mr 22 closed
task F3 23; mr 23 opened
task F4 24; mr 24 merged; debt F4 parked
task F5
review 25; mr 25 merged
task F6 26   # no mr-26.json: the forge can't read it
$S/start-task.sh F7 --branch-only > /dev/null 2>&1; git switch -q main

# --finished --list (#140): what doctor reports, nothing removed.
clean --finished --list
check "--finished --list: exit 0" '[ $rc -eq 0 ]'
check "--finished --list: task, iid and the MR's state for each task with an MR" 'grep -qx "F1 21 merged" "$T/out.txt" && grep -qx "F2 22 closed" "$T/out.txt" && grep -qx "F3 23 opened" "$T/out.txt" && grep -qx "F4 24 merged" "$T/out.txt" && grep -qx "mr-25 25 merged" "$T/out.txt"'
check "--finished --list: an MR the forge can't read is unknown" 'grep -qx "F6 26 unknown" "$T/out.txt"'
check "--finished --list: a branch-only task is listed as finished, with no MR" 'grep -qx "F7 - branch-only" "$T/out.txt"'
check "--finished --list: a task with no MR isn't listed, and nothing else is printed" '! grep -q F5 "$T/out.txt" && [ "$(wc -l < "$T/out.txt" | tr -d " ")" = 7 ]'
check "--finished --list: nothing is removed" '[ -d .work/F1 ] && [ -d .work/F2 ] && [ -d .work/mr-25 ] && git show-ref --verify --quiet refs/heads/feature/F1-slug-f1'
clean --finished --list --force
check "--finished --list takes no other option" '[ $rc -eq 1 ] && [ -d .work/F1 ]'
rm -rf .work/F6

clean --finished
check "--finished: exit 0" '[ $rc -eq 0 ]'
check "--finished: the merged and closed tasks are cleaned" '[ ! -e .work/F1 ] && [ ! -e .work/F2 ] && [ ! -e .work/mr-25 ]'
check "--finished: a branch-only task is cleaned, its branch kept" '[ ! -e .work/F7 ] && has_branch feature/F7 && on_remote feature/F7 && grep -q "^Cleaned: .*F7" "$T/out.txt"'
check "--finished: the open, no-MR and parked-debt tasks are kept" '[ -d .work/F3 ] && [ -d .work/F4 ] && [ -d .work/F5 ]'
check "--finished: a summary of cleaned, skipped and still open" 'grep -q "^Cleaned: .*F1" "$T/out.txt" && grep -q "^Cleaned: .*mr-25" "$T/out.txt" && grep -q "^Skipped: F4 (parked debt" "$T/out.txt" && grep -q "^Still open: .*F3" "$T/out.txt" && grep -q "^Still open: .*F5" "$T/out.txt"'
clean --finished --force
check "--finished takes no other option" '[ $rc -eq 1 ] && [ -d .work/F5 ]'

# ---------- a merged task moves to CLICKUP_DONE_STATUS (#207) ----------
# A fake ClickUp API (curl on PATH), as in test-start-task.sh: one task in
# $CU/task.json, its list in $CU/list.json. Each status write is logged to
# $CU/writes.log and applied; $CU/fail-put makes every PUT answer HTTP 500.
CU="$T/cu"; mkdir -p "$CU" "$T/cbin"
cat > "$T/cbin/curl" <<EOF
#!/usr/bin/env bash
method=GET; body=""; prev=""
for a in "\$@"; do
  [ "\$prev" = -X ] && method="\$a"; [ "\$prev" = --data ] && body="\$a"; prev="\$a"
done
url="\${!#}"; path="\${url#*/api}"; path="\${path%%\\?*}"
echo "\$method \$path" >> "$CU/calls.log"
case "\$method \$path" in
  "GET /v2/list/"*) cat "$CU/list.json"; printf '\n200' ;;
  "GET /v2/task/"*) cat "$CU/task.json"; printf '\n200' ;;
  "PUT /v2/task/"*)
    if [ -f "$CU/fail-put" ]; then printf '{"err":"boom"}\n500'; exit 0; fi
    echo "PUT \$path \$body" >> "$CU/writes.log"
    jq --argjson b "\$body" '.status = {status: \$b.status, type: "custom"}' "$CU/task.json" > "$CU/t" && mv "$CU/t" "$CU/task.json"
    cat "$CU/task.json"; printf '\n200' ;;
  *) printf '{"err":"unexpected"}\n404' ;;
esac
EOF
chmod +x "$T/cbin/curl"
printf '{"statuses":[{"status":"to do","orderindex":0,"type":"open"},{"status":"in progress","orderindex":1,"type":"custom"},{"status":"in review","orderindex":2,"type":"custom"},{"status":"done","orderindex":3,"type":"done"},{"status":"closed","orderindex":4,"type":"closed"}]}' > "$CU/list.json"
# cu <status> <type>: the ClickUp task's status, and empty logs.
cu() { jq -n --arg s "$1" --arg ty "$2" '{id: "abc9", status: {status: $s, type: $ty}, list: {id: "L1"}, assignees: []}' > "$CU/task.json"; : > "$CU/writes.log"; : > "$CU/calls.log"; rm -f "$CU/fail-put"; }
cclean() { PATH="$T/cbin:$PATH" CLICKUP_API_BASE=http://cu.test/api CLICKUP_API_TOKEN=pk_test clean "$@"; }
status_writes() { grep -c '"status"' "$CU/writes.log"; }
rm -rf .work; git switch -q main

: > .agent.env
task D1 41; mr 41 merged; cu "in review" custom; cclean D1
check "CLICKUP_DONE_STATUS unset: cleaned, no ClickUp call" '[ $rc -eq 0 ] && [ ! -e .work/D1 ] && [ ! -s "$CU/calls.log" ]'
echo 'CLICKUP_DONE_STATUS=""' > .agent.env
task D2 42; mr 42 merged; cu "in review" custom; cclean D2
check "CLICKUP_DONE_STATUS empty: cleaned, no ClickUp call" '[ $rc -eq 0 ] && [ ! -e .work/D2 ] && [ ! -s "$CU/calls.log" ]'

echo 'CLICKUP_DONE_STATUS="done"' > .agent.env
task D3 43; mr 43 merged; cu "in review" custom; cclean D3
check "a merged MR: one status write to done, then the cleanup" '[ $rc -eq 0 ] && [ "$(status_writes)" -eq 1 ] && grep -q "\"status\":\"done\"" "$CU/writes.log" && [ ! -e .work/D3 ]'
check "... the move is said before the work folder goes" '[ "$(grep -n "Moved ClickUp task D3 to \"done\"" "$T/out.txt" | cut -d: -f1)" -lt "$(grep -n "Removed .work/D3" "$T/out.txt" | cut -d: -f1)" ]'
task D4 44; mr 44 closed; cu "in review" custom; cclean D4
check "an MR closed unmerged: cleaned, no ClickUp call" '[ $rc -eq 0 ] && [ ! -e .work/D4 ] && [ ! -s "$CU/calls.log" ]'
task D5 45; mr 45 opened; cu "in review" custom; cclean D5 --force
check "--force: cleaned, no ClickUp call" '[ $rc -eq 0 ] && [ ! -e .work/D5 ] && [ ! -s "$CU/calls.log" ]'
task D6 46; mr 46 merged; cu "in review" custom; cclean D6 --force
check "--force, even on a merged MR: no ClickUp call" '[ $rc -eq 0 ] && [ ! -e .work/D6 ] && [ ! -s "$CU/calls.log" ]'
$S/start-task.sh D7 --branch-only > /dev/null 2>&1; git switch -q main; cu "in review" custom; cclean D7
check "a branch-only task: cleaned, no ClickUp call" '[ $rc -eq 0 ] && [ ! -e .work/D7 ] && [ ! -s "$CU/calls.log" ]'
review 47; mr 47 merged; cu "in review" custom; cclean mr-47
check "an MR review (mr-<iid>): cleaned, no ClickUp call (ADR 0003)" '[ $rc -eq 0 ] && [ ! -e .work/mr-47 ] && [ ! -s "$CU/calls.log" ]'
task D8 48; mr 48 merged; cu "done" done; cclean D8
check "already done: left alone (forward only, never reopened), cleaned" '[ $rc -eq 0 ] && [ "$(status_writes)" -eq 0 ] && grep -q "left alone" "$T/out.txt" && [ ! -e .work/D8 ]'
task D9 49; mr 49 merged; cu "closed" closed; cclean D9
check "closed on ClickUp, which comes after done: left alone, cleaned" '[ $rc -eq 0 ] && [ "$(status_writes)" -eq 0 ] && [ ! -e .work/D9 ]'
task D10 50; mr 50 merged; cu "in review" custom; touch "$CU/fail-put"; cclean D10
check "a failed status write: warns, and the folder still goes" '[ $rc -eq 0 ] && grep -qi "warning" "$T/out.txt" && grep -q "500" "$T/out.txt" && [ ! -e .work/D10 ]'
echo 'CLICKUP_DONE_STATUS="shipped"' > .agent.env
task D11 51; mr 51 merged; cu "in review" custom; cclean D11
check "a status the list doesn't have: warns with the list's statuses, and the folder still goes" '[ $rc -eq 0 ] && grep -qi "warning" "$T/out.txt" && grep -q "\"shipped\"" "$T/out.txt" && grep -q "CLICKUP_DONE_STATUS" "$T/out.txt" && [ "$(status_writes)" -eq 0 ] && [ ! -e .work/D11 ]'
echo 'CLICKUP_DONE_STATUS="done"' > .agent.env
task D12 52; mr 52 merged; git switch -q "$(branch_of D12)"; cu "in review" custom; cclean D12
check "a refused cleanup (on its branch): no ClickUp call, nothing removed" '[ $rc -eq 1 ] && [ -d .work/D12 ] && [ ! -s "$CU/calls.log" ]'
git switch -q main; rm -rf .work/D12
PATH="$T/cbin:$PATH" CLICKUP_API_BASE=http://cu.test/api CLICKUP_API_TOKEN=pk_test $S/clickup.sh done mr-47 > "$T/out.txt" 2>&1; rc=$?
st state_init_review mr-53 53; cu "in review" custom
PATH="$T/cbin:$PATH" CLICKUP_API_BASE=http://cu.test/api CLICKUP_API_TOKEN=pk_test $S/clickup.sh done mr-53 > "$T/out.txt" 2>&1; rc=$?
check "clickup.sh done on an MR review: refused, no ClickUp call" '[ $rc -ne 0 ] && grep -q "ADR 0003" "$T/out.txt" && [ ! -s "$CU/calls.log" ]'
rm -rf .work/mr-53

# --finished and --finished --list (#207)
task E1 61; mr 61 merged
task E2 62; mr 62 closed
review 63; mr 63 merged
$S/start-task.sh E4 --branch-only > /dev/null 2>&1; git switch -q main
cu "in review" custom; cclean --finished --list
check "--finished --list: a merged delivery task says it'd move to done" 'grep -qx "E1 61 merged (moves to \"done\" on ClickUp)" "$T/out.txt"'
check "--finished --list: closed, review and branch-only lines unchanged" 'grep -qx "E2 62 closed" "$T/out.txt" && grep -qx "mr-63 63 merged" "$T/out.txt" && grep -qx "E4 - branch-only" "$T/out.txt"'
check "--finished --list: moves nothing, calls nothing" '[ ! -s "$CU/calls.log" ] && [ -d .work/E1 ]'
echo 'CLICKUP_DONE_STATUS=""' > .agent.env; clean --finished --list
check "--finished --list with the setting empty: the plain line" 'grep -qx "E1 61 merged" "$T/out.txt"'
echo 'CLICKUP_DONE_STATUS="done"' > .agent.env
cu "in review" custom; cclean --finished
check "--finished: the merged delivery task is moved, one line for it, and only it" '[ $rc -eq 0 ] && [ "$(status_writes)" -eq 1 ] && [ "$(grep -c "Moved ClickUp task" "$T/out.txt")" -eq 1 ] && grep -q "Moved ClickUp task E1 to \"done\"" "$T/out.txt" && [ ! -e .work/E1 ] && [ ! -e .work/E2 ] && [ ! -e .work/mr-63 ] && [ ! -e .work/E4 ]'
: > .agent.env

echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
