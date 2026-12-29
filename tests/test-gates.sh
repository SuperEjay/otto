#!/usr/bin/env bash
# Tests the push gates in a scratch repo with a local bare remote and the shared
# fake glab: the ship gate's rules (called directly), that push-branch, create-mr and
# upload-evidence go through it, re-fetching the same Duo review isn't a new round,
# and the scripts treat state.env as data.
# Usage: tests/test-gates.sh     (exit 0 = all passed)
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
. "$ROOT/tests/lib/portable.sh"
pass=0; fail=0
check() { if eval "$2"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $1"; cat "$T/out.txt" 2>/dev/null | sed 's/^/      /'; fi; }
S=scripts/agent

# ---------- the shared fake glab (tests/lib/fake-glab): the forge's state in $STUB ----------
# The MR create-mr.sh opens is !7; its threads are discussions-7.json.
export STUB="$T/stub"; mkdir -p "$STUB"; echo me > "$STUB/me"; echo 7 > "$STUB/next-iid"
export FAKE_FORGE="$STUB" PATH="$ROOT/tests/lib/fake-glab:$PATH"
# discs <id>:<author>[,<author>...]: one thread per argument, its notes by those
# authors in order (each note with its own id). "me" is the glab user.
discs() { jq -n --args '[$ARGS.positional[] | split(":") as [$id, $who] | {id: $id, notes: [$who | split(",") | to_entries[] | {id: "\($id)-n\(.key)", resolvable: true, resolved: false, author: {username: .value}, body: "note by \(.value)", position: {new_path: "a.txt", new_line: 1, head_sha: "sha-\($id)"}}]}]' "$@" > "$STUB/discussions-7.json"; }
threads() { jq -n --args '[$ARGS.positional[] | {id: ., notes: [{resolvable: true, resolved: false, author: {username: "duo"}, body: "fix it", position: {new_path: "a.txt", new_line: 1, head_sha: "sha-\(.)"}}]}]' "$@" > "$STUB/discussions-7.json"; }

# ---------- scratch repo ----------
git init -q --bare -b main "$T/remote.git"
git init -q -b main "$T/proj"; cd "$T/proj"
git config user.email t@t; git config user.name t
git remote add origin "$T/remote.git"
mkdir -p scripts; cp -r "$ROOT/payload/scripts/agent" scripts/
printf '.work/\n.agent.env\n' > .gitignore
echo one > a.txt; git add -A; git commit -qm init; git push -q origin main
env_with() { printf 'LINT_CMD=true\nTYPECHECK_CMD=true\nUNIT_CMD=%s\nINTEGRATION_CMD=\nE2E_CMD=\nDUO_USERNAMES=duo\nMAX_REVIEW_ROUNDS=2\n' "$1" > .agent.env; }
env_with true
$S/start-task.sh T1 gate > "$T/out.txt" 2>&1
W=.work/T1

# ---------- run-checks records the verified commit ----------
$S/run-checks.sh T1 fast > "$T/out.txt" 2>&1
check "fast run records nothing" '[ ! -f $W/verified-head ]'
$S/run-checks.sh T1 all > "$T/out.txt" 2>&1
check "full passing run records HEAD" '[ "$(cat $W/verified-head)" = "$(git rev-parse HEAD)" ] && grep -q "^VERIFIED" "$T/out.txt"'
echo dirty >> a.txt
$S/run-checks.sh T1 all > "$T/out.txt" 2>&1
check "dirty tree is not recorded" '[ ! -f $W/verified-head ] && grep -q "uncommitted" "$T/out.txt"'
git checkout -q -- a.txt
$S/run-checks.sh T1 lint types unit integration e2e > "$T/out.txt" 2>&1
check "listing every check counts as full" '[ -f $W/verified-head ]'
env_with false
$S/run-checks.sh T1 all > "$T/out.txt" 2>&1
check "failing full run clears it" '[ ! -f $W/verified-head ]'
env_with true

# ---------- e2e without Playwright is skipped, not failed (#112, ADR 0005) ----------
# e2e_cmd: E2E_CMD as config.sh resolves it here; "<unset>" if it isn't set at all.
e2e_cmd() { bash -c 'source scripts/agent/config.sh; printf "%s" "${E2E_CMD-<unset>}"'; }
printf 'LINT_CMD=true\nTYPECHECK_CMD=true\nUNIT_CMD=true\nINTEGRATION_CMD=\n' > .agent.env
check "no package.json, E2E_CMD not set: empty" '[ -z "$(e2e_cmd)" ]'
echo '{"devDependencies":{"vitest":"^3.0.0"}}' > package.json
check "package.json without @playwright/test: empty" '[ -z "$(e2e_cmd)" ]'
$S/run-checks.sh T1 all > "$T/out.txt" 2>&1
check "run-checks all without Playwright: SKIP e2e, VERIFIED" '[ $? -eq 0 ] && grep -q "^SKIP  e2e" "$T/out.txt" && grep -q "^VERIFIED" "$T/out.txt"'
echo '{"devDependencies":{"@playwright/test":"^1.50.0"}}' > package.json
check "package.json with @playwright/test: Playwright" '[ "$(e2e_cmd)" = "npx playwright test --reporter=line" ]'
echo 'E2E_CMD="npm run e2e"' >> .agent.env
check "an explicit E2E_CMD wins" '[ "$(e2e_cmd)" = "npm run e2e" ]'
sedi '/^E2E_CMD=/d' .agent.env; echo 'E2E_CMD=' >> .agent.env
check "an explicit empty E2E_CMD wins over @playwright/test" '[ -z "$(e2e_cmd)" ]'
rm package.json; rm -f $W/verified-head; env_with true

# ---------- evidence without Playwright (#114) ----------
mkdir -p $W/evidence; echo keep > $W/evidence/APPROVED
$S/capture-evidence.sh T1 > "$T/out.txt" 2>&1; rc=$?
check "capture-evidence without @playwright/test: exit 3, says to use Text evidence" '[ $rc -eq 3 ] && grep -q "No Playwright" "$T/out.txt" && grep -q "Text evidence" "$T/out.txt"'
check "capture-evidence without Playwright: an earlier approval is kept" '[ -f $W/evidence/APPROVED ]'
rm -f $W/evidence/APPROVED

# ---------- ship gate: the rules, called directly ----------
gate() { bash -c 'source scripts/agent/config.sh; source scripts/agent/ship-gate.sh; gate_require "$@"' _ "$@" > "$T/out.txt" 2>&1; }
approve() { bash -c 'source scripts/agent/config.sh; source scripts/agent/evidence-lib.sh; approval_write T1 AC-1.md' > /dev/null; }
mkdir -p $W/evidence; printf -- '- AC-1 · `AC-1.md` · works\n' > $W/evidence/evidence.md; echo ok > $W/evidence/AC-1.md

# verified <task>: the verified commit, as the ship gate tells the router (gate_verified).
verified() { v="$(bash -c 'source scripts/agent/config.sh; source scripts/agent/ship-gate.sh; gate_verified "$1"' _ "$1" 2> "$T/out.txt")"; vrc=$?; }
echo two >> a.txt; git commit -qam "slice 1"
verified T1
check "gate_verified: no verified commit yet, nothing, status 0" '[ $vrc -eq 0 ] && [ -z "$v" ]'
gate T1 push
check "gate: push refused without a verified commit" '[ $? -ne 0 ] && grep -q "No verified commit" "$T/out.txt"'
$S/run-checks.sh T1 all > /dev/null 2>&1
verified T1
check "gate_verified: the commit the full run verified" '[ $vrc -eq 0 ] && [ "$v" = "$(git rev-parse HEAD)" ]'
gate T1 push
check "gate: verified commit may be pushed" '[ $? -eq 0 ]'
echo three >> a.txt; git commit -qam "unverified"
verified T1
check "gate_verified: still the verified commit, not HEAD, after a new commit" '[ "$v" = "$(git rev-parse HEAD~1)" ]'
gate T1 push
check "gate: push refused with commits after verification" '[ $? -ne 0 ] && grep -q "1 commit(s) since" "$T/out.txt"'
$S/run-checks.sh T1 all > /dev/null 2>&1
git switch -q -c other
gate T1 push
check "gate: push refused on another branch" '[ $? -ne 0 ] && grep -q "expected feature/T1-gate" "$T/out.txt"'
git switch -q feature/T1-gate
gate T1 new-mr
check "gate: new MR refused without evidence approval" '[ $? -ne 0 ] && grep -q "not approved" "$T/out.txt"'
approve
echo four >> a.txt; git commit -qam "after approval"; $S/run-checks.sh T1 all > /dev/null 2>&1
gate T1 new-mr
check "gate: new MR refused when evidence is from an older commit" '[ $? -ne 0 ] && grep -q "approved at commit" "$T/out.txt"'
approve
gate T1 new-mr
check "gate: new MR allowed with evidence approved at the verified commit" '[ $? -eq 0 ]'
# A screenshot the user saved by hand, listed in the manifest, is approved like any other file.
printf -- '- AC-1 · `AC-1.md` · works\n- AC-2 · `AC-2-dialog.png` · export dialog (saved by hand)\n' > $W/evidence/evidence.md
printf 'PNG' > $W/evidence/AC-2-dialog.png
bash -c 'source scripts/agent/config.sh; source scripts/agent/evidence-lib.sh; approval_write T1 AC-1.md AC-2-dialog.png' > /dev/null
gate T1 new-mr
check "gate: a hand-saved PNG in the manifest is approved and passes the gate (#114)" '[ $? -eq 0 ] && grep -q "AC-2-dialog.png" $W/evidence/APPROVED'
printf -- '- AC-1 · `AC-1.md` · works\n' > $W/evidence/evidence.md; rm -f $W/evidence/AC-2-dialog.png; approve
echo changed > $W/evidence/AC-1.md
gate T1 new-mr
check "gate: new MR refused when an approved file changed" '[ $? -ne 0 ] && grep -q "changed after approval" "$T/out.txt"'
echo ok > $W/evidence/AC-1.md
{ echo "# approved 2026-01-01T00:00:00Z by t at commit $(git rev-parse --short HEAD)"   # the v1.1.0 format
  echo "$(sha256sum $W/evidence/evidence.md | cut -d' ' -f1)  evidence.md"
  echo "$(sha256sum $W/evidence/AC-1.md | cut -d' ' -f1)  AC-1.md"; } > $W/evidence/APPROVED
gate T1 new-mr
check "gate: short-sha approvals (v1.1.0 format) still match" '[ $? -eq 0 ]'
gate T1 deploy
check "gate: unknown action is refused" '[ $? -eq 2 ]'

# ---------- evidence-lib: the commit is an argument, APPROVED has one owner (#224) ----------
# ev <function> <args>: call an evidence-lib function; its output in $T/out.txt.
ev() { bash -c 'source scripts/agent/config.sh; source scripts/agent/evidence-lib.sh; "$@"' _ "$@" > "$T/out.txt" 2>&1; }
approve; at="$(git rev-parse HEAD)"
git commit -q --allow-empty -m "after the approval"
ev approval_verify T1 "$at"
check "approval_verify <task> <commit>: the approved commit passes while HEAD has moved" '[ $? -eq 0 ] && grep -qx AC-1.md "$T/out.txt"'
ev approval_verify T1
check "approval_verify <task>: judges HEAD by default, refused once it moved" '[ $? -ne 0 ] && grep -q "approved at commit" "$T/out.txt"'
ev approval_verify T1 HEAD
check "approval_verify <task> <commit>: a commit that isn't the approved one is refused" '[ $? -ne 0 ] && grep -q "approved at commit" "$T/out.txt"'
export HEAD_REF="$at"; ev approval_verify T1; rc=$?; unset HEAD_REF
check "approval_verify reads no HEAD_REF from the environment" '[ $rc -ne 0 ]'
git reset -q --keep "$at"
ev approval_id T1
check "approval_id: the sha256 of APPROVED, the id UPLOADED is keyed on" '[ $? -eq 0 ] && [ "$(cat "$T/out.txt")" = "$(sha256sum $W/evidence/APPROVED | cut -d" " -f1)" ]'
cp $W/evidence/APPROVED "$T/copy"; echo other > "$T/other"
ev approval_copied T1 "$T/copy"
check "approval_copied: a byte copy of APPROVED (an UPLOADED from before #213) is recognised" '[ $? -eq 0 ]'
ev approval_copied T1 "$T/other"
check "approval_copied: any other file isn't" '[ $? -ne 0 ]'
ev approval_copied T1 "$T/missing"
check "approval_copied: a missing file isn't" '[ $? -ne 0 ]'
mv $W/evidence/APPROVED "$T/approved.keep"
ev approval_id T1
check "approval_id with no approval: fails, prints nothing on stdout" '[ $? -ne 0 ]'
ev approval_copied T1 "$T/copy"
check "approval_copied with no approval: fails" '[ $? -ne 0 ]'
mv "$T/approved.keep" $W/evidence/APPROVED
check "upload-evidence.sh doesn't know the APPROVED file: evidence-lib owns it (#224)" '! grep -q APPROVED $S/upload-evidence.sh'

# ---------- approve-evidence.sh: the user's terminal approval, no checkboxes (#212) ----------
# ae <args> [answer]: approve-evidence.sh T1 <args> in a terminal (script gives it one), typing <answer>.
ae() { local answer="$1"; shift; tty_run "$S/approve-evidence.sh T1 $([ $# -eq 0 ] || printf '%q ' "$@")" "$answer" > "$T/out.txt" 2>&1; aerc=$?; }
approved_files() { grep -v '^#' $W/evidence/APPROVED | awk '{print $2}' | tr '\n' ' '; }
printf -- '# Evidence: T1\n- AC-1 · `AC-1.md` · works\n- AC-2 · `AC-2-dialog.png` · export dialog\n\n## Not captured\n- AC-3: covered by `tests/a.test.ts`\n' > $W/evidence/evidence.md
printf 'PNG' > $W/evidence/AC-2-dialog.png; rm -f $W/evidence/APPROVED
$S/approve-evidence.sh T1 < /dev/null > "$T/out.txt" 2>&1
check "approve-evidence.sh needs a terminal" '[ $? -ne 0 ] && grep -q "needs a person" "$T/out.txt" && [ ! -f $W/evidence/APPROVED ]'
ae no
check "approve-evidence.sh without typing approve: nothing recorded" '[ $aerc -ne 0 ] && [ ! -f $W/evidence/APPROVED ]'
ae approve
check "approve-evidence.sh: every item approved, no checkboxes needed; a Not captured note isn't an item" '[ $aerc -eq 0 ] && [ "$(approved_files)" = "evidence.md AC-1.md AC-2-dialog.png " ]'
ae approve --without AC-2
check "approve-evidence.sh --without AC-2: AC-2 left out, shown as not approved" '[ $aerc -eq 0 ] && [ "$(approved_files)" = "evidence.md AC-1.md " ] && grep -q "✗ AC-2-dialog.png" "$T/out.txt"'
rm -f $W/evidence/APPROVED; ae approve --without AC-7
check "approve-evidence.sh --without an id not in the manifest: refused before asking, nothing recorded" '[ $aerc -ne 0 ] && grep -q "AC-7" "$T/out.txt" && [ ! -f $W/evidence/APPROVED ]'
ae approve --with AC-2
check "approve-evidence.sh with an unknown option: usage, nothing recorded" '[ $aerc -ne 0 ] && grep -q "usage" "$T/out.txt" && [ ! -f $W/evidence/APPROVED ]'
printf -- '# Evidence: T1\n- [ ] AC-1 · `AC-1.md` · works\n- [x]  AC-2  ·  `AC-2-dialog.png`  ·  export dialog\n' > $W/evidence/evidence.md
ae approve --without ac-1
check "a manifest from before #212 (checkboxes): the marks mean nothing, --without decides" '[ $aerc -eq 0 ] && [ "$(approved_files)" = "evidence.md AC-2-dialog.png " ]'
printf -- '- AC-1 · `AC-1.md` · works\n' > $W/evidence/evidence.md; rm -f $W/evidence/AC-2-dialog.png; approve

# ---------- the scripts go through the gate ----------
echo five >> a.txt; git commit -qam "slice 2"
$S/push-branch.sh T1 > "$T/out.txt" 2>&1
check "push-branch refuses an unverified commit" '[ $? -ne 0 ] && ! git ls-remote --exit-code origin feature/T1-gate >/dev/null'
$S/run-checks.sh T1 all > /dev/null 2>&1
$S/push-branch.sh T1 > "$T/out.txt" 2>&1
check "push-branch pushes the verified commit" '[ $? -eq 0 ] && [ "$(git ls-remote origin feature/T1-gate | cut -f1)" = "$(git rev-parse HEAD)" ]'
printf '# feat: gate [T1]\n\nbody\n' > $W/mr.md
rm -f $W/evidence/APPROVED
$S/create-mr.sh T1 > "$T/out.txt" 2>&1
check "create-mr refuses a new MR without evidence approval" '[ $? -ne 0 ] && [ ! -f "$STUB/mr-7.json" ] && [ ! -s "$STUB/writes.log" ]'
approve
$S/upload-evidence.sh T1 --check > "$T/out.txt" 2>&1
check "upload-evidence --check accepts the approval" '[ $? -eq 0 ] && grep -q "valid: 1 file" "$T/out.txt"'
$S/create-mr.sh T1 > "$T/out.txt" 2>&1
check "MR created at the verified, approved commit, assigned to you (#150)" '[ $? -eq 0 ] && [ "$(cat "$STUB/writes.log")" = $'"'"'create !7\nassign !7'"'"' ] && [ "$(jq -r .source_branch "$STUB/mr-7.json")" = feature/T1-gate ] && [ "$(jq -c "[.assignees[].username]" "$STUB/mr-7.json")" = "[\"me\"]" ] && grep -q "^MR_IID=7$" $W/state.env'
echo six >> a.txt; git commit -qam "duo fix"
$S/create-mr.sh T1 > "$T/out.txt" 2>&1
check "MR update refused before re-verification" '[ $? -ne 0 ]'
$S/run-checks.sh T1 all > /dev/null 2>&1
$S/create-mr.sh T1 > "$T/out.txt" 2>&1
check "MR update allowed once re-verified (no new evidence needed); you're already assigned, no assign write" '[ $? -eq 0 ] && grep -q "^Updated" "$T/out.txt" && [ "$(tail -n1 "$STUB/writes.log")" = "update !7" ]'
jq '.assignees = [{id: 5, username: "ann"}]' "$STUB/mr-7.json" > "$T/m" && mv "$T/m" "$STUB/mr-7.json"
$S/create-mr.sh T1 > "$T/out.txt" 2>&1
check "MR update: someone else assigned, kept" '[ $? -eq 0 ] && [ "$(jq -c "[.assignees[].username]" "$STUB/mr-7.json")" = "[\"ann\"]" ] && [ "$(tail -n1 "$STUB/writes.log")" = "update !7" ]'
jq '.assignees = []' "$STUB/mr-7.json" > "$T/m" && mv "$T/m" "$STUB/mr-7.json"
$S/create-mr.sh T1 > "$T/out.txt" 2>&1
check "MR update: no assignees (an adopted or pre-v2.6.1 MR), you're assigned" '[ $? -eq 0 ] && [ "$(jq -c "[.assignees[].username]" "$STUB/mr-7.json")" = "[\"me\"]" ] && [ "$(tail -n1 "$STUB/writes.log")" = "assign !7" ]'
jq '.assignees = []' "$STUB/mr-7.json" > "$T/m" && mv "$T/m" "$STUB/mr-7.json"
mv "$STUB/me" "$T/me"
$S/create-mr.sh T1 > "$T/out.txt" 2>&1
check "MR update: assigning fails, still updated, warns, exit 0" '[ $? -eq 0 ] && grep -q "^Updated" "$T/out.txt" && grep -qi "warning: couldn.t assign MR !7 to you" "$T/out.txt" && [ "$(jq -c .assignees "$STUB/mr-7.json")" = "[]" ]'
mv "$T/me" "$STUB/me"

# ---------- Duo review rounds ----------
threads d1 d2
$S/fetch-duo-review.sh T1 > "$T/out.txt" 2>&1
check "first fetch is round 1" 'grep -q "^Round 1: 2 " "$T/out.txt"'
check "review.json keeps new_line and the commit each thread was made on (head_sha)" 'jq -e "map([.new_line, .head_sha]) == [[1,\"sha-d1\"],[1,\"sha-d2\"]]" $W/review.json >/dev/null'
$S/fetch-duo-review.sh T1 > "$T/out.txt" 2>&1
check "same threads again stay round 1" 'grep -q "^Round 1: 2 .*not a new round" "$T/out.txt" && grep -q "^REVIEW_ROUND=1$" $W/state.env'
threads d2 d3
$S/fetch-duo-review.sh T1 > "$T/out.txt" 2>&1
check "new threads are round 2" 'grep -q "^Round 2: 2 " "$T/out.txt"'
threads d4
echo MAX_REVIEW_ROUNDS=99 >> $W/state.env   # state.env is data: it can't lift the limit
$S/fetch-duo-review.sh T1 > "$T/out.txt" 2>&1
check "round 3 refused at MAX_REVIEW_ROUNDS=2, even with MAX_REVIEW_ROUNDS=99 in state.env" '[ $? -eq 3 ] && jq -e "map(.id) == [\"d2\",\"d3\"]" $W/review.json >/dev/null'
$S/fetch-duo-review.sh T1 --force > "$T/out.txt" 2>&1
check "--force goes past the limit" 'grep -q "^Round 3: 1 " "$T/out.txt"'

# ---------- threads you already answered (#98) ----------
discs d4:duo,me
$S/fetch-duo-review.sh T1 > "$T/out.txt" 2>&1
check "your reply is the last note: skipped, nothing new, no round (even at the limit)" '[ $? -eq 0 ] && grep -q "^1 thread(s) already answered by you, skipped" "$T/out.txt" && grep -q "^Nothing new since round 3" "$T/out.txt" && grep -q "^REVIEW_ROUND=3$" $W/state.env && jq -e ". == []" $W/review.json >/dev/null'
sedi 's/^DUO_USERNAMES=.*/DUO_USERNAMES=/' .agent.env
discs d4:duo,me d5:me
$S/fetch-duo-review.sh T1 > "$T/out.txt" 2>&1
check "a thread you started yourself counts as answered" '[ $? -eq 0 ] && grep -q "^2 thread(s) already answered by you, skipped" "$T/out.txt" && grep -q "^REVIEW_ROUND=3$" $W/state.env'
env_with true
discs d4:duo,me,duo
$S/fetch-duo-review.sh T1 > "$T/out.txt" 2>&1
check "Duo wrote after your reply: the thread is back, a new round (refused at the limit)" '[ $? -eq 3 ] && grep -q "^REVIEW_ROUND=3$" $W/state.env'
$S/fetch-duo-review.sh T1 --force > "$T/out.txt" 2>&1
check "... and with --force it is round 4" '[ $? -eq 0 ] && grep -q "^Round 4: 1 " "$T/out.txt" && jq -e "map(.id) == [\"d4\"]" $W/review.json >/dev/null'
discs d4:duo,me,duo d6:duo,me
$S/fetch-duo-review.sh T1 > "$T/out.txt" 2>&1
check "an unanswered thread with no new note, plus an answered one: same round, nothing new" '[ $? -eq 0 ] && grep -q "^Round 4: 1 .*not a new round" "$T/out.txt" && grep -q "^Nothing new since round 4" "$T/out.txt" && grep -q "^1 thread(s) already answered" "$T/out.txt" && grep -q "^REVIEW_ROUND=4$" $W/state.env'
check "the seen set is recorded readably: each thread and its last note" 'grep -qx "REVIEW_SEEN=d4:d4-n2" $W/state.env'
# A task in a Duo round before #106 recorded REVIEW_IDS (one cksum per thread and
# last note): upgrading must not make the same threads a new round.
grep -v "^REVIEW_SEEN=" $W/state.env > "$T/s"; echo "REVIEW_IDS=$(printf '%s' d4:d4-n2 | cksum | cut -d' ' -f1)" >> "$T/s"; mv "$T/s" $W/state.env
$S/fetch-duo-review.sh T1 > "$T/out.txt" 2>&1
check "upgraded from REVIEW_IDS: the same threads are no new round (#106)" '[ $? -eq 0 ] && grep -q "^Nothing new since round 4" "$T/out.txt" && grep -q "^REVIEW_ROUND=4$" $W/state.env'
discs d4:duo,me,duo,duo
$S/fetch-duo-review.sh T1 --force > "$T/out.txt" 2>&1
check "... and the next round writes REVIEW_SEEN and drops REVIEW_IDS" '[ $? -eq 0 ] && grep -q "^Round 5: 1 " "$T/out.txt" && grep -qx "REVIEW_SEEN=d4:d4-n3" $W/state.env && ! grep -q "^REVIEW_IDS=" $W/state.env'
# A task in a Duo round on v2.1.0 recorded REVIEW_IDS as one cksum over the
# sorted thread ids (as jq -r printed them): the same threads are no new round.
grep -v "^REVIEW_SEEN=" $W/state.env > "$T/s"; echo "REVIEW_IDS=$(printf 'd4\n' | cksum | cut -d' ' -f1)" >> "$T/s"; mv "$T/s" $W/state.env
$S/fetch-duo-review.sh T1 > "$T/out.txt" 2>&1
check "upgraded from v2.1.0's REVIEW_IDS: the same threads are no new round" '[ $? -eq 0 ] && grep -q "^Nothing new since round 5" "$T/out.txt" && grep -q "^REVIEW_ROUND=5$" $W/state.env'
mv "$STUB/me" "$STUB/me.off"
$S/fetch-duo-review.sh T1 > "$T/out.txt" 2>&1; rc=$?
check "the glab user can't be looked up: the fetch fails (not a round-limit exit), the round is untouched" '[ $rc -ne 0 ] && [ $rc -ne 3 ] && grep -qi "glab user" "$T/out.txt" && grep -q "^REVIEW_ROUND=5$" $W/state.env'
mv "$STUB/me.off" "$STUB/me"
# A finished MR: no review to fetch, the cleanup instead (#132).
cp "$STUB/mr-7.json" "$T/mr7.keep"
for st in merged closed; do
  jq --arg s "$st" '.state = $s' "$T/mr7.keep" > "$STUB/mr-7.json"
  $S/fetch-duo-review.sh T1 > "$T/out.txt" 2>&1; rc=$?
  check "a $st MR: refused with the /cleanup command, the round untouched" '[ $rc -eq 1 ] && grep -q "MR !7 is $st" "$T/out.txt" && grep -q "/cleanup T1" "$T/out.txt" && grep -q "^REVIEW_ROUND=5$" $W/state.env'
done
cp "$T/mr7.keep" "$STUB/mr-7.json"
# ---------- an MR review's threads: every author, no round (ADR 0003) ----------
# Discussions from Duo, a person, a resolved one, a system note and a plain
# (unresolvable) comment.
jq -n '[
  {id: "t1", notes: [{resolvable: true, resolved: false, author: {username: "duo"}, body: "duo says", position: {new_path: "a.txt", new_line: 1}},
                     {author: {username: "ann"}, body: "agreed"}]},
  {id: "t2", notes: [{resolvable: true, resolved: false, author: {username: "ann"}, body: "ann asks"}]},
  {id: "t3", notes: [{resolvable: true, resolved: true, author: {username: "bob"}, body: "done"}]},
  {id: "t4", notes: [{system: true, resolvable: false, author: {username: "ann"}, body: "added 1 commit"}]},
  {id: "t5", notes: [{resolvable: false, author: {username: "bob"}, body: "looks fine overall"}]}
]' > "$STUB/discussions-7.json"
bash -c 'source scripts/agent/config.sh; state_init_review mr-7 7'
cp $W/state.env "$T/delivery-state"
$S/fetch-duo-review.sh mr-7 > "$T/out.txt" 2>&1
check "MR review: every author's open threads go to threads.json, Duo's too" '[ $? -eq 0 ] && jq -e "map(.id) == [\"t1\",\"t2\",\"t5\"]" .work/mr-7/threads.json >/dev/null'
check "MR review: DUO_USERNAMES doesn't filter them" 'jq -e "map(.author) | index(\"ann\")" .work/mr-7/threads.json >/dev/null'
check "MR review: replies and the position are kept" 'jq -e ".[0].replies[0].author == \"ann\" and .[0].file == \"a.txt\" and .[0].line == 1" .work/mr-7/threads.json >/dev/null'
check "MR review: no review round counted, no review.json" '! grep -q "^REVIEW_" .work/mr-7/state.env && [ ! -e .work/mr-7/review.json ]'
check "MR review: it says how many and where, with no round" 'grep -q "^3 open thread(s) from every author in .work/mr-7/threads.json" "$T/out.txt" && ! grep -q "Round" "$T/out.txt"'
$S/fetch-duo-review.sh mr-7 > "$T/out.txt" 2>&1
check "MR review: fetching again still counts nothing" '[ $? -eq 0 ] && ! grep -q "^REVIEW_" .work/mr-7/state.env'
check "MR review: the delivery task's round is untouched" 'cmp -s $W/state.env "$T/delivery-state"'

