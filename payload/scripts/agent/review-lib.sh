#!/usr/bin/env bash
# The review range (#191, GLOSSARY "Review range"): what a review covers. The
# only code that works it out; review-signals.sh (the reviewer's signals) and
# next-stage.sh (the router's focus stop) source it, after config.sh. Each
# function runs git in the current directory: the task's checkout, or an MR
# review's worktree.
#
#   review_target <task>
#       the branch the review compares against: an MR review's target branch,
#       otherwise BASE_BRANCH.
#   review_base <task> [--full]
#       "<sha> <delta|full>": where the range starts; it ends at HEAD.
#         delta  the reviewed head (state REVIEWED_SHA), while it's still in
#                HEAD's history, --full isn't given and the target wasn't
#                merged in since. A reviewed HEAD is an empty delta.
#         full   where HEAD left refs/remotes/origin/<target> (the merge-base).
#                After the target was merged in, a delta would hold everyone
#                else's changes too; this holds only the branch's own.
#       Returns 1, printing nothing, when the target branch can't be read.
#   review_files <task> [--full]
#       the files the range changes, without MR_REVIEW_SKIP_PATTERN ones
#       (lockfiles, generated files). Returns 1 as review_base does.

review_target() {
  local target; target="$(state_target_branch "$1")" || return 1
  printf '%s\n' "${target:-$BASE_BRANCH}"
}

# _review_fork <target> <commit>: where <commit> left origin/<target>, or nothing.
_review_fork() { git merge-base "refs/remotes/origin/$1" "$2" 2>/dev/null; }

review_base() {
  local reviewed target base
  reviewed="$(state_reviewed_sha "$1")" || return 1
  target="$(review_target "$1")" || return 1
  base="$(_review_fork "$target" HEAD)"
  if [ "${2:-}" != --full ] && [ -n "$reviewed" ] && git merge-base --is-ancestor "$reviewed" HEAD 2>/dev/null &&
     [ "$(_review_fork "$target" "$reviewed")" = "$base" ]; then
    printf '%s delta\n' "$(git rev-parse "$reviewed")"; return 0
  fi
  [ -n "$base" ] || return 1
  printf '%s full\n' "$base"
}

review_files() {
  local base
  base="$(review_base "$@")" || return 1
  git diff --name-only "${base%% *}" HEAD | grep -Ev "$MR_REVIEW_SKIP_PATTERN" || true
}
