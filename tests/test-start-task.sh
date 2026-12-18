#!/usr/bin/env bash
# Tests scripts/agent/start-task.sh, including adopting an existing branch or
# your own open MR (#96, ADR 0004), in a scratch repo with a local remote and
# the shared fake glab ("me" is the glab user).
# Usage: tests/test-start-task.sh     (exit 0 = all passed)
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
pass=0; fail=0
check() { if eval "$2"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $1"; sed 's/^/      /' "$T/out.txt" 2>/dev/null; fi; }
S=scripts/agent

# ---------- the shared fake glab (tests/lib/fake-glab): the MR from $STUB/mr-<iid>.json ----------
export STUB="$T/stub"; mkdir -p "$STUB"; echo me > "$STUB/me"
export FAKE_FORGE="$STUB" PATH="$ROOT/tests/lib/fake-glab:$PATH"
# mr <iid> <branch> [state] [author] [target] [source project]: the stub MR.
mr() {
  jq -n --argjson i "$1" --arg b "$2" --arg s "${3:-opened}" --arg a "${4:-me}" --arg t "${5:-main}" --argjson sp "${6:-1}" \
    '{iid: $i, project_id: 1, source_project_id: $sp, state: $s, author: {username: $a}, source_branch: $b, target_branch: $t,
      title: "My own title", description: "My description.\n\nSecond paragraph."}' > "$STUB/mr-$1.json"
}

# ---------- scratch repo; a second clone pushes branches "someone else" made ----------
git init -q --bare -b main "$T/remote.git"
git init -q -b main "$T/proj"; cd "$T/proj"
git config user.email t@t; git config user.name t
git remote add origin "$T/remote.git"
mkdir -p scripts; cp -r "$ROOT/payload/scripts/agent" scripts/
printf '.work/\n.agent.env\n' > .gitignore
echo one > a.txt; git add -A; git commit -qm init; git push -q origin main
git clone -q "$T/remote.git" "$T/other"; git -C "$T/other" config user.email o@o; git -C "$T/other" config user.name o
# remote_branch <name> [commits]: a branch on origin, off main, with commits.
remote_branch() {
  git -C "$T/other" fetch -q origin; git -C "$T/other" switch -q -C "$1" origin/main
  for (( i = 0; i < ${2:-1}; i++ )); do echo "$1 $i" >> "$T/other/b.txt"; git -C "$T/other" add -A; git -C "$T/other" commit -qm "$1 $i"; done
  git -C "$T/other" push -q -f origin "$1"
}
start() { $S/start-task.sh "$@" > "$T/out.txt" 2>&1; rc=$?; }
st() { bash -c 'source scripts/agent/config.sh; "$@"' _ "$@"; }
home() { git switch -q main; }

# ---------- the usual start is unchanged ----------
start T0 usual
check "a normal start: <prefix>/<task>-<slug> from origin/main, not adopted" '[ $rc -eq 0 ] && [ "$(git branch --show-current)" = "$(st state_branch T0)" ] && [ -z "$(st state_adopted T0)" ]'
start T0 usual
check "the same start again: fine" '[ $rc -eq 0 ]'
home
start T0 other-slug
check "the same task on a different branch: refused, naming its branch" '[ $rc -ne 0 ] && grep -q "$(st state_branch T0)" "$T/out.txt" && [ "$(git branch --show-current)" = main ]'

# ---------- a typed route gets the router's checks (route-lib.sh, #226) ----------
refs() { git for-each-ref --format='%(refname) %(objectname)' refs/heads; }
remote_branch "feat/a+b"
for args in "Feat_Thing" "--branch feat/\$(id)" "--branch feat/a+b" "--mr abc" "export csv"; do
  before="$(refs)"; read -r -a words <<< "$args"; start T7 "${words[@]}"
  check "typed route '$args': refused, nothing made" '[ $rc -ne 0 ] && [ ! -d .work/T7 ] && [ "$(refs)" = "$before" ] && [ "$(git branch --show-current)" = main ]'
done
start T7 Feat_Thing
check "a bad slug: the message says what a slug is" 'grep -q "lowercase" "$T/out.txt"'
start T7 --branch "feat/a+b"
check "--branch with other characters: the message says to rename it or use --mr" 'grep -q "git branch -m" "$T/out.txt" && grep -q -- "--mr" "$T/out.txt"'

# ---------- --branch: only on origin ----------
remote_branch feat/mine 2
echo two >> a.txt; git commit -qam "main moves on"; git push -q origin main
start T1 --branch feat/mine
check "--branch on origin only: checked out, tracking origin" '[ $rc -eq 0 ] && [ "$(git branch --show-current)" = feat/mine ] && [ "$(git rev-parse HEAD)" = "$(git rev-parse origin/feat/mine)" ] && [ "$(git rev-parse --abbrev-ref @{u})" = origin/feat/mine ]'
check "the state: that branch, ADOPTED=branch, no MR" '[ "$(st state_branch T1)" = feat/mine ] && [ "$(st state_adopted T1)" = branch ] && ! grep -q "^MR_IID=" .work/T1/state.env'
check "adopted-commits.md lists the branch's own commits and files, not main's" 'grep -q "feat/mine 1" .work/T1/adopted-commits.md && grep -q "b.txt" .work/T1/adopted-commits.md && ! grep -q "main moves on" .work/T1/adopted-commits.md'
check "it says how far behind origin/main it is, and changes nothing about it" 'grep -q "1 commit(s) behind origin/main" "$T/out.txt" && [ "$(git rev-list --count HEAD..origin/main)" -eq 1 ]'
start T1 --branch feat/mine
check "adopting the same branch again: fine" '[ $rc -eq 0 ]'
home
start T1 --branch feat/else
check "the same task, another branch: refused" '[ $rc -ne 0 ] && grep -q feat/mine "$T/out.txt"'
start T1 usual
check "the adopted task with a slug: refused" '[ $rc -ne 0 ] && grep -q feat/mine "$T/out.txt"'

