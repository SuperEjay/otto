#!/usr/bin/env bash
# The auto run's router: decides the next stage, or a stop, from the files in
# .work/<task-id>/, the task state, HEAD and the verified commit. The
# orchestrator follows it without its own judgement. See ADR 0001.
#
#   next-stage.sh <task-id>           print one line:
#       run <agent> <prompt>          run that stage agent as a subagent with
#                                     this prompt (it starts with "AUTO RUN.")
#       stop <stop-id> <reason>       wait for the user's decision; stop ids:
#                                     requirements plan review fix-limit stalled
#                                     pre-ship duo sync; in an MR review, spec focus
#                                     findings stalled. A file missing a line it
#                                     reads is a stop no approval passes, under
#                                     the stage's id: plan review duo verify
#                                     evidence spec focus
#       end <reason>                  the run is over until Duo reviews: the MR
#                                     is open, or a Duo round is answered. In an
#                                     MR review: the findings are posted. A
#                                     branch-only task (#202): always, as it
#                                     runs no stage
#       route <args>                  the task has no branch yet and the user
#                                     approved its requirements and route: run
#                                     scripts/agent/start-task.sh <task-id> <args>
#                                     (a slug, --branch <branch>, --mr <iid> or
#                                     --branch-only [name]), then ask again
#                                     (ADR 0010)
#   next-stage.sh <task-id> --peek    the same decision, as "<stage> <line>",
#                                     and nothing written: no status.md,
#                                     run.log, auto-decisions.md or changes.md
#                                     (#209, /tasks). A delivery task is judged
#                                     at its branch's tip (refs/heads/<branch>)
#                                     rather than HEAD, so it's right for a task
#                                     you're not on. Two more lines follow
#                                     (#227, for /tasks): "next <phrase>"
#                                     (next: <agent>, stopped at <stop-id>,
#                                     route approved, run ended) and
#                                     "wait [<phrase>]": what's waiting on
#                                     you, which every stop and end names
#   next-stage.sh <task-id> approve [--without <ids>]
#                                     the user explicitly approved the stop last
#                                     printed: record it, so the run moves on.
#                                     At pre-ship it also records the evidence
#                                     approval (ADR 0011): every item in
#                                     evidence.md, or all but the ids given
#                                     with --without ("AC-2,AC-4": commas or
#                                     spaces, any case). --without is refused
#                                     at any other stop; an id not in the
#                                     manifest, or a missing file, is refused
#                                     and records nothing
#
# Exit 0 for any decision. Exit 1 with the reason on stderr when it can't
# decide (no task state yet: run /start-task or /review-mr first; a stage agent has no
# "## In an auto run" section; a merge is in progress in the checkout, #247: with
# --peek, only for the task whose branch it is on), or when approve refuses:
# no stop is pending, the stop changed since it was shown, a file needs fixing,
# a review finding has no decision, or at pre-ship an id or a file is wrong.
#
# It walks the pipeline in order and the first unfinished step decides:
#   branch-only       BRANCH_ONLY=yes in the task state (#202): end. Its branch
#                     is made and pushed, and the user builds on it by hand.
#   requirements.md   missing: run requirements. Not approved as it is now: stop.
#                     A task with no branch yet (ADR 0010): the prompt asks for
#                     a route, the stop shows it and approve needs a readable
#                     one; approved, print the route. Nothing past this step
#                     runs until start-task.sh fills the branch in.
#   plan.md           missing: run planner (an adopted task, ADR 0004: told to
#                     tick what the branch's commits cover). Requirements changed since the plan
#                     was accepted: run planner. A Stop flag "yes" or more than
#                     MAX_PLAN_SLICES S slices: stop (once approved, it goes
#                     on); otherwise it goes on and adds an auto-decision to
#                     auto-decisions.md.
#   slices            any "- [ ] S<n>:" or "- [ ] R<n>:" line: run implementer.
#   (MR open)         the Duo round below instead of the next four steps.
#   verified          verification.md "Result: PASS" with "Commit:" = HEAD, and
#                     HEAD is the verified commit. FAIL at HEAD: run implementer
#                     (a fix round). Anything else: run verifier.
#   reviewed          REVIEWED_SHA = HEAD, or run reviewer. In code-review.md, a
#                     finding with no decision, or "Decision: fix" + "Status: open"
#                     routed to requirements or re-plan: stop; once approved,
#                     run requirements (or planner). Open quick fixes: run
#                     implementer (a fix round). Otherwise settled.
#   evidence          evidence/evidence.md "Commit:" = HEAD, or run evidence.
#   pre-ship          mr.md or clickup-comment.md missing: run shipper (write
#                     them, don't push). Then the
#                     pre-ship stop; approving it records the evidence approval
#                     too (ADR 0011). Approved, but the evidence approval no
#                     longer holds (a file changed): the stop again.
#                     Showing it writes changes.md (changes-lib.sh, #211): the
#                     code to review, not part of the fingerprint. A code change
#                     the user asks for there is a finding from the user in
#                     code-review.md (add-user-finding.sh): an open quick fix,
#                     so the review step above sends it to the implementer.
#                     Approved: run shipper (ship). MR_IID recorded: end, or the sync below.
#   Duo round         REVIEW_ROUND 0: end. Newer than review-triage.md's "Round:":
#                     run review-responder (triage). "Replied: yes": end. Then
#                     re-verify as above; ASK threads or commits not yet on
#                     origin/<branch>: the duo stop. Then run review-responder
#                     (push and reply).
#   sync              where the run would end with the MR open (#247): commits
#                     on the branch that aren't on origin/<branch>, from /sync or
#                     made by hand. Re-verify as above, then the sync stop, which
#                     lists them and the files that had conflicts (sync-lib.sh).
#                     Approved: run shipper (push). None left: end. Before the MR
#                     there's no such step: HEAD moved, so the steps above run again.
#
# An MR review (KIND=MR_REVIEW in the task state, ADR 0003) takes its own route,
# read from the review worktree's head instead of HEAD (see decide_review):
#   requirements.md   missing: run requirements. "Spec source: none": the spec
#                     stop; approved, run requirements to use the MR description.
#   focus             more changed files than MR_REVIEW_MAX_FILES (not counting
#                     MR_REVIEW_SKIP_PATTERN): the focus stop, tied to the head
#                     and focus.md.
#   checks            verification.md "Commit:" = the MR head, or run verifier.
#                     PASS or FAIL both go on: failures are findings, not fixes.
#   reviewed          REVIEWED_SHA = the MR head, or run reviewer.
#   findings          always a stop; approve needs post, debt or skip on each.
#   post              a "post" finding without a "Thread:" line: run reviewer
#                     to post it. A posted finding "Status: verified" without a
#                     "Replied:" line: run reviewer to reply on its thread. End.
#   A re-review (the MR's head moved since REVIEWED_SHA) counts only the files
#   changed since then for the focus stop.
#
# Lines it reads, which the agents' templates write (anything missing or
# unreadable is a stop no approval can pass):
#   requirements.md        with no branch yet: "## Route" with "Route: <slug> |
#                          --branch <branch> | --mr <iid> | --branch-only [name]"
#                          (approve refuses anything else)
#   plan.md                "## Stop flags" with "- Requirement gaps: yes|no",
#                          "- Migration: …", "- Feature flag: …", "- Other team: …"
#   verification.md        "Result: PASS|FAIL", "Commit: <HEAD it checked>"
#   code-review.md         "### CR-n …", "- **Decision:** … · **Route:** …",
#                          "- **Status:** …"
#   evidence/evidence.md   "Commit: <HEAD it shows>"
#   review-triage.md       "Round: <n>", "Replied: yes", an "ASK" table cell
#   In an MR review:
#   requirements.md        "Spec source: <ClickUp id | MR description (weak) | none>"
#   code-review.md         "### CR-n …", "- **Decision:** post|debt|skip",
#                          "- **Thread:** <discussion id>" once posted,
#                          "- **Status:** verified|open" and "- **Replied:** …"
#                          on a re-review
#
# Approvals are tied to a checksum of what the stop is about (requirements.md;
# plan.md and requirements.md; code-review.md; HEAD, mr.md, clickup-comment.md,
# the evidence and auto-decisions.md; HEAD and review-triage.md; HEAD for sync), so a change after approval
# brings the stop back. fix-limit is tied to the fix it's about (verify or
# review, and the commit), and stalled to a checksum of the run's inputs.
# Ticks in plan.md don't count as a change: building a slice ticks it.
# Fix rounds (MAX_AUTO_FIX_ROUNDS) count each return to the implementer once per
# commit, and start over when a review settles, a Duo round starts, the run ends
# with the MR open and nothing left to push, or the user
# approves the fix-limit or review stop; approving another stop keeps the count.
# The same run with none of its inputs changed is the stalled stop. When that
# run is the planner updating plan.md for changed requirements, approving it
# keeps the plan as it is. All this is the run record, status.md, with one line
# per decision and approval in the run log, run.log. run-record-lib.sh reads
# and writes both; only this script changes them, and the orchestrator only
# reads them.
set -uo pipefail
source "$(dirname "$0")/config.sh"
source "$(dirname "$0")/evidence-lib.sh"
source "$(dirname "$0")/ship-gate.sh"
source "$(dirname "$0")/findings-lib.sh"
source "$(dirname "$0")/duo-round-lib.sh"
source "$(dirname "$0")/review-lib.sh"
source "$(dirname "$0")/changes-lib.sh"
source "$(dirname "$0")/route-lib.sh"
source "$(dirname "$0")/run-record-lib.sh"
source "$(dirname "$0")/sync-lib.sh"

