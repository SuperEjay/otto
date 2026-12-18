#!/usr/bin/env bash
# Usage: approve-evidence.sh <task-id> [--without AC-2,AC-4]
#
# In an auto run you approve the evidence by replying "approve" (or "approve
# without AC-2, AC-4") at the pre-ship stop (ADR 0011). This script is for runs
# where you pick the agents by hand. YOU run it, in your own terminal:
# 1. Open .work/<task-id>/evidence/evidence.md (Markdown preview shows the screenshots).
# 2. Run this script, with --without and the ids of any items to leave out
#    (commas or spaces, any case). Those aren't uploaded.
# 3. Type "approve".
#
# It records a SHA-256 fingerprint of every approved file in evidence/APPROVED.
# upload-evidence.sh and the shipper refuse to go on if any approved file, or
# the manifest, changes afterwards, or if new commits land after approval
# (the screenshots must show the code that ships). Agents are never allowed to
# run this script.
set -euo pipefail
source "$(dirname "$0")/config.sh"
source "$(dirname "$0")/evidence-lib.sh"

USAGE="usage: approve-evidence.sh <task-id> [--without AC-2,AC-4]"
TASK="${1:?$USAGE}"; shift
WITHOUT=""
if [ $# -gt 0 ]; then
  [ "$1" = --without ] && shift && WITHOUT="$*"
  [ -n "${WITHOUT//[[:space:],]/}" ] || { echo "$USAGE" >&2; exit 1; }
fi
EV="$(task_dir "$TASK")/evidence"
MAN="$EV/evidence.md"
[ -f "$MAN" ] || { echo "No evidence manifest at ${MAN#"$REPO_ROOT"/}." >&2; exit 1; }
if [ ! -t 0 ]; then
  echo "This step needs a person: run it yourself in a terminal." >&2
  exit 1
fi

selected="$(approval_select "$TASK" "$WITHOUT")" || exit 1
approved=(); skipped=()
while IFS=$'\t' read -r id file caption; do
  if grep -qxF -- "$file" <<<"$selected"; then approved+=("$file"); else skipped+=("$file"); fi
done < <(manifest_items "$MAN")

echo "Task $TASK evidence"
echo "  Approved (${#approved[@]}):"
for f in ${approved[@]+"${approved[@]}"}; do echo "    ✓ $f"; done
echo "  Left out (${#skipped[@]}), won't be uploaded:"
for f in ${skipped[@]+"${skipped[@]}"}; do echo "    ✗ $f"; done
if [ "${#approved[@]}" -eq 0 ]; then
  echo "  Nothing to approve. Approving means: ship with no evidence uploaded."
fi
echo

read -r -p "Type 'approve' to approve exactly this set: " answer </dev/tty
[ "$answer" = "approve" ] || { echo "Not approved. Nothing recorded."; exit 1; }

approval_write "$TASK" ${approved[@]+"${approved[@]}"}
echo "Recorded approval of ${#approved[@]} file(s). The shipper can go ahead."
