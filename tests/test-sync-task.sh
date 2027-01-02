#!/usr/bin/env bash
# Tests /sync (scripts/agent/sync-task.sh, #247) in a scratch repo with a local
# bare remote and the fake glab: merging the base branch into a task's branch
# (up to date, clean, conflicts), finishing or cancelling a merge, and every
# refusal, which changes nothing. It never pushes.
# Usage: tests/test-sync-task.sh     (exit 0 = all passed)
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
pass=0; fail=0
check() { if eval "$2"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $1"; sed 's/^/      /' "$T/out.txt" 2>/dev/null; fi; }
S=scripts/agent

# ---------- scratch repo ----------
git init -q --bare -b main "$T/remote.git"
git init -q -b main "$T/proj"; cd "$T/proj"
git config user.email t@t; git config user.name t
git remote add origin "$T/remote.git"
mkdir -p scripts; cp -r "$ROOT/payload/scripts/agent" scripts/
printf '.work/\n.agent.env\n' > .gitignore
echo one > a.txt; echo one > b.txt; echo one > "my file.txt"; git add -A; git commit -qm init; git push -q origin main
: > .agent.env
git clone -q "$T/remote.git" "$T/mate"; git -C "$T/mate" config user.email m@m; git -C "$T/mate" config user.name mate

export FAKE_FORGE="$T/forge" PATH="$ROOT/tests/lib/fake-glab:$PATH"
mkdir -p "$FAKE_FORGE"; echo me > "$FAKE_FORGE/me"
# mr <iid> <state>: the fake forge's MR.
mr() { printf '{"iid":%s,"state":"%s","target_branch":"main","source_branch":"x","author":{"username":"me"}}\n' "$1" "$2" > "$FAKE_FORGE/mr-$1.json"; }
st() { bash -c 'source scripts/agent/config.sh; "$@"' _ "$@"; }
# on_main <file> <text>: a teammate's commit on origin/main.
on_main() { (cd "$T/mate" && git switch -q main && git pull -q && echo "$2" > "$1" && git add -A && git commit -qm "mate: $1 $2" && git push -q origin main); }
# mine <file> <text>: a commit on the branch you're on.
mine() { echo "$2" > "$1"; git add -- "$1"; git commit -qm "feat: $1 $2"; }
start() { git switch -q main; $S/start-task.sh "$@" > /dev/null 2>&1; }
sync() { $S/sync-task.sh "$@" > "$T/out.txt" 2>&1; rc=$?; }
has() { grep -qF -- "$1" "$T/out.txt"; }
message() { git cat-file commit HEAD | sed '1,/^$/d'; }
merging() { git rev-parse -q --verify MERGE_HEAD > /dev/null; }
# what a refusal must leave as it was: HEAD, the branch, the index, the files, .work/ and every remote ref.
snap() { git rev-parse HEAD; git symbolic-ref -q HEAD; git status --porcelain; git diff HEAD; git rev-parse -q --verify MERGE_HEAD; (find .work -type f -exec cat {} +) 2>/dev/null; git ls-remote origin; }
# refused <name> <text in the message>: after keep and sync, exit 1, says so, changed nothing.
keep() { before="$(snap)"; }
refused() { check "$1: refused, and nothing changes" '[ $rc -eq 1 ] && has "'"$2"'" && [ "$(snap)" = "$before" ]'; }

# ---------- already up to date ----------
start T1 sync; mine t1.txt mine; keep
sync T1
check "already up to date: says so, exit 0, nothing changes" '[ $rc -eq 0 ] && has "up to date" && [ "$(snap)" = "$before" ]'

# ---------- a clean merge ----------
on_main m1.txt x; on_main m2.txt x
old="$(git rev-parse HEAD)"; remote="$(git ls-remote origin)"
sync T1
check "a clean merge: exit 0, says how many commits came in" '[ $rc -eq 0 ] && has "2 commit(s)" && has "origin/main"'
check "... as a merge commit: your branch first, origin/main second (never a rebase)" '[ "$(git rev-parse HEAD^1)" = "$old" ] && [ "$(git rev-parse HEAD^2)" = "$(git -C "$T/mate" rev-parse main)" ] && [ -f m1.txt ] && [ -f m2.txt ]'
check "... whose message names both branches" '[ "$(git log -1 --format=%s)" = "Merge branch '"'main'"' into feature/T1-sync" ]'
check "... on a clean tree, no merge in progress" '[ -z "$(git status --porcelain)" ] && ! merging'
check "... and nothing is pushed" '[ "$(git ls-remote origin)" = "$remote" ]'
start T0 fresh; on_main m3.txt x; git config merge.ff only; sync T0
check "a branch with no commits of its own, and merge.ff=only: still a merge commit" '[ $rc -eq 0 ] && [ "$(git rev-list --count --merges origin/main..HEAD)" -eq 1 ]'
git config --unset merge.ff

# ---------- Co-authored-by: taken out, with commit.sh's code ----------
cat > .git/hooks/prepare-commit-msg <<HOOK
#!/bin/sh
[ -f "$T/hook-on" ] || exit 0
[ "\$(cat "$T/hook-on")" = once ] && rm -f "$T/hook-on"
printf '\nCo-authored-by: Copilot <copilot@github.com>\n' >> "\$1"
HOOK
chmod +x .git/hooks/prepare-commit-msg
git switch -q feature/T1-sync; on_main m4.txt x; echo once > "$T/hook-on"; old="$(git rev-parse HEAD)"; sync T1
check "a Co-authored-by trailer on the merge commit is taken out" '[ $rc -eq 0 ] && ! message | grep -qi co-authored-by && [ "$(git log -1 --format=%s)" = "Merge branch '"'main'"' into feature/T1-sync" ]'
check "... and it's still a merge of both parents" '[ "$(git rev-parse HEAD^1)" = "$old" ] && [ "$(git rev-parse HEAD^2)" = "$(git rev-parse origin/main)" ]'
on_main m5.txt x; echo always > "$T/hook-on"; sync T1; rm -f "$T/hook-on"
check "a trailer that comes back: exit 1 and says so; the merge itself is committed" '[ $rc -eq 1 ] && has "git.addAICoAuthor" && ! merging && [ -f m5.txt ]'
check "commit.sh and sync-task.sh share the code: only commit-lib.sh knows the trailer" '[ "$(grep -l "\^co-authored-by" $S/*.sh | tr "\n" " ")" = "$S/commit-lib.sh " ] && grep -q "commit-lib.sh" $S/commit.sh && grep -q "commit-lib.sh" $S/sync-task.sh'

# ---------- conflicts, then finish ----------
start T2 clash; mine a.txt ours; mine "my file.txt" ours; mine b.txt ours
on_main a.txt theirs; on_main "my file.txt" theirs; on_main m6.txt x
old="$(git rev-parse HEAD)"; sync T2
check "conflicts: exit 1, the merge stays in progress, nothing committed" '[ $rc -eq 1 ] && merging && [ "$(git rev-parse HEAD)" = "$old" ]'
check "... each file listed, a name with a space too, and no other" 'grep -qx "  a.txt" "$T/out.txt" && grep -qx "  my file.txt" "$T/out.txt" && ! has "b.txt" && ! has "m6.txt"'
check "... how to finish and how to cancel" 'has "git add" && has "/sync T2" && has "/sync T2 --abort"'
check "... and the files are yours to resolve: the conflict markers are there" 'grep -q "^<<<<<<<" a.txt'
keep; sync T2; refused "finishing with unresolved files" "my file.txt"
echo both > a.txt; git add a.txt; keep; sync T2
check "finishing with one file left: names only that one" '[ $rc -eq 1 ] && grep -qx "  my file.txt" "$T/out.txt" && ! grep -qx "  a.txt" "$T/out.txt" && [ "$(snap)" = "$before" ]'
git add "my file.txt"; keep; sync T2; refused "finishing with conflict markers staged" "my file.txt"
echo both > "my file.txt"; keep; sync T2; refused "finishing with a resolved file not staged" "my file.txt"
git add "my file.txt"; touch "$T/no-commit"
printf '#!/bin/sh\n[ ! -f "%s/no-commit" ] || { echo "hook says no"; exit 1; }\n' "$T" > .git/hooks/pre-commit; chmod +x .git/hooks/pre-commit
keep; sync T2; refused "a commit hook that says no: its message shown, the merge still there" "hook says no"
rm "$T/no-commit"; git remote set-url origin "$T/gone.git"; sync T2; git remote set-url origin "$T/remote.git"
check "finishing: /sync again commits the merge (offline too), with the commits that came in" '[ $rc -eq 0 ] && ! merging && [ "$(git rev-parse HEAD^1)" = "$old" ] && [ "$(git rev-parse HEAD^2)" = "$(git rev-parse origin/main)" ] && has "3 commit(s)" && [ "$(cat a.txt)" = both ]'
check "... on a clean tree, under the same message" '[ -z "$(git status --porcelain)" ] && [ "$(message)" = "Merge branch '"'main'"' into feature/T2-clash" ]'

# ---------- conflicts, then abort ----------
on_main b.txt theirs; old="$(git rev-parse HEAD)"; cp .work/T2/sync.md "$T/sync.keep"; sync T2
check "setup: a second conflict" '[ $rc -eq 1 ] && merging'
echo half > b.txt; git add b.txt; sync T2 --abort
check "--abort: the branch is as it was before the merge" '[ $rc -eq 0 ] && ! merging && [ "$(git rev-parse HEAD)" = "$old" ] && [ -z "$(git status --porcelain)" ] && [ "$(cat b.txt)" = ours ]'
check "... and only the cancelled merge leaves the record" 'cmp -s .work/T2/sync.md "$T/sync.keep"'
keep; sync T2 --abort; refused "--abort with no merge in progress" "No merge"
sync T2; check "after --abort, /sync starts over" '[ $rc -eq 1 ] && merging'; sync T2 --abort

# ---------- a merge it didn't start ----------
git merge -q origin/main > /dev/null 2>&1; keep
sync T2; refused "a merge you started by hand" "didn"
sync T2 --abort; refused "--abort of a merge you started by hand" "didn"
git merge --abort

# ---------- refusals ----------
echo dirty >> a.txt; keep; sync T2; refused "uncommitted changes" "a.txt"
git add a.txt; keep; sync T2; refused "staged changes" "a.txt"
git reset -q --hard
echo untracked > notes.txt; on_main notes.txt theirs; keep; sync T2
check "an untracked file the merge would overwrite: git's message, nothing merged, your file kept" '[ $rc -eq 1 ] && has "notes.txt" && ! merging && [ "$(cat notes.txt)" = untracked ] && cmp -s .work/T2/sync.md "$T/sync.keep"'
rm notes.txt
git switch -q main; keep; sync T2; refused "another branch checked out" "feature/T2-clash"
git switch -q --detach; keep; sync T2; refused "a detached HEAD" "feature/T2-clash"; git switch -q main
sync T2; check "... a merge in progress on another branch is no reason to go on" '[ $rc -eq 1 ]'
keep; sync NOPE; refused "no such task" "NOPE"
st state_init_review mr-9 9; keep; sync mr-9; refused "an MR review" "MR review"
$S/start-task.sh B1 --branch-only > /dev/null 2>&1; keep; sync B1; refused "a branch-only task" "branch-only"
git switch -q main; $S/start-task.sh N1 > /dev/null 2>&1; keep; sync N1; refused "a task with no branch yet" "no branch yet"
keep; sync; refused "no task id" "usage"
keep; sync T2 --force; refused "an unknown option" "usage"
keep; sync T2 --abort now; refused "too many arguments" "usage"

# The MR: merged, closed, or not readable.
start T3 mr; mine t3.txt x; git push -q origin HEAD; st state_set_mr_iid T3 7; on_main m7.txt x
for state in merged closed; do mr 7 $state; keep; sync T3; refused "a $state MR" "MR !7 is $state"; done
rm "$FAKE_FORGE/mr-7.json"; keep; sync T3; refused "an MR glab can't read" "glab auth status"
mr 7 opened; sync T3
check "an open MR: merged, and not pushed" '[ $rc -eq 0 ] && [ -f m7.txt ] && [ "$(git rev-parse HEAD^1)" = "$(git ls-remote origin refs/heads/feature/T3-mr | cut -f1)" ]'

# The branch on origin: behind and diverged.
start T4 pair; mine t4.txt x; git push -q origin HEAD; on_main m8.txt x
(cd "$T/mate" && git fetch -q && git switch -q feature/T4-pair && echo y > t4b.txt && git add -A && git commit -qm "mate: t4b" && git push -q origin HEAD)
keep; sync T4; refused "behind its own branch on origin" "origin/feature/T4-pair"
mine t4c.txt x; keep; sync T4; refused "diverged from its own branch on origin" "diverged"
git push -q -f origin HEAD; mine t4d.txt x; sync T4
check "ahead of its own branch on origin: fine" '[ $rc -eq 0 ] && [ -f m8.txt ]'
git remote set-url origin "$T/gone.git"; keep; sync T4; git remote set-url origin "$T/remote.git"
check "origin can't be reached: refused, no merge" '[ $rc -eq 1 ] && has "origin" && ! merging'

# ---------- the record has one owner ----------
check "only sync-lib.sh (and the guard's list) names sync.md" '[ "$(grep -rE "^[^#]*sync\.md" $S --include="*.sh" | cut -d: -f1 | sort -u | tr "\n" " ")" = "$S/hooks/pre-tool-guard.sh $S/sync-lib.sh " ]'
check "it never pushes: no push and no push-branch.sh in the code" '! grep -v "^[[:space:]]*#" $S/sync-task.sh | grep -E "git push|push-branch"'

echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
