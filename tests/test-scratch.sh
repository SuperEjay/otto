#!/usr/bin/env bash
# Tests the scratch checkout (scripts/agent/scratch-lib.sh): scratch_open makes
# or moves a detached worktree of the repo in its git folder, with the main
# checkout's untracked .env files and its dependencies; scratch_remove takes it
# away without following the dependency links into the main checkout.
# Usage: tests/test-scratch.sh     (exit 0 = all passed)
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
pass=0; fail=0
check() { if eval "$2"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $1"; sed 's/^/      /' "$T/out.txt" 2>/dev/null; fi; }

# ---------- scratch repo: commits to check out, then the user's own files ----------
git init -q -b main "$T/proj"; cd "$T/proj"
git config user.email t@t; git config user.name t
mkdir -p scripts; cp -r "$ROOT/payload/scripts/agent" scripts/
printf '.work/\n.agent.env\nscripts/\n' > .gitignore
echo '{"lock":1}' > package-lock.json; echo one > a.txt; git add -A; git commit -qm one; C1="$(git rev-parse HEAD)"
echo two > a.txt; git commit -qam two; C2="$(git rev-parse HEAD)"
git switch -q -c tracks-env; echo tracked > .env; git add .env; git commit -qm env; C3="$(git rev-parse HEAD)"
git switch -q main
git switch -q -c new-lock; echo '{"lock":2}' > package-lock.json; git commit -qam lock; C4="$(git rev-parse HEAD)"
git switch -q main
# the user's untracked .env files and installed dependencies
echo main-env > .env; echo main-testing > .env.testing
mkdir -p node_modules/dep vendor/pkg vendor/composer; echo main > node_modules/dep/index.js
echo main > vendor/pkg/src.php; echo '<?php' > vendor/composer/autoload_real.php
printf 'node_modules/\nvendor/\n.env\n.env.testing\n' >> .git/info/exclude
echo "INSTALL_CMD='pwd >> \"$T/installs\"; mkdir -p node_modules/dep && echo fresh > node_modules/dep/index.js'" > .agent.env
: > "$T/installs"

GC="$(cd "$(git rev-parse --git-common-dir)" && pwd)"
WT="$GC/pipeline-reviews/x"
sc() { bash -c 'source scripts/agent/config.sh; source scripts/agent/scratch-lib.sh; "$@"' _ "$@" > "$T/out.txt" 2>&1; rc=$?; }
main_intact() { [ "$(cat node_modules/dep/index.js)" = main ] && [ "$(cat vendor/pkg/src.php)" = main ] && [ -f vendor/composer/autoload_real.php ]; }

# ---------- open: a new worktree ----------
sc scratch_open "$WT" "$C1" "$T/log" "$T/stamp"
check "open makes a detached worktree at the commit" '[ $rc -eq 0 ] && [ -f "$WT/.git" ] && [ "$(git -C "$WT" rev-parse HEAD)" = "$C1" ] && [ -z "$(git -C "$WT" branch --show-current)" ]'
check "open prints the dependencies line: linked from the main checkout" 'grep -q "linked from the main checkout" "$T/out.txt" && [ -L "$WT/node_modules" ] && [ -L "$WT/vendor/pkg" ]'
check "open copies the main checkout's untracked .env and .env.testing" '[ "$(cat "$WT/.env")" = main-env ] && [ "$(cat "$WT/.env.testing")" = main-testing ]'

# ---------- open: moving an existing worktree ----------
echo main-env-2 > .env
sc scratch_open "$WT" "$C2" "$T/log" "$T/stamp"
check "open on an existing worktree moves it to the new commit" '[ $rc -eq 0 ] && [ "$(git -C "$WT" rev-parse HEAD)" = "$C2" ] && [ "$(git worktree list | grep -c "pipeline-reviews/x")" -eq 1 ]'
check "a move copies the main checkout's .env again, with its edits" '[ "$(cat "$WT/.env")" = main-env-2 ]'
sc scratch_open "$WT" "$C3" "$T/log" "$T/stamp"
check "a commit that tracks .env: the move works and keeps the commit's own .env" '[ $rc -eq 0 ] && [ "$(git -C "$WT" rev-parse HEAD)" = "$C3" ] && [ "$(cat "$WT/.env")" = tracked ] && [ "$(cat "$WT/.env.testing")" = main-testing ]'
sc scratch_open "$WT" "$C2" "$T/log" "$T/stamp"
check "moving back to a commit without .env copies the main checkout's again" '[ $rc -eq 0 ] && [ "$(cat "$WT/.env")" = main-env-2 ]'

# ---------- open: dependencies when the lockfile differs ----------
sc scratch_open "$WT" "$C4" "$T/log" "$T/stamp"
check "a different lockfile: INSTALL_CMD runs once in the worktree" '[ $rc -eq 0 ] && grep -q "installed with INSTALL_CMD" "$T/out.txt" && [ "$(cat "$T/installs")" = "$WT" ] && [ ! -L "$WT/node_modules" ]'
check "the install never writes into the main checkout" 'main_intact'
sc scratch_open "$WT" "$C4" "$T/log" "$T/stamp"
check "the same lockfile on the next open: the stamp skips the install" '[ $rc -eq 0 ] && grep -q "unchanged since the last run" "$T/out.txt" && [ "$(wc -l < "$T/installs")" -eq 1 ]'
WT2="$GC/pipeline-reviews/y"
echo "INSTALL_CMD='echo npm ERR boom; exit 3'" > .agent.env
sc scratch_open "$WT2" "$C4" "$T/log2"
check "a failed install: status 1, its output in the log" '[ $rc -eq 1 ] && grep -q "npm ERR boom" "$T/log2"'
echo "INSTALL_CMD=true" > .agent.env

# ---------- open: what can't be checked out, and leftovers ----------
WT3="$GC/pipeline-reviews/z"
sc scratch_open "$WT3" 0123456789abcdef0123456789abcdef01234567 "$T/log3"
check "a commit git doesn't have: status 2, git's message in the log" '[ $rc -eq 2 ] && [ -s "$T/log3" ]'
WT4="$GC/pipeline-reviews/stale"
mkdir -p "$WT4/sub"; echo junk > "$WT4/sub/junk.txt"
sc scratch_open "$WT4" "$C1" "$T/log4"
check "a leftover folder that isn't a worktree is replaced" '[ $rc -eq 0 ] && [ -f "$WT4/.git" ] && [ "$(git -C "$WT4" rev-parse HEAD)" = "$C1" ] && [ ! -e "$WT4/sub" ]'

# ---------- remove ----------
sc scratch_open "$WT" "$C1" "$T/log" "$T/stamp"   # back to the linked dependencies
check "(setup) the worktree links the main checkout's dependencies" '[ -L "$WT/node_modules" ] && [ -L "$WT/vendor/pkg" ]'
sc scratch_remove "$WT"
check "remove takes the worktree away: no folder, nothing in git worktree list" '[ $rc -eq 0 ] && [ ! -e "$WT" ] && ! git worktree list | grep -q "pipeline-reviews/x"'
check "remove never follows the node_modules or vendor links into the main checkout" 'main_intact'
sc scratch_open "$WT" "$C1" "$T/log"
rm -rf "$(git -C "$WT" rev-parse --git-dir)"   # git's record of it gone, the files left
sc scratch_remove "$WT"
check "remove clears a half-removed worktree's folder" '[ $rc -eq 0 ] && [ ! -e "$WT" ] && main_intact'
sc scratch_open "$WT" "$C1" "$T/log"
rm -rf "$(git -C "$WT" rev-parse --git-dir)"
sc scratch_open "$WT" "$C2" "$T/log"
check "open on a half-removed worktree makes it again" '[ $rc -eq 0 ] && [ "$(git -C "$WT" rev-parse HEAD)" = "$C2" ] && main_intact'
sc scratch_remove "$GC/pipeline-reviews/never-made"
check "remove of a worktree that isn't there is fine" '[ $rc -eq 0 ]'

echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