# A plan with more S slices than this stops for the user (ADR 0001).
MAX_PLAN_SLICES=6
# The stage agents, the one list of them. An auto run needs each one's
# "## In an auto run" section; a new stage goes here too.
STAGE_AGENTS="requirements planner implementer verifier reviewer evidence shipper review-responder"
# The stage agents with an MR review mode (ADR 0003). An MR review needs each
# one's "## In an MR review" section; an agent gets its mode, then goes here.
REVIEW_AGENTS="requirements verifier reviewer"

USAGE="usage: next-stage.sh <task-id> [--peek | approve [--without <ids>]]"
TASK="${1:?$USAGE}"
CMD="${2:-}"
WITHOUT=""   # approve --without: the evidence ids to leave out at pre-ship (ADR 0011)
PEEK=""
case "$CMD" in
  "") [ $# -le 1 ] || { echo "$USAGE" >&2; exit 1; } ;;
  --peek) [ $# -eq 2 ] || { echo "$USAGE" >&2; exit 1; }; PEEK=yes ;;
  approve)
    if [ $# -gt 2 ]; then
      [ "$3" = --without ] && WITHOUT="${*:4}"
      [ -n "${WITHOUT//[[:space:],]/}" ] || { echo "$USAGE (--without needs the ids to leave out)" >&2; exit 1; }
    fi ;;
  *) echo "$USAGE" >&2; exit 1 ;;
esac

KIND="$(state_kind "$TASK" 2>/dev/null)" || {
  case "$TASK" in
    mr-*) echo "No task state for $TASK. Run /review-mr ${TASK#mr-} first." >&2 ;;
    *) echo "No task state for $TASK. Run /start-task $TASK first." >&2 ;;
  esac
  exit 1
}
# The commit the run is about: HEAD, or in an MR review the review worktree's.
HEAD_DIR="$REPO_ROOT"
[ "$KIND" = MR_REVIEW ] && HEAD_DIR="$(review_worktree "$TASK")"
# --peek judges a delivery task at its branch's tip, so a task you're not on
# reads right too. HEAD_REF is _head's alone: anything else judging the commit
# is passed it (approval_verify, #224).
HEAD_REF=HEAD
if [ -n "$PEEK" ] && [ "$KIND" != MR_REVIEW ] && _b="$(state_branch "$TASK" 2>/dev/null)" &&
   git -C "$REPO_ROOT" show-ref --verify --quiet "refs/heads/$_b"; then
  HEAD_REF="refs/heads/$_b"