$S/review-signals.sh T1 --mark-reviewed > "$T/out.txt" 2>&1
check "review-signals --mark-reviewed records HEAD" '[ $? -eq 0 ] && grep -qx "REVIEWED_SHA=$(git rev-parse HEAD)" $W/state.env'

# ---------- task state is data, never run ----------
# start-task.sh refuses such a slug now (#226), but an MR's source branch comes
# from the forge unchecked, so the scripts must still treat it as data.
$S/start-task.sh T2 'x$(touch${IFS}pwned)' > "$T/out.txt" 2>&1
check "start-task.sh refuses a slug with \$(...), making no task" '[ $? -ne 0 ] && [ ! -e pwned ] && [ ! -d .work/T2 ]'
b='feature/T2-x$(touch${IFS}pwned)'; git switch -q -c "$b" origin/main
$S/start-task.sh T2 > /dev/null 2>&1; bash -c 'source scripts/agent/config.sh; state_set_branch T2 "$1"' _ "$b"
$S/push-branch.sh T2 > "$T/out.txt" 2>&1
check "a branch name with \$(...) isn't run by the scripts" '[ ! -e pwned ] && grep -q "No verified commit for T2" "$T/out.txt"'
$S/fetch-duo-review.sh T2 > "$T/out.txt" 2>&1
check "no MR yet: the shared message" '[ $? -eq 1 ] && grep -qx "No MR for T2 yet (no MR_IID in .work/T2/state.env). Run scripts/agent/create-mr.sh T2 first." "$T/out.txt"'

