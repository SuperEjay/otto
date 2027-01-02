#!/usr/bin/env bash
# Tests next-stage.sh, the auto run's router, in a scratch repo with a local
# bare remote: fixture .work/ files for each stage, and the one line it prints
# (run / stop / end) or what `approve` accepts.
# Usage: tests/test-next-stage.sh     (exit 0 = all passed)
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
. "$ROOT/tests/lib/portable.sh"
pass=0; fail=0
check() { if eval "$2"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $1"; cat "$T/out.txt" 2>/dev/null | sed 's/^/      /'; fi; }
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
: > .agent.env   # MAX_AUTO_FIX_ROUNDS stays at its default, 2
W=.work/T1

# commit_change: move HEAD.  verify PASS|FAIL: verification.md at HEAD (PASS also
# records the verified commit, as run-checks.sh all does).
commit_change() { echo x >> a.txt; git commit -qam change; }
verify() {
  printf '# Verification: T1\nResult: %s\nCommit: %s\n' "$1" "$(git rev-parse HEAD)" > $W/verification.md
  if [ "$1" = PASS ]; then git rev-parse HEAD > $W/verified-head; else rm -f $W/verified-head; fi
}

# mark_reviewed: the reviewer reviewed HEAD (what review-signals.sh --mark-reviewed records).
mark_reviewed() { bash -c 'source scripts/agent/config.sh; state_set_reviewed_sha T1 "$(git rev-parse HEAD)"'; }
# review_md "<decision> <route> <status>"...: code-review.md with one finding per argument.
review_md() {
  local i=0 f d r st
  { echo "# Code review: T1"; echo "Verdict: FIX FIRST"; echo "## Findings"
    for f in "$@"; do
      i=$((i + 1)); read -r d r st <<< "$f"
      echo "### CR-$i · major · Correctness · \`a.txt:$i\`"
      echo "- **Problem:** p"; echo "- **Effort:** S · **Recommend:** fix"
      echo "- **Decision:** $d · **Route:** $r"; echo "- **Status:** $st"
    done
  } > $W/code-review.md
}

# evidence_md [sha]: an evidence manifest captured at this commit (default HEAD):
# a plain list of items, id · file · caption, no checkboxes (#212).
evidence_md() {
  mkdir -p $W/evidence; echo "AC-1 output" > $W/evidence/AC-1.md; echo "AC-2 output" > $W/evidence/AC-2.md
  printf '# Evidence: T1\nCommit: %s\n- AC-1 · `AC-1.md` · works\n- AC-2 · `AC-2.md` · also works\n' "${1:-$(git rev-parse HEAD)}" > $W/evidence/evidence.md
}

# mr_opened: what create-mr.sh records.
mr_opened() { bash -c 'source scripts/agent/config.sh; state_set_mr_iid T1 7'; }

# duo_round <n>: what fetch-duo-review.sh records for a new Duo round.
duo_round() { bash -c 'source scripts/agent/config.sh; state_set_review T1 "$1" "ids$1"' _ "$1"; }
# triage_md <round> <replied yes|no> <verdict>...: review-triage.md with one thread per verdict.
triage_md() {
  local round="$1" replied="$2" v i=0; shift 2
  { echo "# Duo review triage: T1"; echo "Round: $round"; [ "$replied" = yes ] && echo "Replied: yes"
    echo "| Thread | File:line | Verdict | Reason | Commit |"; echo "|---|---|---|---|---|"
    for v in "$@"; do i=$((i + 1)); echo "| d$i | a.txt:$i | $v | r | |"; done
  } > $W/review-triage.md
}

# next <args>: run next-stage.sh, output in $T/out.txt and $out, exit code in $rc.
next() { $S/next-stage.sh "$@" > "$T/out.txt" 2>&1; rc=$?; out="$(cat "$T/out.txt")"; }

# ---------- no task state ----------
next T1
check "no task state: exit 1, pointing at /start-task" '[ $rc -eq 1 ] && grep -q "/start-task" "$T/out.txt"'

$S/start-task.sh T1 router > "$T/out.txt" 2>&1

# ---------- the stage agents know an auto run (an old or kept agent file doesn't) ----------
AG=.github/agents
cp $AG/planner.agent.md "$T/planner.keep"
sedi '/^## In an auto run$/d' $AG/planner.agent.md
cp "$T/planner.keep" $AG/planner.agent.md.new   # what install.sh --update writes next to a kept file
next T1
check "a stage agent without the auto-run section: exit 1, naming it and its .new" '[ $rc -eq 1 ] && grep -qF "$AG/planner.agent.md" "$T/out.txt" && grep -qF "planner.agent.md.new" "$T/out.txt"'
check "no decision is recorded for it" '[ ! -f $W/status.md ]'
next T1 approve
check "approve checks the agents too" '[ $rc -eq 1 ] && grep -qF "$AG/planner.agent.md" "$T/out.txt"'
rm $AG/planner.agent.md.new; next T1
check "no .new next to it: exit 1, naming it, pointing at --update rather than a .new" '[ $rc -eq 1 ] && grep -qF "$AG/planner.agent.md" "$T/out.txt" && ! grep -qF ".new" "$T/out.txt" && grep -q -- "--update" "$T/out.txt"'
rm $AG/planner.agent.md; next T1
check "a missing stage agent: exit 1, naming it" '[ $rc -eq 1 ] && grep -qF "$AG/planner.agent.md" "$T/out.txt" && ! grep -qF ".new" "$T/out.txt"'
cp "$T/planner.keep" $AG/planner.agent.md
sedi '/^## In an auto run$/d' $AG/pipeline.agent.md 2>/dev/null
next T1
check "only the eight stage agents are checked, not the orchestrator" '[ $rc -eq 0 ]'
cp "$ROOT/payload/.github/agents/pipeline.agent.md" $AG/; rm -f $W/status.md

# ---------- requirements: always stops ----------
next T1
check "no requirements.md: run the requirements agent" '[ $rc -eq 0 ] && [ "$out" = "run requirements AUTO RUN. Analyse T1." ]'
printf '# T1: Export\n## Acceptance criteria\n- AC-1: x\n' > $W/requirements.md
next T1
check "requirements.md written: stop for the user" '[ $rc -eq 0 ] && [[ "$out" == "stop requirements "*"requirements.md"* ]]'
check "status.md records the pending stop" 'grep -q "^Pending stop: requirements " $W/status.md'

# ---------- approve: tied to what the stop was about ----------
echo "- AC-2: y" >> $W/requirements.md
next T1 approve
check "approve refuses a stop that changed since it was shown" '[ $rc -eq 1 ] && grep -q "changed" "$T/out.txt"'
next T1; next T1 approve
check "approve records the shown stop" '[ $rc -eq 0 ] && grep -q "^Approved requirements: " $W/status.md'
next T1
check "approved requirements: run the planner" '[ "$out" = "run planner AUTO RUN. Plan T1." ]'
next T1 approve
check "approve with no pending stop: exit 1" '[ $rc -eq 1 ] && grep -q "No stop" "$T/out.txt"'
echo "- AC-3: z" >> $W/requirements.md
next T1
check "requirements changed after approval: the stop repeats" '[[ "$out" == "stop requirements "* ]]'
next T1; next T1 approve; next T1
check "approved again: on to the planner" '[ "$out" = "run planner AUTO RUN. Plan T1." ]'
cp $W/state.env "$T/state.keep"
bash -c 'source scripts/agent/config.sh; state_set_adopted T1 branch'
next T1
check "an adopted task: the planner is told to credit the existing commits (ADR 0004)" '[ "$out" = "run planner AUTO RUN. Plan T1. The branch was adopted: tick the slices its existing commits already cover." ]'
cp "$T/state.keep" $W/state.env

# ---------- run.log: one line per decision and approval (ADR 0002) ----------
# "<UTC time> <run|stop|end|approve> <agent or stop id, - for end> round=<n>/<max> head=<short HEAD>"
$S/start-task.sh T3 runlog > "$T/out.txt" 2>&1
L=.work/T3/run.log
HEAD7="$(git rev-parse --short HEAD)"
# log_line <n>: line n of T3's run.log, with the time checked and cut off.
log_line() { sed -n "${1}p" $L | sed -nE 's/^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z //p'; }
log_count() { [ -f $L ] && wc -l < $L | tr -d ' ' || echo 0; }
check "no run.log before the first decision" '[ ! -f $L ]'
next T3
check "run: logged with the agent, the fix round and HEAD" '[ "$(log_line 1)" = "run requirements round=0/2 head=$HEAD7" ]'
printf '# T3: Export\n## Acceptance criteria\n- AC-1: x\n' > .work/T3/requirements.md
next T3
check "stop: logged with the stop id" '[ "$(log_line 2)" = "stop requirements round=0/2 head=$HEAD7" ]'
echo "- AC-2: y" >> .work/T3/requirements.md
next T3 approve
check "a refused approval logs nothing" '[ $rc -eq 1 ] && [ "$(log_count)" -eq 2 ]'
next T3; next T3 approve
check "approve: logged with the stop id, after the stop it approves" '[ "$(log_line 3)" = "stop requirements round=0/2 head=$HEAD7" ] && [ "$(log_line 4)" = "approve requirements round=0/2 head=$HEAD7" ]'
next T3 approve
check "approve with no stop pending logs nothing" '[ $rc -eq 1 ] && [ "$(log_count)" -eq 4 ]'
next T3
check "lines are only ever appended" '[ "$(log_count)" -eq 5 ] && [ "$(log_line 5)" = "run planner round=0/2 head=$HEAD7" ]'
check "status.md doesn't change because of run.log" '! grep -q "run.log" .work/T3/status.md'
git switch -q "$(bash -c 'source scripts/agent/config.sh; state_branch T1')"   # start-task.sh switched to T3's branch

# ---------- a task with no branch yet: requirements, then the route (#201, ADR 0010) ----------
$S/start-task.sh R1 > "$T/out.txt" 2>&1
R=.work/R1
# route_md <route line>: requirements.md with a ## Route section holding that line.
route_md() { printf '# R1: Export\n## Acceptance criteria\n- AC-1: x\n\n## Route\nRoute: %s\nWhy: the task names it\n' "$1" > $R/requirements.md; }
next R1
check "no branch, no requirements.md: the requirements agent, told to propose the route" '[ "$out" = "run requirements AUTO RUN. Analyse R1. It has no branch yet: propose its route under ## Route in requirements.md." ]'
printf '# R1: Export\n## Acceptance criteria\n- AC-1: x\n' > $R/requirements.md
next R1
check "no branch, no Route line: the requirements stop, saying the route is missing" '[[ "$out" == "stop requirements "* ]] && grep -q "Route" "$T/out.txt"'
next R1 approve
check "no Route line: approve refused, naming the line" '[ $rc -eq 1 ] && grep -q "Route:" "$T/out.txt" && ! grep -q "^Approved requirements" $R/status.md'
for bad in "--branch" "--branch -x" "--mr abc" "--mr 7 8" 'x; rm -rf /' "--branch-only -x" "--branch-only a b" "--branch-only feat/\$(id)" "--branch-onlyx" "Feat Thing" "--branch feat/\$(id)"; do
  route_md "$bad"; next R1; next R1 approve
  check "Route: $bad is refused at approve" '[ $rc -eq 1 ] && grep -q "Route:" "$T/out.txt"'
done
route_md "--branch feat/x"
next R1
check "the requirements stop shows the proposed route" '[[ "$out" == "stop requirements "* ]] && [[ "$out" == *"--branch feat/x"* ]]'
next R1 approve
check "approving requirements approves the route" '[ $rc -eq 0 ] && grep -q "^Approved requirements: " $R/status.md'
next R1
check "approved, still no branch: the route, for the orchestrator to apply" '[ $rc -eq 0 ] && [ "$out" = "route --branch feat/x" ]'
check "the route is no pending stop" 'grep -qx "Pending stop: " $R/status.md'
printf '# Plan\n## Stop flags\n- Requirement gaps: no\n- Migration: no\n- Feature flag: no\n- Other team: no\n## Slices\n- [ ] S1: x\n' > $R/plan.md
next R1
check "no branch: never the planner or a later stage, even with a plan.md" '[ "$out" = "route --branch feat/x" ]'
next R1
check "asked again: the same route, no stalled stop" '[ "$out" = "route --branch feat/x" ]'
check "run.log logs the route" 'grep -qE " route - round=" $R/run.log'
for good in "export-csv" "--mr 142" "--branch release/2.1_fix" "--branch-only" "--branch-only export-csv" "--branch-only release/2.0"; do
  route_md "$good"; next R1; next R1 approve; next R1
  check "Route: $good is applied as given" '[ "$out" = "route $good" ]'
done
route_md "--branch feat/x"; next R1; next R1 approve
bash -c 'source scripts/agent/config.sh; state_set_branch R1 feat/x'
next R1
check "once the route is applied, the run goes on past requirements" '[[ "$out" == "run "* ]] && [[ "$out" != "route "* ]] && [[ "$out" != "run requirements "* ]]'

# ---------- a branch-only task (#202): the router never runs its stages ----------
$S/start-task.sh R2 > "$T/out.txt" 2>&1
printf '# R2: Release\n## Acceptance criteria\n- AC-1: x\n\n## Route\nRoute: --branch-only release/2.0\nWhy: the team only wants the branch\n' > .work/R2/requirements.md
next R2
check "a --branch-only route: the requirements stop says approving it pushes the branch and ends the run" '[[ "$out" == "stop requirements "* ]] && [[ "$out" == *"/start-task R2 --branch-only release/2.0"* ]] && [[ "$out" == *"ends the run"* ]]'
next R2 approve; next R2
check "approved: the --branch-only route, for the orchestrator to apply" '[ "$out" = "route --branch-only release/2.0" ]'
bash -c 'source scripts/agent/config.sh; state_set_branch R2 release/2.0; state_set_branch_only R2'
next R2
check "after the --branch-only route is applied: the run ends, never the planner" '[[ "$out" == "end "* ]] && [[ "$out" == *"release/2.0"* ]]'
bash -c 'source scripts/agent/config.sh; state_init O1; state_set_branch O1 feature/O1; state_set_branch_only O1'
next O1
check "a branch-only task: the run ends, naming its branch and how to hand it to the pipeline" '[ $rc -eq 0 ] && [[ "$out" == "end "* ]] && [[ "$out" == *"feature/O1"* ]] && [[ "$out" == *"/start-task O1 --branch feature/O1"* ]]'
check "a branch-only task: no requirements agent, even with no requirements.md" '[ ! -f .work/O1/requirements.md ] && [[ "$out" != *"requirements"* ]]'
check "a branch-only task: no pending stop, the end logged" 'grep -qx "Pending stop: " .work/O1/status.md && grep -qE " end - round=" .work/O1/run.log'
next O1 approve
check "a branch-only task: nothing to approve" '[ $rc -eq 1 ]'

# ---------- plan: stops only on a flag or more than 6 slices ----------
# plan_md <slices> [gaps] [migration] [flag] [team]: a plan with unchecked S slices.
plan_md() {
  local i
  { echo "# Plan: T1"; echo "## Slices"
    for i in $(seq 1 "$1"); do echo "- [ ] S$i: slice $i"; echo "  - Files: \`a.txt\`"; done
    echo "## Stop flags"
    echo "- Requirement gaps: ${2:-no}"; echo "- Migration: ${3:-no}"
    echo "- Feature flag: ${4:-no}"; echo "- Other team: ${5:-no}"
  } > $W/plan.md
}
# A plan with no Stop flags heading at all (v2 dropped the separate check for
# v1.1.0 tasks, ADR 0002): the same plan stop as a missing line.
printf '# Plan: T1\n## Slices\n- [ ] S1: one\n' > $W/plan.md
next T1
check "plan.md with no Stop flags heading: stop plan, naming the missing line" '[ $rc -eq 0 ] && [[ "$out" == "stop plan "*"Requirement gaps"* ]]'
printf '# Plan: T1\n## Slices\n- [ ] S1: one\n## Stop flags\n- Migration: no\n' > $W/plan.md
next T1
check "Stop flags heading missing a line: stop plan, naming the missing line" '[[ "$out" == "stop plan "*"Requirement gaps"* ]]'
next T1 approve
check "an unreadable plan can't be approved" '[ $rc -eq 1 ]'
plan_md 3 no yes
next T1
check "a migration flag stops the plan" '[[ "$out" == "stop plan "*"Migration"* ]]'
check "no auto-decision for a plan that stops" '[ ! -f $W/auto-decisions.md ]'
R=scripts/agent/next-stage.sh
check "the slice limit is set once, as MAX_PLAN_SLICES" '[ "$(grep -c "^MAX_PLAN_SLICES=6$" $R)" -eq 1 ] && ! grep -qE "gt 6|than 6|6 or fewer|^#.* 6 S slices" $R'
plan_md 6
next T1
check "6 slices go on, as an auto-decision" '[[ "$out" == "run implementer "* ]] && grep -q "6 or fewer slices" $W/auto-decisions.md'
rm $W/auto-decisions.md
plan_md 7
next T1
check "7 slices stop the plan" '[[ "$out" == "stop plan "*"7 slices (more than 6)"* ]]'
next T1 approve; next T1
check "an approved plan goes on" '[[ "$out" != stop* ]] && [ ! -f $W/auto-decisions.md ]'
sedi 's/^- \[ \] S1:/- [x] S1:/' $W/plan.md; next T1
check "a ticked slice doesn't bring the approved plan's stop back" '[[ "$out" == "run implementer "* ]]'
sedi 's/^- \[ \] S2:/- [X] S2:/' $W/plan.md; next T1
check "nor does a second one" '[[ "$out" == "run implementer "* ]]'
sedi 's/^- \[ \] S7: slice 7/- [ ] S7: slice 7 (changed)/' $W/plan.md; next T1
check "a changed slice does bring it back" '[[ "$out" == "stop plan "*"7 slices"* ]]'
plan_md 3
next T1
BUILD="run implementer AUTO RUN. Build T1: implement the next unchecked slice in plan.md."
check "a plan with no flags goes on to the implementer" '[ "$out" = "$BUILD" ]'
check "and records the auto-decision under the Plan rule" '[ "$(grep -c "Plan accepted without a stop" $W/auto-decisions.md)" -eq 1 ] && grep -q "Rule:.*Plan" $W/auto-decisions.md'
next T1
check "the auto-decision is recorded once per plan" '[ "$(grep -c "Plan accepted without a stop" $W/auto-decisions.md)" -eq 1 ]'
echo "- AC-4: w" >> $W/requirements.md
next T1; next T1 approve
cp $W/state.env "$T/state.keep"; bash -c 'source scripts/agent/config.sh; state_set_adopted T1 branch'
next T1
check "an adopted task's re-plan still says the branch was adopted" '[ "$out" = "run planner AUTO RUN. Requirements for T1 changed; update plan.md. The branch was adopted: tick the slices its existing commits already cover." ]'
cp "$T/state.keep" $W/state.env
next T1
check "requirements changed after the plan: run the planner to update it" '[ "$out" = "run planner AUTO RUN. Requirements for T1 changed; update plan.md." ]'
next T1
check "the planner changed nothing for the new requirements: stop stalled, offering to keep the plan" '[[ "$out" == "stop stalled planner "*"keep plan.md as it is"* ]]'
next T1 approve; next T1
check "approved: the plan is kept for the new requirements, no planner loop" '[ "$out" = "run implementer AUTO RUN. Build T1: implement the next unchecked slice in plan.md." ]'
plan_md 4
next T1
check "updated plan: accepted again" '[ "$out" = "$BUILD" ] && [ "$(grep -c "Plan accepted without a stop" $W/auto-decisions.md)" -eq 2 ]'

# ---------- slices ----------
sedi 's/^- \[ \] S1:/- [x] S1:/; s/^- \[ \] S2:/- [x] S2:/; s/^- \[ \] S3:/- [x] S3:/' $W/plan.md
next T1
check "one slice left: still the implementer" '[ "$out" = "$BUILD" ]'
check "ticked slices don't add another plan auto-decision" '[ "$(grep -c "Plan accepted without a stop" $W/auto-decisions.md)" -eq 2 ]'
sedi 's/^- \[ \] S4:/- [x] S4:/' $W/plan.md
next T1
check "every slice ticked: not the implementer" '[ "$out" != "$BUILD" ]'
printf '## Review slices\n- [ ] R1: fix CR-2\n' >> $W/plan.md
next T1
check "an unchecked review slice: the implementer" '[ "$out" = "$BUILD" ]'
sedi 's/^- \[ \] R1:/- [x] R1:/' $W/plan.md

# ---------- verify, and the fix-round limit ----------
VERIFY="run verifier AUTO RUN. Verify T1."
FIX="run implementer AUTO RUN. Fix the verification failures for T1 (see verification.md)."
next T1
check "all slices built: run the verifier" '[ "$out" = "$VERIFY" ]'
verify FAIL; next T1
check "FAIL at HEAD: back to the implementer, fix round 1" '[ "$out" = "$FIX" ] && grep -qx "Fix round: 1/2" $W/status.md'
next T1
check "the same run again with nothing changed: stop stalled" '[[ "$out" == "stop stalled implementer "* ]]'
check "and the round isn't counted twice" 'grep -qx "Fix round: 1/2" $W/status.md'
next T1
check "asked again without an approval: still stalled" '[[ "$out" == "stop stalled implementer "* ]]'
check "run.log grows on each call, and the stall is still seen (run.log isn't an input)" '[ "$(grep -c " stop stalled " $W/run.log)" -ge 2 ]'
commit_change; next T1
check "HEAD moved since the FAIL: verify again" '[ "$out" = "$VERIFY" ]'
verify FAIL; next T1
check "second FAIL: fix round 2" '[ "$out" = "$FIX" ] && grep -qx "Fix round: 2/2" $W/status.md'
commit_change; verify FAIL; next T1
check "third FAIL: stop at MAX_AUTO_FIX_ROUNDS (default 2)" '[[ "$out" == "stop fix-limit "*"2 fix rounds"* ]]'
next T1 approve; next T1
check "approving the fix-limit stop allows another round" '[ "$out" = "$FIX" ] && grep -qx "Fix round: 1/2" $W/status.md'
next T1
next T1 approve; next T1
check "approving the stalled stop runs the stage once more" '[ "$out" = "$FIX" ]'
check "approving the stalled stop doesn't start the fix rounds over" 'grep -qx "Fix round: 1/2" $W/status.md'
next T1
check "still nothing changed: stalled again" '[[ "$out" == "stop stalled implementer "* ]]'
printf '# Verification: T1\nResult: FAIL\n' > $W/verification.md
next T1
check "verification.md without a Commit line: a stop no approval passes" '[[ "$out" == "stop verify "*"Commit:"* ]] && { next T1 approve; [ $rc -eq 1 ]; }'
commit_change; verify PASS; rm $W/verified-head; next T1
check "PASS without the verified commit recorded: verify again" '[ "$out" = "$VERIFY" ]'
verify PASS; next T1
check "PASS at the verified commit: past the verifier" '[ "$out" != "$VERIFY" ] && [ "$out" != "$FIX" ]'

# ---------- code review ----------
REVIEW="run reviewer AUTO RUN. Review T1."
QUICK="run implementer AUTO RUN. Fix the review findings for T1 (Decision: fix, Route: quick, Status: open in code-review.md)."
check "verified, not reviewed at HEAD: run the reviewer" '[ "$out" = "$REVIEW" ]'
mark_reviewed; next T1
check "reviewed at HEAD but no code-review.md: a stop no approval passes" '[[ "$out" == "stop review "*"code-review.md"* ]] && { next T1 approve; [ $rc -eq 1 ]; }'
review_md "fix quick open" "debt _ open" "skip _ open"
next T1
check "an open quick fix: back to the implementer, a fix round on the same count as verify" '[ "$out" = "$QUICK" ] && grep -qx "Fix round: 2/2" $W/status.md'
commit_change; verify PASS; next T1
check "after the fix: verify passed, a delta review" '[ "$out" = "$REVIEW" ]'
mark_reviewed; review_md "fix quick fixed" "_pending_ _(set_if_fix)_ open"
next T1
check "a finding without a decision: stop review" '[[ "$out" == "stop review "*"CR-2"* ]]'
next T1 approve
check "approve refuses while a finding has no decision" '[ $rc -eq 1 ] && grep -q "CR-2" "$T/out.txt"'
next T1 approve --without AC-1
check "approve --without at a stop other than pre-ship: refused, names pre-ship (#212)" '[ $rc -eq 1 ] && grep -q "pre-ship" "$T/out.txt" && ! grep -q "^Approved review: " $W/status.md'
review_md "fix quick verified" "fix _(set_if_fix)_ open"
next T1
check "an open fix without a route: stop review" '[[ "$out" == "stop review "*"CR-2"* ]]'
review_md "fix quick verified" "fix re-plan open"
next T1
check "a re-plan route: stop review" '[[ "$out" == "stop review "*"re-plan"* ]]'
next T1 approve; next T1
check "approved: the planner adds review slices" '[ "$out" = "run planner AUTO RUN. Re-plan the review findings for T1 (Route: re-plan in code-review.md)." ]'
review_md "fix re-plan open" "fix requirements open"
next T1; next T1 approve; next T1
check "a requirements route goes furthest back: the requirements agent" '[ "$out" = "run requirements AUTO RUN. Update requirements for T1 from the code review (Route: requirements in code-review.md)." ]'
review_md "fix quick open"; next T1
check "after approving a review stop, another quick fix: the count started over, fix round 1" 'grep -qx "Fix round: 1/2" $W/status.md'
commit_change; verify PASS; mark_reviewed
review_md "fix quick verified" "debt _ open" "skip _ open"
next T1
check "settled review: past the reviewer, fix rounds start over" '[ "$out" != "$REVIEW" ] && [[ "$out" != "stop review"* ]] && grep -qx "Fix round: 0/2" $W/status.md'

# ---------- evidence ----------
EVIDENCE="run evidence AUTO RUN. Capture evidence for T1."
check "settled review: capture evidence" '[ "$out" = "$EVIDENCE" ]'
mkdir -p $W/evidence; printf '# Evidence: T1\n- AC-1 · `AC-1.md` · works\n' > $W/evidence/evidence.md
next T1
check "evidence.md without a Commit line: a stop no approval passes" '[[ "$out" == "stop evidence "*"Commit:"* ]] && { next T1 approve; [ $rc -eq 1 ]; }'
evidence_md 0000000000000000000000000000000000000000; next T1
check "evidence captured at another commit: capture again" '[ "$out" = "$EVIDENCE" ]'
evidence_md; next T1
check "evidence at HEAD: past the evidence agent" '[ "$out" != "$EVIDENCE" ] && [[ "$out" != "stop evidence"* ]]'

# ---------- the pre-ship stop, and the shipper in two steps ----------
check "evidence at HEAD, no mr.md: the shipper writes it without pushing" '[ "$out" = "run shipper AUTO RUN. Write mr.md for T1. Don'"'"'t push or create the MR." ]'
printf 'Export invoices\n## What & why\nx\n' > $W/mr.md
next T1
check "mr.md but no clickup-comment.md: the shipper writes it, still without pushing (#213)" '[ "$out" = "run shipper AUTO RUN. Write mr.md for T1. Don'"'"'t push or create the MR." ]'
printf '**Action Taken**\n- Invoices export as CSV.\n\nMerge request: <mr-link>\n' > $W/clickup-comment.md
next T1
check "mr.md written: the one pre-ship stop" '[[ "$out" == "stop pre-ship "*"evidence.md"*"mr.md"*"auto-decisions.md"* ]]'
check "the pre-ship stop names clickup-comment.md for review (#213)" '[[ "$out" == *"clickup-comment.md"* ]]'
check "the pre-ship stop: approve in chat, approve without, retake; no ticks, no terminal script (#212)" '[[ "$out" == *"approve without AC-2"*"retake AC-2"* ]] && [[ "$out" != *"approve-evidence.sh"* ]] && [[ "$out" != *"Tick"* ]]'
check "no gaps in verification.md: the stop doesn't mention gaps (#114)" '[[ "$out" != *"gap"* ]]'
cp $W/verification.md "$T/verification.keep"
printf '## Gaps\n- e2e skipped: no @playwright/test in package.json\n- AC-2: the export dialog isn'"'"'t tested end to end\n' >> $W/verification.md; next T1
check "verification.md lists gaps: the pre-ship stop says how many, and where (#114)" '[[ "$out" == "stop pre-ship "*"verification.md lists 2 gap(s)"*"Gaps section"* ]]'
check "gaps and no Playwright: the stop points to the gap-checker agent (#123)" '[[ "$out" == *"gap-checker"*"Check the gaps for T1"* ]]'
echo '{"devDependencies":{"@playwright/test":"^1.50.0"}}' > package.json; next T1
check "gaps with Playwright: no gap-checker line" '[[ "$out" == *"2 gap(s)"* ]] && [[ "$out" != *"gap-checker"* ]]'
rm package.json
cp "$T/verification.keep" $W/verification.md
printf '## Gaps\n- pre-existing: tests/a.test.js > A old (also fails on main at abc1234)\n- pre-existing: tests/b.test.js > B old (also fails on main at abc1234)\n- waived: unit: tests/c.test.js > C: needs the SMTP sandbox\n- e2e skipped: no @playwright/test in package.json\n' >> $W/verification.md; next T1
check "pre-existing and waived failures are gaps the pre-ship stop counts (#162, #163)" '[[ "$out" == "stop pre-ship "*"verification.md lists 4 gap(s)"* ]]'
cp "$T/verification.keep" $W/verification.md; next T1
# Approving in chat (#212): the pipeline agent runs next-stage.sh approve [--without ids] on the user's reply.
SHIP="run shipper AUTO RUN. Ship T1. The user confirmed the push at the pre-ship stop."
approved_files() { grep -v '^#' $W/evidence/APPROVED | awk '{print $2}' | tr '\n' ' '; }
fp0="$(grep "^Pending stop: " $W/status.md)"
next T1 approve --without AC-9
check "approve without an id not in the manifest: refused, names it, nothing recorded, the stop stays" '[ $rc -eq 1 ] && grep -q "AC-9" "$T/out.txt" && [ ! -f $W/evidence/APPROVED ] && ! grep -q "^Approved pre-ship: " $W/status.md && [ "$(grep "^Pending stop: " $W/status.md)" = "$fp0" ]'
next T1 approve --without AC-1,AC-9
check "one unknown id among known ones: still refused, nothing recorded" '[ $rc -eq 1 ] && grep -q "AC-9" "$T/out.txt" && [ ! -f $W/evidence/APPROVED ]'
next T1 approve --without
check "--without with no ids: refused, nothing recorded" '[ $rc -eq 1 ] && [ ! -f $W/evidence/APPROVED ]'
next T1 approve --bogus
check "approve with an unknown option: usage, nothing recorded" '[ $rc -eq 1 ] && grep -q "usage" "$T/out.txt" && [ ! -f $W/evidence/APPROVED ]'
next T1
check "after a refusal the pre-ship stop is shown again, same fingerprint" '[[ "$out" == "stop pre-ship "* ]] && [ "$(grep "^Pending stop: " $W/status.md)" = "$fp0" ]'
rm $W/evidence/AC-2.md; next T1 approve
check "approve with an item whose file is gone: refused, names it, nothing recorded" '[ $rc -eq 1 ] && grep -q "AC-2.md" "$T/out.txt" && [ ! -f $W/evidence/APPROVED ]'
echo "AC-2 output" > $W/evidence/AC-2.md
next T1 approve
check "approve at pre-ship: records the evidence approval of every item and the stop (#212)" '[ $rc -eq 0 ] && grep -q "^Approved pre-ship: " $W/status.md && [ "$(approved_files)" = "evidence.md AC-1.md AC-2.md " ] && grep -q "at commit $(git rev-parse HEAD)" $W/evidence/APPROVED'
$S/upload-evidence.sh T1 --check > "$T/out.txt" 2>&1; rc=$?
check "... upload-evidence.sh --check passes with both files" '[ $rc -eq 0 ] && grep -q "valid: 2 file" "$T/out.txt"'
next T1
check "approved in chat: the shipper ships" '[ "$out" = "$SHIP" ]'
echo "retaken" > $W/evidence/AC-1.md; next T1
check "an evidence file changed after approval, same HEAD and manifest: the pre-ship stop again (#212)" '[[ "$out" == "stop pre-ship "* ]]'
next T1 approve --without "ac-2, AC-1"
check "approve without every item, ids in any case with spaces: an empty approved set" '[ $rc -eq 0 ] && [ "$(approved_files)" = "evidence.md " ]'
next T1
check "... the shipper ships with no evidence" '[ "$out" = "$SHIP" ]'
echo "- note" >> $W/evidence/evidence.md; next T1
check "evidence.md changed after approval: the pre-ship stop again" '[[ "$out" == "stop pre-ship "* ]]'
next T1 approve --without AC-2
check "approve without AC-2: AC-2 left out of APPROVED" '[ $rc -eq 0 ] && [ "$(approved_files)" = "evidence.md AC-1.md " ]'
$S/upload-evidence.sh T1 --check > "$T/out.txt" 2>&1; rc=$?
check "... upload-evidence.sh --check counts only AC-1" '[ $rc -eq 0 ] && grep -q "valid: 1 file" "$T/out.txt"'
next T1
check "approved again: the shipper ships" '[ "$out" = "$SHIP" ]'
git commit -q --allow-empty -m "after the chat approval"; next T1
check "a new commit after the chat approval voids it: no ship, upload-evidence.sh --check refuses" '[ "$out" != "$SHIP" ] && ! $S/upload-evidence.sh T1 --check > /dev/null 2>&1'
git reset -q --hard HEAD~1; next T1
check "back at the approved commit: the shipper ships" '[ "$out" = "$SHIP" ]'
echo "- Also exports an empty list." >> $W/clickup-comment.md; next T1
check "clickup-comment.md changed after approval: the pre-ship stop again (#213)" '[[ "$out" == "stop pre-ship "* ]]'
next T1 approve; next T1
check "approved with the new comment: the shipper ships" '[ "$out" = "$SHIP" ]'
echo "- CR-9: decided after the stop" >> $W/auto-decisions.md; next T1
check "auto-decisions.md changed after approval: the pre-ship stop again" '[[ "$out" == "stop pre-ship "* ]]'
next T1 approve
# --peek from another branch passes the task branch's tip to approval_verify (#224).
br="$(git branch --show-current)"; git switch -q main
next T1 --peek
check "--peek from another branch: the approval is judged at the task branch's tip, so the shipper ships (#224)" '[ $rc -eq 0 ] && [ "$(head -n1 <<<"$out")" = "ship $SHIP" ]'
git switch -q "$br"; next T1
check "approved with the new auto-decision: the shipper ships" '[ "$out" = "run shipper AUTO RUN. Ship T1. The user confirmed the push at the pre-ship stop." ]'

# ---------- the code review at the pre-ship stop: changes.md and a code change request (#211) ----------
SHIP="run shipper AUTO RUN. Ship T1. The user confirmed the push at the pre-ship stop."
CH=$W/changes.md
$S/add-user-finding.sh T1 "Rename it" > "$T/out.txt" 2>&1; rc=$?
check "a code change request refused when the pre-ship stop isn't the one waiting" '[ $rc -eq 1 ] && grep -q "pre-ship" "$T/out.txt" && ! grep -q "User request" $W/code-review.md'
rm -f $CH; echo "- CR-10: decided after the stop" >> $W/auto-decisions.md; next T1
check "the pre-ship stop names changes.md first, and how to see the branch in VS Code" '[[ "$out" == "stop pre-ship "*"changes.md"*"Compare with Merge Base"*"evidence.md"* ]]'
# each_commit_listed: every commit on the branch since origin/main, short sha and subject, oldest first.
each_commit_listed() { [ "$(sed -n "/^## Commits/,/^## /p" $CH | grep -E "^- \`[0-9a-f]+\` " | sed -E "s/^- \`([0-9a-f]+)\` (.*)/\1 \2/")" = "$(git log --reverse --format="%h %s" origin/main..HEAD)" ]; }
check "changes.md written with the stop: every commit, short sha and subject" '[ -f $CH ] && each_commit_listed'
check "changes.md: the per-file stat" 'sed -n "/^## Files/,/^## /p" $CH | grep -qE "^ a\.txt +\| +[0-9]+ \+"'
check "changes.md: a diff block per file" 'grep -qx "## a.txt" $CH && grep -qx "\`\`\`diff" $CH && grep -q "^+x$" $CH'
fp1="$(grep "^Pending stop: " $W/status.md)"
rm $CH; next T1
check "changes.md is written again when it's missing, and the stop's fingerprint is the same" '[ -f $CH ] && [ "$(grep "^Pending stop: " $W/status.md)" = "$fp1" ]'
echo "edited by hand" >> $CH; next T1
check "an edit to changes.md isn't a change to the stop: rewritten, same fingerprint" '! grep -q "edited by hand" $CH && [ "$(grep "^Pending stop: " $W/status.md)" = "$fp1" ]'
$S/add-user-finding.sh T1 > "$T/out.txt" 2>&1 <<'REPLY'
Rename total to "grandTotal" and keep $amount as is
REPLY
rc=$?
check "a code change request at the pre-ship stop: a new finding from the user, read from stdin as typed" '[ $rc -eq 0 ] && grep -q "Added CR-4 " "$T/out.txt" && grep -q "^### CR-4 · major · User request" $W/code-review.md && grep -qxF "  > Rename total to \"grandTotal\" and keep \$amount as is" $W/code-review.md'
next T1
check "... goes to the implementer as a quick fix" '[ "$out" = "$QUICK" ] && grep -qx "Fix round: 1/2" $W/status.md'
printf 'Notes\n```\ncode\n```\n' > b.md; git add b.md; git commit -qm "fix: rename total"
sedi 's/^- \*\*Status:\*\* open$/- **Status:** fixed (abc1234)/' $W/code-review.md
next T1
check "... then the verifier" '[ "$out" = "$VERIFY" ]'
verify PASS; next T1
check "... then the reviewer" '[ "$out" = "$REVIEW" ]'
mark_reviewed; sedi 's/^- \*\*Status:\*\* fixed (abc1234)$/- **Status:** verified/' $W/code-review.md; next T1
check "... then the evidence, as HEAD moved" '[ "$out" = "$EVIDENCE" ]'
evidence_md; next T1
check "... and back to the pre-ship stop" '[[ "$out" == "stop pre-ship "* ]]'
check "changes.md is rewritten for the new HEAD: the fix commit and its file" 'each_commit_listed && grep -q "fix: rename total" $CH && grep -qx "## b.md" $CH && sed -n "/^## Files/,/^## /p" $CH | grep -q "b\.md"'
check "a diff with a fence in it gets a longer fence, so it can't close the block" 'grep -qx "\`\`\`\`diff" $CH && grep -qx "+\`\`\`" $CH'
next T1 approve
check "approved: no stop is waiting, before the router runs again (#240)" '[ $rc -eq 0 ] && grep -qx "Pending stop: " $W/status.md'
cp $W/code-review.md "$T/review.keep"; $S/add-user-finding.sh T1 "Rename the button" > "$T/out.txt" 2>&1; rc=$?
check "... so a code change request is refused and code-review.md stays as it is (#240)" '[ $rc -eq 1 ] && grep -q "pre-ship" "$T/out.txt" && cmp -s "$T/review.keep" $W/code-review.md'
cp $W/status.md "$T/status.keep"; next T1 approve
check "... and a second approve is refused, nothing recorded" '[ $rc -eq 1 ] && grep -q "No stop is waiting" "$T/out.txt" && cmp -s "$T/status.keep" $W/status.md'
next T1
check "approved after the code change: the shipper ships" '[ "$out" = "$SHIP" ]'
mr_opened; next T1
check "MR open: the run ends until Duo has reviewed" '[ "$out" = "end MR open. Run /fetch-review T1 after Duo has reviewed it." ]'
check "end: logged with - for the id" 'tail -n1 $W/run.log | grep -qE "^[0-9TZ:-]+ end - round=[0-9]+/2 head=[0-9a-f]+$"'

# ---------- the Duo round ----------
TRIAGE="run review-responder AUTO RUN. Triage T1."
PUSH="run review-responder AUTO RUN. Push and reply T1."
duo_round 1; next T1
check "a new Duo round: triage it" '[ "$out" = "$TRIAGE" ]'
triage_md 1 no FIX ASK; commit_change; next T1
check "triaged with a fix committed: re-verify" '[ "$out" = "run verifier AUTO RUN. Re-verify T1." ]'
verify FAIL; next T1
check "re-verify FAIL: back to the implementer as a fix round" '[ "$out" = "$FIX" ] && grep -qx "Fix round: 1/2" $W/status.md'
commit_change; verify PASS; next T1
check "verified, an ASK thread and a commit to push: the duo stop" '[[ "$out" == "stop duo "*"1 ASK"*"push"* ]]'
next T1 approve; next T1
check "approved: push and reply" '[ "$out" = "$PUSH" ]'
git push -q origin HEAD; triage_md 1 yes FIX ASK; next T1
check "replied: the round is done, the run ends" '[ "$out" = "end Duo round 1 is answered. Run /fetch-review T1 after the next review." ]'
duo_round 2; next T1
check "round 2: triage again" '[ "$out" = "$TRIAGE" ]'
triage_md 2 no "PUSH BACK"; next T1
check "no ASK, nothing to push: push and reply without a stop" '[ "$out" = "$PUSH" ]'
triage_md 2 no FIX; commit_change; verify FAIL; next T1
check "a fix round in Duo round 2" 'grep -qx "Fix round: 1/2" $W/status.md'
duo_round 3; next T1
check "a new Duo round starts the fix rounds over" '[ "$out" = "$TRIAGE" ] && grep -qx "Fix round: 0/2" $W/status.md'
printf '# Duo review triage: T1\n| d1 | a.txt:1 | FIX | r | |\n' > $W/review-triage.md; next T1
check "review-triage.md without a Round line: a stop no approval passes" '[[ "$out" == "stop duo "*"Round:"* ]] && { next T1 approve; [ $rc -eq 1 ]; }'
triage_md 3 no Fix; next T1
check "review-triage.md with a verdict other than FIX, PUSH BACK or ASK: a stop that names it (#106)" '[[ "$out" == "stop duo "*"\"Fix\""*"FIX, PUSH BACK or ASK"* ]] && { next T1 approve; [ $rc -eq 1 ]; }'
triage_md 3 no FIX "PUSH BACK"; awk -F'|' 'BEGIN { OFS = "|" } /^\| d2 / { $5 = " ASK " } { print }' $W/review-triage.md > "$T/t" && mv "$T/t" $W/review-triage.md
commit_change; verify PASS; next T1
check "an ASK in the Reason column isn't an ASK thread (#106)" '[[ "$out" == "stop duo "* ]] && [[ "$out" != *"ASK thread"* ]]'

# ---------- /sync, the MR open (#247): verify, the sync stop, push, end ----------
export FAKE_FORGE="$T/forge" PATH="$ROOT/tests/lib/fake-glab:$PATH"; mkdir -p "$FAKE_FORGE"
printf '{"iid":7,"state":"opened","target_branch":"main"}\n' > "$FAKE_FORGE/mr-7.json"
# on_main <file> <text>: someone else's commit on origin/main, without leaving the branch.
on_main() { rm -rf "$T/mate"; git clone -q "$T/remote.git" "$T/mate" && (cd "$T/mate" && git config user.email m@m && git config user.name m && echo "$2" > "$1" && git add -A && git commit -qm "mate: $1" && git push -q origin main); }
BR="$(git branch --show-current)"
REVERIFY="run verifier AUTO RUN. Re-verify T1."
SYNC_PUSH="run shipper AUTO RUN. Push T1. The user confirmed the push at the sync stop."
ENDED="end Duo round 3 is answered. Run /fetch-review T1 after the next review."
triage_md 3 yes FIX; git push -q origin HEAD; next T1
check "MR open, everything pushed: the run ends" '[ "$out" = "$ENDED" ] && grep -qx "Fix round: 0/2" $W/status.md'
on_main m1.txt x; on_main m2.txt x; $S/sync-task.sh T1 > /dev/null 2>&1; next T1
check "a synced branch: re-verify first" '[ "$out" = "$REVERIFY" ]'
verify FAIL; next T1
check "a failed check after a sync: back to the implementer, as a fix round" '[ "$out" = "$FIX" ] && grep -qx "Fix round: 1/2" $W/status.md'
commit_change; git commit -q --amend -m "fix: call the new name"; next T1
check "fixed: verify again" '[ "$out" = "$REVERIFY" ]'
verify PASS; next T1
check "verified: the sync stop" '[[ "$out" == "stop sync "* ]] && grep -q "^Pending stop: sync " $W/status.md'
check "... lists the branch's commits to push, the merge and the fix" '[[ "$out" == *"\`$(git rev-parse --short HEAD^)\` Merge branch '"'main'"' into $BR"*"\`$(git rev-parse --short HEAD)\` fix: call the new name"* ]]'
check "... counts what the merge brought in rather than listing it" '[[ "$out" == *"2 commit(s)"* ]] && [[ "$out" != *"mate: m1.txt"* ]]'
check "... says no file had conflicts, and that approving confirms the push" '[[ "$out" != *"onflicts"* ]] && [[ "$out" == *"Approving confirms the push"* ]]'
next T1 --peek
check "--peek names the sync stop and what it waits for" '[ "$(head -n1 <<<"$out" | cut -d" " -f1-3)" = "sync stop sync" ] && [ "$(sed -n 2,3p <<<"$out")" = "next stopped at sync
wait approve the push of the commits not on the MR yet" ]'
next T1 approve; next T1
check "approved: the shipper pushes" '[ "$out" = "$SYNC_PUSH" ]'
next T1
check "the push refused or not done: stalled, not a loop" '[[ "$out" == "stop stalled shipper "* ]]'
$S/push-branch.sh T1 > "$T/out.txt" 2>&1; rc=$?
check "push-branch.sh pushes it" '[ $rc -eq 0 ] && [ "$(git ls-remote origin "refs/heads/$BR" | cut -f1)" = "$(git rev-parse HEAD)" ]'
next T1
check "pushed: the run ends, and the fix rounds start over" '[ "$out" = "$ENDED" ] && grep -qx "Fix round: 0/2" $W/status.md'

commit_change; next T1
check "a commit you added by hand after the MR opened: verified too" '[ "$out" = "$REVERIFY" ]'
verify PASS; next T1
check "... then the sync stop" '[[ "$out" == "stop sync "*"change"* ]] && [[ "$out" != *"came in"* ]]'
next T1 approve; commit_change; next T1
check "another commit after the approval: verify again, the approval is gone" '[ "$out" = "$REVERIFY" ]'
verify PASS; next T1
check "... and the sync stop again" '[[ "$out" == "stop sync "* ]]'
git switch -q main; next T1
check "on another branch: no verifying the wrong commit; it says which branch to switch to" '[[ "$out" == "end "*"git switch $BR"* ]]'
next T1 --peek
check "... and --peek still judges the task's branch" '[ "$(sed -n 2p <<<"$out")" = "next stopped at sync" ]'
git switch -q "$BR"; git push -q origin HEAD

# Conflicts: no router run during the merge, and the stop names the files.
echo ours > clash.txt; git add clash.txt; git commit -qm "feat: clash"; git push -q origin HEAD; on_main clash.txt theirs
$S/sync-task.sh T1 > /dev/null 2>&1; snap0="$(cat $W/status.md $W/run.log)"; next T1
check "a merge in progress: the router refuses, says how to finish or abort it, and records nothing" '[ $rc -eq 1 ] && grep -qF "/sync T1 --abort" "$T/out.txt" && grep -qF "git add" "$T/out.txt" && [ "$(cat $W/status.md $W/run.log)" = "$snap0" ]'
next T1 approve
check "... approve too" '[ $rc -eq 1 ] && grep -q "merge is in progress" "$T/out.txt"'
next T1 --peek
check "... and --peek for that task" '[ $rc -eq 1 ] && grep -q "merge is in progress" "$T/out.txt"'
next R1 --peek
check "... but --peek still reads a task on another branch" '[ $rc -eq 0 ]'
next R1
check "... a run of another task is refused, naming the task to finish" '[ $rc -eq 1 ] && grep -qF "/sync T1" "$T/out.txt"'
echo both > clash.txt; git add clash.txt; $S/sync-task.sh T1 > /dev/null 2>&1; verify PASS; next T1
check "after a sync with conflicts: the stop names the files that had them" '[[ "$out" == "stop sync "*"conflicts"*"clash.txt"* ]]'
on_main m3.txt x; $S/sync-task.sh T1 > /dev/null 2>&1; verify PASS; next T1
check "a second, clean sync before the push: still named" '[[ "$out" == "stop sync "*"clash.txt"* ]]'
git push -q origin HEAD; commit_change; verify PASS; next T1
check "once pushed, an old conflict isn't named again" '[[ "$out" == "stop sync "* ]] && [[ "$out" != *"clash.txt"* ]]'
git push -q origin HEAD
git merge -q --no-commit --no-ff "$(git commit-tree "HEAD^{tree}" -p HEAD~1 -m other)" > /dev/null 2>&1; next T1
check "a merge /sync didn't start: refused, pointing at git" '[ $rc -eq 1 ] && grep -qF "git merge --abort" "$T/out.txt" && ! grep -qF "/sync" "$T/out.txt"'
git merge --abort; next T1
check "aborted: the router runs again" '[ $rc -eq 0 ] && [ "$out" = "$ENDED" ]'
bash -c 'source scripts/agent/config.sh; state_set_review T1 0 ""'; commit_change; next T1
check "MR open with no Duo round yet: commits to push are verified the same way" '[ "$out" = "$REVERIFY" ]'
git push -q origin HEAD; next T1
check "... and with none, it ends as before" '[ "$out" = "end MR open. Run /fetch-review T1 after Duo has reviewed it." ]'
bash -c 'source scripts/agent/config.sh; state_set_review T1 3 ids3'

# ---------- /sync before the MR (#247): the same route, from verify on ----------
$S/start-task.sh S1 before > /dev/null 2>&1; W1="$W"; W=.work/S1
printf '# S1\n## Acceptance criteria\n- AC-1: x\n' > $W/requirements.md; next S1; next S1 approve
plan_md 1; sedi 's/^- \[ \]/- [x]/' $W/plan.md
echo s1 > s1.txt; git add s1.txt; git commit -qm "feat: s1"; verify PASS
bash -c 'source scripts/agent/config.sh; state_set_reviewed_sha S1 "$(git rev-parse HEAD)"'
review_md "fix quick verified"; evidence_md; echo "T" > $W/mr.md; echo c > $W/clickup-comment.md; next S1
check "before the MR: at the pre-ship stop" '[[ "$out" == "stop pre-ship "* ]]'
next S1 approve; on_main m4.txt x; $S/sync-task.sh S1 > /dev/null 2>&1; next S1
check "synced before the MR: back to the verifier, though pre-ship was approved" '[ "$out" = "run verifier AUTO RUN. Verify S1." ]'
verify PASS; next S1
check "... then the reviewer" '[ "$out" = "run reviewer AUTO RUN. Review S1." ]'
check "... over the branch's own files only, not what the merge brought in" '[ "$(bash -c "source $S/config.sh; source $S/review-lib.sh; review_files S1")" = s1.txt ]'
bash -c 'source scripts/agent/config.sh; state_set_reviewed_sha S1 "$(git rev-parse HEAD)"'; next S1
check "... then the evidence again" '[ "$out" = "run evidence AUTO RUN. Capture evidence for S1." ]'
evidence_md; next S1
check "... and the pre-ship stop again, never the sync stop" '[[ "$out" == "stop pre-ship "* ]]'
W="$W1"; git switch -q "$BR"

# ---------- the agents' templates write the lines next-stage.sh reads ----------
A="$ROOT/payload/.github/agents"
check "planner template: the four Stop flags" 'grep -qx "## Stop flags" $A/planner.agent.md && [ "$(grep -cxE -- "- (Requirement gaps|Migration|Feature flag|Other team): no" $A/planner.agent.md)" -eq 4 ]'
check "verifier template: Commit is the HEAD it checked, PASS or FAIL" 'grep -q "^Commit: <the HEAD you checked" $A/verifier.agent.md && ! grep -q "or none>" $A/verifier.agent.md'
check "requirements template: the Route line, in the four shapes the router reads (ADR 0010, #202)" 'grep -qx "## Route" $A/requirements.agent.md && grep -qxF "Route: <slug> | --branch <branch> | --mr <iid> | --branch-only [name]" $A/requirements.agent.md'
check "evidence template: Commit line" 'grep -q "^Commit: <the HEAD" $A/evidence.agent.md'
check "review-responder: Round and Replied lines in review-triage.md" 'grep -q "Round: <n>" $A/review-responder.agent.md && grep -q "Replied: yes" $A/review-responder.agent.md'
check "triage_md writes the table header of the review-responder's template (#106)" 'triage_md 1 no FIX; grep -qxF "$(sed -n "/^| Thread /p" $W/review-triage.md)" $A/review-responder.agent.md'

# ---------- the header's contract names every stop the script raises ----------
NS="$ROOT/payload/scripts/agent/next-stage.sh"
# stop_doc: the header's "stop <stop-id> <reason>" entry as one line.
stop_doc() { awk '/^#  +stop <stop-id> <reason>/ { on = 1 } /^#  +end <reason>/ { on = 0 } on' "$NS" | sed 's/^#//' | tr -s ' \n' '  '; }
ids() { grep -oE "_$1 [a-z-]+ " "$NS" | awk '{ print $2 }' | sort -u; }
for id in $(ids stop); do
  check "header: the $id stop is listed" 'stop_doc | sed "s/no approval passes.*//" | grep -qw -- "$id"'
done
for id in $(ids unreadable); do
  check "header: the $id stop is listed as one no approval passes" 'stop_doc | grep -q "no approval passes" && stop_doc | sed "s/.*no approval passes//" | grep -qw -- "$id"'
done
# macOS ships bash 3.2: no associative arrays, mapfile or ${x,,}.
check "runs on bash 3.2: no bash 4 features" '! grep -nE "(declare|local) -A|mapfile|readarray|\$\{[A-Za-z_]+(,,|\^\^)\}" "$NS"'
check "header: end names both ends of a run" 'grep -E "^#  +end <reason>" -A1 "$NS" | grep -q "Duo round"'
check "one parser for a stage file's last Key line: _plan_flag and _field use _last_value (status.md is run-record-lib.sh's, #241)" '[ "$(grep -cF "index(\$0, k) == 1" "$NS")" -eq 1 ] && ( for f in _plan_flag _field; do sed -n "/^$f() {/,/^}/p" "$NS" | grep -q _last_value || exit 1; done )'
# no_unclear_names: none of _fp, _st (functions) or v, tr (variables: declared, set or read) in the router.
no_unclear_names() {
  ! grep -nE '(^|[^A-Za-z0-9_])(_fp|_st)([^A-Za-z0-9_]|$)' "$NS" &&
  ! grep -nE 'local [^#]*[[:space:]](v|tr)([[:space:]]|$)|(^|[[:space:]])(v|tr)=|\$\{?(v|tr)([^A-Za-z0-9_]|$)' "$NS"
}
check "no unclear names: _fp, _st, v and tr are renamed" 'no_unclear_names > "$T/out.txt"'

# ---------- the MR review route (ADR 0003) ----------
# A review task as start-review.sh leaves it, without glab: the state, and a
# review worktree whose commits stand for the MR's head. HEAD of the user's own
# checkout plays no part.
cd "$T/proj"
R=.work/mr-7
WT="$(bash -c 'source scripts/agent/config.sh; review_worktree mr-7')"
git worktree add -q --detach "$WT" origin/main
bash -c 'source scripts/agent/config.sh; state_init_review mr-7 7 && state_set_target_branch mr-7 main'
printf 'MR_REVIEW_MAX_FILES=3\n' > .agent.env
mrhead() { git -C "$WT" rev-parse "$@" HEAD; }
# mr_change <file>...: the author's commit on the MR, changing these files.
mr_change() { local f; for f in "$@"; do mkdir -p "$WT/$(dirname "$f")"; echo "$RANDOM" >> "$WT/$f"; done; git -C "$WT" add -A; git -C "$WT" commit -qm change; }
spec_md() { printf '# Requirements: mr-7\n%s\n## Acceptance criteria\n- AC-1: x\n' "$1" > $R/requirements.md; }
checks_md() { printf '# Verification: mr-7\nResult: %s\nCommit: %s\n' "$1" "${2:-$(mrhead)}" > $R/verification.md; }
mr_reviewed() { bash -c 'source scripts/agent/config.sh; state_set_reviewed_sha mr-7 "$1"' _ "$(mrhead)"; }
# mr_review_md "<decision> [thread|-] [status|-] [replied]"...: an MR review's
# code-review.md, one finding per argument.
mr_review_md() {
  local i=0 f d th st rp
  { echo "# Code review: mr-7"; echo "## Findings"
    for f in "$@"; do
      i=$((i + 1)); read -r d th st rp <<< "$f"
      echo "### CR-$i · major · Correctness · \`a.txt:$i\`"; echo "- **Problem:** p"
      echo "- **Decision:** $d"; [ -n "$th" ] && [ "$th" != - ] && echo "- **Thread:** $th"
      [ -n "$st" ] && [ "$st" != - ] && echo "- **Status:** $st"; [ -n "$rp" ] && echo "- **Replied:** $rp"
    done
  } > $R/code-review.md
}
mr_change src/a.ts

cp .github/agents/verifier.agent.md "$T/verifier.bak"
awk '/^## In an MR review$/ { skip = 1; next } /^## / { skip = 0 } !skip' "$T/verifier.bak" > .github/agents/verifier.agent.md
next mr-7
check "review: an agent without its In an MR review section: exit 1, it says which" '[ $rc -eq 1 ] && grep -q "verifier.agent.md has no .## In an MR review. section" "$T/out.txt"'
cp "$T/verifier.bak" .github/agents/verifier.agent.md
next mr-9
check "review: no task state points at /review-mr" '[ $rc -eq 1 ] && grep -q "/review-mr 9" "$T/out.txt"'

# ---------- spec ----------
next mr-7
check "review: no requirements.md: the requirements agent finds the spec" '[ $rc -eq 0 ] && [ "$out" = "run requirements AUTO RUN. Find the spec for mr-7, an MR review of !7." ]'
spec_md "No source line"; next mr-7
check "review: no Spec source line: a spec stop no approval passes" '[ "${out%% *}" = stop ] && grep -q "^stop spec .*no .Spec source:. line" "$T/out.txt"'
next mr-7 approve
check "review: ... and approve refuses it" '[ $rc -eq 1 ]'
spec_md "Spec source: none"; next mr-7
check "review: Spec source none: the spec stop asks for an id, the ACs, or the MR description" '[ $rc -eq 0 ] && grep -q "^stop spec No ClickUp task found for !7" "$T/out.txt" && grep -q "ClickUp task id" "$T/out.txt" && grep -q "MR description" "$T/out.txt"'
next mr-7 approve
check "review: the spec stop can be approved" '[ $rc -eq 0 ] && grep -q "^Approved spec: " $R/status.md'
next mr-7
check "review: approved: the requirements agent writes the ACs from the MR description" '[ "$out" = "run requirements AUTO RUN. The user approved the MR description as the spec for mr-7. Write the ACs from it, with Spec source: MR description (weak)." ]'
spec_md "Spec source: MR description (weak)"; next mr-7
check "review: a weak spec goes on to the checks" '[ "$out" = "run verifier AUTO RUN. Run the checks for mr-7 in its review worktree. Failures are findings, not fixes." ]'
spec_md "Spec source: ClickUp 86abc"; next mr-7
check "review: a ClickUp spec goes on with no stop" '[ "${out%% *}" = run ] && [ "$(echo "$out" | cut -d" " -f2)" = verifier ]'

# ---------- focus ----------
mr_change src/b.ts src/c.ts package-lock.json dist/app.js src/__generated__/x.ts
next mr-7
check "review: lockfiles and generated files don't count toward MR_REVIEW_MAX_FILES" '[ "$(echo "$out" | cut -d" " -f2)" = verifier ]'
mr_change src/d.ts; next mr-7
check "review: more files than MR_REVIEW_MAX_FILES: the focus stop" '[ $rc -eq 0 ] && grep -q "^stop focus !7 changes 4 files (more than MR_REVIEW_MAX_FILES=3" "$T/out.txt"'
next mr-7 approve; next mr-7
check "review: focus approved: on to the checks" '[ "$(echo "$out" | cut -d" " -f2)" = verifier ]'
printf 'src/a.ts\n' > $R/focus.md; next mr-7
check "review: a focus.md written after approval brings the focus stop back" 'grep -q "^stop focus " "$T/out.txt" && grep -q "focus.md" "$T/out.txt"'
next mr-7 approve

# ---------- checks: failures are findings, not a stop ----------
checks_md FAIL "$(git rev-parse origin/main)"; next mr-7
check "review: checks at an older head run again" '[ "$(echo "$out" | cut -d" " -f2)" = verifier ]'
printf '# Verification: mr-7\nCommit: %s\n' "$(mrhead)" > $R/verification.md; next mr-7
check "review: verification.md with no Result: a stop no approval passes" 'grep -q "^stop verify " "$T/out.txt"'
checks_md FAIL; next mr-7
check "review: failed checks go on to the reviewer, no fix round" '[ "$out" = "run reviewer AUTO RUN. Review mr-7." ] && grep -q "^Fix round: 0/" $R/status.md'
checks_md PASS; next mr-7
check "review: passed checks go on to the reviewer" '[ "$out" = "run reviewer AUTO RUN. Review mr-7." ]'
check "review: the run log shows the MR head, not the user's HEAD" '[ "$(tail -n1 $R/run.log | sed "s/.*head=//")" = "$(mrhead --short)" ]'

# ---------- the stalled stop ----------
next mr-7
check "review: the same run with nothing changed is the stalled stop" 'grep -q "^stop stalled reviewer ran but changed nothing" "$T/out.txt"'

# ---------- findings ----------
mr_reviewed; next mr-7
check "review: reviewed with no code-review.md: a stop no approval passes" 'grep -q "^stop review " "$T/out.txt"'
mr_review_md "post" "_pending_" "fix"; next mr-7
check "review: the findings stop, always" 'grep -q "^stop findings Review .work/mr-7/code-review.md" "$T/out.txt"'
next mr-7 approve
check "review: approve refuses a finding with no post, debt or skip" '[ $rc -eq 1 ] && grep -q "Decide CR-2 CR-3 first (post, debt or skip)" "$T/out.txt"'
mr_review_md "post" "debt" "skip" "post"; next mr-7
check "review: all decided: still the findings stop" 'grep -q "^stop findings " "$T/out.txt"'
next mr-7 approve
check "review: the findings stop can be approved" '[ $rc -eq 0 ]'
next mr-7
check "review: approved: the reviewer posts only the findings marked post" '[ "$out" = "run reviewer AUTO RUN. Post the findings marked post for mr-7: CR-1 CR-4." ]'
mr_review_md "post 101" "debt" "skip" "post"; next mr-7
check "review: a recorded thread doesn't bring the findings stop back" '[ "$out" = "run reviewer AUTO RUN. Post the findings marked post for mr-7: CR-4." ]'
mr_review_md "post 101" "debt" "skip" "post 102"; next mr-7
check "review: every post has its thread: end, with the counts" '[ "$out" = "end Review of !7 done at $(mrhead --short): 2 posted, 1 parked in .work/mr-7/tech-debt.md, 1 skipped. Run /review-mr 7 again after the author pushes." ]'
mr_review_md "skip" "debt" "skip" "post 102"; next mr-7
check "review: a changed decision brings the findings stop back" 'grep -q "^stop findings " "$T/out.txt"'

# ---------- the target branch can't be read: a stop, not a silent pass ----------
KEEP_REVIEWED="$(bash -c 'source scripts/agent/config.sh; state_reviewed_sha mr-7')"
bash -c 'source scripts/agent/config.sh; state_set_target_branch mr-7 no-such-branch && state_set_reviewed_sha mr-7 ""'   # a first review: counted from the target
mr_change src/target.ts; next mr-7
check "review: the MR's target branch can't be read: a focus stop no approval passes" 'grep -q "^stop focus .*origin/no-such-branch" "$T/out.txt" && grep -q "/review-mr 7" "$T/out.txt"'
next mr-7 approve
check "review: ... and approve refuses it" '[ $rc -eq 1 ]'
bash -c 'source scripts/agent/config.sh; state_set_target_branch mr-7 main && state_set_reviewed_sha mr-7 "$1"' _ "$KEEP_REVIEWED"
git -C "$WT" reset -q --hard HEAD~1   # undo the extra commit, so the run below is as before

# ---------- re-review: nothing new (#86) ----------
mr_review_md "post 101" "debt" "skip" "post 102"; next mr-7   # back to the decisions approved
check "re-review: no new commits since the review: end, nothing to do" '[ "${out%% *}" = end ] && grep -q "Review of !7 done at $(mrhead --short)" "$T/out.txt"'

# ---------- re-review: the author pushes again (#86) ----------
OLD_HEAD="$(mrhead)"
mr_change src/a.ts; next mr-7
check "re-review: only the files since the review count: no focus stop for one file" '[ "$(echo "$out" | cut -d" " -f2)" = verifier ]'
checks_md PASS; next mr-7
check "re-review: the reviewer runs on the new head" '[ "$out" = "run reviewer AUTO RUN. Review mr-7." ]'
mr_reviewed
mr_review_md "post 101 verified" "debt" "skip" "post 102 open" "post"; next mr-7
check "re-review: new findings and statuses bring the findings stop back" 'grep -q "^stop findings " "$T/out.txt"'
next mr-7 approve; next mr-7
check "re-review: the new finding is posted first" '[ "$out" = "run reviewer AUTO RUN. Post the findings marked post for mr-7: CR-5." ]'
mr_review_md "post 101 verified" "debt" "skip" "post 102 open" "post 103"; next mr-7
check "re-review: then a reply on each verified finding's thread" '[ "$out" = "run reviewer AUTO RUN. Reply on the threads of the findings verified for mr-7: CR-1. Don'"'"'t resolve them." ]'
mr_review_md "post 101 verified yes" "debt" "skip" "post 102 open" "post 103"; next mr-7
check "re-review: replied: end, with the verified count, and no findings stop again" '[ "$out" = "end Review of !7 done at $(mrhead --short): 3 posted, 1 parked in .work/mr-7/tech-debt.md, 1 skipped, 1 verified since posting. Run /review-mr 7 again after the author pushes." ]'
mr_review_md "post 101 verified declined" "debt" "skip" "post 102 open" "post 103"; next mr-7
check "re-review: a declined reply counts as answered" '[ "${out%% *}" = end ]'
for i in 1 2 3 4 5; do mr_change "src/many$i.ts"; done; next mr-7
check "re-review: more new files than the limit: the focus stop" 'grep -q "^stop focus !7 changes 5 files" "$T/out.txt"'

# ---------- a task started on v1.2.2 carries on (ADR 0002) ----------
# v1.2.2's own scripts start the task, stop it at requirements and record the
# approval; the current scripts then take over, as after install.sh --update.
if git -C "$ROOT" cat-file -e "v1.2.2^{commit}" 2>/dev/null; then
  mkdir "$T/v122"; git -C "$ROOT" archive v1.2.2 payload/scripts/agent payload/.github/agents | tar -x -C "$T/v122"
  git init -q --bare -b main "$T/carry.git"
  git init -q -b main "$T/carry"; cd "$T/carry"
  git config user.email t@t; git config user.name t; git remote add origin "$T/carry.git"
  mkdir -p scripts .github; cp -r "$T/v122/payload/scripts/agent" scripts/; cp -r "$T/v122/payload/.github/agents" .github/
  printf '.work/\n.agent.env\n' > .gitignore; : > .agent.env
  echo one > a.txt; git add -A; git commit -qm init; git push -q origin main
  $S/start-task.sh T2 carry > "$T/out.txt" 2>&1
  printf '# T2: Export\n## Acceptance criteria\n- AC-1: x\n' > .work/T2/requirements.md
  $S/next-stage.sh T2 > "$T/out.txt" 2>&1; $S/next-stage.sh T2 approve > "$T/out.txt" 2>&1
  check "v1.2.2 approved its requirements stop" 'grep -q "^Approved requirements: " .work/T2/status.md'
  rm -rf scripts/agent .github/agents
  cp -r "$ROOT/payload/scripts/agent" scripts/; cp -r "$ROOT/payload/.github/agents" .github/
  next T2
  check "after the update, the run carries on to the planner" '[ $rc -eq 0 ] && [ "$out" = "run planner AUTO RUN. Plan T2." ]'
  check "a task from v1.2.2 has no run.log; it starts with this decision" '[ "$(wc -l < .work/T2/run.log)" -eq 1 ] && grep -q " run planner " .work/T2/run.log'
  cd "$T/proj"
else
  echo "skip: v1.2.2 carry-on test (v1.2.2 isn't in this clone, e.g. a shallow one)"
fi

# ---------- --peek (#209): the same decision, nothing written, at the task branch's tip ----------
snap() { (cd .work && find . -type f -exec md5sum {} + | sort); }
br="$(bash -c 'source scripts/agent/config.sh; state_branch T1')"; git switch -q "$br"
before="$(snap)"
next T1 --peek
check "--peek: exit 0, '<stage> <the decision line>' first" '[ $rc -eq 0 ] && [[ "$(head -n1 <<<"$out")" =~ ^[a-z-]+\ (run|stop|end|route)\  ]]'
check "--peek (#227): then 'next <phrase>' and 'wait [<phrase>]', three lines in all" '[ "$(wc -l <<<"$out" | tr -d " ")" = 3 ] && sed -n 2p <<<"$out" | grep -qE "^next (next: [a-z-]+|stopped at [a-z-]+|route approved|run ended)$" && sed -n 3p <<<"$out" | grep -qE "^wait( .+)?$"'
check "--peek writes nothing in .work/ (no status.md, run.log or auto-decisions.md change)" '[ "$(snap)" = "$before" ]'
peek_all="$out"; peek_line="$(head -n1 <<<"$out")"; peek_line="${peek_line#* }"
git switch -q main
next T1 --peek
check "--peek from another branch: the same decision, judged at the task branch's tip" '[ $rc -eq 0 ] && [ "$out" = "$peek_all" ] && [ "$(snap)" = "$before" ]'
git switch -q "$br"
next T1
check "--peek's line is the one a normal call prints" '[ "$out" = "$peek_line" ]'
next T1 --peek approve
check "--peek takes nothing after it" '[ $rc -eq 1 ] && grep -q "usage" "$T/out.txt"'
next T1 approve --peek
check "approve --peek is refused" '[ $rc -eq 1 ]'

# The router owns what each stop waits on you for (#227): --peek says it.
bash -c 'source scripts/agent/config.sh; state_init P1 feature/P1-x' > /dev/null 2>&1
mkdir -p .work/P1; printf '# P1\n## Acceptance criteria\n- AC-1: x\n' > .work/P1/requirements.md
next P1 --peek
check "--peek at a requirements stop: stopped at requirements, its approval waits on you" '[ $rc -eq 0 ] && [ "$(sed -n 2,3p <<<"$out")" = "next stopped at requirements
wait approve the requirements, or answer their open questions" ]'
bash -c 'source scripts/agent/config.sh; state_init P2' > /dev/null 2>&1
mkdir -p .work/P2; printf '# P2\n## Acceptance criteria\n- AC-1: x\n## Route\nRoute: p2-x\n' > .work/P2/requirements.md
next P2 --peek
check "--peek with no branch yet: the requirements and the route wait on you" '[ "$(sed -n 3p <<<"$out")" = "wait approve the requirements and the route" ]'
next P2; next P2 approve; next P2 --peek
check "--peek at an approved route: route approved, start-task applies it" '[ "$(sed -n 2,3p <<<"$out")" = "next route approved
wait /start-task P2 p2-x applies it (or say continue to the pipeline agent)" ]'
rm -f .work/P1/requirements.md; next P1 --peek
check "--peek at a stage to run: next: <agent>, nothing waits" '[ "$(sed -n 2,3p <<<"$out")" = "next next: requirements
wait" ]'

echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
