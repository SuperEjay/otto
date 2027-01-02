#!/usr/bin/env bash
# The run record (#241, GLOSSARY "Run record"): what the router remembers about
# an auto run between calls. The pending stop, the approvals, the fix rounds,
# the accepted plan and the last run are in .work/<task-id>/status.md; its
# history is the run log, .work/<task-id>/run.log. Only this file reads or
# writes either. Source it after config.sh; don't run it.
#
# Only the router (next-stage.sh) changes the record. Another script may ask
# it which stop is waiting (run_waiting), nothing more.
#
# run_load reads the record into memory, the functions below work on that, and
# only the two run_save_* functions write. So next-stage.sh --peek, which never
# calls one, writes nothing. A function that changes memory returns only a
# status: call it in the current shell, as $(...) would lose the change.
#
# The record knows no stop ids and no stage files. A fingerprint is plain text,
# compared and never worked out here, and what each stop means, says and does
# to the fix rounds is the router's to decide.
#
#   run_waiting <task>            the stop waiting for the user, "<stop> <fp>";
#                                 nothing and status 1 when there's none. It
#                                 reads the file, so it needs no run_load. An
#                                 approved stop no longer waits (#240), until
#                                 the router shows it again.
#   run_load <task>               read the record; no file yet is an empty one
#   run_approved <stop> <fp>      status 0 when the user approved this stop at
#                                 this fingerprint; never for an empty one
#   run_use_approval <stop> <fp>  the same, and the approval is used up
#   run_plan_accepted             the accepted plan's fingerprints, or nothing
#   run_accept_plan <fps>         the plan is accepted at these
#   run_count_fix <key>           count a fix round. The key says what is being
#                                 fixed: asked again for the key counted last,
#                                 it counts nothing. Status 1, nothing counted,
#                                 when MAX_AUTO_FIX_ROUNDS are used up.
#   run_reset_fixes               the count starts over; the last key stays
#   run_repeats <line> <fp>       status 0 when this is the run remembered last,
#                                 with the same inputs. Remembers it either way.
#   run_save_decision <stage> <verb> <what> <fp> <line> <head>
#                                 write the decision printed: its verb (run,
#                                 stop, end, route), the agent or stop id (or
#                                 empty), a stop's fingerprint, the line itself
#                                 and the short HEAD for the run log
#   run_save_approval <stage> <stop> <fp> <head>
#                                 write that the user approved this stop, so
#                                 none is waiting; the last decision stays
#
# status.md is "Key: value" lines, read as data, never sourced; the last line
# for a key wins. A run log line is "<UTC time> <verb or approve> <agent or stop
# id, - for none> round=<n>/<max> head=<short HEAD>", only ever appended. Both
# formats stay as they are, so a task in progress carries on after an update
# (ADR 0002).

_run_status() { echo "$(task_dir "$1")/status.md"; }

run_waiting() {
  local file line pending=""
  file="$(_run_status "$1")"
  [ -f "$file" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in "Pending stop: "*) pending="${line#"Pending stop: "}" ;; esac
  done < "$file"
  [ -n "$pending" ] || return 1
  printf '%s\n' "$pending"
}

run_load() {
  local file line round=""
  _RUN_TASK="$1"; _RUN_DECISION=""; _RUN_LAST=""; _RUN_LAST_FP=""; _RUN_KEY=""; _RUN_PLAN=""
  _RUN_APPROVALS=""   # "<stop>: <fp>" lines: bash 3.2 (macOS) has no associative arrays
  file="$(_run_status "$1")"
  if [ -f "$file" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      case "$line" in
        "Last decision: "*)   _RUN_DECISION="${line#"Last decision: "}" ;;
        "Last run: "*)        _RUN_LAST="${line#"Last run: "}" ;;
        "Last run inputs: "*) _RUN_LAST_FP="${line#"Last run inputs: "}" ;;
        "Fix round: "*)       round="${line#"Fix round: "}" ;;
        "Fix key: "*)         _RUN_KEY="${line#"Fix key: "}" ;;
        "Plan accepted: "*)   _RUN_PLAN="${line#"Plan accepted: "}" ;;
        "Approved "*": "*)    _RUN_APPROVALS="${_RUN_APPROVALS:+$_RUN_APPROVALS$'\n'}${line#"Approved "}" ;;
      esac
    done < "$file"
  fi
  _RUN_ROUND="${round%%/*}"; _RUN_ROUND="${_RUN_ROUND:-0}"
}

run_approved() {
  local line fp=""
  [ -n "$2" ] || return 1
  while IFS= read -r line; do
    case "$line" in "$1: "*) fp="${line#"$1: "}" ;; esac
  done <<<"$_RUN_APPROVALS"
  [ "$fp" = "$2" ]
}

_run_drop_approval() { _RUN_APPROVALS="$(grep -v "^$1: " <<<"$_RUN_APPROVALS")" || true; }

run_use_approval() {
  run_approved "$1" "$2" || return 1
  _run_drop_approval "$1"
}

run_plan_accepted() { printf '%s\n' "$_RUN_PLAN"; }
run_accept_plan() { _RUN_PLAN="$1"; }

run_count_fix() {
  [ "$1" != "$_RUN_KEY" ] || return 0
  [ "$_RUN_ROUND" -lt "$MAX_AUTO_FIX_ROUNDS" ] || return 1
  _RUN_ROUND=$((_RUN_ROUND + 1)); _RUN_KEY="$1"
}
run_reset_fixes() { _RUN_ROUND=0; }

run_repeats() {
  local same=1
  [ "$1" = "$_RUN_LAST" ] && [ "$2" = "$_RUN_LAST_FP" ] && same=0
  _RUN_LAST="$1"; _RUN_LAST_FP="$2"
  return "$same"
}

# _run_write <stage> <pending stop, or empty>: status.md from memory.
_run_write() {
  local file; file="$(_run_status "$_RUN_TASK")"
  mkdir -p "$(dirname "$file")"
  {
    echo "# Auto run status: $_RUN_TASK"
    echo "Written by scripts/agent/next-stage.sh. Don't edit it."
    echo
    echo "Stage: $1"
    echo "Last decision: $_RUN_DECISION"
    echo "Last run: $_RUN_LAST"
    echo "Last run inputs: $_RUN_LAST_FP"
    echo "Pending stop: $2"
    echo "Fix round: $_RUN_ROUND/$MAX_AUTO_FIX_ROUNDS"
    echo "Fix key: $_RUN_KEY"
    echo "Plan accepted: $_RUN_PLAN"
    if [ -n "$_RUN_APPROVALS" ]; then sed 's/^/Approved /' <<<"$_RUN_APPROVALS"; fi
  } > "$file.tmp"
  mv "$file.tmp" "$file"
}

# _run_log <verb> <what> <head>: one line in the run log.
_run_log() {
  printf '%s %s %s round=%s/%s head=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "${2:--}" \
    "$_RUN_ROUND" "$MAX_AUTO_FIX_ROUNDS" "$3" >> "$(task_dir "$_RUN_TASK")/run.log"
}

run_save_decision() {
  local pending=""
  [ "$2" = stop ] && pending="$3 $4"
  _RUN_DECISION="$5"
  _run_write "$1" "$pending"
  _run_log "$2" "$3" "$6"
}

run_save_approval() {
  _run_drop_approval "$2"
  _RUN_APPROVALS="${_RUN_APPROVALS:+$_RUN_APPROVALS$'\n'}$2: $3"
  _run_write "$1" ""
  _run_log approve "$2" "$4"
}