# ---------- --branch: local behind origin, diverged, local only, missing ----------
remote_branch feat/behind 2; git fetch -q origin
git branch -q feat/behind "origin/feat/behind~1"   # your copy is one commit behind
start T2 --branch feat/behind
check "local behind origin: fast-forwarded" '[ $rc -eq 0 ] && [ "$(git rev-parse HEAD)" = "$(git rev-parse origin/feat/behind)" ]'
home

remote_branch feat/split 1; git fetch -q origin
git switch -q -c feat/split origin/feat/split; echo mine > c.txt; git add c.txt; git commit -qm "local only commit"; home
git -C "$T/other" switch -q feat/split; echo theirs >> "$T/other/b.txt"; git -C "$T/other" commit -qam theirs; git -C "$T/other" push -q origin feat/split
start T3 --branch feat/split
check "local and origin diverged: refused, no state" '[ $rc -ne 0 ] && grep -qi diverged "$T/out.txt" && [ ! -f .work/T3/state.env ] && [ "$(git branch --show-current)" = main ]'

git branch -q feat/local main
start T4 --branch feat/local
check "a branch only you have: adopted" '[ $rc -eq 0 ] && [ "$(git branch --show-current)" = feat/local ] && [ "$(st state_adopted T4)" = branch ]'
home
start T5 --branch feat/nowhere
check "a branch that exists nowhere: refused, no state" '[ $rc -ne 0 ] && [ ! -f .work/T5/state.env ]'

start T15 --branch main
check "--branch BASE_BRANCH: refused, the pipeline never works on the base branch" '[ $rc -ne 0 ] && grep -q "base branch" "$T/out.txt" && [ ! -f .work/T15/state.env ] && [ "$(git branch --show-current)" = main ]'

# git ls-remote fails (network, auth): an error, not "the branch isn't on origin"
mkdir -p "$T/gitfail"; REAL_GIT="$(command -v git)"
printf '#!/usr/bin/env bash\n[ "$1" = ls-remote ] && { echo "fatal: could not read from remote" >&2; exit 128; }\nexec "%s" "$@"\n' "$REAL_GIT" > "$T/gitfail/git"; chmod +x "$T/gitfail/git"
PATH="$T/gitfail:$PATH" $S/start-task.sh T16 --branch feat/local > "$T/out.txt" 2>&1; rc=$?
check "origin can't be asked about the branch: refused, says so, no state" '[ $rc -ne 0 ] && grep -qi "origin" "$T/out.txt" && [ ! -f .work/T16/state.env ] && [ "$(git branch --show-current)" = main ]'

# ---------- a dirty tree (#161): refused, naming each file and how to set it aside ----------
echo notes > "my notes.txt"; git add "my notes.txt"; git commit -qm notes; git push -q origin main
echo dirty >> a.txt; git add a.txt; echo dirty >> "my notes.txt"
start T6 --branch feat/mine
check "uncommitted changes: refused, no branch switch, no task folder" '[ $rc -eq 1 ] && grep -q "uncommitted changes" "$T/out.txt" && [ "$(git branch --show-current)" = main ] && [ ! -d .work/T6 ]'
check "each dirty file is listed with its state" 'grep -Eq "staged +a\.txt$" "$T/out.txt" && grep -Eq "modified +my notes\.txt$" "$T/out.txt"'
check "it prints the stash line for those files, paths quoted, and the pop reminder" 'grep -qF "git stash push -- '"'"'a.txt'"'"' '"'"'my notes.txt'"'"'" "$T/out.txt" && grep -q "git stash pop" "$T/out.txt"'
check "no .gitignore among them: no commit-it-on-its-own line" '! grep -q "on its own" "$T/out.txt"'
git reset -q; git checkout -q -- a.txt "my notes.txt"
echo "*.log" >> .gitignore
start T6 usual
check "a dirty .gitignore: refused, told to commit it on its own first" '[ $rc -eq 1 ] && grep -Eq "modified +\.gitignore$" "$T/out.txt" && grep -q "\.gitignore.*on its own" "$T/out.txt" && [ ! -d .work/T6 ]'
git checkout -q -- .gitignore
git mv "my notes.txt" notes.txt
start T6 usual
check "a staged rename: plain git stash push (a path that left the index can't be named)" '[ $rc -eq 1 ] && grep -Eq "^  git stash push$" "$T/out.txt"'
git mv notes.txt "my notes.txt"

