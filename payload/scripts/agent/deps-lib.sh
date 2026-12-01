#!/usr/bin/env bash
# Dependencies for a worktree of this repo: an MR review's (start-review.sh,
# ADR 0003) and the base run's (baseline-lib.sh, ADR 0008). Source after
# config.sh; don't run.
#
#   deps_prepare <worktree> <log> [stamp]
#       When the worktree's lockfiles all match the main checkout's, it
#       reuses the main checkout's node_modules/ and vendor/ (each when the
#       main checkout has it and the worktree doesn't track it):
#       - node_modules/ is a link to the main checkout's.
#       - vendor/ is the worktree's own folder (#168). Composer's autoloader
#         and vendor/bin's proxies find the project root from their own path
#         with symlinks resolved (PHP's __DIR__), so through a link the app's
#         classes would load from the main checkout. vendor/composer/,
#         vendor/bin/ and the loose files are copied; each package folder is a
#         link, safe because the lockfiles match.
#       Otherwise INSTALL_CMD installs everything fresh in the worktree, its
#       output in <log>, after removing the links, so it never writes into
#       the main checkout's packages. With a <stamp> file, an install is skipped when the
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

# _deps_vendor <from> <to>: <to> becomes a vendor/ of its own, the packages in
# it links to <from>'s.
_deps_vendor() {
  local e name
  mkdir "$2" || return 1
  for e in "$1"/* "$1"/.[!.]*; do
    [ -e "$e" ] || [ -L "$e" ] || continue
    name="${e##*/}"
    if [ -d "$e" ] && [ ! -L "$e" ] && [ "$name" != composer ] && [ "$name" != bin ]; then
      ln -s "$e" "$2/$name"
    else
      cp -RP "$e" "$2/$name"
    fi
  done
}

# _deps_vendor_linked <worktree>: its vendor/ is one _deps_vendor made.
_deps_vendor_linked() {
  local e
  [ -d "$1/vendor" ] && [ ! -L "$1/vendor" ] || return 1
  for e in "$1"/vendor/*; do
    [ -L "$e" ] && [ "$(readlink "$e")" = "$REPO_ROOT/vendor/${e##*/}" ] && return 0
  done
  return 1
}

deps_prepare() {
  local wt="$1" log="$2" stamp="${3:-}" locks d linked=""
  locks="$(_deps_locks "$wt")"
  if [ "$locks" = "$(_deps_locks "$REPO_ROOT")" ]; then
    [ -z "$stamp" ] || rm -f "$stamp"
    for d in $DEPS_DIRS; do
      [ -d "$REPO_ROOT/$d" ] || continue
      [ -n "$(git -C "$wt" ls-files -- "$d" | head -n 1)" ] && continue   # committed, so already there
      rm -rf "${wt:?}/$d"   # a link, or a folder whose links rm doesn't follow
      if [ "$d" = vendor ]; then
        _deps_vendor "$REPO_ROOT/$d" "$wt/$d" || return 1
        linked="$linked vendor's packages"
      else
        ln -s "$REPO_ROOT/$d" "$wt/$d"
        linked="$linked $d"
      fi
    done
    if [ -n "$linked" ]; then echo "linked from the main checkout (${linked# })"
    else echo "none (the main checkout has no node_modules or vendor)"; fi
    return 0
  fi
  if [ -z "$INSTALL_CMD" ]; then echo "not installed (a lockfile differs and INSTALL_CMD is empty)"; return 0; fi
  if [ -n "$stamp" ] && [ "$(cat "$stamp" 2>/dev/null)" = "$locks" ]; then echo "installed (unchanged since the last run)"; return 0; fi
  for d in $DEPS_DIRS; do [ -L "$wt/$d" ] && rm -f "$wt/$d"; done
  if _deps_vendor_linked "$wt"; then rm -rf "${wt:?}/vendor"; fi
  if ! (cd "$wt" && CI=1 bash -c "$INSTALL_CMD") > "$log" 2>&1; then
    [ -z "$stamp" ] || rm -f "$stamp"
    return 1
  fi
  [ -z "$stamp" ] || echo "$locks" > "$stamp"
  echo "installed with INSTALL_CMD (a lockfile differs)"
}
