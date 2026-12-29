#!/usr/bin/env bash
# Tests the start of an MR review (scripts/agent/start-review.sh, ADR 0003) in
# a scratch repo with a local bare remote and the shared fake glab: which MRs it accepts,
# the review worktree at the MR's head (fork MRs too, through
# refs/merge-requests/<iid>/head), and that the user's own checkout is never
# touched.
# Usage: tests/test-start-review.sh     (exit 0 = all passed)
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(cd "$(mktemp -d)" && pwd -P)"; trap 'rm -rf "$T"' EXIT
. "$ROOT/tests/lib/portable.sh"
pass=0; fail=0
check() { if eval "$2"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $1"; sed 's/^/      /' "$T/out.txt" 2>/dev/null; fi; }
S=scripts/agent

# ---------- the shared fake glab (tests/lib/fake-glab): the forge's state in $STUB ----------
export STUB="$T/stub"; mkdir -p "$STUB"
NO_GLAB_PATH="$STUB:$PATH"                      # stubs only: as if glab weren't installed
export FAKE_FORGE="$STUB" PATH="$STUB:$ROOT/tests/lib/fake-glab:$PATH"
mr() { printf '{"iid":%s,"state":"%s","draft":%s,"target_branch":"%s","source_branch":"feature/86abc-export","title":"Export invoices","description":"Closes CU-86abc","web_url":"https://gitlab.test/mr/%s","author":{"username":"ann"}}\n' "$1" "$2" "${3:-false}" "${4:-main}" "$1" > "$STUB/mr-$1.json"; }
printf '[{"id":"c1","title":"feat: export","message":"feat: export\\n\\nRefs #86xyz"}]' > "$STUB/commits-7.json"

# ---------- scratch repo: the MR's commits live only under refs/merge-requests/ ----------
git init -q --bare -b main "$T/remote.git"
git init -q -b main "$T/proj"; cd "$T/proj"
git config user.email t@t; git config user.name t
git remote add origin "$T/remote.git"
mkdir -p scripts; cp -r "$ROOT/payload/scripts/agent" scripts/
printf '.work/\n.agent.env\n' > .gitignore
echo one > a.txt; git add -A; git commit -qm init; git push -q origin main
# mr_push <iid> <text>: a commit on top of main, published only as the MR's head
# (as GitLab does for a fork MR); prints nothing, leaves the checkout on main.
mr_push() {
  git -C "$T/proj" worktree add -q --detach "$T/fork" "${3:-main}" 2>/dev/null
  echo "$2" > "$T/fork/a.txt"; git -C "$T/fork" commit -qam "$2"
  git -C "$T/fork" push -q origin "HEAD:refs/merge-requests/$1/head" --force
  git -C "$T/fork" rev-parse HEAD > "$T/head-$1"
  git -C "$T/proj" worktree remove --force "$T/fork"
}
st() { bash -c 'source scripts/agent/config.sh; "$@"' _ "$@" 2>&1; }
WT="$(dirname "$(st review_worktree mr-7)")"   # the folder config.sh puts review worktrees in
WTS="${WT##*/}"
review() { $S/start-review.sh "$@" > "$T/out.txt" 2>&1; rc=$?; }

mr_push 7 seven

# ---------- refused: merged, closed, unknown, bad arguments ----------
mr 7 merged; review 7
check "a merged MR is refused, nothing created" '[ $rc -eq 1 ] && grep -q "MR !7 is merged" "$T/out.txt" && [ ! -e .work/mr-7 ] && [ ! -e "$WT/mr-7" ]'
mr 7 closed; review 7
check "a closed MR is refused, nothing created" '[ $rc -eq 1 ] && grep -q "MR !7 is closed" "$T/out.txt" && [ ! -e .work/mr-7 ] && [ ! -e "$WT/mr-7" ]'
mr 7 locked; review 7
check "a locked MR is refused: only open MRs" '[ $rc -eq 1 ] && grep -q "MR !7 is locked: only open MRs" "$T/out.txt" && [ ! -e .work/mr-7 ]'
jq 'del(.target_branch)' "$STUB/mr-7.json" > "$T/m" && mv "$T/m" "$STUB/mr-7.json"; review 7
check "an MR without a target branch is refused, nothing created" '[ $rc -eq 1 ] && grep -q "Could not read MR !7" "$T/out.txt" && grep -q "no target branch" "$T/out.txt" && [ ! -e .work/mr-7 ]'
review 99
check "an MR glab can't find is refused, with glab's message" '[ $rc -eq 1 ] && grep -q "Could not read MR !99" "$T/out.txt" && grep -q "404" "$T/out.txt" && [ ! -e .work/mr-99 ]'
review
check "no iid: usage, status 1" '[ $rc -ne 0 ] && grep -q "usage: start-review.sh <mr-iid> \[clickup-task-id\]" "$T/out.txt"'
review '!7'
check "an iid that isn't a number is refused" '[ $rc -eq 1 ] && grep -q "MR iid must be a number" "$T/out.txt" && [ ! -e ".work/mr-!7" ]'

# ---------- a draft, with a dirty checkout on the user's own branch ----------
git switch -q -c feature/mine
echo mine > a.txt; echo new > untracked.txt                # uncommitted work
echo review-env > .env; echo .env >> .git/info/exclude      # the user's untracked .env
mr 7 opened true; review 7 86abc
check "a draft MR is accepted" '[ $rc -eq 0 ]'
check "the review worktree is at the MR head (a fork MR, fetched by its ref)" '[ "$(git -C "$WT/mr-7" rev-parse HEAD)" = "$(cat "$T/head-7")" ]'
wts="$(git worktree list)"
check "git knows the worktree" 'grep -q "$WTS/mr-7" <<<"$wts"'
check "the review worktree gets the main checkout's untracked .env" '[ "$(cat "$WT/mr-7/.env")" = review-env ]'
check "a dirty checkout doesn't block it, and is left as it was" '[ "$(cat a.txt)" = mine ] && [ -f untracked.txt ]'
check "the user stays on their branch at their commit" '[ "$(git branch --show-current)" = feature/mine ] && [ "$(git rev-parse HEAD)" = "$(git rev-parse main)" ]'
check "the task state is an MR review of !7" '[ "$(st state_kind mr-7)" = MR_REVIEW ] && [ "$(st state_mr_iid mr-7)" = 7 ]'
check "the MR's target branch is stored and fetched" '[ "$(st state_target_branch mr-7)" = main ] && git rev-parse -q --verify refs/remotes/origin/main >/dev/null'
check "the MR's details and commit messages are saved for the spec lookup" 'jq -e ".title == \"Export invoices\" and .description == \"Closes CU-86abc\" and .source_branch == \"feature/86abc-export\" and .web_url == \"https://gitlab.test/mr/7\" and (.commits[0].message | test(\"#86xyz\"))" .work/mr-7/mr.json >/dev/null'
check "the ClickUp id passed at the start is stored" '[ "$(st state_clickup_id mr-7)" = 86abc ]'
check "it says where the worktree and work folder are" 'grep -q "$WT/mr-7" "$T/out.txt" && grep -q "Work folder: .work/mr-7" "$T/out.txt"'

# ---------- personal rules (#175, ADR 0009): refreshed at every review start ----------
COPY=.github/instructions/personal.instructions.md
mkdir -p "$T/home" "$T/sync"; echo "- Review rule one." > "$T/sync/rules.md"
HOME="$T/home" OTTO_PERSONAL_RULES="$T/sync/rules.md" $S/start-review.sh 7 86abc > "$T/out.txt" 2>&1; rc=$?
check "personal rules: start-review copies the master into the main checkout (AC-2)" '[ $rc -eq 0 ] && grep -qxF "Copied from $T/sync/rules.md by Otto; edit the master, this file is overwritten." "$COPY" && grep -qx -- "- Review rule one." "$COPY"'
check "personal rules: the copy is git-excluded (AC-3)" 'grep -qx "/$COPY" "$(git rev-parse --git-path info/exclude)" && git check-ignore -q "$COPY"'
echo "- hand edit" >> "$COPY"
HOME="$T/home" OTTO_PERSONAL_RULES="$T/sync/rules.md" $S/start-review.sh 7 86abc > "$T/out.txt" 2>&1; rc=$?
check "personal rules: a hand edit is overwritten at the next review start (AC-2)" '[ $rc -eq 0 ] && ! grep -q "hand edit" "$COPY"'
cp "$COPY" "$T/copy.kept"
HOME="$T/home" OTTO_PERSONAL_RULES="$T/gone/rules.md" $S/start-review.sh 7 86abc > "$T/out.txt" 2>&1; rc=$?
check "personal rules: a missing master warns with its path and keeps the copy (AC-4)" '[ $rc -eq 0 ] && grep -q "$T/gone/rules.md" "$T/out.txt" && cmp -s "$COPY" "$T/copy.kept"'
rm -f "$COPY"

# ---------- a second run: the author pushed again ----------
mr_push 7 seven-again "$(cat "$T/head-7")"
review 7
check "a second run moves the worktree to the new head" '[ $rc -eq 0 ] && [ "$(git -C "$WT/mr-7" rev-parse HEAD)" = "$(cat "$T/head-7")" ]'
check "a second run without an id keeps the stored one" '[ "$(st state_clickup_id mr-7)" = 86abc ]'
check "a second run leaves the user's checkout alone" '[ "$(git branch --show-current)" = feature/mine ] && [ "$(cat a.txt)" = mine ]'
review 7 86xyz
check "an id passed on a later run replaces the stored one" '[ $rc -eq 0 ] && [ "$(st state_clickup_id mr-7)" = 86xyz ]'
check "the worktree is still the only one for !7" '[ "$(git worktree list | grep -c "$WTS/mr-7")" -eq 1 ]'

# ---------- a worktree folder removed by hand ----------
rm -rf "$WT/mr-7"
review 7
check "a worktree deleted by hand is made again" '[ $rc -eq 0 ] && [ "$(git -C "$WT/mr-7" rev-parse HEAD)" = "$(cat "$T/head-7")" ]'
rm -rf "$WT/mr-7"; mkdir -p "$WT/mr-7"
review 7
check "an empty folder left in its place is made a worktree again" '[ $rc -eq 0 ] && [ -f "$WT/mr-7/.git" ] && [ "$(git -C "$WT/mr-7" rev-parse HEAD)" = "$(cat "$T/head-7")" ]'

# ---------- set-review-spec.sh: the ClickUp id given at the spec stop ----------
spec() { $S/set-review-spec.sh "$@" > "$T/out.txt" 2>&1; rc=$?; }
spec 7 86new
check "set-review-spec.sh stores the id" '[ $rc -eq 0 ] && [ "$(st state_clickup_id mr-7)" = 86new ]'
check "set-review-spec.sh leaves the worktree where it was" '[ "$(git -C "$WT/mr-7" rev-parse HEAD)" = "$(cat "$T/head-7")" ]'
spec 7 'CU-86 x'
check "set-review-spec.sh refuses an id with spaces" '[ $rc -eq 1 ] && grep -q "ClickUp id" "$T/out.txt" && [ "$(st state_clickup_id mr-7)" = 86new ]'
spec 8 86abc
check "set-review-spec.sh needs a started review" '[ $rc -eq 1 ] && grep -q "/review-mr 8" "$T/out.txt" && [ ! -e .work/mr-8 ]'

# ---------- clickup.sh in an MR review: the stored id, read only ----------
cat > "$STUB/curl" <<'EOF'
#!/usr/bin/env bash
url="${@: -1}"; echo "$url" >> "$STUB/curl.log"
case "$url" in
  */comment*) printf '{"comments":[]}\n200' ;;
  */task/*) printf '{"id":"86new","name":"Export","url":"https://app.clickup.com/t/86new"}\n200' ;;
  *) printf '{}\n200' ;;
esac
EOF
chmod +x "$STUB/curl"; : > "$STUB/curl.log"
cu() { CLICKUP_API_TOKEN=pk_test $S/clickup.sh "$@" > "$T/out.txt" 2>&1; rc=$?; }
cu fetch mr-7
check "clickup.sh fetch mr-<iid> fetches the stored ClickUp id" '[ $rc -eq 0 ] && grep -q "/v2/task/86new?" "$STUB/curl.log" && ! grep -q "mr-7" "$STUB/curl.log"'
check "... into the review's own work folder" 'grep -q "^# Export" .work/mr-7/clickup/task.md && [ ! -e .work/86new ]'
: > "$STUB/curl.log"; echo note > "$T/note.txt"
for w in "comment mr-7 $T/note.txt" "status mr-7" "attach mr-7 $T/note.txt"; do
  cu $w
  check "clickup.sh ${w%% *} in an MR review: refused, nothing sent" '[ $rc -eq 1 ] && grep -q "An MR review never writes to ClickUp" "$T/out.txt" && [ ! -s "$STUB/curl.log" ]'
done

# ---------- a delivery task is not an MR review ----------
git stash -q -u; git switch -q main
printf 'LINT_CMD=\nTYPECHECK_CMD=\nUNIT_CMD=\nINTEGRATION_CMD=\nE2E_CMD=\n' > .agent.env
$S/start-task.sh T1 gate > "$T/out.txt" 2>&1
check "a task started with start-task.sh still reads as delivery" '[ "$(st state_kind T1)" = DELIVERY ]'
mkdir -p .work/mr-5; cp .work/T1/state.env .work/mr-5/state.env
spec 5 86abc
check "set-review-spec.sh refuses a delivery task" '[ $rc -eq 1 ] && grep -q "No MR review of !5 yet" "$T/out.txt" && ! grep -q CLICKUP_ID .work/mr-5/state.env'

# ---------- dependencies in the review worktree (#80) ----------
# The user's checkout has installed dependencies for its lockfile. INSTALL_CMD
# is a stub that records where it ran and how often.
git switch -q main   # start-task.sh switched to T1's branch
echo '{"lock":1}' > package-lock.json; git add package-lock.json; git commit -qm lock; git push -q origin main
mkdir -p node_modules/dep; echo main > node_modules/dep/index.js
# vendor/ as Composer lays it out (#168): the autoloader and bin proxies find the
# project root from their own location, symlinks resolved, as PHP's __DIR__ does.
mkdir -p vendor/pkg vendor/composer vendor/bin; echo main > vendor/pkg/src.php; echo '<?php' > vendor/autoload.php
echo 'cd -P "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P' > vendor/composer/root.sh
echo 'cd -P "$(dirname "$0")/../.." && pwd -P' > vendor/bin/root
printf 'node_modules/\nvendor/\n' >> .git/info/exclude
cat > .agent.env <<'EOF'
LINT_CMD='pwd > "$STUB/lint-dir"; [ -f node_modules/dep/index.js ]'
TYPECHECK_CMD=
UNIT_CMD='false'
INTEGRATION_CMD=
E2E_CMD=
INSTALL_CMD='pwd >> "$STUB/installs"; mkdir -p node_modules/dep vendor/pkg && echo fresh > node_modules/dep/index.js && echo fresh > vendor/pkg/src.php'
EOF
: > "$STUB/installs"
mr_push 11 eleven main
mr 11 opened; review 11
check "same lockfile: node_modules is linked from the main checkout, no install" '[ $rc -eq 0 ] && [ -L "$WT/mr-11/node_modules" ] && [ "$(cat "$WT/mr-11/node_modules/dep/index.js")" = main ] && [ ! -s "$STUB/installs" ]'
check "it says the dependencies are linked" 'grep -q "Dependencies: linked" "$T/out.txt"'
R11="$(cd "$WT/mr-11" && pwd -P)"
check "same lockfile: vendor/ is the worktree's own folder, its packages linked from the main checkout (#168)" '[ -d "$WT/mr-11/vendor" ] && [ ! -L "$WT/mr-11/vendor" ] && [ -L "$WT/mr-11/vendor/pkg" ] && [ "$(cat "$WT/mr-11/vendor/pkg/src.php")" = main ]'
check "same lockfile: Composer's autoloader finds the review worktree as the project root (#168)" '[ "$(bash "$WT/mr-11/vendor/composer/root.sh")" = "$R11" ]'
check "same lockfile: so do vendor/bin's proxies (#168)" '[ "$(bash "$WT/mr-11/vendor/bin/root")" = "$R11" ]'
review 11
check "the same lockfile again: vendor/ is set up the same way, the main checkout's untouched" '[ $rc -eq 0 ] && [ -L "$WT/mr-11/vendor/pkg" ] && [ "$(bash "$WT/mr-11/vendor/composer/root.sh")" = "$R11" ] && [ ! -L vendor/pkg ] && [ "$(bash vendor/composer/root.sh)" = "$(pwd -P)" ]'

# the author changes the lockfile
git -C "$T/proj" worktree add -q --detach "$T/fork" "$(cat "$T/head-11")"
echo '{"lock":2}' > "$T/fork/package-lock.json"; git -C "$T/fork" commit -qam "bump dep"
git -C "$T/fork" push -q origin "HEAD:refs/merge-requests/11/head" --force; git -C "$T/proj" worktree remove --force "$T/fork"
review 11
check "a changed lockfile: INSTALL_CMD runs in the worktree, the link is replaced" '[ $rc -eq 0 ] && [ "$(cat "$STUB/installs")" = "$WT/mr-11" ] && [ ! -L "$WT/mr-11/node_modules" ] && [ "$(cat "$WT/mr-11/node_modules/dep/index.js")" = fresh ]'
check "the main checkout's node_modules is untouched" '[ ! -L node_modules ] && [ "$(cat node_modules/dep/index.js)" = main ]'
check "a changed lockfile: the install never writes through vendor/'s package links (#168)" '[ ! -L "$WT/mr-11/vendor/pkg" ] && [ "$(cat "$WT/mr-11/vendor/pkg/src.php")" = fresh ] && [ "$(cat vendor/pkg/src.php)" = main ]'
check "the install log is kept" 'grep -q "Dependencies: installed" "$T/out.txt" && [ -f .work/mr-11/logs/install.log ]'
review 11
check "the same lockfile again: no second install" '[ $rc -eq 0 ] && [ "$(wc -l < "$STUB/installs")" -eq 1 ]'
sedi "s|^INSTALL_CMD=.*|INSTALL_CMD='echo npm ERR boom; exit 3'|" .agent.env
echo '{"lock":3}' > "$T/lock3"
git -C "$T/proj" worktree add -q --detach "$T/fork" "$(git -C "$WT/mr-11" rev-parse HEAD)"
cp "$T/lock3" "$T/fork/package-lock.json"; git -C "$T/fork" commit -qam "bump again"
git -C "$T/fork" push -q origin "HEAD:refs/merge-requests/11/head" --force; git -C "$T/proj" worktree remove --force "$T/fork"
review 11
check "a failed install stops the review, pointing at its log" '[ $rc -eq 1 ] && grep -q "INSTALL_CMD failed" "$T/out.txt" && grep -q ".work/mr-11/logs/install.log" "$T/out.txt"'
cu fetch mr-11
check "clickup.sh fetch for a review with no ClickUp id says how to set one" '[ $rc -eq 1 ] && grep -q "No ClickUp task for mr-11 yet" "$T/out.txt" && grep -q "set-review-spec.sh 11 <clickup-id>" "$T/out.txt"'

# ---------- run-checks.sh in an MR review: the worktree, no verified commit ----------
sedi "s|^INSTALL_CMD=.*|INSTALL_CMD='true'|" .agent.env
$S/run-checks.sh mr-11 all > "$T/out.txt" 2>&1; rc=$?
check "run-checks.sh runs an MR review's checks in its worktree" '[ "$(cat "$STUB/lint-dir")" = "$WT/mr-11" ] && grep -q "^PASS  lint" "$T/out.txt"'
check "a failing check still fails the run" '[ $rc -eq 1 ] && grep -q "^FAIL  unit" "$T/out.txt"'
sedi "s|^UNIT_CMD=.*|UNIT_CMD=true|" .agent.env
$S/run-checks.sh mr-11 all > "$T/out.txt" 2>&1; rc=$?
check "a passing full run records no verified commit in an MR review" '[ $rc -eq 0 ] && [ ! -e .work/mr-11/verified-head ] && ! grep -q "^VERIFIED" "$T/out.txt"'
check "it says which commit it checked" 'grep -q "^CHECKED $(git -C "$WT/mr-11" rev-parse HEAD)" "$T/out.txt"'
$S/run-checks.sh T1 lint > "$T/out.txt" 2>&1
check "a delivery task's checks still run in the main checkout" '[ "$(cat "$STUB/lint-dir")" = "$PWD" ]'

# ---------- --done: cleanup-task.sh, once the MR is merged or closed (#87, #132) ----------
review 11 --done
check "--done on an open MR: refused, the worktree stays" '[ $rc -eq 1 ] && grep -q "MR !11 is opened" "$T/out.txt" && [ -e "$WT/mr-11" ] && [ -d .work/mr-11 ]'
mr 11 merged; review 11 --done
wts="$(git worktree list)"
check "--done removes the review worktree" '[ $rc -eq 0 ] && [ ! -e "$WT/mr-11" ] && ! grep -q "$WTS/mr-11" <<<"$wts"'
check "--done removes the work folder too" '[ ! -e .work/mr-11 ]'
check "--done says what it removed" 'grep -q "Removed the review worktree of !11" "$T/out.txt" && grep -q "Removed .work/mr-11" "$T/out.txt"'
mr 7 closed; review 7 --done
check "--done never touches the main checkout's node_modules or vendor (the worktree linked to them)" '[ $rc -eq 0 ] && [ "$(cat node_modules/dep/index.js)" = main ] && [ "$(cat vendor/pkg/src.php)" = main ] && [ -f vendor/composer/root.sh ] && [ -f vendor/bin/root ] && [ -f vendor/autoload.php ]'
review 11 --done
check "--done again: no such task any more, exit 1" '[ $rc -eq 1 ] && grep -q "No task mr-11" "$T/out.txt"'
review 7 --keep
check "an unknown option is refused" '[ $rc -eq 1 ] && grep -q "usage" "$T/out.txt"'

echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