# ---------- --mr: your own open MR ----------
remote_branch feat/mr7 1; mr 7 feat/mr7
: > "$STUB/calls.log"; start T7 --mr 7
check "--mr: its source branch is checked out, ADOPTED=mr" '[ $rc -eq 0 ] && [ "$(git branch --show-current)" = feat/mr7 ] && [ "$(st state_adopted T7)" = mr ] && [ "$(st state_branch T7)" = feat/mr7 ]'
check "--mr: no MR_IID yet, so the full route runs before ship" '! grep -q "^MR_IID=" .work/T7/state.env'
check "--mr: your title and description are kept in adopted-mr.md" '[ "$(head -n1 .work/T7/adopted-mr.md)" = "# My own title" ] && grep -q "^Second paragraph.$" .work/T7/adopted-mr.md'
check "--mr asks GitLab twice: who you are, and the MR" '[ "$(cat "$STUB/calls.log")" = "$(printf "api user\napi projects/:id/merge_requests/7")" ]'
check "--mr: adopted-mr.md is the title, a blank line, then the description" '[ "$(cat .work/T7/adopted-mr.md)" = "$(printf "# My own title\n\nMy description.\n\nSecond paragraph.")" ]'
home

remote_branch feat/mr8 1; mr 8 feat/mr8 opened ann
start T8 --mr 8
check "--mr on a teammate's MR: refused, pointing at /review-mr" '[ $rc -ne 0 ] && grep -q "/review-mr 8" "$T/out.txt" && [ ! -f .work/T8/state.env ] && [ "$(git branch --show-current)" = main ]'
mr 9 feat/mr7 merged
start T9 --mr 9
check "--mr on a merged MR: refused" '[ $rc -ne 0 ] && grep -q merged "$T/out.txt" && [ ! -f .work/T9/state.env ]'
mr 10 feat/mr7 opened me release
start T10 --mr 10
check "--mr targeting another branch than BASE_BRANCH: refused" '[ $rc -ne 0 ] && grep -q release "$T/out.txt" && [ ! -f .work/T10/state.env ]'
mr 11 feat/mr7 opened me main 2
start T11 --mr 11
check "--mr from a fork: refused" '[ $rc -ne 0 ] && grep -qi fork "$T/out.txt" && [ ! -f .work/T11/state.env ]'
start T12 --mr 404
check "--mr that doesn't exist: refused" '[ $rc -ne 0 ] && [ ! -f .work/T12/state.env ]'
rm "$STUB/me"; start T14 --mr 7; echo me > "$STUB/me"
check "--mr when the glab user can't be looked up: refused, says to check glab auth" '[ $rc -ne 0 ] && grep -q "glab auth status" "$T/out.txt" && [ ! -f .work/T14/state.env ]'
start T13 --mr abc
check "--mr with a non-number: refused" '[ $rc -ne 0 ] && grep -q "number" "$T/out.txt"'
start T14 --mr
check "--mr without an iid: usage" '[ $rc -ne 0 ] && grep -q "usage" "$T/out.txt"'

# ---------- only a task id (#201, ADR 0010): requirements first, no branch yet ----------
home
heads() { git for-each-ref --format='%(refname) %(objectname)' refs/heads; }
before="$(heads)"
start B1
check "a bare start: a task state with no branch" '[ $rc -eq 0 ] && st state_branchless B1 && [ -d .work/B1/logs ]'
check "a bare start creates no branch and switches nothing" '[ "$(heads)" = "$before" ] && [ "$(git branch --show-current)" = main ]'
check "a bare start says the branch comes once the route is picked" 'grep -q "no branch yet" "$T/out.txt"'
start B1
check "a bare start again: fine, still no branch" '[ $rc -eq 0 ] && st state_branchless B1 && [ "$(heads)" = "$before" ]'
echo dirty >> a.txt
start B9
check "a bare start on a dirty tree: fine, it switches and commits nothing" '[ $rc -eq 0 ] && st state_branchless B9 && [ "$(git branch --show-current)" = main ]'
start B1 req
check "applying a route on a dirty tree: refused, the task keeps no branch" '[ $rc -eq 1 ] && grep -q "uncommitted changes" "$T/out.txt" && st state_branchless B1 && [ "$(heads)" = "$before" ]'
git checkout -q -- a.txt