# ---------- only the ship gate knows where the verified commit is kept ----------
# The guard (hooks/) names the file only to protect it from agents.
hits="$(cd "$ROOT/payload/scripts/agent" && grep -n "verified-head" *.sh | grep -v "^ship-gate.sh:" | grep -vE "^[^:]+:[0-9]+:[[:space:]]*#")"
check "no script but ship-gate.sh reads verified-head (the router asks gate_verified)" '[ -z "$hits" ] || { echo "$hits" > "$T/out.txt"; false; }'

# ---------- the leak gate (#174): workflow words never leave the machine ----------
# pushed <sha>: origin's feature/T1-gate is at <sha>.
pushed() { [ "$(git ls-remote origin feature/T1-gate | cut -f1)" = "$1" ]; }
git switch -q feature/T1-gate
git fetch -q origin; git reset -q --hard origin/feature/T1-gate; before="$(git rev-parse HEAD)"
printf 'see AC-1 for this\n' >> a.txt; git commit -qam "feat: total"; $S/run-checks.sh T1 all > /dev/null 2>&1
$S/push-branch.sh T1 > "$T/out.txt" 2>&1
check "AC-2: a workflow word in an added line: push refused, the file and line shown" '[ $? -ne 0 ] && pushed "$before" && grep -q "^Not pushing: workflow words" "$T/out.txt" && grep -q "a.txt:$(($(wc -l < a.txt)))  \\\\bAC-\[0-9\]  see AC-1 for this" "$T/out.txt" && grep -qF "waive-leak.sh T1" "$T/out.txt"'
$S/create-mr.sh T1 > "$T/out.txt" 2>&1
check "AC-2: create-mr goes through the same gate" '[ $? -ne 0 ] && pushed "$before" && grep -q "^Not pushing: workflow words" "$T/out.txt"'
git reset -q --hard "$before"
printf 'more\n' >> a.txt; git commit -qam "feat: total, as plan.md says"; $S/run-checks.sh T1 all > /dev/null 2>&1
$S/push-branch.sh T1 > "$T/out.txt" 2>&1
check "AC-2: a workflow word in a commit message: refused, the commit shown" '[ $? -ne 0 ] && pushed "$before" && grep -q "commit $(git rev-parse --short HEAD)  plan\\\\.md" "$T/out.txt"'
git reset -q --hard "$before"
printf 'const base = "http://localhost:3000"\n' > c.txt; git add c.txt; git commit -qm "feat: base url"; $S/run-checks.sh T1 all > /dev/null 2>&1
$S/push-branch.sh T1 > "$T/out.txt" 2>&1
check "AC-3: localhost: in code passes the push gate" '[ $? -eq 0 ] && pushed "$(git rev-parse HEAD)"'
# A slug is lowercase (#226), so the workflow word comes in an adopted branch name.
git branch -q feature/T3-AC-4-total origin/main; $S/start-task.sh T3 --branch feature/T3-AC-4-total > /dev/null 2>&1; $S/run-checks.sh T3 all > /dev/null 2>&1
$S/push-branch.sh T3 > "$T/out.txt" 2>&1
check "AC-2: a workflow word in the branch name: refused" '[ $? -ne 0 ] && grep -q "branch name  \\\\bAC-\[0-9\]  feature/T3-AC-4-total" "$T/out.txt" && ! git ls-remote --exit-code origin feature/T3-AC-4-total > /dev/null'
git switch -q feature/T1-gate