fi
_head() { git -C "$HEAD_DIR" rev-parse "$@" "$HEAD_REF"; }
_short_head() { _head --short 2>/dev/null || echo none; }   # for the run log

DIR="$(task_dir "$TASK")"
REL="${DIR#"$REPO_ROOT"/}"
# An adopted task (ADR 0004): every planner prompt says so, the first plan and
# each update, so the planner keeps crediting the branch's existing commits.
ADOPTED_NOTE=""
[ -n "$(state_adopted "$TASK" 2>/dev/null || true)" ] && ADOPTED_NOTE=" The branch was adopted: tick the slices its existing commits already cover."
PLAN_UPDATE="Requirements for $TASK changed; update plan.md.$ADOPTED_NOTE"   # the planner's prompt when requirements change

# ---------- before deciding: no run while a merge is in progress (#247) ----------
# HEAD and the files don't belong together then, so no stage can work on them.
# --peek judges a branch's tip, so only the merging branch's own task is unreadable.
if sync_merging > /dev/null; then
  _on="$(git symbolic-ref --quiet --short HEAD || true)"
  if [ -z "$PEEK" ] || { [ -n "$_on" ] && [ "$(state_branch "$TASK" 2>/dev/null)" = "$_on" ]; }; then
    for _t in "$TASK" $(state_tasks); do
      [ "$(state_branch "$_t" 2>/dev/null)" = "$_on" ] && sync_ours "$_t" || continue
      echo "A merge is in progress on $_on, started by /sync $_t. Finish it: resolve each conflict, stage it with git add, then run /sync $_t again. Or cancel it: /sync $_t --abort. Then continue." >&2
      exit 1
    done
    echo "A merge is in progress on ${_on:-a detached HEAD}. Finish it (git commit) or cancel it (git merge --abort), then continue." >&2
    exit 1
  fi
fi

# ---------- before deciding: can this task use an auto run at all? ----------
# A stage agent without its "## In an auto run" section (a file you changed,
# which install.sh --update keeps) writes none of the lines read below, so
# every plan would hit a stop no approval passes. That isn't a stop: the run
# can't start until it's fixed.
for _agent in $STAGE_AGENTS; do
  _af=".github/agents/$_agent.agent.md"
  grep -qx '## In an auto run' "$REPO_ROOT/$_af" 2>/dev/null && continue
  if [ -f "$REPO_ROOT/$_af.new" ]; then
    _fix="Merge $_af.new into it, or run install.sh --update --force to take the new version."
  else
    _fix="Run install.sh --update to get the new version (next to it, to merge, if you changed it), or --update --force to replace it."
  fi
  [ -f "$REPO_ROOT/$_af" ] && _what="has no '## In an auto run' section" || _what="is missing"
  echo "$_af $_what, so an auto run can't use it. $_fix Until then, run the stages yourself." >&2
  exit 1
done

# An MR review also needs the agents' MR review modes. Without one, the agent
# would run its delivery steps on someone else's MR.
if [ "$KIND" = MR_REVIEW ]; then
  for _agent in $REVIEW_AGENTS; do
    _af=".github/agents/$_agent.agent.md"
    grep -qx '## In an MR review' "$REPO_ROOT/$_af" 2>/dev/null && continue
    echo "$_af has no '## In an MR review' section, so an MR review can't use it. Run install.sh --update to get the new version (next to it, to merge, if you changed it), or --update --force to replace it." >&2
    exit 1
  done
fi

# ---------- Key: value lines, parsed, never sourced ----------
# _last_value <file> <prefix> [section]: the rest of the last line that starts
# with <prefix> (only under "## <section>", if given), or empty. A missing file
# is empty too. The readers below trim the value each in their own way.
_last_value() {
  [ -f "$1" ] || return 0
  awk -v k="$2" -v s="${3:-}" 's != "" && /^## / { on = ($0 == "## " s) }
    (s == "" || on) && index($0, k) == 1 { v = substr($0, length(k) + 1) } END { print v }' "$1"
}

# _checksum <file|@HEAD|@verified|@unticked:file|@nothreads:file>...: one
# checksum over these inputs (a missing file counts too). @verified is the
# verified commit, from the ship gate (gate_verified). @unticked:<file> reads every "- [x]"
# as "- [ ]", so ticking a slice in plan.md isn't a change to what was
# approved. @nothreads:<file> leaves out the lines added after approval
# (findings_without_added: Thread and Replied), so posting a finding or
# replying on its thread isn't a change to the decisions approved.
_checksum() {
  local f verified
  for f in "$@"; do
    echo "== $f"
    if [ "$f" = @HEAD ]; then _head
    elif [ "$f" = @verified ]; then   # the verified commit, from the ship gate
      verified="$(gate_verified "$TASK")"; if [ -n "$verified" ]; then printf '%s\n' "$verified"; else echo "(none)"; fi
    elif [ "${f#@nothreads:}" != "$f" ] && [ -f "$DIR/${f#@nothreads:}" ]; then
      findings_without_added "$DIR/${f#@nothreads:}"
    elif [ "${f#@unticked:}" != "$f" ] && [ -f "$DIR/${f#@unticked:}" ]; then
      sed -E 's/^([[:space:]]*- )\[[xX]\]/\1[ ]/' "$DIR/${f#@unticked:}"
    elif [ -f "$DIR/$f" ]; then cat "$DIR/$f"
    else echo "(none)"; fi
  done | sha256 /dev/stdin | cut -c1-16
}