start B1 req
check "applying the slug route: the branch is made and filled in" '[ $rc -eq 0 ] && [ "$(st state_branch B1)" = "feature/B1-req" ] && [ "$(git branch --show-current)" = feature/B1-req ] && [ "$(grep -c "^BRANCH=" .work/B1/state.env)" -eq 1 ] && [ -z "$(st state_adopted B1)" ]'
start B1
check "a bare start on a task that has a branch: fine, names it, switches nothing" '[ $rc -eq 0 ] && grep -q "feature/B1-req" "$T/out.txt" && [ "$(st state_branch B1)" = "feature/B1-req" ]'
home
start B2; start B2 --branch feat/mine
check "applying the --branch route: adopted, adopted-commits.md written" '[ $rc -eq 0 ] && [ "$(st state_branch B2)" = feat/mine ] && [ "$(st state_adopted B2)" = branch ] && grep -q "feat/mine 1" .work/B2/adopted-commits.md'
home
start B3; start B3 --mr 7
check "applying the --mr route: the MR's branch, ADOPTED=mr, adopted-mr.md" '[ $rc -eq 0 ] && [ "$(st state_branch B3)" = feat/mr7 ] && [ "$(st state_adopted B3)" = mr ] && [ -f .work/B3/adopted-mr.md ]'
home
start B4; start B4 --mr 8
check "applying --mr on a teammate's MR: refused, the task keeps no branch" '[ $rc -ne 0 ] && grep -q "/review-mr 8" "$T/out.txt" && st state_branchless B4'
start B4 --branch feat/split
check "applying --branch on a diverged branch: refused, the task keeps no branch" '[ $rc -ne 0 ] && grep -qi diverged "$T/out.txt" && st state_branchless B4 && [ "$(git branch --show-current)" = main ]'

# ---------- --branch-only (#202, ADR 0010): create and push a starting branch, nothing more ----------
home
base_sha() { git rev-parse origin/main; }
on_origin() { git ls-remote --heads origin "$1" | cut -f1; }
start O1 --branch-only
check "--branch-only alone: <prefix>/<task>, at origin/main" '[ $rc -eq 0 ] && [ "$(st state_branch O1)" = feature/O1 ] && [ "$(git rev-parse feature/O1)" = "$(base_sha)" ]'
check "--branch-only: pushed to origin at origin/main, tracking it" '[ "$(on_origin feature/O1)" = "$(base_sha)" ] && [ "$(git rev-parse --abbrev-ref feature/O1@{u})" = origin/feature/O1 ]'
check "--branch-only: BRANCH_ONLY=yes, not adopted, and you are on the branch" 'st state_branch_only O1 && [ -z "$(st state_adopted O1)" ] && [ "$(git branch --show-current)" = feature/O1 ]'
check "--branch-only: says Otto does nothing more, and how to clean up" 'grep -q "pushed" "$T/out.txt" && grep -q "/cleanup O1" "$T/out.txt"'
start O1 --branch-only
check "--branch-only again, the branch still at origin/main: fine" '[ $rc -eq 0 ] && st state_branch_only O1'
home
start O2 --branch-only export-csv
check "--branch-only <slug>: <prefix>/<task>-<slug>" '[ $rc -eq 0 ] && [ "$(st state_branch O2)" = feature/O2-export-csv ] && [ "$(on_origin feature/O2-export-csv)" = "$(base_sha)" ]'
home
start O3 --branch-only release/2.0
check "--branch-only <name with a slash>: that name, as given" '[ $rc -eq 0 ] && [ "$(st state_branch O3)" = release/2.0 ] && [ "$(on_origin release/2.0)" = "$(base_sha)" ] && st state_branch_only O3'
home
start O2 --branch-only other/name
check "--branch-only: a task already on another branch is refused" '[ $rc -ne 0 ] && grep -q feature/O2-export-csv "$T/out.txt" && [ -z "$(on_origin other/name)" ]'
heads() { git for-each-ref --format='%(refname) %(objectname)' refs/heads; }
for bad in "Bad_Name" "-x" "feat/\$(id)" "a b"; do
  before="$(heads)"; start O4 --branch-only "$bad"
  check "--branch-only '$bad': refused, nothing made" '[ $rc -ne 0 ] && [ ! -f .work/O4/state.env ] && [ "$(heads)" = "$before" ]'
done
BASE_BRANCH=release/base $S/start-task.sh O4 --branch-only release/base > "$T/out.txt" 2>&1; rc=$?
check "--branch-only: the base branch itself is refused" '[ $rc -ne 0 ] && grep -q "base branch" "$T/out.txt" && [ -z "$(on_origin release/base)" ] && [ ! -f .work/O4/state.env ]'
git branch -q feat/old "origin/main~1"
start O4 --branch-only feat/old
check "--branch-only: a local branch at another commit is refused" '[ $rc -ne 0 ] && grep -q "feat/old" "$T/out.txt" && [ -z "$(on_origin feat/old)" ] && [ ! -f .work/O4/state.env ] && [ "$(git branch --show-current)" = main ]'
remote_branch feat/taken 1; home
start O4 --branch-only feat/taken
check "--branch-only: a branch on origin at another commit is refused" '[ $rc -ne 0 ] && grep -q "feat/taken" "$T/out.txt" && ! git show-ref --verify --quiet refs/heads/feat/taken && [ ! -f .work/O4/state.env ]'
echo dirty >> a.txt
start O4 --branch-only
check "--branch-only on a dirty tree: refused, nothing pushed" '[ $rc -eq 1 ] && grep -q "uncommitted changes" "$T/out.txt" && [ -z "$(on_origin feature/O4)" ]'
git checkout -q -- a.txt
start O5; start O5 --branch-only
check "--branch-only as the route of a bare start: the branch filled in, BRANCH_ONLY=yes" '[ $rc -eq 0 ] && [ "$(st state_branch O5)" = feature/O5 ] && st state_branch_only O5 && [ "$(on_origin feature/O5)" = "$(base_sha)" ]'
home
start O1 --branch feature/O1
check "--branch on a branch-only task: adopted as usual, BRANCH_ONLY cleared" '[ $rc -eq 0 ] && [ "$(st state_adopted O1)" = branch ] && ! st state_branch_only O1'
home

