#!/usr/bin/env bash
# Usage: sync-task.sh <task-id>            merge the base branch in, or finish that merge
#        sync-task.sh <task-id> --abort    cancel the merge in progress
# /sync (#247, ADR 0013): brings a task's branch up to date by merging
# origin/<BASE_BRANCH> into it. Never a rebase: the pipeline can't force-push.
# It never pushes either: the router has the new commit verified first.
#
#   up to date   says so and changes nothing.
#   clean        commits the merge and prints how many commits came in.
#   conflicts    leaves the merge in progress, lists the files and exits 1. The
#                user resolves and stages them (an agent never does), then runs
#                this again: it commits the merge. A commit one of the project's
#                git hooks refuses is left in progress too.
#   --abort      puts the branch back as it was before the merge.
# The merge commit goes through commit-lib.sh, like every commit an agent makes:
# commit.sh can't finish a merge, as git refuses a commit of named files then.
# The merge and its conflicts are recorded in .work/<task-id>/sync.md
# (sync-lib.sh), which the router's sync stop reads.
#
# Refuses, changing nothing and with the reason on stderr (exit 1): an MR
# review; a branch-only task; a task with no branch yet; another branch checked
# out; a merge in progress it didn't start; uncommitted changes to tracked files
# (but for its own merge, where every file must be resolved, without conflict
# markers, and staged); an MR that's merged, closed or can't be read; a branch
# behind or diverged from its own origin/<branch>; an origin it can't reach.
# Finishing and --abort ask neither origin nor GitLab, so they work offline.
set -euo pipefail
source "$(dirname "$0")/config.sh"
source "$(dirname "$0")/commit-lib.sh"
source "$(dirname "$0")/sync-lib.sh"
source "$(dirname "$0")/forge-lib.sh"
require git

USAGE="usage: sync-task.sh <task-id> [--abort]"
refuse() { printf '%s\n' "$@" >&2; exit 1; }
TASK="${1:-}"; ABORT="${2:-}"
[ -n "$TASK" ] && [ $# -le 2 ] && case "$ABORT" in ''|--abort) ;; *) false ;; esac || refuse "$USAGE"
[ -f "$(task_dir "$TASK")/state.env" ] || refuse "No task $TASK here. Run /start-task $TASK first."
cd "$REPO_ROOT"
git() { command git -c core.quotePath=false "$@"; }   # file names as they are, also with accents
indent() { sed 's/^/  /'; }

case "$(state_shape "$TASK")" in
  branch) ;;
  review) refuse "$TASK is an MR review: it's read-only, so there's no branch of yours to sync. Nothing changed." ;;
  branch-only) refuse "$TASK is a branch-only task: its branch is yours to merge by hand. To hand it to the pipeline: /start-task $TASK --branch $(state_branch "$TASK"). Nothing changed." ;;
  *) refuse "$TASK has no branch yet: it's made from an up-to-date origin/$BASE_BRANCH when its route is applied. Nothing changed." ;;
esac
BRANCH="$(state_branch "$TASK")" || exit 1
current="$(git symbolic-ref --quiet --short HEAD || true)"
[ "$current" = "$BRANCH" ] || refuse "You're on ${current:-a detached HEAD}, not $TASK's branch $BRANCH. Nothing changed: switch to it first (git switch $BRANCH)."

# commit_merge: commit the merge in progress, and say what came in.
commit_merge() {
  local merged came msg rc=0
  merged="$(sync_merging)"
  came="$(git rev-list --count "HEAD..$merged")"
  msg="$(mktemp)"
  printf "Merge branch '%s' into %s\n" "$BASE_BRANCH" "$BRANCH" > "$msg"
  git commit --quiet -F "$msg" || rc=1
  rm -f "$msg"
  [ "$rc" -eq 0 ] || refuse "Git didn't commit the merge (see above), so it's still in progress. Fix what it reports, stage it with git add, then run /sync $TASK again. To cancel the merge: /sync $TASK --abort"
  commit_strip_coauthors || exit 1
  echo "Merged origin/$BASE_BRANCH into $BRANCH: $came commit(s) came in ($(git rev-parse --short HEAD)). Nothing is pushed: the new commit has to be verified first."
}

