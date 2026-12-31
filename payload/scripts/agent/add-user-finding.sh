#!/usr/bin/env bash
# Usage: add-user-finding.sh <task-id> <<'REPLY'
#        <the user's reply, word for word>
#        REPLY
#    or: add-user-finding.sh <task-id> "<request>"
#
# The request is read from stdin when it isn't given as an argument: a quoted
# heredoc keeps the user's words as typed, quotes and $ included.
# The orchestrator (the pipeline agent) runs this when the user's reply at the
# pre-ship stop asks for a change to the code (#211). It adds the reply to
# .work/<task-id>/code-review.md as a new finding from the user: Decision fix,
# Route quick, Status open (findings-lib.sh, finding_add_user). next-stage.sh
# then sends it to the implementer, and the run comes back through verify,
# review and evidence to the pre-ship stop, with a fresh changes.md.
#
# It refuses unless the pre-ship stop is the one waiting, and in an MR review,
# where findings are posted, never fixed.
set -euo pipefail
source "$(dirname "$0")/config.sh"
source "$(dirname "$0")/findings-lib.sh"
source "$(dirname "$0")/run-record-lib.sh"

usage='usage: add-user-finding.sh <task-id> ["<request>"], or the request on stdin'
TASK="${1:?$usage}"
if [ $# -ge 2 ]; then REQUEST="$2"; elif [ ! -t 0 ]; then REQUEST="$(cat)"; else REQUEST=""; fi
if [ -z "${REQUEST//[[:space:]]/}" ]; then echo "The request is empty. $usage" >&2; exit 1; fi
if state_is_review "$TASK"; then
  echo "$TASK is an MR review: its findings are posted for the author, never fixed here." >&2; exit 1
fi
DIR="$(task_dir "$TASK")"
REL="${DIR#"$REPO_ROOT"/}"
waiting="$(run_waiting "$TASK")" || waiting=""
if [ "${waiting%% *}" != pre-ship ]; then
  echo "The pre-ship stop isn't the one waiting for $TASK, so there's nothing to add a code change to. Run scripts/agent/next-stage.sh $TASK and show the user its line." >&2
  exit 1
fi
if [ ! -f "$DIR/code-review.md" ]; then
  echo "No $REL/code-review.md to add the request to. Run scripts/agent/next-stage.sh $TASK again." >&2; exit 1
fi
id="$(finding_add_user "$DIR/code-review.md" "$REQUEST")" || { echo "Couldn't add the request to $REL/code-review.md." >&2; exit 1; }
echo "Added $id to $REL/code-review.md: Decision fix, Route quick, Status open. Run scripts/agent/next-stage.sh $TASK."
