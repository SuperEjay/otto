#!/usr/bin/env bash
# BASE_BRANCH detection: origin's default branch. Source this file; don't run it.
# Usage: detect_base_branch         prints the branch name, nothing else
#        base_branch_on_origin <b>  0: origin has it, 1: it doesn't, 2: can't tell
#
# doctor.sh prints the pick next to its test tooling section (install.sh shows
# it through doctor.sh) and warns when the configured BASE_BRANCH isn't on
# origin. install.sh writes the pick into a .agent.env it creates (ADR 0007).
# Nothing here writes a file. Run both from inside the project.

# Network calls never prompt for credentials, so doctor and install can't hang.
_bb_git_remote() { GIT_TERMINAL_PROMPT=0 git "$@" </dev/null 2>/dev/null; }

# detect_base_branch: origin/HEAD (offline), else ls-remote (network), else main.
# No origin, or offline with no origin/HEAD ref: main, with no error.
detect_base_branch() {
  local b
  b="$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null)"
  b="${b#origin/}"
  if [ -z "$b" ] && git remote get-url origin >/dev/null 2>&1; then
    b="$(_bb_git_remote ls-remote --symref origin HEAD | sed -n 's#^ref: refs/heads/\([^[:space:]]*\)[[:space:]]*HEAD$#\1#p' | head -n1)"
  fi
  printf '%s\n' "${b:-main}"
}

# base_branch_on_origin <branch>: the local origin/<branch> ref, else ls-remote.
base_branch_on_origin() {
  local out
  git remote get-url origin >/dev/null 2>&1 || return 2
  git rev-parse --verify --quiet "refs/remotes/origin/$1" >/dev/null 2>&1 && return 0
  out="$(_bb_git_remote ls-remote --heads origin "refs/heads/$1")" || return 2
  [ -n "$out" ]
}
