#!/usr/bin/env bash
# Dependencies for a worktree of this repo: an MR review's (start-review.sh,
# ADR 0003) and the base run's (baseline-lib.sh, ADR 0008). Source after
# config.sh; don't run.
#
#   deps_prepare <worktree> <log> [stamp]
#       When the worktree's lockfiles all match the main checkout's,
#       node_modules/ and vendor/ are links to the main checkout's (each when
#       the main checkout has it and the worktree doesn't track it).
#       Otherwise INSTALL_CMD installs everything fresh in the worktree, its
#       output in <log>. With a <stamp> file, an install is skipped when the
#       lockfiles haven't changed since the last one.
#       Prints one line saying what it did. Status 1 when INSTALL_CMD failed.
# shellcheck disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/evidence-lib.sh"   # sha256

DEPS_LOCKFILES="package-lock.json npm-shrinkwrap.json yarn.lock pnpm-lock.yaml bun.lock bun.lockb composer.lock"
DEPS_DIRS="node_modules vendor"

# _deps_locks <dir>: one checksum over the lockfiles in <dir> (a missing one counts too).
_deps_locks() {
  local f
  for f in $DEPS_LOCKFILES; do echo "== $f"; if [ -f "$1/$f" ]; then cat "$1/$f"; fi; done | sha256 /dev/stdin | cut -c1-16
}

deps_prepare() {
  local wt="$1" log="$2" stamp="${3:-}" locks d linked=""
  locks="$(_deps_locks "$wt")"
  if [ "$locks" = "$(_deps_locks "$REPO_ROOT")" ]; then
    [ -z "$stamp" ] || rm -f "$stamp"
    for d in $DEPS_DIRS; do
      [ -d "$REPO_ROOT/$d" ] || continue
      [ -n "$(git -C "$wt" ls-files -- "$d" | head -n 1)" ] && continue   # committed, so already there
      [ -L "$wt/$d" ] || rm -rf "${wt:?}/$d"
      ln -sfn "$REPO_ROOT/$d" "$wt/$d"
      linked="$linked $d"
    done
    if [ -n "$linked" ]; then echo "linked from the main checkout (${linked# })"
    else echo "none (the main checkout has no node_modules or vendor)"; fi
    return 0
  fi
  if [ -z "$INSTALL_CMD" ]; then echo "not installed (a lockfile differs and INSTALL_CMD is empty)"; return 0; fi
  if [ -n "$stamp" ] && [ "$(cat "$stamp" 2>/dev/null)" = "$locks" ]; then echo "installed (unchanged since the last run)"; return 0; fi
  for d in $DEPS_DIRS; do [ -L "$wt/$d" ] && rm -f "$wt/$d"; done
  if ! (cd "$wt" && CI=1 bash -c "$INSTALL_CMD") > "$log" 2>&1; then
    [ -z "$stamp" ] || rm -f "$stamp"
    return 1
  fi
  [ -z "$stamp" ] || echo "$locks" > "$stamp"
  echo "installed with INSTALL_CMD (a lockfile differs)"
}