# ---------- the decision ----------
# decide sets VERB (run|stop|end|route), WHAT (agent or stop id), TEXT (prompt
# or reason), STAGE, WAIT (what's waiting on you, for --peek and /tasks: #227)
# and for a stop STOP_FP: the fingerprint an approval is tied to.
# Every stop and end says what it waits on you for: one missing is a bug here,
# and the router refuses to go on rather than show a stop /tasks can't name.
_no_wait() { echo "next-stage.sh: the $1 has no 'waiting on you' text (a bug in next-stage.sh)." >&2; exit 1; }
_run()  { VERB=run;  WHAT="$1"; TEXT="AUTO RUN. $2"; WAIT=""; }
_stop() { VERB=stop; WHAT="$1"; STOP_FP="$2"; TEXT="$3"; WAIT="${4:-}"; [ -n "$WAIT" ] || _no_wait "$1 stop"; }
_end()  { VERB=end;  WHAT=""; TEXT="$1"; WAIT="${2:-}"; [ -n "$WAIT" ] || _no_wait "end"; }
_route() { VERB=route; WHAT=""; TEXT="$1"; WAIT="/start-task $TASK $1 applies it (or say continue to the pipeline agent)"; }
# _fix_run <key> <prompt>: back to the implementer for a fix. The key (the
# commit it fixes) makes a round count once, however often this is asked.
_fix_run() { FIX_KEY="$1"; _run implementer "$2"; }
# _unreadable <stop-id> <reason>: a stop no approval can pass; the file needs fixing.
_unreadable() { VERB=stop; WHAT="$1"; STOP_FP=""; TEXT="$2"; WAIT="a file needs fixing: say continue to the pipeline agent to see which"; }

# _plan_flag <name>: yes or no from "- <name>: yes|no" under "## Stop flags".
_plan_flag() {
  _last_value "$DIR/plan.md" "- $1:" "Stop flags" | tr -d ' \t' | tr '[:upper:]' '[:lower:]'
}

# check_plan <requirements fp>: decide whether the plan may go on (sets PLAN_ACCEPTED
# and AUTO_PLAN), or set a run/stop. Returns 1 when it set a decision.
check_plan() {
  local rfp="$1" pfp acc name flag n reasons=() sfp
  pfp="$(_checksum @unticked:plan.md)"; acc="$(run_plan_accepted)"
  if [ -n "$acc" ] && [ "${acc% *}" = "$pfp" ] && [ "${acc#* }" != "$rfp" ]; then
    _run planner "$PLAN_UPDATE"; return 1
  fi
  [ "$acc" = "$pfp $rfp" ] && return 0

  for name in "Requirement gaps" "Migration" "Feature flag" "Other team"; do
    flag="$(_plan_flag "$name")"
    case "$flag" in
      yes) reasons+=("$name") ;;
      no) ;;
      *) _unreadable plan "$REL/plan.md has no readable '- $name: yes|no' line under '## Stop flags'. The planner must write it."; return 1 ;;
    esac
  done
  n="$(grep -cE '^- \[[ xX]\] S[0-9]+:' "$DIR/plan.md")"
  [ "$n" -gt "$MAX_PLAN_SLICES" ] && reasons+=("$n slices (more than $MAX_PLAN_SLICES)")

  if [ "${#reasons[@]}" -gt 0 ]; then
    sfp="$(_checksum @unticked:plan.md requirements.md)"
    if ! run_approved plan "$sfp"; then
      local IFS=,; _stop plan "$sfp" "Review $REL/plan.md: it flags ${reasons[*]}." "approve the plan"; return 1
    fi
  else
    AUTO_PLAN="$n"
  fi
  PLAN_ACCEPTED="$pfp $rfp"
}

# route_args: the route in requirements.md's "## Route" section, as
# start-task.sh's arguments after the task id, or empty when it isn't one of
# the routes (ADR 0010). The orchestrator runs it, so only what route-lib.sh's
# route_parse accepts passes: the same check start-task.sh makes (#226).
route_args() {
  local route words
  route="$(_last_value "$DIR/requirements.md" "Route:" Route | tr -s ' \t' '  ' | sed -E 's/^ +| +$//g')"
  [ -n "$route" ] || return 0
  read -r -a words <<< "$route"
  if route_parse "$TASK" "${words[@]}" > /dev/null 2>&1; then printf '%s\n' "$route"; fi
}

