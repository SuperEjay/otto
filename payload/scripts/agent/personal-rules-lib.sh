#!/usr/bin/env bash
# Personal rules (ADR 0009): one master file per person, copied into each
# project. Source this file; don't run it.
#
# The master is the file OTTO_PERSONAL_RULES names (in .agent.env, or exported
# in your shell), or ~/.config/otto/AGENTS.md when that's unset. The copy is
# .github/instructions/personal.instructions.md, with applyTo front matter so
# it reaches every chat, and it's always git-excluded in .git/info/exclude,
# never .gitignore: it belongs to one person. install.sh (install and
# --update), start-task.sh and start-review.sh overwrite it every time, so a
# hand edit to the copy is lost: edit the master.
#
#   personal_rules_master [repo-root]   the master's path; status 0 when it's
#                                       configured (set, or the fallback exists),
#                                       1 when there's none
#   personal_rules_sync [repo-root]     write the copy and the exclude line.
#                                       Prints "copied from <master>" on stdout;
#                                       a set but missing master is a warning on
#                                       stderr, and any existing copy stays.
#                                       Never fails the caller.
#   personal_rules_remove [repo-root]   delete the copy and its exclude line
#                                       (uninstall). The master is never touched.

PERSONAL_RULES_COPY=".github/instructions/personal.instructions.md"

# _personal_rules_setting <repo-root>: OTTO_PERSONAL_RULES, .agent.env first
# (as config.sh reads it), then the environment. ~/ is expanded.
_personal_rules_setting() {
  local v=""
  if [ -f "$1/.agent.env" ] && grep -qE '^[[:space:]]*(export[[:space:]]+)?OTTO_PERSONAL_RULES=' "$1/.agent.env"; then
    v="$(cd "$1" && bash -c 'set +u; source ./.agent.env >/dev/null 2>&1; printf "%s" "${OTTO_PERSONAL_RULES:-}"' 2>/dev/null)"
  fi
  [ -n "$v" ] || v="${OTTO_PERSONAL_RULES:-}"
  case "$v" in "~/"*) v="$HOME/${v#"~/"}" ;; esac
  printf '%s' "$v"
}

personal_rules_master() {
  local root="${1:-$(git rev-parse --show-toplevel)}" v
  v="$(_personal_rules_setting "$root")"
  if [ -n "$v" ]; then printf '%s\n' "$v"; return 0; fi
  v="${HOME:-}/.config/otto/AGENTS.md"
  [ -n "${HOME:-}" ] && [ -f "$v" ] && { printf '%s\n' "$v"; return 0; }
  return 1
}

# _personal_rules_exclude <repo-root>: .git/info/exclude (shared by worktrees).
_personal_rules_exclude() {
  local p; p="$(cd "$1" && git rev-parse --git-path info/exclude)"
  case "$p" in /*) printf '%s\n' "$p" ;; *) printf '%s\n' "$1/$p" ;; esac
}

personal_rules_sync() {
  local root="${1:-$(git rev-parse --show-toplevel)}" master copy exclude
  master="$(personal_rules_master "$root")" || return 0   # none configured: quietly nothing
  if [ ! -f "$master" ] || [ ! -r "$master" ]; then
    if [ -f "$root/$PERSONAL_RULES_COPY" ]; then
      echo "personal rules: no file at $master (OTTO_PERSONAL_RULES): kept the existing copy, $PERSONAL_RULES_COPY" >&2
    else
      echo "personal rules: no file at $master (OTTO_PERSONAL_RULES): no copy written" >&2
    fi
    return 0
  fi
  copy="$root/$PERSONAL_RULES_COPY"
  mkdir -p "$(dirname "$copy")"
  { printf -- '---\napplyTo: "**"\n---\n\n'
    printf 'Copied from %s by Otto; edit the master, this file is overwritten.\n\n' "$master"
    cat "$master"
  } > "$copy.tmp" && mv "$copy.tmp" "$copy" || { rm -f "$copy.tmp"; echo "personal rules: couldn't write $PERSONAL_RULES_COPY" >&2; return 0; }
  exclude="$(_personal_rules_exclude "$root")"
  if ! grep -qxF "/$PERSONAL_RULES_COPY" "$exclude" 2>/dev/null; then
    mkdir -p "$(dirname "$exclude")"
    [ -s "$exclude" ] && [ -n "$(tail -c1 "$exclude")" ] && echo >> "$exclude"
    echo "/$PERSONAL_RULES_COPY" >> "$exclude"
  fi
  echo "copied from $master"
}

personal_rules_remove() {
  local root="${1:-$(git rev-parse --show-toplevel)}" exclude
  rm -f "$root/$PERSONAL_RULES_COPY"
  exclude="$(_personal_rules_exclude "$root")"
  if [ -f "$exclude" ] && grep -qxF "/$PERSONAL_RULES_COPY" "$exclude"; then
    grep -vxF "/$PERSONAL_RULES_COPY" "$exclude" > "$exclude.tmp"; mv "$exclude.tmp" "$exclude"
  fi
}