# ---------- personal rules (#175, ADR 0009): refreshed at every task start ----------
home
COPY=.github/instructions/personal.instructions.md
mkdir -p "$T/home" "$T/sync"; printf '# Mine\n- Write MR titles in the imperative.\n' > "$T/sync/rules.md"
pstart() { HOME="$T/home" OTTO_PERSONAL_RULES="$1" $S/start-task.sh "${@:2}" > "$T/out.txt" 2>&1; rc=$?; }
pstart "$T/sync/rules.md" T20 personal
check "personal rules: start-task copies the master, with front matter and header (AC-2)" '[ $rc -eq 0 ] && [ "$(head -n3 "$COPY")" = "$(printf -- "---\napplyTo: \"**\"\n---")" ] && grep -qxF "Copied from $T/sync/rules.md by Otto; edit the master, this file is overwritten." "$COPY" && grep -qx -- "- Write MR titles in the imperative." "$COPY"'
check "personal rules: the copy is in .git/info/exclude, and the tree stays clean (AC-3)" 'grep -qx "/$COPY" "$(git rev-parse --git-path info/exclude)" && [ -z "$(git status --porcelain)" ]'
home; echo "- my hand edit" >> "$COPY"; echo "- Second rule." >> "$T/sync/rules.md"
pstart "$T/sync/rules.md" T20 personal
check "personal rules: a hand edit to the copy is overwritten at the next start (AC-2)" '[ $rc -eq 0 ] && ! grep -q "my hand edit" "$COPY" && grep -qx -- "- Second rule." "$COPY"'
check "personal rules: the exclude line is written once" '[ "$(grep -cx "/$COPY" "$(git rev-parse --git-path info/exclude)")" -eq 1 ]'
home; cp "$COPY" "$T/copy.kept"
pstart "$T/offline/rules.md" T20 personal
check "personal rules: a master that's set but missing warns with its path, keeps the copy, and the task still starts (AC-4)" '[ $rc -eq 0 ] && grep -q "$T/offline/rules.md" "$T/out.txt" && cmp -s "$COPY" "$T/copy.kept"'
home; rm -f "$COPY"
pstart "" T20 personal
check "personal rules: none configured and no fallback: no copy, no warning (AC-4)" '[ $rc -eq 0 ] && [ ! -e "$COPY" ] && ! grep -qi "personal rules" "$T/out.txt"'
home; mkdir -p "$T/home/.config/otto"; echo "- From the fallback." > "$T/home/.config/otto/AGENTS.md"
pstart "" T20 personal
check "personal rules: unset falls back to ~/.config/otto/AGENTS.md (AC-2)" '[ $rc -eq 0 ] && grep -qx -- "- From the fallback." "$COPY"'

# ---------- a ClickUp task URL in place of the id (#208) ----------
: > .agent.env
home; start "https://app.clickup.com/t/86u1abc" url-plain
check "a URL: https://app.clickup.com/t/<id> gives <id>, its work folder .work/<id>/" '[ $rc -eq 0 ] && [ -f .work/86u1abc/state.env ] && [ "$(st state_branch 86u1abc)" = feature/86u1abc-url-plain ] && [ "$(git branch --show-current)" = feature/86u1abc-url-plain ]'
check "... and says the id it took, first" '[ "$(head -n1 "$T/out.txt")" = "ClickUp task id: 86u1abc (from the URL)" ]'
check "... the URL is never in a name: no work folder or branch with clickup.com in it" '! ls .work | grep -q clickup && ! git branch --list "*clickup*" | grep -q .'
home; start "app.clickup.com/t/86u1def" url-nohttps
check "without https://: the same id" '[ $rc -eq 0 ] && [ "$(st state_branch 86u1def)" = feature/86u1def-url-nohttps ]'
home; start "http://app.clickup.com/t/86u1ghi" url-http
check "with http://: the same id" '[ $rc -eq 0 ] && [ "$(st state_branch 86u1ghi)" = feature/86u1ghi-url-http ]'
home; start "https://app.clickup.com/t/9012345/DEV-123" url-custom
check "/t/<team-id>/<CUSTOM-ID> gives the custom id, its work folder .work/DEV-123/" '[ $rc -eq 0 ] && [ -f .work/DEV-123/state.env ] && [ "$(st state_branch DEV-123)" = feature/DEV-123-url-custom ] && grep -q "ClickUp task id: DEV-123" "$T/out.txt"'
home; start "https://app.clickup.com/t/86u1jkl?comment=90&threadedComment=12#section" url-query
check "a query string and #fragment are ignored" '[ $rc -eq 0 ] && [ "$(st state_branch 86u1jkl)" = feature/86u1jkl-url-query ]'
home; start "https://app.clickup.com/t/9012345/DEV-124#x" url-custfrag
check "a fragment after a custom id is ignored" '[ $rc -eq 0 ] && [ "$(st state_branch DEV-124)" = feature/DEV-124-url-custfrag ]'
home; start "https://app.clickup.com/t/86u1mno/"
check "a trailing slash is fine; only the URL: a branchless task" '[ $rc -eq 0 ] && st state_branchless 86u1mno'
home; start "https://app.clickup.com/t/86u1pqr" --branch-only
check "a URL with --branch-only: the branch is named from the id" '[ $rc -eq 0 ] && [ "$(st state_branch 86u1pqr)" = feature/86u1pqr ] && git ls-remote --exit-code --heads origin feature/86u1pqr > /dev/null'
home
for bad in "https://app.clickup.com/9012345/v/li/901" "https://example.com/t/abc" "https://app.clickup.com/t/" "https://app.clickup.com/t/a/b/c" "https://app.clickup.com/t/ab%20c" "app.clickup.com.evil.test/t/abc" "ftp://app.clickup.com/t/abc" "https://sharing.clickup.com/t/abc"; do
  before="$(ls .work 2>/dev/null | sort | tr "\n" " ")"; br="$(git for-each-ref --format="%(refname)" refs/heads | tr "\n" " ")"
  start "$bad" bad-url
  check "an unknown URL is refused, showing the accepted forms, and creates nothing: $bad" '[ $rc -ne 0 ] && grep -q "app.clickup.com/t/<id>" "$T/out.txt" && grep -q "app.clickup.com/t/<team-id>/<CUSTOM-ID>" "$T/out.txt" && [ "$(ls .work 2>/dev/null | sort | tr "\n" " ")" = "$before" ] && [ "$(git for-each-ref --format="%(refname)" refs/heads | tr "\n" " ")" = "$br" ] && [ "$(git branch --show-current)" = main ]'
