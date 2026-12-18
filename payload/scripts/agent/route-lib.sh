#!/usr/bin/env bash
# The route module (#226): the one reading of ADR 0010's route grammar, the
# arguments after the task id in /start-task and on requirements.md's Route:
# line. next-stage.sh asks it whether a Route: line is a route; start-task.sh
# applies what it returns. Source config.sh first (BRANCH_PREFIX).
#
# route_parse <task> [args...] prints one line, "<kind> [<value>]":
#   none                    only the task id: requirements first, no branch
#   new <branch>            <slug>: <BRANCH_PREFIX>/<task>-<slug>, a new branch
#   branch <branch>         --branch <branch>: adopt that branch as it is
#   mr <iid>                --mr <iid>: adopt your own open MR's branch
#   branch-only <branch>    --branch-only [<slug> | <name/with/slash>]: a
#                           starting branch only; a name with a / is used as
#                           given, a slug makes <BRANCH_PREFIX>/<task>-<slug>,
#                           nothing makes <BRANCH_PREFIX>/<task>
# Or it refuses: the reason on stderr, nothing on stdout, status 1.
#
# One grammar for both entry points: a slug is lowercase letters, digits and -;
# a branch name is letters, digits, . _ - and /, not starting with - or /; an
# iid is digits. Every branch it names must also pass git check-ref-format
# (.., .lock, a trailing /). The orchestrator runs the Route: line as a
# command, so nothing else gets through. An MR's source branch comes from the
# forge, not from here, so --mr adopts a branch of any name.

ROUTE_USAGE="usage: start-task.sh <clickup-task-id> [<short-slug> | --branch <branch> | --mr <iid> | --branch-only [<slug> | <name/with/slash>]]"

_route_slug() { [[ $1 =~ ^[a-z0-9][a-z0-9-]*$ ]]; }
_route_name() { [[ $1 =~ ^[A-Za-z0-9._][A-Za-z0-9._/-]*$ ]]; }
# _route_ref <branch>: git's own check, the backstop.
_route_ref() {
  git check-ref-format --branch "$1" > /dev/null 2>&1 && return 0
  echo "$1 isn't a valid branch name." >&2; return 1
}

route_parse() {
  local task="$1"; shift
  local mode="${1:-}" name branch
  case "$mode" in
    "")
      echo none ;;
    --branch)
      [ $# -eq 2 ] || { echo "$ROUTE_USAGE" >&2; return 1; }
      name="$2"
      if ! _route_name "$name"; then
        echo "--branch takes a branch name of letters, digits, . _ - and / (not starting with - or /). Got: $name" >&2
        echo "Rename the branch (git branch -m <new-name>) and adopt the new name, or, if it has an MR, use --mr <iid>." >&2
        return 1
      fi
      _route_ref "$name" || return 1
      echo "branch $name" ;;
    --mr)
      [ $# -eq 2 ] || { echo "$ROUTE_USAGE" >&2; return 1; }
      case "$2" in ''|*[!0-9]*) echo "The MR iid must be a number, the 142 in !142. Got: $2" >&2; return 1 ;; esac
      echo "mr $2" ;;
    --branch-only)
      [ $# -le 2 ] || { echo "$ROUTE_USAGE" >&2; return 1; }
      name="${2:-}"
      if [ -z "$name" ]; then branch="$BRANCH_PREFIX/$task"
      elif [[ $name == */* ]] && _route_name "$name"; then branch="$name"
      elif _route_slug "$name"; then branch="$BRANCH_PREFIX/$task-$name"
      else
        echo "--branch-only takes a slug (lowercase words joined by -, for $BRANCH_PREFIX/$task-<slug>) or a branch name with a / (release/2.0). Got: $name" >&2
        return 1
      fi
      _route_ref "$branch" || return 1
      echo "branch-only $branch" ;;
    -*)
      echo "$ROUTE_USAGE" >&2; return 1 ;;
    *)
      [ $# -eq 1 ] || { echo "$ROUTE_USAGE" >&2; return 1; }
      if ! _route_slug "$mode"; then
        echo "A slug is lowercase letters, digits and - (export-csv), for the branch $BRANCH_PREFIX/$task-<slug>. Got: $mode" >&2
        return 1
      fi
      branch="$BRANCH_PREFIX/$task-$mode"
      _route_ref "$branch" || return 1
      echo "new $branch" ;;
  esac
}