decide() {
  # A branch-only task (#202): its branch is made and pushed, and the user
  # builds on it by hand. The router runs none of its stages, whether it was
  # started with --branch-only or got it as its route.
  if state_branch_only "$TASK"; then
    local only_branch; only_branch="$(state_branch "$TASK" 2>/dev/null)"
    STAGE=branch-only
    _end "Task $TASK is a branch-only task: its branch $only_branch is created and pushed, and the pipeline does nothing more for it. Build on it yourself. To hand it to the pipeline: /start-task $TASK --branch $only_branch. To remove its work folder (the branch stays): /cleanup $TASK." \
      "finished, ready to clean up: /cleanup $TASK (the branch stays)"
    return
  fi
  STAGE=requirements
  local branchless="" route=""
  state_branchless "$TASK" && branchless=1
  if [ ! -f "$DIR/requirements.md" ]; then
    _run requirements "Analyse $TASK.${branchless:+ It has no branch yet: propose its route under ## Route in requirements.md.}"; return
  fi
  local fp; fp="$(_checksum requirements.md)"
  [ -n "$branchless" ] && route="$(route_args)"
  if [ -n "$branchless" ] && [ -z "$route" ]; then
    APPROVE_BLOCK="$REL/requirements.md has no readable 'Route:' line under '## Route' (<slug>, --branch <branch>, --mr <iid> or --branch-only [name]). Reply with the route you want; the requirements agent writes it."
    _stop requirements "$fp" "Review $REL/requirements.md: answer its open questions here. It proposes no route the pipeline can apply (a 'Route:' line under '## Route'): reply with the one you want." \
      "approve the requirements and the route"; return
  fi
  if ! run_approved requirements "$fp"; then
    if [ -n "$branchless" ]; then
      local after=""
      [[ $route == --branch-only* ]] && after=" Approving creates and pushes the branch, and ends the run: you build on it yourself."
      _stop requirements "$fp" "Review $REL/requirements.md: answer its open questions here, or approve it and its route: /start-task $TASK $route.$after To take another route, reply with it." \
        "approve the requirements and the route"; return
    fi
    _stop requirements "$fp" "Review $REL/requirements.md: answer its open questions here, or approve it." \
      "approve the requirements, or answer their open questions"; return
  fi
  # No branch yet: nothing past requirements runs until the route is applied.
  if [ -n "$branchless" ]; then STAGE=route; _route "$route"; return; fi

  STAGE=plan
  if [ ! -f "$DIR/plan.md" ]; then _run planner "Plan $TASK.$ADOPTED_NOTE"; return; fi
  check_plan "$fp" || return

  STAGE=build
  if grep -qE '^- \[ \] [SR][0-9]+:' "$DIR/plan.md"; then
    _run implementer "Build $TASK: implement the next unchecked slice in plan.md."; return
  fi

  if state_mr_iid "$TASK" > /dev/null 2>&1; then STAGE=duo; check_duo; return; fi

  STAGE=verify
  check_verified || return

  STAGE=review
  check_review || return

  STAGE=evidence
  if [ -f "$DIR/evidence/evidence.md" ]; then
    local ec; ec="$(_field evidence/evidence.md Commit)"
    if [ -z "$ec" ]; then
      _unreadable evidence "$REL/evidence/evidence.md has no 'Commit:' line. The evidence agent must write the HEAD it captured."; return
    fi
  fi
  if [ "${ec:-}" != "$(_head)" ]; then _run evidence "Capture evidence for $TASK."; return; fi

  STAGE=ship
  # The shipper writes mr.md and clickup-comment.md (#213) in that one run.
  if [ ! -f "$DIR/mr.md" ] || [ ! -f "$DIR/clickup-comment.md" ]; then _run shipper "Write mr.md for $TASK. Don't push or create the MR."; return; fi
  fp="$(_checksum @HEAD mr.md clickup-comment.md evidence/evidence.md auto-decisions.md)"
  # Approving records the evidence approval (ADR 0011); an evidence file
  # changed since voids it, and the stop comes back.
  if ! run_approved pre-ship "$fp" || ! approval_verify "$TASK" "$(_head)" > /dev/null 2>&1; then
    local gaps gap_note=""
    gaps="$(sed -n '/^## Gaps/,/^## /p' "$DIR/verification.md" 2>/dev/null | grep -c '^- ')" || true
    if [ "${gaps:-0}" -gt 0 ]; then
      gap_note=" $REL/verification.md lists $gaps gap(s), such as checks that were skipped or ACs not tested end to end: read its Gaps section first."
      # Without Playwright, the user can check them in VS Code's browser (#123).
      has_playwright || gap_note="$gap_note Optional: pick the gap-checker agent and say \"Check the gaps for $TASK\"."
    fi
    _stop pre-ship "$fp" "Before the push: review the code in $REL/changes.md (every commit and each file's diff; or in VS Code: Source Control, Graph, right-click the branch's latest commit, Compare with Merge Base), then $REL/evidence/evidence.md, $REL/mr.md, $REL/clickup-comment.md (the ClickUp comment, in plain words) and $REL/auto-decisions.md.$gap_note Reply approve to approve all the evidence and confirm the push, or approve without AC-2, AC-4 (the ids in evidence.md) to leave those items out of the upload. To change something, reply with it: retake AC-2: <note> for the evidence, or what to change in the code or the MR text." \
      "approve the evidence and the MR go-ahead"
    return
  fi
  _run shipper "Ship $TASK. The user confirmed the push at the pre-ship stop."
}

# ---------- the MR review route (ADR 0003) ----------
# decide_review: like decide, for an MR review. There's no branch, plan, fix
# round or Duo round: the review reads the MR head in the review worktree,
# and its checks and findings never send work back to the implementer.
decide_review() {
  local iid="${TASK#mr-}" head src fp n
  head="$(_head)"

  STAGE=spec
  if [ ! -f "$DIR/requirements.md" ]; then _run requirements "Find the spec for $TASK, an MR review of !$iid."; return; fi
  src="$(_last_value "$DIR/requirements.md" "Spec source:" | sed -E 's/^[[:space:]]+|[[:space:]]+$//g')"
  if [ -z "$src" ]; then
    _unreadable spec "$REL/requirements.md has no 'Spec source:' line. The requirements agent must write where the spec came from."; return
  fi
  if [ "$(tr '[:upper:]' '[:lower:]' <<<"$src")" = none ]; then
    fp="$(_checksum requirements.md)"
    if run_approved spec "$fp"; then
      _run requirements "The user approved the MR description as the spec for $TASK. Write the ACs from it, with Spec source: MR description (weak)."; return
    fi
    _stop spec "$fp" "No ClickUp task found for !$iid (see $REL/requirements.md). Reply with a ClickUp task id or the acceptance criteria, or approve reviewing against the MR description alone (a weak spec check)." \
      "the spec: a ClickUp task or the ACs, or approve the MR description"
    return
  fi

  STAGE=focus   # moot once this head is reviewed
  n=0
  if [ "$(state_reviewed_sha "$TASK")" != "$head" ]; then
    local files
    if ! files="$(_review_files)"; then
      _unreadable focus "Can't count the MR's files: origin/$(review_target "$TASK") (its target branch) can't be read here. Run /review-mr $iid again to fetch it."; return
    fi
    n="$(printf '%s' "$files" | grep -c . || true)"
  fi
  if [ "$n" -gt "$MR_REVIEW_MAX_FILES" ]; then
    fp="$(_checksum @HEAD focus.md)"
    if ! run_approved focus "$fp"; then
      local what="approve to review the $MR_REVIEW_MAX_FILES files with the most churn"
      [ -f "$DIR/focus.md" ] && what="approve to review what $REL/focus.md lists"
      _stop focus "$fp" "!$iid changes $n files (more than MR_REVIEW_MAX_FILES=$MR_REVIEW_MAX_FILES, not counting lockfiles and generated files). Reply with what to review, or $what." "pick the files to review"
      return
    fi
  fi

  STAGE=checks
  if [ "$(_field verification.md Commit)" != "$head" ]; then
    _run verifier "Run the checks for $TASK in its review worktree. Failures are findings, not fixes."; return
  fi
  case "$(_field verification.md Result)" in
    PASS|FAIL) ;;
    *) _unreadable verify "$REL/verification.md has no 'Result: PASS|FAIL' line."; return ;;
  esac

  STAGE=review
  if [ "$(state_reviewed_sha "$TASK")" != "$head" ]; then _run reviewer "Review $TASK."; return; fi
  if [ ! -f "$DIR/code-review.md" ]; then
    _unreadable review "The MR head was reviewed, but there's no $REL/code-review.md. Run the reviewer again by hand."; return
  fi

  STAGE=findings
  local id d r th st rp pending=() unposted=() unreplied=() posted=0 debt=0 skipped=0 verified=0
  while IFS=$'\037' read -r id d r th st rp _; do
    case "$d" in
      post) if [ -z "$th" ]; then unposted+=("$id"); continue; fi
            posted=$((posted + 1))
            if [ "$st" = verified ]; then verified=$((verified + 1)); [ -n "$rp" ] || unreplied+=("$id"); fi ;;
      debt) debt=$((debt + 1)) ;;
      skip) skipped=$((skipped + 1)) ;;
      *) pending+=("$id") ;;
    esac
  done < <(findings_list "$DIR/code-review.md")
  fp="$(_checksum @nothreads:code-review.md)"
  if ! run_approved findings "$fp"; then
    [ "${#pending[@]}" -gt 0 ] && APPROVE_BLOCK="Decide ${pending[*]} first (post, debt or skip); approval can't decide for you."
    _stop findings "$fp" "Review $REL/code-review.md: mark each finding post, debt (kept in $REL/tech-debt.md) or skip. Approving posts the ones marked post, each with your confirmation." \
      "post, park or skip each finding"
    return
  fi

  STAGE=post
  if [ "${#unposted[@]}" -gt 0 ]; then
    _run reviewer "Post the findings marked post for $TASK: ${unposted[*]}."; return
  fi
  if [ "${#unreplied[@]}" -gt 0 ]; then
    _run reviewer "Reply on the threads of the findings verified for $TASK: ${unreplied[*]}. Don't resolve them."; return
  fi
  local also=""; [ "$verified" -gt 0 ] && also=", $verified verified since posting"
  _end "Review of !$iid done at $(_head --short): $posted posted, $debt parked in $REL/tech-debt.md, $skipped skipped$also. Run /review-mr $iid again after the author pushes." \
    "/review-mr $iid again after the author pushes, or /cleanup $TASK once the MR is merged or closed"
}

