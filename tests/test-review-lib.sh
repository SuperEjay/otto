#!/usr/bin/env bash
# Tests the review range (scripts/agent/review-lib.sh, GLOSSARY "Review range"):
# what a review covers, shared by review-signals.sh and the router's focus stop.
# Runs in a scratch repo with a local remote.
# Usage: tests/test-review-lib.sh     (exit 0 = all passed)
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
pass=0; fail=0
check() { if eval "$2"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $1"; sed 's/^/      /' "$T/out.txt" 2>/dev/null; fi; }
S=scripts/agent

# ---------- scratch repo: main on origin, a branch off it ----------
git init -q --bare -b main "$T/remote.git"
git init -q -b main "$T/proj"; cd "$T/proj"
git config user.email t@t; git config user.name t
git remote add origin "$T/remote.git"
mkdir -p scripts; cp -r "$ROOT/payload/scripts/agent" scripts/
printf '.work/\n' > .gitignore
mkdir src; echo one > src/a.ts
git add -A; git commit -qm init; git push -q origin main
FORK="$(git rev-parse HEAD)"
git checkout -q -b feature/T1
echo two > src/b.ts; echo '{}' > package-lock.json; mkdir dist; echo x > dist/app.js
git add -A; git commit -qm "the work"
FIRST="$(git rev-parse HEAD)"
bash -c 'source scripts/agent/config.sh; state_init T1 feature/T1'

# lib <shell code>: runs it with config.sh and review-lib.sh sourced, output in out.txt.
lib() { bash -c "source $S/config.sh; source $S/review-lib.sh; $1" > "$T/out.txt" 2>&1; rc=$?; out="$(cat "$T/out.txt")"; }
reviewed() { bash -c 'source scripts/agent/config.sh; state_set_reviewed_sha T1 "$1"' _ "$1"; }

# ---------- the target ----------
lib 'review_target T1'
check "a task's target is BASE_BRANCH" '[ "$out" = main ]'

# ---------- a first review: the whole branch ----------
lib 'review_base T1'
check "no review yet: the full range from where the branch left its target" '[ $rc -eq 0 ] && [ "$out" = "$FORK full" ]'
lib 'review_files T1'
check "review_files: the files changed, without lockfiles and generated files" '[ $rc -eq 0 ] && [ "$out" = src/b.ts ]'

# ---------- a re-review: only the commits since the reviewed head ----------
reviewed "$FIRST"
lib 'review_base T1'
check "reviewed == HEAD: an empty delta from HEAD" '[ "$out" = "$FIRST delta" ]'
lib 'review_files T1'
check "... with no files" '[ $rc -eq 0 ] && [ -z "$out" ]'
echo three > src/c.ts; git add -A; git commit -qm "a fix"
lib 'review_base T1'
check "after more commits: the delta since the reviewed head" '[ "$out" = "$FIRST delta" ]'
lib 'review_files T1'
check "... and only its files" '[ "$out" = src/c.ts ]'
lib 'review_base T1 --full'
check "--full: the whole branch again" '[ "$out" = "$FORK full" ]'
lib 'review_files T1 --full'
check "review_files --full: every counted file" '[ "$out" = "$(printf "src/b.ts\nsrc/c.ts")" ]'

# ---------- the target was merged in since the last review ----------
git checkout -q -b teammate "$FORK"; echo theirs > src/theirs.ts; git add -A; git commit -qm "a teammate's work"
git push -q origin teammate:main; git fetch -q origin
THEIRS="$(git rev-parse HEAD)"
git checkout -q feature/T1
lib 'review_base T1'
check "the target moved but wasn't merged in: still the delta" '[ "$out" = "$FIRST delta" ]'
git checkout -q -b synced; git merge -q --no-edit origin/main
lib 'review_base T1'
check "the target merged in since the review: the full range, from the target's tip" '[ $rc -eq 0 ] && [ "$out" = "$THEIRS full" ]'
lib 'review_files T1'
check "... with only the branch's own files, none the merge brought in" '[ "$out" = "$(printf "src/b.ts\nsrc/c.ts")" ]'
$S/review-signals.sh T1 > "$T/out.txt" 2>&1
check "... and so do the reviewer's signals" 'grep -q "^Scope: full branch vs origin/main" .work/T1/review-signals.md && grep -q "src/b.ts" .work/T1/review-signals.md && ! grep -q "src/theirs.ts" .work/T1/review-signals.md'
MERGED="$(git rev-parse HEAD)"; reviewed "$MERGED"
echo four > src/e.ts; git add -A; git commit -qm "a fix after the merge"
lib 'review_base T1'
check "the merge itself was reviewed: the delta since then" '[ "$out" = "$MERGED delta" ]'
bash -c 'source scripts/agent/config.sh; state_init_review mr-8 8 && state_set_target_branch mr-8 main && state_set_reviewed_sha mr-8 "$1"' _ "$FIRST"
lib 'review_files mr-8'
check "an MR review whose author merged the target: only the MR's own files" '[ "$out" = "$(printf "src/b.ts\nsrc/c.ts\nsrc/e.ts")" ]'
bash -c 'source scripts/agent/config.sh; state_set_target_branch mr-8 no-such-branch'
lib 'review_base mr-8'
check "the target can't be read, but the reviewed head is here: still the delta" '[ $rc -eq 0 ] && [ "$out" = "$FIRST delta" ]'
reviewed "$FIRST"; git checkout -q feature/T1

# ---------- a rewritten history: the reviewed head is gone ----------
git checkout -q --detach "$FORK"; echo again > src/d.ts; git add -A; git commit -qm rebased
lib 'review_base T1'
check "the reviewed head isn't an ancestor: the full range again" '[ "$out" = "$FORK full" ]'

# ---------- an MR review: its target branch ----------
git push -q origin "$FORK:refs/heads/release"
bash -c 'source scripts/agent/config.sh; state_init_review mr-7 7 && state_set_target_branch mr-7 release'
git fetch -q origin
lib 'review_target mr-7'
check "an MR review's target is its target branch" '[ "$out" = release ]'
lib 'review_base mr-7'
check "an MR review: the full range from its target branch" '[ $rc -eq 0 ] && [ "$out" = "$FORK full" ]'

# ---------- the target can't be read ----------
bash -c 'source scripts/agent/config.sh; state_set_target_branch mr-7 no-such-branch'
lib 'review_base mr-7'
check "the target branch can't be read: returns 1, prints nothing" '[ $rc -eq 1 ] && [ -z "$out" ]'
lib 'review_files mr-7'
check "review_files: returns 1 too" '[ $rc -eq 1 ] && [ -z "$out" ]'
# a local branch named origin/<target> isn't the remote's branch
git branch -q origin/no-such-branch "$FORK"
lib 'review_base mr-7'
check "a local branch called origin/<target> doesn't count as the target" '[ $rc -eq 1 ]'

# ---------- changes.md (changes-lib.sh, #211): uses the full range ----------
git checkout -q feature/T1
reviewed "$(git rev-parse HEAD)"   # a reviewed head doesn't shrink changes.md to a delta
mkdir -p "docs/a b"; echo doc > "docs/a b/c.md"; echo hi > "src/café.ts"; git mv src/a.ts src/renamed.ts
git add -A; git commit -qm "more work"
CH=.work/T1/changes.md
chg() { bash -c "source $S/config.sh; source $S/review-lib.sh; source $S/changes-lib.sh; changes_write T1 $CH" > "$T/out.txt" 2>&1; rc=$?; }
chg
check "changes.md: both commits, though HEAD was reviewed" '[ $rc -eq 0 ] && grep -q "the work" $CH && grep -q "more work" $CH'
check "changes.md: a path with \" b/\" in it keeps its whole name" 'grep -qx "## docs/a b/c.md" $CH'
check "changes.md: a renamed file is headed by its new path" 'grep -qx "## src/renamed.ts" $CH'
check "changes.md: a non-ASCII path reads as typed, not quoted" 'grep -qx "## src/café.ts" $CH'
check "changes.md: one diff block per file" '[ "$(grep -c "^## " $CH)" -eq $(( 2 + $(git diff --name-only -M origin/main...HEAD | wc -l) )) ] && [ "$(grep -c "^\`\`\`*diff$" $CH)" -eq $(( $(grep -c "^## " $CH) - 2 )) ]'
git update-ref -d refs/remotes/origin/main
chg
check "changes.md: the target can't be read: it says so, and returns 1" '[ $rc -eq 1 ] && grep -q "git fetch origin" $CH && ! grep -q "^## Commits" $CH'
check "... and leaves no temp file" '[ ! -f $CH.tmp ]'

echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
