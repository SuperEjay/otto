#!/usr/bin/env bash
# ClickUp REST API helper. Replaces the ClickUp MCP server where MCP is blocked.
#
#   clickup.sh fetch   <task-id>             Pull the task into .work/<task-id>/clickup/
#   clickup.sh comment <task-id> <file>      Post the file's text as a task comment
#   clickup.sh status  <task-id>             Move the task forward to CLICKUP_REVIEW_STATUS
#                                            (the shipper, once the MR is open, #225)
#   clickup.sh attach  <task-id> [--record <file>] <file>...
#                                            Upload files as task attachments.
#                                            --record appends "<name>\t<url>"
#                                            for each upload, with the url
#                                            ClickUp returned (#213)
#   clickup.sh start   <task-id>             Move the task forward to CLICKUP_START_STATUS
#                                            and assign it to you (start-task.sh, #205)
#   clickup.sh done    <task-id>             Move the task forward to CLICKUP_DONE_STATUS
#                                            (cleanup-task.sh, once its MR is merged, #207)
#   clickup.sh id      <task-id-or-url>      Print the task id a ClickUp task URL names
#                                            (start-task.sh, #208, #225). Needs no token.
#
# Every status write goes forward only (move_forward): a task already at or
# past the status, and any done or closed task, is left alone.
#
# For an MR review (<task-id> is mr-<iid>, ADR 0003), fetch reads the ClickUp
# task stored in its task state into .work/mr-<iid>/clickup/, and every write
# is refused: an MR review never writes to ClickUp. A task with no branch yet
# (started with only its id, ADR 0010) may fetch and start, but every other
# write is refused until its route is applied.
# Needs CLICKUP_API_TOKEN (personal token, "pk_...") in the environment, and
# CLICKUP_TEAM_ID (your Workspace ID) for custom task IDs and ClickUp Docs.
# The token is only ever sent in a header. This script never prints it.
# A comment, and every attached text file, is checked by the leak gate
# (leak-lib.sh) before anything is sent (#182).
set -euo pipefail
source "$(dirname "$0")/config.sh"
source "$(dirname "$0")/leak-lib.sh"