# _review_files: the files the MR's review range counts (review-lib.sh), read
# in its review worktree. Returns 1 when the target branch can't be read.
_review_files() { (cd "$HEAD_DIR" && review_files "$TASK"); }

# check_duo: the MR is open. /fetch-review moves the Duo round on; each round
# is triaged, re-verified, and pushed and replied to, with one stop before the
# push when there are ASK threads or commits to push.
check_duo() {
  local round triage triage_round replied asks head pushed fp why=""
  round="$(state_review_round "$TASK")"
  if [ "$round" = 0 ]; then check_pushed || return; _end "MR open. Run /fetch-review $TASK after Duo has reviewed it." \
    "Duo's review: /fetch-review $TASK once Duo has commented, or /cleanup $TASK once the MR is merged"; return; fi
  if ! triage="$(round_triage "$DIR/review-triage.md" 2>&1)"; then
    _unreadable duo "$REL/$triage. The review-responder must write it from the review-triage.md template in its instructions."; return
  fi
  read -r triage_round replied asks <<< "$triage"
  if [ "$triage_round" -lt "$round" ]; then
    RESET_ROUNDS=1; _run review-responder "Triage $TASK."; return
  fi
  if [ "$replied" = yes ]; then
    check_pushed || return
    _end "Duo round $round is answered. Run /fetch-review $TASK after the next review." \
      "Duo's review: /fetch-review $TASK once Duo has commented, or /cleanup $TASK once the MR is merged"; return
  fi

  check_verified "Re-verify" || return

  head="$(_head)"
  pushed="$(git rev-parse --verify -q "refs/remotes/origin/$(state_branch "$TASK")" || true)"
  if [ "$asks" -gt 0 ] || [ "$pushed" != "$head" ]; then
    fp="$(_checksum @HEAD review-triage.md)"
    if ! run_approved duo "$fp"; then
      [ "$asks" -gt 0 ] && why=" $asks ASK thread(s) wait for you; they get no reply."
      [ "$pushed" != "$head" ] && why="$why Approving confirms the push of the verified fixes."
      _stop duo "$fp" "Review $REL/review-triage.md.$why" \
        "the Duo round: the ASK threads, and the go-ahead to push and reply"; return
    fi
  fi
  _run review-responder "Push and reply $TASK."
}

