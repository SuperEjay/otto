#!/usr/bin/env bash
# Usage: start-review.sh <mr-iid> [clickup-task-id]
#        start-review.sh <mr-iid> --done
# Starts an MR review (ADR 0003): checks the MR is open (drafts too), creates
# .work/mr-<iid>/ and checks the MR's head out into a review worktree. Run it
# again to move the worktree to the MR's new head. The user's branch and
# uncommitted work are never touched, so a dirty checkout is fine.
# A ClickUp id given here is stored and wins over one found later; a run
# without one keeps the stored id.
#
# The review worktree is a scratch checkout (scratch-lib.sh): it gets the main
# checkout's untracked .env and .env.testing, and its dependencies. When the
# worktree's lockfiles match the main checkout's, its node_modules is a link to
# the main checkout's, and its vendor a folder of its own whose packages are
# links. When they differ (the MR changes one), INSTALL_CMD installs them fresh
# in the worktree, once per lockfile version; the log goes to
# .work/mr-<iid>/logs/install.log.
#
# --done runs cleanup-task.sh mr-<iid>: once the MR is merged or closed, it
# removes the review worktree (and the dependencies installed there) and
# .work/mr-<iid>/.
set -euo pipefail
source "$(dirname "$0")/config.sh"
source "$(dirname "$0")/scratch-lib.sh"

USAGE="usage: start-review.sh <mr-iid> [clickup-task-id] | start-review.sh <mr-iid> --done"
IID="${1:?$USAGE}"
CLICKUP_ID="${2:-}"
case "$IID" in
  ''|*[!0-9]*) echo "The MR iid must be a number, the 142 in !142. Got: $IID" >&2; exit 1 ;;
esac
TASK="mr-$IID"
DIR="$(task_dir "$TASK")"
WT="$(review_worktree "$TASK")"

case "$CLICKUP_ID" in
  --done)   # the same cleanup as any finished task (#132)
    exec "$(dirname "$0")/cleanup-task.sh" "$TASK" ;;
  -*) echo "$USAGE" >&2; exit 1 ;;
esac
require git glab jq
source "$(dirname "$0")/forge-lib.sh"
# Your personal rules (ADR 0009), refreshed from the master in the main
# checkout, where the review agents run. A missing master only warns.
source "$(dirname "$0")/personal-rules-lib.sh"
personal_rules_sync "$REPO_ROOT" > /dev/null

MR_LINE="$(forge_mr "$IID")" || { echo "Could not read MR !$IID with glab (see above)." >&2; exit 1; }
IFS=$'\037' read -r _ MR_STATE _ _ TARGET _ <<<"$MR_LINE"
if ! why="$(forge_eligible review "$MR_LINE")"; then
  case "$why" in
    merged|closed) echo "MR !$IID is $MR_STATE: there's nothing to review." >&2 ;;
    *) echo "MR !$IID is $MR_STATE: only open MRs (drafts too) can be reviewed." >&2 ;;
  esac
  exit 1
fi

# The MR's head through GitLab's own ref, so a fork MR works too. The target
# branch, fetched too, is what the router counts the MR's changes against.
git fetch --quiet origin "refs/merge-requests/$IID/head"
HEAD_SHA="$(git rev-parse FETCH_HEAD)"
git fetch --quiet origin "$TARGET"

state_init_review "$TASK" "$IID"
# The MR's details and commit messages, where the requirements agent looks
# for the ClickUp task (ADR 0003): branch, title and description, then commits.
forge_mr_summary "$IID" > "$DIR/mr.json.tmp" || { rm -f "$DIR/mr.json.tmp"; echo "Could not read MR !$IID's details with glab (see above)." >&2; exit 1; }
mv "$DIR/mr.json.tmp" "$DIR/mr.json"
state_set_target_branch "$TASK" "$TARGET"
[ -z "$CLICKUP_ID" ] || state_set_clickup_id "$TASK" "$CLICKUP_ID"

# ---------- the review worktree and its dependencies (scratch-lib.sh) ----------
mkdir -p "$DIR/logs"
LOG="$DIR/logs/install.log"
code=0; DEPS="$(scratch_open "$WT" "$HEAD_SHA" "$LOG" "$DIR/installed-lock")" || code=$?
case "$code" in
  0) ;;
  2) echo "Could not check MR !$IID's head out into the review worktree. See ${LOG#"$REPO_ROOT"/}." >&2 ;;
  *) echo "The MR changes a lockfile, and INSTALL_CMD failed in the review worktree. See ${LOG#"$REPO_ROOT"/}." >&2 ;;
esac
if [ "$code" -ne 0 ]; then
  tail -n "$FAIL_TAIL_LINES" "$LOG" | sed 's/^/      /' >&2
  exit 1
fi

DRAFT=""; [ "$(jq -r '.draft' "$DIR/mr.json")" = true ] && DRAFT=" (draft)"
echo "MR !$IID$DRAFT at ${HEAD_SHA:0:12}. Review worktree: $WT. Work folder: ${DIR#"$REPO_ROOT"/}"
echo "Dependencies: $DEPS"