# Posted text: the MR title and description, ClickUp comments, uploaded evidence.
git fetch -q origin; git reset -q --hard origin/feature/T1-gate; $S/run-checks.sh T1 all > /dev/null 2>&1
: > "$STUB/writes.log"; at="$(git rev-parse HEAD)"; printf 'x\n' >> a.txt; git commit -qam "feat: more"; $S/run-checks.sh T1 all > /dev/null 2>&1
printf '# feat: gate [T1]\n\nTry it on http://localhost:3000/cart.\n' > $W/mr.md
$S/create-mr.sh T1 > "$T/out.txt" 2>&1
check "AC-3: localhost: in the MR description: refused, nothing pushed or written" '[ $? -ne 0 ] && grep -q "^Not posting" "$T/out.txt" && grep -qF "localhost:" "$T/out.txt" && pushed "$at" && [ ! -s "$STUB/writes.log" ]'
printf '# feat: gate for AC-1 [T1]\n\nbody\n' > $W/mr.md
$S/create-mr.sh T1 > "$T/out.txt" 2>&1
check "a workflow word in the MR title: refused" '[ $? -ne 0 ] && grep -q "mr.md:1" "$T/out.txt" && pushed "$at"'
printf '# feat: gate [T1]\n\nbody\n' > $W/mr.md