# check_pushed: the run may end with the MR open, as the MR has every commit of
# the branch; or set a run/stop for the ones it doesn't have (a /sync merge, or
# commits made by hand) and return 1. With no local branch or no
# origin/<branch> (deleted with a merged MR), there's nothing to compare: it ends.
check_pushed() {
  local branch tip pushed total listed=0 commits="" conflicts="" c names more="" fp
  branch="$(state_branch "$TASK")"
  tip="$(git rev-parse --verify -q "refs/heads/$branch")"
  pushed="$(git rev-parse --verify -q "refs/remotes/origin/$branch")"
  total=0
  [ -z "$tip" ] || [ -z "$pushed" ] || total="$(git rev-list --count "$pushed..$tip")"
  if [ "$total" -eq 0 ]; then RESET_ROUNDS=1; return 0; fi

  STAGE=sync
  # Every check below reads HEAD, so on another branch it would judge that one.
  if [ -z "$PEEK" ] && [ "$(git branch --show-current)" != "$branch" ]; then
    _end "$branch has $total commit(s) that aren't on its MR yet, but it isn't checked out. To have them verified and pushed, switch to it (git switch $branch), then continue $TASK." \
      "switch to $branch to push its new commits"
    return 1
  fi
  check_verified "Re-verify" || return 1

  fp="$(_checksum @HEAD)"
  if ! run_approved sync "$fp"; then
    # The branch's own commits, oldest first; a merge stands for what it brought in.
    while IFS= read -r c; do
      listed=$((listed + 1))
      commits="${commits:+$commits; }$(git log -1 --format='`%h` %s' "$c")"
      names="$(git rev-parse --verify -q "$c^2")" && names="$(sync_conflicts "$TASK" "$names")" || names=""
      [ -z "$names" ] || conflicts="${conflicts:+$conflicts$'\n'}$names"
    done < <(git rev-list --first-parent --reverse "$pushed..$tip")
    [ "$total" -eq "$listed" ] || more=" The merges bring in $((total - listed)) commit(s) from elsewhere."
    [ -z "$conflicts" ] || more="$more These files had conflicts, resolved by hand, so check them: $(sort -u <<<"$conflicts" | awk 'NR > 1 { printf ", " } { printf "%s", $0 }')."
    _stop sync "$fp" "Commits on $branch that aren't on its MR yet, verified and ready to push: $commits.$more Approving confirms the push. To change something first, reply with it." \
      "approve the push of the commits not on the MR yet"
    return 1
  fi
  _run shipper "Push $TASK. The user confirmed the push at the sync stop."; return 1
}

# _field <file> <Key>: the value after the last "Key:" line, first word only.
_field() {
  local w _
  read -r w _ <<< "$(_last_value "$DIR/$1" "$2:")"
  printf '%s\n' "$w"
}

# check_verified [verb]: HEAD is verified (verification.md PASS at HEAD, and HEAD is
# the verified commit), or set a run/stop and return 1.
check_verified() {
  local verb="${1:-Verify}" head vc vr
  head="$(_head)"
  if [ -f "$DIR/verification.md" ]; then
    vc="$(_field verification.md Commit)"; vr="$(_field verification.md Result)"
    if [ -z "$vc" ]; then
      _unreadable verify "$REL/verification.md has no 'Commit:' line. The verifier must write the HEAD it checked."; return 1
    fi
    if [ "$vc" = "$head" ]; then
      case "$vr" in
        FAIL) _fix_run "verify:$head" "Fix the verification failures for $TASK (see verification.md)."; return 1 ;;
        PASS) [ "$(gate_verified "$TASK")" = "$head" ] && return 0 ;;
        *) _unreadable verify "$REL/verification.md has no 'Result: PASS|FAIL' line."; return 1 ;;
      esac
    fi
  fi
  _run verifier "$verb $TASK."; return 1
}

