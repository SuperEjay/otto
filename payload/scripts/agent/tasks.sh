#!/usr/bin/env bash
# Usage: tasks.sh
# /tasks (#209): one line per task in .work/, for when several are in flight or
# after a break:
#   <id>[ (review)] · <stage> · <branch> [· MR !<iid>] · <next> [· waiting on you: <what>]
# The stage, what comes next and what's waiting on you are the router's, in
# its own words (next-stage.sh --peek, which writes nothing and judges each
# task at its own branch's tip; #227): the stop it's at, or once the run has
# ended, what finishes the task. This script only lays the line out. The
# branch is "no branch yet" before a route is applied (ADR 0010),
# "branch-only <name>" for a branch-only task (#202) and "review worktree" for
# an MR review (ADR 0003). Parked debt to copy before the cleanup is added.
#
# Read-only and local: .work/ and git only, no ClickUp or GitLab call, so it's
# instant and works offline. It can't tell whether an MR is merged (that needs
# GitLab): doctor.sh says which tasks are finished.
set -uo pipefail
source "$(dirname "$0")/config.sh"
NEXT_STAGE="$(dirname "$0")/next-stage.sh"

n=0
for f in "$WORK_DIR"/*/state.env; do
  [ -f "$f" ] || continue
  n=$((n + 1))
  t="$(basename "$(dirname "$f")")"
  iid="$(_state_optional "$t" MR_IID "" 2>/dev/null)" || iid=""
  label="$t"
  if state_is_review "$t"; then label="$t (review)"; where="review worktree"
  elif state_branch_only "$t"; then where="branch-only $(state_branch "$t" 2>/dev/null)"
  elif state_branchless "$t"; then where="no branch yet"
  else where="$(state_branch "$t" 2>/dev/null)" || where="(unreadable state)"
  fi

  # The router's own words (#227): line 1 "<stage> <decision>", then
  # "next <what comes next>" and "wait [<what's waiting on you>]".
  wait=""
  if ! decision="$(bash "$NEXT_STAGE" "$t" --peek 2>&1)"; then
    stage="?"; next="the router can't tell: $(head -n1 <<<"$decision")"
  else
    stage="$(head -n1 <<<"$decision")"; stage="${stage%% *}"
    next="$(sed -n '2s/^next //p' <<<"$decision")"
    wait="$(sed -n '3s/^wait //p' <<<"$decision")"
  fi

  # Parked debt is a decision still to make before the cleanup, once there's an MR.
  if [ -n "$iid" ]; then
    debt="$(grep -cE '^- \*\*Status:\*\* parked' "$(task_dir "$t")/tech-debt.md" 2>/dev/null)" || debt=0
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