# task_id <id-or-url>: the task id the user means (#208, #225). A ClickUp task
# URL in place of the id: anything with :// or clickup.com in it is read as
# one. Accepted: app.clickup.com/t/<id> and app.clickup.com/t/<team-id>/<CUSTOM-ID>,
# with or without http(s)://, any ?query or #fragment ignored. Anything else is
# printed as given. An unknown URL: the accepted forms on stderr, exit 1.
# No token and no ClickUp call: `clickup.sh id` runs before both are needed.
task_id() {
  local in="$1" u rest id=""
  if [[ $in != *://* && $in != *clickup.com* ]]; then printf '%s\n' "$in"; return 0; fi
  u="${in%%#*}"; u="${u%%\?*}"
  case "$u" in https://*) u="${u#https://}" ;; http://*) u="${u#http://}" ;; esac
  rest="${u#app.clickup.com/t/}"
  if [ "$rest" != "$u" ]; then
    rest="${rest%/}"
    if [[ $rest =~ ^[A-Za-z0-9_-]+$ ]]; then id="$rest"
    elif [[ $rest =~ ^[A-Za-z0-9_-]+/([A-Za-z0-9_-]+)$ ]]; then id="${BASH_REMATCH[1]}"; fi
  fi
  if [ -z "$id" ]; then
    echo "Not a ClickUp task URL: $in" >&2
    echo "Give the task id, or its URL in one of these forms (with or without https://):" >&2
    echo "  app.clickup.com/t/<id>" >&2
    echo "  app.clickup.com/t/<team-id>/<CUSTOM-ID>" >&2
    return 1
  fi
  printf '%s\n' "$id"
}
if [ "${1:-}" = id ]; then task_id "${2:?usage: clickup.sh id <task-id-or-url>}"; exit; fi

require curl jq

: "${CLICKUP_API_BASE:=https://api.clickup.com/api}"
: "${CLICKUP_TEAM_ID:=}"
: "${CLICKUP_MAX_SUBTASKS:=20}"
: "${CLICKUP_DOWNLOAD_ATTACHMENTS:=true}"
if [ -z "${CLICKUP_API_TOKEN:-}" ]; then
  echo "CLICKUP_API_TOKEN is not set. See README-agent-pipeline.md, step 6." >&2
  exit 1
fi

CMD="${1:?usage: clickup.sh fetch|comment|status|attach|start|done <task-id> ...}"
TASK="${2:?task id}"
WORK="$TASK"   # the work folder's task id; for an MR review, not the ClickUp id
if state_is_review "$TASK"; then
  if [ "$CMD" != fetch ]; then
    echo "An MR review never writes to ClickUp (ADR 0003): clickup.sh $CMD $TASK refused." >&2; exit 1
  fi
  TASK="$(state_clickup_id "$WORK")"
  if [ -z "$TASK" ]; then
    echo "No ClickUp task for $WORK yet. Run scripts/agent/set-review-spec.sh ${WORK#mr-} <clickup-id> first." >&2; exit 1
  fi
fi
# start (#205) is the one write such a task makes: /start-task moves it on the board.
if [ "$CMD" != fetch ] && [ "$CMD" != start ] && state_branchless "$TASK"; then
  echo "Task $TASK has no branch yet: until its route is applied, it may only fetch and analyse requirements (ADR 0010). clickup.sh $CMD $TASK refused." >&2; exit 1
fi

# api METHOD PATH [JSON_BODY]: prints the response body, fails on HTTP >= 400
api() {
  local method="$1" path="$2" body="${3:-}" out code
  local args=(-sS -X "$method" -H "Authorization: $CLICKUP_API_TOKEN"
              -H "Accept: application/json" -w $'\n%{http_code}')
  if [ -n "$body" ]; then args+=(-H "Content-Type: application/json" --data "$body"); fi
  out="$(curl "${args[@]}" "$CLICKUP_API_BASE$path")"
  code="${out##*$'\n'}"; out="${out%$'\n'*}"
  if [ "$code" -ge 400 ] 2>/dev/null || [ -z "$code" ]; then
    echo "ClickUp API $method $path failed (HTTP ${code:-none}): $(printf '%s' "$out" | head -c 300)" >&2
    return 1
  fi
  printf '%s' "$out"
}

# Custom task IDs (e.g. DEV-123) need custom_task_ids=true&team_id=...
id_query() {
  if [[ "$1" =~ ^[A-Za-z]+-[0-9]+$ ]]; then
    [ -n "$CLICKUP_TEAM_ID" ] || { echo "Custom task ID $1 needs CLICKUP_TEAM_ID." >&2; exit 1; }
    echo "custom_task_ids=true&team_id=$CLICKUP_TEAM_ID"
  fi
}

# Resolve whatever id the user gave to ClickUp's internal task id.
real_id() {
  local q; q="$(id_query "$1")"
  api GET "/v2/task/$1?${q}" | jq -r '.id'
}

fetch() {
  local dir out q task tid
  dir="$(task_dir "$WORK")/clickup"
  mkdir -p "$dir/attachments" "$dir/docs"
  out="$dir/task.md"
  q="$(id_query "$TASK")"

  task="$(api GET "/v2/task/$TASK?include_subtasks=true&include_markdown_description=true${q:+&$q}")"
  printf '%s' "$task" > "$dir/task.json"
  tid="$(jq -r '.id' <<<"$task")"

  # --- header, description, custom fields, checklists
  jq -r '
    def ms2date: if . == null or . == "" then "-" else ((tonumber / 1000) | strftime("%Y-%m-%d")) end;
    def cfval:
      if .value == null or .value == "" then empty
      elif .type == "drop_down" then (.value as $v | ([.type_config.options[]? | select(.orderindex == $v or .id == $v) | .name] | first) // ($v | tostring))
      elif .type == "labels" then ([.value[] as $v | .type_config.options[]? | select(.id == $v) | (.label // .name)] | join(", "))
      elif .type == "date" then (.value | ms2date)
      elif (.value | type) == "array" then (.value | map(if type == "object" then (.username // .name // .title // tostring) else tostring end) | join(", "))
      elif (.value | type) == "object" then (.value | tostring)
      else (.value | tostring) end;
    "# \(.name)",
    "",
    "- URL: \(.url)",
    "- Status: \(.status.status // "-")  ·  Priority: \(.priority.priority // "-")  ·  Due: \(.due_date | ms2date)",
    "- Assignees: \([.assignees[]?.username] | join(", ") | if . == "" then "-" else . end)",
    "- Tags: \([.tags[]?.name] | join(", ") | if . == "" then "-" else . end)",
    "",
    "## Description",
    "",
    ((.markdown_description // .text_content // "") | if . == "" then "_(empty)_" else . end),
    "",
    ( [ .custom_fields[]? | {name, v: cfval} | select(.v != null and .v != "") ] as $cf
      | if ($cf | length) > 0 then ("## Custom fields", "", ($cf[] | "- \(.name): \(.v)"), "") else empty end ),
    ( if ((.checklists // []) | length) > 0 then
        ("## Checklists", "",
         (.checklists[] | "### \(.name)", (.items[]? | "- [\(if .resolved then "x" else " " end)] \(.name)"), ""))
      else empty end )
  ' <<<"$task" > "$out"

  # --- subtasks (with their own descriptions, which often hold requirements)
  local subs n=0
  subs="$(jq -r '.subtasks[]?.id' <<<"$task")"
  if [ -n "$subs" ]; then
    printf '## Subtasks\n\n' >> "$out"
    while read -r sid; do
      n=$((n + 1))
      if [ "$n" -gt "$CLICKUP_MAX_SUBTASKS" ]; then
        echo "- _(more subtasks not fetched; raise CLICKUP_MAX_SUBTASKS)_" >> "$out"; break
      fi
      api GET "/v2/task/$sid?include_markdown_description=true" | jq -r '
        "### [\(.status.status // "-")] \(.name) (\(.id))",
        ((.markdown_description // .text_content // "") | if . == "" then "_(no description)_" else . end),
        ""' >> "$out"
    done <<<"$subs"
  fi

  # --- attachments
  local count
  count="$(jq '(.attachments // []) | length' <<<"$task")"
  if [ "$count" -gt 0 ]; then
    printf '## Attachments\n\n' >> "$out"
    jq -r '.attachments[] | [.id, (.title // "file"), (.url // "")] | @tsv' <<<"$task" |
    while IFS=$'\t' read -r aid title url; do
      local safe file
      safe="$(printf '%s' "$title" | tr -c 'A-Za-z0-9._-' '_' | cut -c1-80)"
      file="$dir/attachments/${aid}-${safe}"
      if [ "$CLICKUP_DOWNLOAD_ATTACHMENTS" = "true" ] && [ -n "$url" ] && curl -sSfL -o "$file" "$url"; then
        local note="" lower
        lower="$(printf '%s' "$file" | tr '[:upper:]' '[:lower:]')"   # bash 3.2 (macOS) safe
        case "$lower" in
          *.pdf)  command -v pdftotext >/dev/null && pdftotext -layout "$file" "$file.txt" 2>/dev/null && note=" (text: ${file#"$dir"/}.txt)" ;;
          *.docx) command -v pandoc >/dev/null && pandoc -t gfm "$file" -o "$file.md" 2>/dev/null && note=" (text: ${file#"$dir"/}.md)" ;;
        esac
        echo "- $title → \`${file#"$dir"/}\`$note" >> "$out"
      else
        echo "- $title → $url (not downloaded)" >> "$out"
      fi
    done
    echo >> "$out"
  fi

  # --- comments, oldest first, with threaded replies (the API pages 25 at a time, newest first)
  local all='[]' page start="" start_id=""
  while :; do
    page="$(api GET "/v2/task/$tid/comment${start:+?start=$start&start_id=$start_id}")"
    all="$(jq -s '.[0] + (.[1].comments // [])' <(printf '%s' "$all") <(printf '%s' "$page"))"
    [ "$(jq '(.comments // []) | length' <<<"$page")" -ge 25 ] || break
    start="$(jq -r '.comments[-1].date' <<<"$page")"
    start_id="$(jq -r '.comments[-1].id' <<<"$page")"
  done
  printf '%s' "$all" > "$dir/comments.json"

  if [ "$(jq 'length' <<<"$all")" -gt 0 ]; then
    printf '## Comments (oldest first)\n\n' >> "$out"
    jq -r 'reverse[] | [.id, (.reply_count // 0 | tostring)] | @tsv' <<<"$all" |
    while IFS=$'\t' read -r cid replies; do
      jq -r --arg id "$cid" '.[] | select(.id == $id)
        | "**\(.user.username // "?")** (\((.date | tonumber / 1000) | strftime("%Y-%m-%d"))): \(.comment_text // "" | gsub("\\s+$"; ""))"' <<<"$all" >> "$out"
      if [ "$replies" != "0" ]; then
        api GET "/v2/comment/$cid/reply" | jq -r '(.comments // []) | reverse[]
          | "  ↳ **\(.user.username // "?")**: \(.comment_text // "" | gsub("\\s+$"; "") | gsub("\n"; "\n    "))"' >> "$out"
      fi
      echo >> "$out"
    done
  fi

  # --- linked ClickUp Docs (URLs like app.clickup.com/<ws>/v/dc/<doc-id>/...)
  local docs
  docs="$( { jq -r '.markdown_description // .text_content // ""' <<<"$task"; jq -r '.[].comment_text // ""' <<<"$all"; } \
           | grep -oE '/v/dc/[A-Za-z0-9_-]+' | sed 's#/v/dc/##' | sort -u || true)"
  if [ -n "$docs" ]; then
    printf '## Linked ClickUp Docs\n\n' >> "$out"
    if [ -z "$CLICKUP_TEAM_ID" ]; then
      echo "- _(found linked Docs but CLICKUP_TEAM_ID is not set, so they weren't fetched)_" >> "$out"
    else
      while read -r did; do
        if api GET "/v3/workspaces/$CLICKUP_TEAM_ID/docs/$did/pages?max_page_depth=-1&content_format=text%2Fmd" \
           | jq -r '
               def walk_pages(d): .[] | ("#" * (d + 1) + " " + (.name // "Untitled")), "", (.content // ""), "", ((.pages // []) | walk_pages(d + 1));
               (if type == "array" then . else (.pages // []) end) | walk_pages(0)' > "$dir/docs/$did.md"; then
          echo "- Doc $did → \`docs/$did.md\`" >> "$out"
        else
          echo "- Doc $did → could not fetch (no access?)" >> "$out"
        fi
      done <<<"$docs"
    fi
  fi

  echo "Fetched $TASK → ${out#"$REPO_ROOT"/} ($(wc -l < "$out" | tr -d ' ') lines)"
}

comment() {
  local file="${3:?message file}" tid body
  [ -s "$file" ] || { echo "Message file is empty or missing: $file" >&2; exit 1; }
  leak_check_post "$WORK" "the comment" "$file" || exit 1
  tid="$(real_id "$TASK")"
  body="$(jq -n --rawfile t "$file" '{comment_text: $t, notify_all: false}')"
  api POST "/v2/task/$tid/comment" "$body" >/dev/null
  echo "Commented on $TASK"
}

# status: move the task forward to CLICKUP_REVIEW_STATUS once its MR is open
# (the shipper, on every ship). Forward only, like start and done (#225): a
# re-ship never moves a task back from QA, nor reopens a done or closed one.
# It takes no status of its own: every status write comes from a setting.
status() {
  local want="${CLICKUP_REVIEW_STATUS:-}" q task
  [ $# -le 2 ] || { echo "usage: clickup.sh status <task-id>  (moves it forward to CLICKUP_REVIEW_STATUS; it takes no status of its own)" >&2; exit 2; }
  [ -n "$want" ] || { echo "CLICKUP_REVIEW_STATUS isn't set: ClickUp task $TASK is left as it is."; return 0; }
  q="$(id_query "$TASK")"
  task="$(api GET "/v2/task/$TASK${q:+?$q}")" || return 1
  move_forward "$task" "$want" CLICKUP_REVIEW_STATUS
}

attach() {
  shift 2
  local record=""
  if [ "${1:-}" = --record ]; then record="${2:?--record needs a file}"; shift 2; fi
  [ $# -gt 0 ] || { echo "usage: clickup.sh attach <task-id> [--record <file>] <file>..." >&2; exit 2; }
  local tid f out code url n=0
  # Every file first, so one refusal sends nothing. Text files only: grep -I
  # skips binary ones such as screenshots.
  for f in "$@"; do
    [ -f "$f" ] || { echo "Not a file: $f" >&2; exit 1; }
    if [ ! -s "$f" ] || grep -qI . "$f"; then
      leak_check_post "$WORK" "$(basename "$f")" "$f" || exit 1
    fi
  done
  tid="$(real_id "$TASK")"
  for f in "$@"; do
    out="$(curl -sS -X POST -H "Authorization: $CLICKUP_API_TOKEN" -H "Accept: application/json" \
             -F "attachment=@$f" -w $'\n%{http_code}' "$CLICKUP_API_BASE/v2/task/$tid/attachment")"
    code="${out##*$'\n'}"
    if [ -z "$code" ] || [ "$code" -ge 400 ] 2>/dev/null; then
      echo "Upload failed for $(basename "$f") (HTTP ${code:-none}): $(printf '%s' "${out%$'\n'*}" | head -c 300)" >&2
      exit 1
    fi
    # The url ClickUp returned, recorded as soon as the file is up, so a later
    # run can link it without uploading it again (#213).
    url="$(jq -r '.url // empty' <<<"${out%$'\n'*}" 2>/dev/null || true)"
    if [ -n "$record" ] && [ -n "$url" ]; then printf '%s\t%s\n' "$(basename "$f")" "$url" >> "$record"; fi
    n=$((n + 1)); echo "  uploaded $(basename "$f")"
  done
  echo "Attached $n file(s) to $TASK"
}

# move_forward <task-json> <status> <setting>: move the task forward to
# <status>, the value of <setting> (#205, #207). Forward only: the list's
# status order (GET /v2/list) decides, so a task already at or past <status>,
# and any done or closed task, is left alone (never reopened). Returns 1, with
# the reason on stderr, when the list can't be read, has no such status, or
# the write fails.
move_forward() {
  local task="$1" want="$2" setting="$3" tid cur ctype lid list names wpos cpos wname
  tid="$(jq -r '.id' <<<"$task")"
  cur="$(jq -r '.status.status // ""' <<<"$task")"; ctype="$(jq -r '.status.type // ""' <<<"$task")"
  lid="$(jq -r '.list.id // ""' <<<"$task")"
  case "$ctype" in
    done|closed) echo "ClickUp task $TASK is \"$cur\" ($ctype): left alone."; return 0 ;;
  esac
  list="$(api GET "/v2/list/$lid")" || return 1
  names="$(jq -r '[.statuses[]?.status] | join(", ")' <<<"$list")"
  wpos="$(WANT="$want" jq -r '[.statuses[]? | select((.status | ascii_downcase) == (env.WANT | ascii_downcase))][0] | .orderindex // empty' <<<"$list")"
  wname="$(WANT="$want" jq -r '[.statuses[]? | select((.status | ascii_downcase) == (env.WANT | ascii_downcase))][0] | .status // empty' <<<"$list")"
  cpos="$(CUR="$cur" jq -r '[.statuses[]? | select((.status | ascii_downcase) == (env.CUR | ascii_downcase))][0] | .orderindex // empty' <<<"$list")"
  if [ -z "$wpos" ]; then
    echo "Warning: this task's ClickUp list has no status \"$want\" ($setting). Its statuses: $names." >&2
    return 1
  elif [ -z "$cpos" ] || [ "$cpos" -ge "$wpos" ]; then
    echo "ClickUp task $TASK is already at \"$cur\", left alone."
  elif api PUT "/v2/task/$tid" "$(jq -cn --arg s "$wname" '{status: $s}')" > /dev/null; then
    echo "Moved ClickUp task $TASK to \"$wname\"."
  else return 1; fi
}

# start: move the task forward to CLICKUP_START_STATUS, and assign it to the
# user who owns the token (#205). Assigning only ever adds you. The status
# move and the assignment are tried on their own; exit 1 if either failed,
# with the reason on stderr (start-task.sh only warns).
start() {
  local want="${CLICKUP_START_STATUS:-}" q task tid me failed=0
  [ -n "$want" ] || { echo "CLICKUP_START_STATUS isn't set: ClickUp task $TASK is left as it is."; return 0; }
  q="$(id_query "$TASK")"
  task="$(api GET "/v2/task/$TASK${q:+?$q}")" || return 1
  tid="$(jq -r '.id' <<<"$task")"
  move_forward "$task" "$want" CLICKUP_START_STATUS || failed=1

  if ! me="$(api GET "/v2/user" | jq -r '.user.id // empty')" || [ -z "$me" ]; then failed=1
  elif [ "$(jq --argjson me "$me" '[.assignees[]?.id] | index($me)' <<<"$task")" != null ]; then :
  elif api PUT "/v2/task/$tid" "$(jq -cn --argjson me "$me" '{assignees: {add: [$me]}}')" > /dev/null; then
    echo "Assigned ClickUp task $TASK to you."
  else failed=1; fi
  return "$failed"
}

# done: move the task forward to CLICKUP_DONE_STATUS once its MR is merged
# (#207). cleanup-task.sh runs it, and only warns when it fails.
done_status() {
  local want="${CLICKUP_DONE_STATUS:-}" q task
  [ -n "$want" ] || { echo "CLICKUP_DONE_STATUS isn't set: ClickUp task $TASK is left as it is."; return 0; }
  q="$(id_query "$TASK")"
  task="$(api GET "/v2/task/$TASK${q:+?$q}")" || return 1
  move_forward "$task" "$want" CLICKUP_DONE_STATUS
}

case "$CMD" in
  start)   start ;;
  done)    done_status ;;
  fetch)   fetch ;;
  comment) comment "$@" ;;
  status)  status "$@" ;;
  attach)  attach "$@" ;;
  *) echo "Unknown command: $CMD" >&2; exit 2 ;;
esac