# ---------- a merge in progress: finish or cancel it ----------
if sync_merging > /dev/null; then
  sync_ours "$TASK" || refuse "There's a merge in progress on $BRANCH that /sync didn't start. Nothing changed: finish it (git commit) or cancel it (git merge --abort) yourself."
  if [ -n "$ABORT" ]; then
    git merge --abort
    sync_drop "$TASK"
    echo "Cancelled the merge: $BRANCH is back at $(git rev-parse --short HEAD), as it was before."
    exit 0
  fi
  left="$(git diff --name-only --diff-filter=U)"
  [ -z "$left" ] || refuse "These files still have conflicts:" "$(indent <<<"$left")" \
    "Nothing changed: resolve each one yourself, stage it with git add, then run /sync $TASK again. To cancel the merge: /sync $TASK --abort"
  left="$(git diff --name-only)"
  [ -z "$left" ] || refuse "These files have changes that aren't staged, so the merge would leave them out:" "$(indent <<<"$left")" \
    "Nothing changed: stage them with git add, then run /sync $TASK again."
  left="$(sync_conflicts "$TASK" "$(sync_merging)" | while IFS= read -r f; do
    if git show ":$f" 2>/dev/null | grep -aE '^(<<<<<<<|>>>>>>>) ' > /dev/null; then printf '%s\n' "$f"; fi
  done)"
  [ -z "$left" ] || refuse "These files are staged with conflict markers (<<<<<<< or >>>>>>>) still in them:" "$(indent <<<"$left")" \
    "Nothing changed: resolve them, stage them again with git add, then run /sync $TASK again. If those lines belong there, finish the merge yourself with git commit."
  commit_merge
  exit 0
fi
[ -z "$ABORT" ] || refuse "No merge is in progress on $BRANCH, so there's nothing to cancel."

# ---------- start one: every refusal first ----------
dirty="$(git diff --name-only HEAD)"
[ -z "$dirty" ] || refuse "You have uncommitted changes to tracked files:" "$(indent <<<"$dirty")" \
  "Nothing changed: commit them or set them aside (git stash push), then run /sync $TASK again."

iid="$(state_mr_iid_if_any "$TASK")"
if [ -n "$iid" ]; then
  state="$(forge_mr_state "$iid" 2>/dev/null)" || state=""   # no glab, not logged in, no such MR
  case "$state" in
    opened) ;;
    '') refuse "Can't tell whether MR !$iid is still open: check glab auth status. Nothing changed." ;;
    *) refuse "MR !$iid is $state, so there's nothing left to sync. Nothing changed. Once it's merged or closed, /cleanup $TASK removes the task's work folder." ;;
  esac
fi

unreachable="Can't fetch from origin (see above). Nothing changed: check your connection and access, then run /sync $TASK again."
# ls-remote --exit-code: 0 found, 2 not on origin (never pushed), anything else an error.
rc=0; git ls-remote --exit-code --heads origin "refs/heads/$BRANCH" > /dev/null || rc=$?
case "$rc" in
  0)
    git fetch --quiet origin "+refs/heads/$BRANCH:refs/remotes/origin/$BRANCH" || refuse "$unreachable"
    if ! git merge-base --is-ancestor "refs/remotes/origin/$BRANCH" HEAD; then
      if git merge-base --is-ancestor HEAD "refs/remotes/origin/$BRANCH"; then
        refuse "Your $BRANCH is behind origin/$BRANCH. Nothing merged: bring it up to date first (git merge --ff-only origin/$BRANCH), then run /sync $TASK again."
      fi
      refuse "Your $BRANCH and origin/$BRANCH have diverged. Nothing merged: the pipeline never force-pushes, so bring them together yourself, then run /sync $TASK again."
    fi ;;
  2) ;;
  *) refuse "$unreachable" ;;
esac
git fetch --quiet origin "+refs/heads/$BASE_BRANCH:refs/remotes/origin/$BASE_BRANCH" || refuse "$unreachable"

base="$(git rev-parse "refs/remotes/origin/$BASE_BRANCH")"
if git merge-base --is-ancestor "$base" HEAD; then
  echo "$BRANCH is already up to date with origin/$BASE_BRANCH. Nothing changed."
  exit 0
fi

# ---------- merge ----------
# Always a merge commit, made by commit_merge, whatever your git settings say.
# rerere may fill in a resolution you recorded earlier, but never stages it.
sync_begin "$TASK" "$base"
if out="$(git -c rerere.autoUpdate=false merge --no-ff --no-squash --no-commit "$base" 2>&1)"; then
  commit_merge
  exit 0
fi
if ! sync_merging > /dev/null; then   # git wouldn't start it, such as over an untracked file
  sync_drop "$TASK"
  refuse "$out" "Git refused the merge. Nothing changed."
fi
files="$(git diff --name-only --diff-filter=U)"
[ -z "$files" ] || sync_add_conflicts "$TASK" <<<"$files"
refuse "Merging origin/$BASE_BRANCH into $BRANCH has conflicts. The merge is in progress, waiting for you. Files with conflicts:" "$(indent <<<"$files")" \
  "Resolve each one yourself (agents never do) and stage it with git add, then run /sync $TASK again to finish. To cancel the merge: /sync $TASK --abort"