# A fake curl: logs each call and keeps the last --data body (posted.json). An
# upload answers its file's url (#213), or HTTP 500 for the file named in
# CURL_FAIL, or no url with CURL_NO_URL set; anything else answers {"id":"cu1"}.
mkdir -p "$T/bin"
cat > "$T/bin/curl" <<STUBEOF
#!/usr/bin/env bash
echo "\$*" >> "$T/curl.log"
f=""; prev=""
for a in "\$@"; do
  case "\$a" in attachment=@*) f="\$(basename "\${a#attachment=@}")" ;; esac
  [ "\$prev" = --data ] && printf '%s' "\$a" > "$T/posted.json"
  prev="\$a"
done
if [ -n "\$f" ]; then
  if [ "\$f" = "\${CURL_FAIL:-}" ]; then printf '{"err":"boom"}\n500'; exit 0; fi
  if [ -n "\${CURL_NO_URL:-}" ]; then printf '{"id":"a1"}\n200'; exit 0; fi
  printf '{"id":"a1","url":"https://files.test/%s"}\n200' "\$f"; exit 0
fi
printf '{"id":"cu1"}\n200'
STUBEOF
chmod +x "$T/bin/curl"
cu() { : > "$T/curl.log"; rm -f "$T/posted.json"; PATH="$T/bin:$PATH" CLICKUP_API_TOKEN=x CURL_FAIL="${CURL_FAIL:-}" CURL_NO_URL="${CURL_NO_URL:-}" "$@" > "$T/out.txt" 2>&1; }
printf 'Works on localhost:3000 now.\n' > "$T/comment.md"
cu $S/clickup.sh comment T1 "$T/comment.md"
check "localhost: in a ClickUp comment: refused, nothing sent" '[ $? -ne 0 ] && grep -q "^Not posting" "$T/out.txt" && [ ! -s "$T/curl.log" ]'
printf 'Works now.\n' > "$T/comment.md"
cu $S/clickup.sh comment T1 "$T/comment.md"
check "a clean ClickUp comment is sent" '[ $? -eq 0 ] && grep -q "/comment" "$T/curl.log"'
# clickup.sh attach (#182): agents can run it directly, so it checks text files itself.
printf 'ok\n' > "$T/clean.txt"; printf 'Seen on localhost:3000\n' > "$T/leaky.txt"; printf '\211PNG\r\n\032\n\000\000localhost:\n' > "$T/shot.png"
cu $S/clickup.sh attach T1 "$T/leaky.txt"
check "#182: attach with localhost: in a text file: refused, the hit shown, nothing sent" '[ $? -ne 0 ] && grep -q "^Not posting" "$T/out.txt" && grep -q "leaky.txt:1" "$T/out.txt" && grep -qF "waive-leak.sh T1" "$T/out.txt" && [ ! -s "$T/curl.log" ]'
cu $S/clickup.sh attach T1 "$T/clean.txt" "$T/leaky.txt"
check "#182: attach with a hit in the second file: nothing uploaded, not even the first" '[ $? -ne 0 ] && ! grep -q "/attachment" "$T/curl.log"'
cu $S/clickup.sh attach T1 "$T/clean.txt" "$T/shot.png"
check "#182: attach uploads a clean text file and a binary file unscanned" '[ $? -eq 0 ] && [ "$(grep -c "/attachment" "$T/curl.log")" -eq 2 ]'
printf '%s\tleak:localhost:\tan example URL\t2026-12-03T00:00:00Z\n' "$(git rev-parse HEAD)" >> $W/waivers
cu $S/clickup.sh attach T1 "$T/leaky.txt"
check "#182: a waived pattern lets the attached file through" '[ $? -eq 0 ] && grep -q "/attachment" "$T/curl.log"'
grep -v $'\tleak:localhost:\t' $W/waivers > "$T/w" || true; mv "$T/w" $W/waivers
cu $S/clickup.sh attach T1 --record "$T/rec" "$T/shot.png"
check "#213: attach --record keeps each upload's url: file, tab, url" '[ $? -eq 0 ] && [ "$(cat "$T/rec")" = "$(printf "shot.png\thttps://files.test/shot.png")" ]'

# ---------- the ClickUp comment: plain words, approved screenshots linked (#213) ----------
CC=$W/clickup-comment.md; UP=$W/evidence/UPLOADED
posted() { jq -r .comment_text "$T/posted.json"; }
n_uploads() { grep -c "/attachment" "$T/curl.log"; }
n_comments() { grep -c "/comment" "$T/curl.log"; }
printf -- '- AC-1 · `AC-1.md` · works\n- AC-2 · `export-dialog.png` · the dialog\n- AC-3 · `saved.JPG` · hand-saved\n- AC-4 · `left-out.png` · left out\n' > $W/evidence/evidence.md
echo ok > $W/evidence/AC-1.md; printf PNG > $W/evidence/export-dialog.png; printf JPG > $W/evidence/saved.JPG; printf PNG > $W/evidence/left-out.png
ae approve --without AC-4
rm -f $CC; cu $S/upload-evidence.sh T1
check "no clickup-comment.md: refused, names it, nothing sent" '[ $? -ne 0 ] && grep -q "clickup-comment.md" "$T/out.txt" && [ ! -s "$T/curl.log" ]'
cat > $CC <<'EOF'
**Action Taken**
- Invoices can be exported as a CSV file from localhost:3000.

**Tested Scenarios**
- ✅ The export dialog opens from the invoice list ([screenshot](evidence/export-dialog.png))
- ✅ A screenshot saved by hand ([screenshot](evidence/saved.JPG))
- ✅ An empty list still exports ([screenshot](evidence/left-out.png))
- ✅ The API returns a header row ([screenshot](evidence/AC-1.md))

Merge request: <mr-link>
EOF
cu $S/upload-evidence.sh T1
check "the comment has localhost: refused before any upload, nothing sent" '[ $? -ne 0 ] && grep -q "^Not posting" "$T/out.txt" && [ ! -s "$T/curl.log" ]'
sedi 's/ from localhost:3000//' $CC
CURL_FAIL=saved.JPG cu $S/upload-evidence.sh T1
check "an upload fails: no comment posted, says so" '[ $? -ne 0 ] && ! grep -q "/comment" "$T/curl.log" && grep -qi "no comment" "$T/out.txt"'
check "... the upload that worked kept its url in UPLOADED" 'grep -qxF "$(printf "export-dialog.png\thttps://files.test/export-dialog.png")" $UP'
check "only approved images are uploaded: never .md evidence, never a file left out" '! grep -q "AC-1.md\|left-out.png" "$T/curl.log"'
cu $S/upload-evidence.sh T1
check "re-run: uploads only what's missing, reusing the saved url" '[ $? -eq 0 ] && [ "$(n_uploads)" -eq 1 ] && grep -q "saved.JPG" "$T/curl.log"'
check "... and posts exactly one comment" '[ "$(n_comments)" -eq 1 ]'
check "the comment links each screenshot under its scenario" 'posted | grep -qxF -- "- ✅ The export dialog opens from the invoice list ([screenshot](https://files.test/export-dialog.png))" && posted | grep -qxF -- "- ✅ A screenshot saved by hand ([screenshot](https://files.test/saved.JPG))"'
check "a screenshot left out, or text evidence: its scenario stays, with no link" 'posted | grep -qxF -- "- ✅ An empty list still exports" && posted | grep -qxF -- "- ✅ The API returns a header row"'
check "the MR link is filled in from GitLab, and no local path is left" 'posted | grep -qxF "Merge request: https://gitlab.test/mr/7" && ! posted | grep -q "evidence/\|<mr-link>"'
check "UPLOADED records every url, and that the comment was posted" 'grep -qxF "$(printf "saved.JPG\thttps://files.test/saved.JPG")" $UP && grep -q "^# posted " $UP'
cu $S/upload-evidence.sh T1
check "re-run after posting: no second upload, no second comment" '[ $? -eq 0 ] && [ "$(n_uploads)" -eq 0 ] && [ "$(n_comments)" -eq 0 ]'
ae approve --without AC-4
CURL_NO_URL=1 cu $S/upload-evidence.sh T1
check "ClickUp returns no url: refused with a message, no broken link posted" '[ $? -ne 0 ] && grep -qi "no url" "$T/out.txt" && ! grep -q "/comment" "$T/curl.log"'
cu $S/upload-evidence.sh T1
check "... the next run uploads them again and posts" '[ $? -eq 0 ] && [ "$(n_comments)" -eq 1 ]'

# ---------- a task with no branch yet publishes nothing (#201, ADR 0010) ----------
# Only fetching and analysing requirements: no push, no MR, no ClickUp write.
$S/start-task.sh N1 > "$T/out.txt" 2>&1
mkdir -p .work/N1/evidence; echo ok > .work/N1/evidence/AC-1.md
: > "$STUB/writes.log"; remote_before="$(git ls-remote origin)"
for s in push-branch create-mr upload-evidence; do
  cu $S/$s.sh N1
  check "no branch: $s.sh refuses through state_branch, nothing sent" '[ $? -ne 0 ] && grep -q "^Task N1 has no branch yet" "$T/out.txt" && [ ! -s "$T/curl.log" ] && [ ! -s "$STUB/writes.log" ] && [ "$(git ls-remote origin)" = "$remote_before" ]'
done
echo hello > "$T/note.md"
for w in "comment N1 $T/note.md" "status N1" "attach N1 $T/note.md"; do
  cu $S/clickup.sh $w
  check "no branch: clickup.sh ${w%% *} refused, nothing sent" '[ $? -ne 0 ] && grep -q "no branch yet" "$T/out.txt" && [ ! -s "$T/curl.log" ]'
done

echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