# check_review: the review at HEAD is settled, or set a run/stop and return 1.
# Open quick fixes go back to the implementer; a finding with no decision, or
# a fix routed to requirements or re-plan, stops for the user. Approving that
# stop sends the run to the furthest-back route.
check_review() {
  local head id d r th st rp pending=() req=() replan=() quick=() fp
  head="$(_head)"
  if [ "$(state_reviewed_sha "$TASK")" != "$head" ]; then _run reviewer "Review $TASK."; return 1; fi
  if [ ! -f "$DIR/code-review.md" ]; then
    _unreadable review "HEAD was reviewed, but there's no $REL/code-review.md. Run the reviewer again by hand."; return 1
  fi
  while IFS=$'\037' read -r id d r th st rp _; do
    case "$d" in
      fix) [ "$st" = open ] || continue
           case "$r" in quick) quick+=("$id") ;; requirements) req+=("$id") ;; re-plan) replan+=("$id") ;; *) pending+=("$id") ;; esac ;;
      debt|skip) ;;
      *) pending+=("$id") ;;
    esac
  done < <(findings_list "$DIR/code-review.md")

  if [ $(( ${#pending[@]} + ${#req[@]} + ${#replan[@]} )) -gt 0 ]; then
    fp="$(_checksum code-review.md)"
    if [ "${#pending[@]}" -eq 0 ] && run_approved review "$fp"; then
      if [ "${#req[@]}" -gt 0 ]; then
        _run requirements "Update requirements for $TASK from the code review (Route: requirements in code-review.md)."
      else
        _run planner "Re-plan the review findings for $TASK (Route: re-plan in code-review.md)."
      fi
      return 1
    fi
    local why=""
    [ "${#pending[@]}" -gt 0 ] && why="$why no clear decision or route: ${pending[*]};" && APPROVE_BLOCK="Decide ${pending[*]} first (fix with a route, debt or skip); approval can't decide for you."
    [ "${#req[@]}" -gt 0 ] && why="$why routed to requirements: ${req[*]};"
    [ "${#replan[@]}" -gt 0 ] && why="$why routed to re-plan: ${replan[*]};"
    _stop review "$fp" "Review $REL/code-review.md:${why%;}." \
      "approve the review findings that go back to the requirements or the plan"
    return 1
  fi
  if [ "${#quick[@]}" -gt 0 ]; then
    _fix_run "review:$head" "Fix the review findings for $TASK (Decision: fix, Route: quick, Status: open in code-review.md)."
    return 1
  fi
  RESET_ROUNDS=1
}

# apply_fix_round: count a new fix round, or turn it into the fix-limit stop.
apply_fix_round() {
  [ -z "$RESET_ROUNDS" ] || run_reset_fixes
  [ "$VERB" = run ] && [ -n "$FIX_KEY" ] || return 0
  run_count_fix "$FIX_KEY" && return 0
  _stop fix-limit "$FIX_KEY" "$MAX_AUTO_FIX_ROUNDS fix rounds used (MAX_AUTO_FIX_ROUNDS) and the work still needs fixing: $TEXT Approve to allow more rounds, or tell me how to go on." \
    "the fix rounds ran out: approve more, or step in"
}

# check_stall: the same run as last time, with none of its inputs changed,
# means the stage ran and changed nothing: stop instead of looping. Approving
# that stop lets the stage run once more.
INPUTS=(@HEAD requirements.md plan.md verification.md code-review.md evidence/evidence.md
        evidence/APPROVED mr.md clickup-comment.md auto-decisions.md review-triage.md state.env @verified)
[ "$KIND" = MR_REVIEW ] && INPUTS=(@HEAD requirements.md focus.md verification.md code-review.md tech-debt.md state.env)
check_stall() {
  [ "$VERB" = run ] || return 0
  local inputs_fp; inputs_fp="$(_checksum "${INPUTS[@]}")"
  LAST_RUN="run $WHAT $TEXT"
  run_repeats "$LAST_RUN" "$inputs_fp" || return 0
  if run_use_approval stalled "$inputs_fp"; then return 0; fi
  local offer="Approve to run it once more"
  _plan_update_stalled && offer="Approve to keep plan.md as it is for the new requirements"
  _stop stalled "$inputs_fp" "$WHAT ran but changed nothing in $REL or the code. $offer, or tell me how to go on. It would get: $TEXT" \
    "a stage changed nothing: approve a rerun, or say how to go on"
}
# _plan_update_stalled: the stalled run is the planner updating plan.md for
# changed requirements. Approving that stop accepts the plan as it is.
_plan_update_stalled() { [ "$LAST_RUN" = "run planner AUTO RUN. $PLAN_UPDATE" ]; }


# ---------- auto-decisions.md ----------
_auto_decision() {
  local f="$DIR/auto-decisions.md"
  [ -f "$f" ] || printf '# Auto-decisions: %s\nDecisions the pipeline made for you in an auto run. Review them before shipping.\n' "$TASK" > "$f"
  printf '\n## %s\n- **When:** %s\n- **What:** %s\n- **Why:** %s\n- **Rule:** %s\n' \
    "$1" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$2" "$3" "$4" >> "$f"
}
record_auto_plan() {
  _auto_decision "Plan accepted without a stop" \
    "plan.md ($1 slices) went on to the implementer." \
    "none of its Stop flags is \"yes\", and it has $MAX_PLAN_SLICES or fewer slices." \
    "Plan: stop only on requirement gaps, a migration, a feature flag, another team's work, or more than $MAX_PLAN_SLICES slices (ADR 0001)."
}

STOP_FP=""; PLAN_ACCEPTED=""; AUTO_PLAN=""; FIX_KEY=""; LAST_RUN=""; RESET_ROUNDS=""; APPROVE_BLOCK=""
run_load "$TASK"
if [ "$KIND" = MR_REVIEW ]; then decide_review; else decide; fi
apply_fix_round
check_stall

if [ "$CMD" = approve ]; then
  pending="$(run_waiting "$TASK")"
  if [ -z "$pending" ]; then echo "No stop is waiting for an approval." >&2; exit 1; fi
  if [ -n "$WITHOUT" ] && [ "${pending%% *}" != pre-ship ]; then
    echo "--without names evidence to leave out, which only the pre-ship stop approves. Nothing recorded." >&2; exit 1
  fi
  if [ "$VERB" = stop ] && [ -z "$STOP_FP" ]; then
    echo "This stop can't be approved: $TEXT" >&2; exit 1
  fi
  if [ "$VERB" = stop ] && [ -n "$APPROVE_BLOCK" ]; then
    echo "Not approved: $APPROVE_BLOCK" >&2; exit 1
  fi
  if [ "$VERB" != stop ] || [ "$pending" != "$WHAT $STOP_FP" ]; then
    echo "The stop changed since it was shown. Run next-stage.sh $TASK again and show the user the new stop." >&2
    exit 1
  fi
  if [ "$WHAT" = pre-ship ]; then
    # The user's reply approves the evidence too (ADR 0011): every item but
    # the ones left out. A wrong id or a missing file records nothing.
    approve_files="$(approval_select "$TASK" "$WITHOUT")" || { echo "Not approved. Nothing recorded." >&2; exit 1; }
    approve_list=()
    while IFS= read -r f; do [ -n "$f" ] && approve_list+=("$f"); done <<<"$approve_files"
    approval_write "$TASK" ${approve_list[@]+"${approve_list[@]}"}
  fi
  case "$WHAT" in fix-limit|review) run_reset_fixes ;; esac   # more rounds allowed, or the findings were decided: the count starts over
  # A plan accepted on the way to this stop isn't recorded here: the next call
  # accepts it again, with its auto-decision.
  if [ "$WHAT" = stalled ] && _plan_update_stalled; then
    run_accept_plan "$(_checksum @unticked:plan.md) $(_checksum requirements.md)"   # keep the plan for the new requirements
  fi
  run_save_approval "$STAGE" "$WHAT" "$STOP_FP" "$(_short_head)"
  echo "Approved the $WHAT stop."
  exit 0
fi

case "$VERB" in
  run)  LINE="run $WHAT $TEXT" ;;
  stop) LINE="stop $WHAT $TEXT" ;;
  end)  LINE="end $TEXT" ;;
  route) LINE="route $TEXT" ;;
esac
# --peek (#209): the decision, and nothing written. Then (#227) what comes
# next and what's waiting on you, in /tasks' words.
if [ -n "$PEEK" ]; then
  case "$VERB" in
    run)   next="next: $WHAT" ;;
    stop)  next="stopped at $WHAT" ;;
    route) next="route approved" ;;
    end)   next="run ended" ;;
  esac
  printf '%s %s\nnext %s\nwait%s\n' "$STAGE" "$LINE" "$next" "${WAIT:+ $WAIT}"
  exit 0
fi
[ -z "$PLAN_ACCEPTED" ] || run_accept_plan "$PLAN_ACCEPTED"
run_save_decision "$STAGE" "$VERB" "$WHAT" "$STOP_FP" "$LINE" "$(_short_head)"
[ -n "$AUTO_PLAN" ] && record_auto_plan "$AUTO_PLAN"
# The pre-ship stop shows the code (#211): changes.md, from HEAD, written again
# each time the stop is shown. Not an input or part of the fingerprint.
if [ "$VERB" = stop ] && [ "$WHAT" = pre-ship ]; then changes_write "$TASK" "$DIR/changes.md" || true; fi
echo "$LINE"
