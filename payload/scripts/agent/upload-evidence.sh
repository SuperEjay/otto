#!/usr/bin/env bash
# Usage: upload-evidence.sh <task-id> [--check]
#   --check  only verify the approval is present and still valid (exit 0/1)
#
# Posts the task's one ClickUp comment (#213): .work/<id>/clickup-comment.md,
# the plain-language comment the shipper wrote and the user reviewed at the
# pre-ship stop. First it uploads the approved screenshots (images only: text
# evidence stays in the MR), then it fills in their links and the MR's, and
# posts the comment once.
#
#   ([screenshot](evidence/<file>))  an approved screenshot: its ClickUp url.
#                                    Any other file (left out, or text
#                                    evidence): the link is dropped, the
#                                    scenario stays.
#   <mr-link>                        the branch's open MR, from GitLab.
#
# evidence/UPLOADED records the approval it's for, each uploaded file's url
# ("<file>\t<url>", from clickup.sh attach --record) and "# posted" once the
# comment is up. A re-run reuses the urls and uploads nothing twice; once
# posted, it does nothing. If an upload fails, or ClickUp returned no url for
# a screenshot, no comment is posted.
#
# Refuses if there's no approval, if any approved file or the manifest changed
# after it, or if HEAD has moved past the commit the evidence was approved at;
# if there's no clickup-comment.md or no open MR. The comment is checked by
# the leak gate (leak-lib.sh) before anything is sent. A task with no branch
# yet (ADR 0010) is refused.
set -euo pipefail
source "$(dirname "$0")/config.sh"
source "$(dirname "$0")/evidence-lib.sh"
source "$(dirname "$0")/forge-lib.sh"
source "$(dirname "$0")/leak-lib.sh"

TASK="${1:?usage: upload-evidence.sh <task-id> [--check]}"
MODE="${2:-}"
BRANCH="$(state_branch "$TASK")" || exit 1   # no branch yet: no ClickUp write (ADR 0010)
DIR="$(task_dir "$TASK")"
EV="$DIR/evidence"
APPROVED="$EV/APPROVED"
UPLOADED="$EV/UPLOADED"
COMMENT="$DIR/clickup-comment.md"

approved_files="$(approval_verify "$TASK")" || exit 1
if [ "$MODE" = "--check" ]; then
  echo "Evidence approval is valid: $(grep -c . <<<"$approved_files" || true) file(s). $(approval_summary "$TASK")"
  exit 0
fi

# Before #213, UPLOADED was a copy of APPROVED: that set is already posted.
if [ -f "$UPLOADED" ] && cmp -s "$UPLOADED" "$APPROVED"; then
  echo "This approved set was already uploaded. Nothing to do."; exit 0
fi
stamp="# approval $(sha256 "$APPROVED")"
if [ -f "$UPLOADED" ] && [ "$(head -n1 "$UPLOADED")" != "$stamp" ]; then rm -f "$UPLOADED"; fi
if [ -f "$UPLOADED" ] && grep -q '^# posted ' "$UPLOADED"; then
  echo "The ClickUp comment for this approved set is already posted. Nothing to do."; exit 0
fi
[ -s "$COMMENT" ] || { echo "No ${COMMENT#"$REPO_ROOT"/}: the shipper writes it with mr.md, before the pre-ship stop." >&2; exit 1; }

# The approved screenshots: images only, by extension (#213).
shots=()
while IFS= read -r f; do
  lower="$(tr '[:upper:]' '[:lower:]' <<<"$f")"
  case "$lower" in *.png|*.jpg|*.jpeg|*.gif|*.webp) shots+=("$f") ;; esac
done <<<"$approved_files"

# fill_comment <url-map> <mr-url>: the comment with each evidence/<file> link
# set to its url from the map ("<file>\t<url>" lines), or dropped with its
# parentheses when the file has none, and <mr-link> set to <mr-url>. Text is
# passed through ENVIRON, never awk -v, and built with substr, never sub(), so
# a url's & or \ stays as it is.
fill_comment() {
  MR_URL="$2" awk -F'\t' '
    FILENAME == ARGV[1] { if ($0 !~ /^#/ && $2 != "") url[$1] = $2; next }
    {
      s = $0; out = ""
      while (match(s, /\[[^]]*\]\(evidence\/[^)]+\)/)) {
        pre = substr(s, 1, RSTART - 1); link = substr(s, RSTART, RLENGTH); s = substr(s, RSTART + RLENGTH)
        f = substr(link, index(link, "](evidence/") + 11); f = substr(f, 1, length(f) - 1)
        if (f in url) out = out pre substr(link, 1, index(link, "](") + 1) url[f] ")"
        else {
          if (substr(pre, length(pre)) == "(" && substr(s, 1, 1) == ")") { pre = substr(pre, 1, length(pre) - 1); s = substr(s, 2) }
          sub(/[ \t]+$/, "", pre); out = out pre
        }
      }
      s = out s; out = ""
      while ((i = index(s, "<mr-link>")) > 0) { out = out substr(s, 1, i - 1) ENVIRON["MR_URL"]; s = substr(s, i + 9) }
      print out s
    }' "$1" "$COMMENT"
}

# Check the words before anything is sent (the links aren't known yet).
pre="$EV/.clickup-comment-check.md"
fill_comment /dev/null "<mr-link>" > "$pre"
leak_check_post "$TASK" "the ClickUp comment" "$pre" || exit 1

mr="$(forge_mr_for_branch "$BRANCH")" || { echo "Can't ask GitLab for $BRANCH's open MR (see above). No comment posted." >&2; exit 1; }
[ -n "$mr" ] || { echo "No open MR for $BRANCH: run create-mr.sh first. No comment posted." >&2; exit 1; }

# Upload what has no url yet, then make sure every screenshot has one.
[ -f "$UPLOADED" ] || echo "$stamp" > "$UPLOADED"
url_of() { F="$1" awk -F'\t' '$1 == ENVIRON["F"] && $2 != "" { u = $2 } END { print u }' "$UPLOADED"; }
todo=()
for f in ${shots[@]+"${shots[@]}"}; do [ -n "$(url_of "$f")" ] || todo+=("$EV/$f"); done
if [ "${#todo[@]}" -gt 0 ]; then
  "$(dirname "$0")/clickup.sh" attach "$TASK" --record "$UPLOADED" "${todo[@]}" ||
    { echo "An upload failed, so no comment was posted. Run upload-evidence.sh $TASK again: it keeps what's already up." >&2; exit 1; }
fi
for f in ${shots[@]+"${shots[@]}"}; do
  [ -n "$(url_of "$f")" ] ||
    { echo "ClickUp returned no URL for $f, so its link would be broken. No comment posted; run upload-evidence.sh $TASK again." >&2; exit 1; }
done

msg="$EV/.clickup-comment-posted.md"
fill_comment "$UPLOADED" "${mr#* }" > "$msg"
"$(dirname "$0")/clickup.sh" comment "$TASK" "$msg"
echo "# posted $(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$UPLOADED"
echo "Uploaded ${#shots[@]} screenshot(s) and posted the ClickUp comment on $TASK."
