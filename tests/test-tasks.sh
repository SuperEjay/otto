#!/usr/bin/env bash
# Tests /tasks (scripts/agent/tasks.sh, #209) in a scratch repo with a local
# bare remote: one line per .work/ task with its stage (the router's, through
# next-stage.sh --peek), its branch, its MR and what's waiting on you. It's
# read-only and local: nothing in .work/ changes, the branch you're on stays,
# and there's no ClickUp or GitLab call.
# Usage: tests/test-tasks.sh     (exit 0 = all passed)
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
pass=0; fail=0
check() { if eval "$2"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $1"; sed 's/^/      /' "$T/out.txt" 2>/dev/null; fi; }
S=scripts/agent

# ---------- scratch repo ----------
git init -q --bare -b main "$T/remote.git"
git init -q -b main "$T/proj"; cd "$T/proj"
git config user.email t@t; git config user.name t
git remote add origin "$T/remote.git"
mkdir -p scripts .github; cp -r "$ROOT/payload/scripts/agent" scripts/
cp -r "$ROOT/payload/.github/agents" .github/   # next-stage.sh checks the stage agents first
printf '.work/\n.agent.env\n' > .gitignore
echo one > a.txt; git add -A; git commit -qm init; git push -q origin main
: > .agent.env

# No network: curl and glab log the call and fail.
mkdir -p "$T/nonet"
for c in curl glab; do printf '#!/usr/bin/env bash\necho "%s $*" >> "%s/net.log"\nexit 1\n' "$c" "$T" > "$T/nonet/$c"; chmod +x "$T/nonet/$c"; done
tasks() { PATH="$T/nonet:$PATH" $S/tasks.sh "$@" > "$T/out.txt" 2>&1; rc=$?; }
line() { grep -E "^$1( |$)" "$T/out.txt"; }
st() { bash -c 'source scripts/agent/config.sh; "$@"' _ "$@"; }
nx() { $S/next-stage.sh "$@" > /dev/null 2>&1; }

# ---------- no tasks ----------
tasks
check "no .work/: No tasks in progress." '[ $rc -eq 0 ] && [ "$(cat "$T/out.txt")" = "No tasks in progress." ]'
mkdir .work; tasks
check "an empty .work/: the same" '[ $rc -eq 0 ] && [ "$(cat "$T/out.txt")" = "No tasks in progress." ]'

# ---------- the six kinds of task ----------
# through_plan <task>: requirements approved, and a plan with every slice built.
through_plan() {
  printf '# %s\n## Acceptance criteria\n- AC-1: x\n' "$1" > ".work/$1/requirements.md"
  nx "$1"; nx "$1" approve
  printf '# Plan\n## Stop flags\n- Requirement gaps: no\n- Migration: no\n- Feature flag: no\n- Other team: no\n## Slices\n- [%s] S1: x\n' "${2:-x}" > ".work/$1/plan.md"
}

# A1: only the id, no branch yet, its requirements and route waiting on you.
$S/start-task.sh A1 > /dev/null 2>&1
printf '# A1\n## Acceptance criteria\n- AC-1: x\n## Route\nRoute: --branch-only\nWhy: a starting branch\n' > .work/A1/requirements.md

# B1: mid-build, a slice left.
$S/start-task.sh B1 build > /dev/null 2>&1
through_plan B1 " "
printf '# Tech debt parked during B1\n\n### CR-2 · minor · Naming · `a.txt:1`\n- **What:** w\n- **Status:** parked\n' > .work/B1/tech-debt.md
git switch -q main

# C1: everything done up to the pre-ship stop: the evidence and the MR
# go-ahead wait on you. Left on main, so the router must judge C1's branch.
$S/start-task.sh C1 ship > /dev/null 2>&1
through_plan C1
echo c1 > c1.txt; git add c1.txt; git commit -qm c1
D=.work/C1; H="$(git rev-parse HEAD)"
printf '# Verification: C1\nResult: PASS\nCommit: %s\n' "$H" > $D/verification.md; echo "$H" > $D/verified-head
st state_set_reviewed_sha C1 "$H"
printf '# Code review: C1\nVerdict: SHIP\n## Findings\n' > $D/code-review.md
mkdir -p $D/evidence; echo "AC-1 output" > $D/evidence/AC-1.md
printf '# Evidence: C1\nCommit: %s\n- AC-1 · `AC-1.md` · works\n' "$H" > $D/evidence/evidence.md
printf 'Export\n## What & why\nx\n' > $D/mr.md
printf '**Action Taken**\n- Export works.\n\nMerge request: <mr-link>\n' > $D/clickup-comment.md
$S/next-stage.sh C1 > "$T/out.txt" 2>&1
check "setup: C1 is at the pre-ship stop" 'grep -q "^stop pre-ship " "$T/out.txt"'
rm -f $D/changes.md   # the normal call above writes it (#211); --peek must not
git switch -q main

# E1: a branch-only task, finished at once.
$S/start-task.sh E1 --branch-only > /dev/null 2>&1
git switch -q main

# F1: its MR open, no Duo round yet, and parked debt.
$S/start-task.sh F1 done > /dev/null 2>&1
through_plan F1
st state_set_mr_iid F1 31
printf '# Tech debt parked during F1\n\n### CR-5 · major · Maintainability · `a.txt:1`\n- **What:** w\n- **Status:** parked\n' > .work/F1/tech-debt.md
git switch -q main

# mr-9: an MR review whose spec waits on you.
st state_init_review mr-9 9
git worktree add -q --detach "$(st review_worktree mr-9)" HEAD
printf '# Review spec: mr-9\nSpec source: none\n' > .work/mr-9/requirements.md

snap() { (cd .work && find . -type f -exec md5sum {} + | sort); }
before="$(snap)"; : > "$T/net.log"
tasks
check "exit 0, one line per task folder, nothing else" '[ $rc -eq 0 ] && [ "$(wc -l < "$T/out.txt" | tr -d " ")" = 6 ]'
check "A1 (no branch yet): its requirements stage, no branch yet, the requirements and route wait on you" 'line A1 | grep -q "requirements" && line A1 | grep -q "no branch yet" && line A1 | grep -q "waiting on you: approve the requirements and the route"'
check "B1 (mid-build): the build stage, the implementer next, its branch, nothing waiting" 'line B1 | grep -q "build" && line B1 | grep -q "implementer" && line B1 | grep -q "feature/B1-build" && ! line B1 | grep -q "waiting on you"'
check "C1 (pre-ship, not checked out): the ship stage, the evidence and the MR go-ahead wait on you" 'line C1 | grep -q "ship" && line C1 | grep -q "feature/C1-ship" && line C1 | grep -q "waiting on you: approve the evidence and the MR go-ahead"'
check "E1 (branch-only): branch-only, finished and ready to clean up" 'line E1 | grep -q "branch-only" && line E1 | grep -q "finished" && line E1 | grep -q "/cleanup E1"'
check "F1 (MR open): its MR, Duo's review or /cleanup once merged, and the parked debt" 'line F1 | grep -q "MR !31" && line F1 | grep -q "/fetch-review F1" && line F1 | grep -q "/cleanup F1 once" && line F1 | grep -q "1 parked debt"'
check "mr-9 (an MR review): the review marker, its MR, the spec waits on you" 'line mr-9 | grep -q "review" && line mr-9 | grep -q "MR !9" && line mr-9 | grep -q "spec" && line mr-9 | grep -q "waiting on you"'
check "B1 has parked debt but no MR yet: no note, it only shows once there's an MR" '! line B1 | grep -q "parked"'
# The words come from the router now (#227): every line is as it was when
# tasks.sh kept its own table of stops (#209), byte for byte.
check "every line, byte for byte, as /tasks printed it before the router owned the words" '[ "$(cat "$T/out.txt")" = "A1 · requirements · no branch yet · stopped at requirements · waiting on you: approve the requirements and the route
B1 · build · feature/B1-build · next: implementer
C1 · ship · feature/C1-ship · stopped at pre-ship · waiting on you: approve the evidence and the MR go-ahead
E1 · branch-only · branch-only feature/E1 · run ended · waiting on you: finished, ready to clean up: /cleanup E1 (the branch stays)
F1 · duo · feature/F1-done · MR !31 · run ended · waiting on you: Duo'"'"'s review: /fetch-review F1 once Duo has commented, or /cleanup F1 once the MR is merged; 1 parked debt in tech-debt.md to copy before /cleanup
mr-9 (review) · spec · review worktree · MR !9 · stopped at spec · waiting on you: the spec: a ClickUp task or the ACs, or approve the MR description" ]'
check "tasks.sh keeps no table of stop ids or verbs: the router's words, laid out" '! grep -qE "requirements\)|pre-ship\)|fix-limit\)|run\)|stop\)|end\)" scripts/agent/tasks.sh'

# ---------- read-only, local only ----------
check "no network: no curl or glab call at all" '[ ! -s "$T/net.log" ]'
check "nothing in .work/ changed (no status.md, run.log or changes.md written)" '[ "$(snap)" = "$before" ] && [ ! -f .work/C1/changes.md ]'
check "you stay on the branch you were on" '[ "$(git branch --show-current)" = main ]'

# ---------- an approval at the task's own commit, read from another branch ----------
git switch -q feature/C1-ship; nx C1; nx C1 approve; git switch -q main
tasks
check "C1's pre-ship stop approved on its branch: from main, the shipper is next, nothing waits (the evidence approval is read at C1's tip)" 'line C1 | grep -q "next: shipper" && ! line C1 | grep -q "waiting on you"'

# ---------- a stop no approval passes (#227) ----------
cp .work/B1/plan.md "$T/plan.keep"; sed 's/^- Migration: no$/- Migration: maybe/' "$T/plan.keep" > .work/B1/plan.md
tasks
check "B1's plan unreadable: stopped at plan, and a file needs fixing (not 'approve the plan')" 'line B1 | grep -q "stopped at plan · waiting on you: a file needs fixing: say continue to the pipeline agent to see which$"'
cp "$T/plan.keep" .work/B1/plan.md

# ---------- the sync stop (#247) ----------
git switch -q feature/F1-done; echo f1 > f1.txt; git add f1.txt; git commit -qm "feat: f1"; git push -q origin HEAD
echo more >> f1.txt; git commit -qam "fix: by hand"; git switch -q main; tasks
check "F1, a commit not on its open MR: verified next" 'line F1 | grep -q "F1 · sync · feature/F1-done · MR !31 · next: verifier"'
H="$(git rev-parse feature/F1-done)"; printf '# Verification: F1\nResult: PASS\nCommit: %s\n' "$H" > .work/F1/verification.md; echo "$H" > .work/F1/verified-head
tasks
check "... once verified: stopped at sync, the push waits on you" 'line F1 | grep -q "stopped at sync · waiting on you: approve the push of the commits not on the MR yet"'

# ---------- a task the router can't read ----------
mv .github/agents/planner.agent.md "$T/planner.keep"
tasks
check "the router can't decide (an agent file missing): the line says so, the others still print" '[ $rc -eq 0 ] && line B1 | grep -q "planner.agent.md" && [ "$(wc -l < "$T/out.txt" | tr -d " ")" = 6 ]'
mv "$T/planner.keep" .github/agents/planner.agent.md

echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