done
start 86u1stu bare-id
check "a bare id still works as before, and prints no id line" '[ $rc -eq 0 ] && [ "$(st state_branch 86u1stu)" = feature/86u1stu-bare-id ] && ! grep -q "ClickUp task id:" "$T/out.txt"'
home

# ---------- the ClickUp task: moved to CLICKUP_START_STATUS, you assigned (#205) ----------
# A fake ClickUp API (curl on PATH): the task is $CU/task.json, its list
# $CU/list.json, you are user 42. Each write is logged to $CU/writes.log and
# applied to task.json. $CU/fail-put makes every PUT answer HTTP 500.
CU="$T/cu"; mkdir -p "$CU" "$T/cbin"
cat > "$T/cbin/curl" <<EOF
#!/usr/bin/env bash
method=GET; body=""; prev=""
for a in "\$@"; do
  [ "\$prev" = -X ] && method="\$a"; [ "\$prev" = --data ] && body="\$a"; prev="\$a"
done
url="\${!#}"; path="\${url#*/api}"; path="\${path%%\\?*}"
echo "\$method \$path" >> "$CU/calls.log"
case "\$method \$path" in
  "GET /v2/user") printf '{"user":{"id":42,"username":"me"}}\n200' ;;
  "GET /v2/list/"*) cat "$CU/list.json"; printf '\n200' ;;
  "GET /v2/task/"*) cat "$CU/task.json"; printf '\n200' ;;
  "PUT /v2/task/"*)
    if [ -f "$CU/fail-put" ]; then printf '{"err":"boom"}\n500'; exit 0; fi
    echo "PUT \$path \$body" >> "$CU/writes.log"
    jq --argjson b "\$body" 'if \$b.status then .status = {status: \$b.status, type: "custom"} else . end
      | .assignees += [(\$b.assignees.add // [])[] | {id: .}]' "$CU/task.json" > "$CU/t" && mv "$CU/t" "$CU/task.json"
    cat "$CU/task.json"; printf '\n200' ;;
  *) printf '{"err":"unexpected"}\n404' ;;
esac
EOF
chmod +x "$T/cbin/curl"
printf '{"statuses":[{"status":"to do","orderindex":0,"type":"open"},{"status":"in progress","orderindex":1,"type":"custom"},{"status":"in review","orderindex":2,"type":"custom"},{"status":"blocked","orderindex":3,"type":"custom"},{"status":"done","orderindex":4,"type":"done"},{"status":"closed","orderindex":5,"type":"closed"}]}' > "$CU/list.json"
# task <status> <type> [assignee ids json]: a fresh task, and empty logs.
task() { jq -n --arg s "$1" --arg ty "$2" --argjson as "${3:-[7]}" '{id: "abc9", status: {status: $s, type: $ty}, list: {id: "L1"}, assignees: [$as[] | {id: .}]}' > "$CU/task.json"; : > "$CU/writes.log"; : > "$CU/calls.log"; rm -f "$CU/fail-put"; }
# cstart <args>: start-task.sh with the fake ClickUp and a token.
cstart() { home; PATH="$T/cbin:$PATH" CLICKUP_API_BASE=http://cu.test/api CLICKUP_API_TOKEN=pk_test start "$@"; }
writes() { cat "$CU/writes.log"; }
status_writes() { grep -c '"status"' "$CU/writes.log"; }
assign_writes() { grep -c '"assignees"' "$CU/writes.log"; }

: > .agent.env; task "to do" open
cstart C1 clickup-unset
check "CLICKUP_START_STATUS unset: no ClickUp call at all" '[ $rc -eq 0 ] && [ ! -s "$CU/calls.log" ]'
echo 'CLICKUP_START_STATUS=""' > .agent.env; cstart C1 clickup-unset
check "CLICKUP_START_STATUS empty: no ClickUp call at all" '[ $rc -eq 0 ] && [ ! -s "$CU/calls.log" ]'

echo 'CLICKUP_START_STATUS="in progress"' > .agent.env
task "to do" open; cstart C2 clickup-slug
check "a slug start: moves the task to in progress" '[ $rc -eq 0 ] && [ "$(status_writes)" -eq 1 ] && grep -q "\"status\":\"in progress\"" "$CU/writes.log" && grep -qi "in progress" "$T/out.txt"'
check "... and assigns you (user 42), adding only, never removing" '[ "$(assign_writes)" -eq 1 ] && grep -q "\"add\":\[42\]" "$CU/writes.log" && ! grep -q "\"rem\"" "$CU/writes.log"'
: > "$CU/writes.log"; cstart C2 clickup-slug
check "the same start again: no second move, no second assign, says it was left alone" '[ $rc -eq 0 ] && [ ! -s "$CU/writes.log" ] && grep -q "already at \"in progress\", left alone" "$T/out.txt"'

task "to do" open; cstart C3
check "a bare start (only the id, no branch yet): moves it too" '[ $rc -eq 0 ] && [ "$(status_writes)" -eq 1 ] && st state_branchless C3'
task "to do" open; remote_branch feat/c4; cstart C4 --branch feat/c4
check "--branch: moves it" '[ $rc -eq 0 ] && [ "$(status_writes)" -eq 1 ]'
task "to do" open; remote_branch feat/c5; mr 15 feat/c5; cstart C5 --mr 15
check "--mr: moves it" '[ $rc -eq 0 ] && [ "$(status_writes)" -eq 1 ]'
task "to do" open; cstart C6 --branch-only
check "--branch-only: moves it, though it fetches nothing" '[ $rc -eq 0 ] && [ "$(status_writes)" -eq 1 ] && st state_branch_only C6'

task "in review" custom; cstart C7 clickup-past
check "already past the start status (in review): left alone, says so, still assigned" '[ $rc -eq 0 ] && [ "$(status_writes)" -eq 0 ] && grep -q "already at \"in review\", left alone" "$T/out.txt" && [ "$(assign_writes)" -eq 1 ]'
task "to do" done; cstart C8 clickup-done
check "a task whose status type is done: never moved, even when its status comes first in the order" '[ $rc -eq 0 ] && [ "$(status_writes)" -eq 0 ] && grep -q "left alone" "$T/out.txt"'
task "to do" closed; cstart C9 clickup-closed
check "a task whose status type is closed: never moved, whatever the order" '[ $rc -eq 0 ] && [ "$(status_writes)" -eq 0 ] && grep -q "left alone" "$T/out.txt"'
task "to do" open '[7,42]'; cstart C10 clickup-mine
check "already an assignee: no assign write" '[ $rc -eq 0 ] && [ "$(assign_writes)" -eq 0 ] && [ "$(status_writes)" -eq 1 ]'

echo 'CLICKUP_START_STATUS="doing"' > .agent.env
task "to do" open; cstart C11 clickup-wrong
check "a wrong status name: warns, lists the real statuses, exit 0 with the branch made" '[ $rc -eq 0 ] && [ "$(st state_branch C11)" = feature/C11-clickup-wrong ] && grep -qi "warning" "$T/out.txt" && grep -q "\"doing\"" "$T/out.txt" && grep -q "to do, in progress, in review, blocked, done, closed" "$T/out.txt"'
check "... and still assigns you" '[ "$(assign_writes)" -eq 1 ] && [ "$(status_writes)" -eq 0 ]'

echo 'CLICKUP_START_STATUS="in progress"' > .agent.env
task "to do" open; touch "$CU/fail-put"; cstart C12 clickup-http
check "an HTTP error: warns, exit 0 with the branch made" '[ $rc -eq 0 ] && [ "$(st state_branch C12)" = feature/C12-clickup-http ] && grep -qi "warning" "$T/out.txt" && grep -q "500" "$T/out.txt"'
task "to do" open; home; PATH="$T/cbin:$PATH" CLICKUP_API_TOKEN= start C13 clickup-token
check "no token: warns, exit 0 with the branch made, no ClickUp call" '[ $rc -eq 0 ] && [ "$(st state_branch C13)" = feature/C13-clickup-token ] && grep -qi "warning" "$T/out.txt" && grep -q "CLICKUP_API_TOKEN" "$T/out.txt" && [ ! -s "$CU/calls.log" ]'

task "to do" open; st state_init_review mr-5 5
PATH="$T/cbin:$PATH" CLICKUP_API_TOKEN=pk_test $S/clickup.sh start mr-5 > "$T/out.txt" 2>&1; rc=$?
check "an MR review (mr-<iid>): refused, no ClickUp call (ADR 0003)" '[ $rc -ne 0 ] && grep -q "ADR 0003" "$T/out.txt" && [ ! -s "$CU/calls.log" ]'
task "to do" open; PATH="$T/cbin:$PATH" CLICKUP_API_TOKEN=pk_test $S/clickup.sh comment C3 "$T/out.txt" > "$T/out2.txt" 2>&1; rc=$?
check "a task with no branch yet: start is its one ClickUp write; comment is still refused" '[ $rc -ne 0 ] && grep -q "ADR 0010" "$T/out2.txt" && [ ! -s "$CU/writes.log" ]'

# ---------- clickup.sh status: the shipper's move to CLICKUP_REVIEW_STATUS, forward only (#225) ----------
# cstatus <args>: clickup.sh status on C2 (a task with a branch), with the fake ClickUp.
cstatus() { PATH="$T/cbin:$PATH" CLICKUP_API_BASE=http://cu.test/api CLICKUP_API_TOKEN=pk_test $S/clickup.sh status C2 "$@" > "$T/out.txt" 2>&1; rc=$?; }
echo 'CLICKUP_REVIEW_STATUS="in review"' > .agent.env
task "in progress" custom; cstatus
check "status: moves an in-progress task forward to in review" '[ $rc -eq 0 ] && [ "$(status_writes)" -eq 1 ] && grep -q "\"status\":\"in review\"" "$CU/writes.log" && grep -q "Moved ClickUp task C2 to \"in review\"" "$T/out.txt"'
task "in review" custom; cstatus
check "status: a task already in review (a re-ship): left alone, says so" '[ $rc -eq 0 ] && [ ! -s "$CU/writes.log" ] && grep -q "already at \"in review\", left alone" "$T/out.txt"'
task "blocked" custom; cstatus
check "status: a task past review (blocked, or QA): never moved backward" '[ $rc -eq 0 ] && [ ! -s "$CU/writes.log" ] && grep -q "already at \"blocked\", left alone" "$T/out.txt"'
task "done" done; cstatus
check "status: a done task is never reopened" '[ $rc -eq 0 ] && [ ! -s "$CU/writes.log" ] && grep -q "left alone" "$T/out.txt"'
task "to do" closed; cstatus
check "status: a closed task is never reopened, whatever the order" '[ $rc -eq 0 ] && [ ! -s "$CU/writes.log" ] && grep -q "left alone" "$T/out.txt"'
task "in progress" custom; cstatus done
check "status: an explicit status is refused with the usage, nothing sent" '[ $rc -eq 2 ] && grep -q "usage: clickup.sh status <task-id>" "$T/out.txt" && [ ! -s "$CU/calls.log" ]'
echo 'CLICKUP_REVIEW_STATUS=""' > .agent.env
task "in progress" custom; cstatus
check "status: CLICKUP_REVIEW_STATUS empty: no ClickUp call, exit 0" '[ $rc -eq 0 ] && [ ! -s "$CU/calls.log" ] && grep -q "CLICKUP_REVIEW_STATUS" "$T/out.txt"'
echo 'CLICKUP_REVIEW_STATUS="QA review"' > .agent.env
task "in progress" custom; cstatus
check "status: a status the list lacks: warns with the real statuses, exit 1, nothing written" '[ $rc -eq 1 ] && grep -qi "warning" "$T/out.txt" && grep -q "CLICKUP_REVIEW_STATUS" "$T/out.txt" && grep -q "to do, in progress, in review, blocked, done, closed" "$T/out.txt" && [ ! -s "$CU/writes.log" ]'


# ---------- clickup.sh id: ClickUp's id rules in one place, no token needed (#225) ----------
cid() { env -u CLICKUP_API_TOKEN PATH="$T/cbin:$PATH" $S/clickup.sh id "$1" > "$T/out.txt" 2>"$T/err.txt"; rc=$?; }
task "to do" open
cid 86u1abc
check "id: a plain id is printed as it is, with no token and no ClickUp call" '[ $rc -eq 0 ] && [ "$(cat "$T/out.txt")" = 86u1abc ] && [ ! -s "$CU/calls.log" ]'
cid "https://app.clickup.com/t/86u1abc?x=1#y"
check "id: app.clickup.com/t/<id> gives <id>, query and fragment ignored" '[ $rc -eq 0 ] && [ "$(cat "$T/out.txt")" = 86u1abc ]'
cid "app.clickup.com/t/9012345/DEV-123/"
check "id: app.clickup.com/t/<team-id>/<CUSTOM-ID> gives the custom id" '[ $rc -eq 0 ] && [ "$(cat "$T/out.txt")" = DEV-123 ]'
cid "https://example.com/t/abc"
check "id: an unknown URL is refused with the accepted forms on stderr, nothing on stdout" '[ $rc -eq 1 ] && [ ! -s "$T/out.txt" ] && grep -q "Not a ClickUp task URL" "$T/err.txt" && grep -q "app.clickup.com/t/<team-id>/<CUSTOM-ID>" "$T/err.txt" && [ ! -s "$CU/calls.log" ]'
check "start-task.sh holds no URL parsing of its own: it asks clickup.sh id" '! grep -q "app.clickup.com/t/" $S/start-task.sh && grep -q "clickup.sh\" id" $S/start-task.sh'

echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
