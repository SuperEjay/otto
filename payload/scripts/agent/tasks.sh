#!/usr/bin/env bash
# Usage: tasks.sh
# /tasks (#209): one line per task in .work/, for when several are in flight or
# after a break:
#   <id>[ (review)] · <stage> · <branch> [· MR !<iid>] · <next> [· waiting on you: <what>]
# The stage and what comes next are the router's (next-stage.sh --peek, which
# writes nothing and judges each task at its own branch's tip). The branch is
# "no branch yet" before a route is applied (ADR 0010), "branch-only <name>"
# for a branch-only task (#202) and "review worktree" for an MR review
# (ADR 0003). What's waiting on you comes from the stop the router is at, or,
# once the run has ended, what finishes the task: a Duo round, a re-review,
# the cleanup, and parked debt to copy first.
#
# Read-only and local: .work/ and git only, no ClickUp or GitLab call, so it's
# instant and works offline. It can't tell whether an MR is merged (that needs
# GitLab): doctor.sh says which tasks are finished.
set -uo pipefail
source "$(dirname "$0")/config.sh"
source "$(dirname "$0")/findings-lib.sh"
NEXT_STAGE="$(dirname "$0")/next-stage.sh"

n=0
for f in "$WORK_DIR"/*/state.env; do
  [ -f "$f" ] || continue
  n=$((n + 1))
  t="$(basename "$(dirname "$f")")"
  iid="$(_state_optional "$t" MR_IID "" 2>/dev/null)" || iid=""
  label="$t"; review=""
  if state_is_review "$t"; then label="$t (review)"; review=yes; where="review worktree"
  elif state_branch_only "$t"; then where="branch-only $(state_branch "$t" 2>/dev/null)"
  elif state_branchless "$t"; then where="no branch yet"
  else where="$(state_branch "$t" 2>/dev/null)" || where="(unreadable state)"
  fi

  wait=""
  if ! decision="$(bash "$NEXT_STAGE" "$t" --peek 2>&1)"; then
    stage="?"; next="the router can't tell: $(head -n1 <<<"$decision")"
  else
    stage="${decision%% *}"; line="${decision#* }"
    verb="${line%% *}"; rest="${line#* }"; what="${rest%% *}"
    case "$verb" in
      run)   next="next: $what" ;;
      route) next="route approved"; wait="/start-task $t $rest applies it (or say continue to the pipeline agent)" ;;
      stop)
        next="stopped at $what"
        case "$what" in
          requirements) if state_branchless "$t"; then wait="approve the requirements and the route"
                        else wait="approve the requirements, or answer their open questions"; fi ;;
          plan)      wait="approve the plan" ;;
          review)    wait="approve the review findings that go back to the requirements or the plan" ;;
          fix-limit) wait="the fix rounds ran out: approve more, or step in" ;;
          stalled)   wait="a stage changed nothing: approve a rerun, or say how to go on" ;;
          pre-ship)  wait="approve the evidence and the MR go-ahead" ;;
          duo)       wait="the Duo round: the ASK threads, and the go-ahead to push and reply" ;;
          spec)      wait="the spec: a ClickUp task or the ACs, or approve the MR description" ;;
          focus)     wait="pick the files to review" ;;
          findings)  wait="post, park or skip each finding" ;;
          *)         wait="the $what stop: say continue to the pipeline agent to see it" ;;
        esac ;;
      end)
        next="run ended"
        if [ "$stage" = branch-only ]; then
          wait="finished, ready to clean up: /cleanup $t (the branch stays)"
        elif [ -n "$review" ]; then
          wait="/review-mr ${t#mr-} again after the author pushes, or /cleanup $t once the MR is merged or closed"
        else
          wait="Duo's review: /fetch-review $t once Duo has commented, or /cleanup $t once the MR is merged"
        fi ;;
      *) next="$line" ;;
    esac
  fi

  # Parked debt is a decision still to make before the cleanup, once there's an MR.
  if [ -n "$iid" ]; then
    debt="$(debt_parked "$(task_dir "$t")/tech-debt.md" | grep -c .)" || debt=0
    if [ "${debt:-0}" -gt 0 ]; then
      wait="${wait:+$wait; }$debt parked debt in tech-debt.md to copy before /cleanup"
    fi
  fi

  out="$label · $stage · $where"
  [ -z "$iid" ] || out="$out · MR !$iid"
  out="$out · $next"
  [ -z "$wait" ] || out="$out · waiting on you: $wait"
  printf '%s\n' "$out"
done
[ "$n" -gt 0 ] || echo "No tasks in progress."
exit 0
