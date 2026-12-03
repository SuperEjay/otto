#!/usr/bin/env bash
# Tests the leak gate's scan (#174): leak-lib.sh on its own, in a scratch repo.
# The two pattern groups, what each scan reads (only added diff lines, commit
# messages, the branch name, posted text), extra patterns from .agent.env, and
# the user's waiver at HEAD.
# Usage: tests/test-leak.sh     (exit 0 = all passed)
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
pass=0; fail=0
check() { if eval "$2"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $1"; cat "$T/out.txt" 2>/dev/null | sed 's/^/      /'; fi; }
TAB=$'\t'

git init -q --bare -b main "$T/remote.git"
git init -q -b main "$T/proj"; cd "$T/proj"
git config user.email t@t; git config user.name t
git remote add origin "$T/remote.git"
mkdir -p scripts; cp -r "$ROOT/payload/scripts/agent" scripts/
printf '.work/\n.agent.env\n' > .gitignore
printf 'one\nsee AC-1 here\n' > a.txt; git add -A; git commit -qm init; git push -q origin main

# lib <code>: run <code> with config.sh and leak-lib.sh sourced; output in out.txt, status in rc.
lib() { bash -c 'source scripts/agent/config.sh; source scripts/agent/leak-lib.sh; eval "$1"' _ "$1" > "$T/out.txt" 2>&1; rc=$?; }
# text_hits <group> <text>: the hits leak_scan_text finds in <text>.
text_hits() { printf '%s\n' "$2" | bash -c 'source scripts/agent/config.sh; source scripts/agent/leak-lib.sh; leak_scan_text "posted text" "$1"' _ "$1" > "$T/out.txt" 2>&1; rc=$?; }

# ---------- AC-1: each default pattern hits ----------
while IFS='|' read -r group sample; do
  text_hits "$group" "a line with $sample in it"
  check "AC-1: $group hits \"$sample\"" '[ $rc -eq 0 ] && [ -s "$T/out.txt" ] && grep -q "^posted text:1$TAB" "$T/out.txt"'
done <<'EOF'
workflow|AC-1
workflow|CR-2
workflow|S-3
workflow|D-4
workflow|.work/T1
workflow|plan.md
workflow|requirements.md
workflow|verification.md
workflow|code-review.md
workflow|tech-debt.md
workflow|evidence.md
workflow|mr.md
workflow|review.json
workflow|AGENTS.md
workflow|implementer.agent.md
workflow|the implementer
workflow|Verifier
workflow|the shipper
workflow|review-responder
workflow|gap-checker
workflow|fix(review)
env|localhost:3000
env|127.0.0.1
env|/home/me/app
env|/Users/me/app
env|/tmp/out.txt
env|pk_123abc
EOF

text_hits workflow "rename the Cart total, see GTM-10229"
check "AC-1: clean text passes (the ClickUp id is allowed)" '[ $rc -eq 0 ] && [ ! -s "$T/out.txt" ]'
text_hits workflow "MAC-1 and TRACKS-2 and code_verifier and planner are product words"
check "AC-1: ids inside longer words and everyday words don't hit" '[ $rc -eq 0 ] && [ ! -s "$T/out.txt" ]'
text_hits env "AC-1"
check "the env group alone doesn't look for workflow words" '[ ! -s "$T/out.txt" ]'
text_hits workflow "localhost:3000"
check "the workflow group alone doesn't look for environment details" '[ ! -s "$T/out.txt" ]'
text_hits "workflow env" $'first\nsecond on localhost:8080'
check "a hit names the line and the pattern, then the text" '[ "$(cat "$T/out.txt")" = "posted text:2${TAB}localhost:${TAB}second on localhost:8080" ]'

# ---------- the branch: added lines, file names, commit messages, the branch name ----------
git switch -q -c feature/T1-cart
lib 'leak_scan_push'
check "a branch with no commits passes" '[ $rc -eq 0 ] && [ ! -s "$T/out.txt" ]'
sed -i '/AC-1/d' a.txt; echo two >> a.txt; git commit -qam "fix: drop the old note"
lib 'leak_scan_push'
check "AC-1: a clean diff and message pass; a removed line with AC-1 isn't scanned" '[ $rc -eq 0 ] && [ ! -s "$T/out.txt" ]'
printf 'x\nconst url = "http://localhost:3000"\n' > b.txt; git add b.txt; git commit -qm "feat: add b"
lib 'leak_scan_push'
check "AC-3: localhost: in code passes the push scan" '[ $rc -eq 0 ] && [ ! -s "$T/out.txt" ]'
printf 'y\n// covers AC-2\n' >> b.txt; git commit -qam "test: cover the total"
lib 'leak_scan_push'
check "an added line: file and new line number" 'grep -q "^b.txt:4${TAB}\\\\bAC-\[0-9\]${TAB}// covers AC-2$" "$T/out.txt"'
git reset -q --hard HEAD~1
echo z > plan.md; git add plan.md; git commit -qm "chore: notes"
lib 'leak_scan_push'
check "an added file's name is scanned" 'grep -q "^file name${TAB}plan\\\\.md${TAB}plan.md$" "$T/out.txt"'
git reset -q --hard HEAD~1
git commit -q --allow-empty -m "feat: total" -m "Implements S-1 from plan.md"
lib 'leak_scan_push'
check "a commit message: its short sha" 'grep -q "^commit $(git rev-parse --short HEAD)${TAB}\\\\bS-\[0-9\]${TAB}Implements S-1 from plan.md$" "$T/out.txt" && grep -c "^commit" "$T/out.txt" | grep -qx 2'
git reset -q --hard HEAD~1
git branch -q -m feature/T1-AC-3-cart
lib 'leak_scan_push'
check "the branch name" 'grep -q "^branch name${TAB}\\\\bAC-\[0-9\]${TAB}feature/T1-AC-3-cart$" "$T/out.txt"'
git branch -q -m feature/T1-cart

# ---------- AC-4: extra patterns from .agent.env ----------
cat > .agent.env <<'EOF'
LEAK_WORKFLOW_PATTERNS='round [0-9]
triage'
LEAK_ENV_PATTERNS='staging\.internal'
EOF
text_hits workflow "after round 2 of triage"
check "AC-4: extra workflow patterns, one per line" '[ "$(cut -f2 "$T/out.txt" | sort | tr "\n" " ")" = "round [0-9] triage " ]'
text_hits env "see https://staging.internal/x"
check "AC-4: extra env patterns" 'grep -q "${TAB}staging\\\\.internal${TAB}" "$T/out.txt"'
text_hits workflow "see AC-1"
check "AC-4: extra patterns add to the defaults" 'grep -q "AC-" "$T/out.txt"'
git commit -q --allow-empty -m "fix: total after triage"
lib 'leak_scan_push'
check "AC-4: the push scan uses them too" 'grep -q "${TAB}triage${TAB}" "$T/out.txt"'
git reset -q --hard HEAD~1; rm .agent.env

# ---------- refusing, and the user's waiver (AC-5) ----------
mkdir -p .work/T1
git commit -q --allow-empty -m "feat: total for AC-1"
lib 'leak_check_push T1'
check "leak_check_push refuses, shows the location, the pattern and the waiver command" '[ $rc -eq 1 ] && grep -q "commit $(git rev-parse --short HEAD)" "$T/out.txt" && grep -qF "scripts/agent/waive-leak.sh T1 '"'"'\bAC-[0-9]'"'"' \"<reason>\"" "$T/out.txt"'
printf '%s\tleak:\\bAC-[0-9]\tthe ticket is called that\t2026-12-03T00:00:00Z\n' "$(git rev-parse HEAD)" > .work/T1/waivers
lib 'leak_check_push T1'
check "AC-5: a waiver at HEAD lets that pattern through" '[ $rc -eq 0 ]'
git commit -q --allow-empty -m "fix: more"
lib 'leak_check_push T1'
check "AC-5: a new commit cancels it" '[ $rc -eq 1 ]'
git reset -q --hard HEAD~2

printf 'Fixed the total.\nTested on localhost:3000 for AC-1.\n' > "$T/msg.md"
lib "leak_check_post T1 'the reply' '$T/msg.md'"
check "AC-3: localhost: in a reply is refused, with both hits" '[ $rc -eq 1 ] && grep -q "the reply:2" "$T/out.txt" && grep -qF "localhost:" "$T/out.txt" && grep -qF "\bAC-[0-9]" "$T/out.txt"'
printf '%s\tleak:localhost:\tit is the docs example\t2026-12-03T00:00:00Z\n' "$(git rev-parse HEAD)" > .work/T1/waivers
lib "leak_check_post T1 'the reply' '$T/msg.md'"
check "AC-5: a waiver only lets its own pattern through" '[ $rc -eq 1 ] && ! grep -qF "waive-leak.sh T1 '"'"'localhost:'"'"'" "$T/out.txt" && grep -qF "waive-leak.sh T1 '"'"'\\bAC-[0-9]'"'"'" "$T/out.txt"'
printf 'Fixed the total.\n' > "$T/msg.md"
lib "leak_check_post T1 'the reply' '$T/msg.md'"
check "clean posted text passes, quietly" '[ $rc -eq 0 ] && [ ! -s "$T/out.txt" ]'

# ---------- waive-leak.sh: the user's waiver, in the one waiver file ----------
# waive <task> <args>: waive-leak.sh in a terminal (script gives it one).
waive() { script -qec "scripts/agent/waive-leak.sh $(printf '%q ' "$@")" /dev/null > "$T/out.txt" 2>&1; wrc=$?; }
rm -f .work/T1/waivers
scripts/agent/waive-leak.sh T1 'localhost:' "docs" < /dev/null > "$T/out.txt" 2>&1; wrc=$?
check "the waiver needs a terminal" '[ $wrc -ne 0 ] && [ ! -e .work/T1/waivers ] && grep -q "needs a person" "$T/out.txt"'
waive T1 'localhost:'
check "the waiver needs a reason" '[ $wrc -ne 0 ] && [ ! -e .work/T1/waivers ] && grep -qi "reason" "$T/out.txt"'
waive T1 'nope[0-9]' "x"
check "only a pattern the gate checks can be waived" '[ $wrc -ne 0 ] && [ ! -e .work/T1/waivers ] && grep -q "not one of the leak gate" "$T/out.txt"'
waive T1 'localhost:' "it is the docs example"
check "AC-5: the waiver records HEAD, leak:<pattern> and the reason, in the waivers file" '[ $wrc -eq 0 ] && [ "$(cut -f1-3 .work/T1/waivers)" = "$(git rev-parse HEAD)${TAB}leak:localhost:${TAB}it is the docs example" ]'
printf 'on localhost:3000\n' > "$T/msg.md"
lib "leak_check_post T1 'the reply' '$T/msg.md'"
check "AC-5: the user's waiver lets the hit through" '[ $rc -eq 0 ]'
bash -c 'source scripts/agent/config.sh; state_init_review mr-7 7'
waive mr-7 '\bCR-[0-9]' "quoting the other thread"
check "an MR review's posts can be waived too" '[ $wrc -eq 0 ] && grep -q "leak:\\\\bCR-\[0-9\]" .work/mr-7/waivers'

# ---------- #183: waiver_grant, the user-only step both waive scripts share ----------
# grant <args>: waiver_grant in a terminal (script gives it one); status in grc.
grant() { script -qec "bash -c 'source scripts/agent/config.sh; source scripts/agent/waiver-lib.sh; waiver_grant $(printf '%q ' "$@")'" /dev/null > "$T/out.txt" 2>&1; grc=$?; }
bash -c 'source scripts/agent/config.sh; state_init G1 feature/T1-cart'
rm -f .work/G1/waivers
bash -c 'source scripts/agent/config.sh; source scripts/agent/waiver-lib.sh; waiver_grant G1 unit "a reason"' < /dev/null > "$T/out.txt" 2>&1; grc=$?
check "#183: waiver_grant needs a terminal" '[ $grc -ne 0 ] && [ ! -e .work/G1/waivers ] && grep -q "needs a person" "$T/out.txt"'
grant G1 unit "   "
check "#183: waiver_grant refuses a blank reason" '[ $grc -ne 0 ] && [ ! -e .work/G1/waivers ] && grep -qi "reason is required" "$T/out.txt"'
git switch -q -c other
grant G1 unit "a reason"
check "#183: waiver_grant refuses off the task branch" '[ $grc -ne 0 ] && [ ! -e .work/G1/waivers ] && grep -q "expected feature/T1-cart" "$T/out.txt"'
git switch -q feature/T1-cart; git branch -q -D other
grant G1 unit "first"
grant G1 unit "second"
check "#183: waiver_grant records HEAD and the key, replacing an earlier grant of the same key" '[ $grc -eq 0 ] && [ "$(wc -l < .work/G1/waivers)" -eq 1 ] && [ "$(cut -f1-3 .work/G1/waivers)" = "$(git rev-parse HEAD)${TAB}unit${TAB}second" ]'
check "#183: waiver_grant says what it waived, why, and for how long" 'grep -q "^Waived for G1 at $(git rev-parse --short HEAD): unit" "$T/out.txt" && grep -q "Reason: second" "$T/out.txt" && grep -q "until the next commit" "$T/out.txt"'

# ---------- AC-6: the guide and .agent.env.example describe the gate ----------
check "AC-6: the guide describes the gate and the waiver" 'grep -q "^### The leak gate" "$ROOT/payload/docs/agent-pipeline.md" && grep -q "waive-leak.sh <task-id>" "$ROOT/payload/docs/agent-pipeline.md"'
check "AC-6: .agent.env.example has both pattern settings" 'grep -q "^LEAK_WORKFLOW_PATTERNS=" "$ROOT/payload/.agent.env.example" && grep -q "^LEAK_ENV_PATTERNS=" "$ROOT/payload/.agent.env.example"'

# ---------- #197: every post runs the leak gate first (a static check) ----------
# The refusal tests in test-gates.sh and test-post-review.sh prove each poster;
# this catches the next one that forgets the gate entirely. It reads lines in
# order, comments skipped, and traces no branches.
FORGE_TEXT="forge_mr_create forge_mr_update forge_reply forge_post_thread"
FORGE_NO_TEXT="forge_mr_assign_me forge_resolve"
# post_problems <dir>: one line per problem in the scripts in <dir>, none when all is well.
post_problems() {
  local dir="$1" f name first gate fn
  local calls="(^|[^[:alnum:]_])($(echo $FORGE_TEXT | tr ' ' '|'))([^[:alnum:]_]|$)"
  for f in "$dir"/*.sh "$dir"/hooks/*.sh; do
    name="${f#"$dir"/}"
    [ "$name" = forge-lib.sh ] && continue
    # 1. a text-carrying forge write only after "leak_check_post ... || exit"
    first="$(grep -nE "$calls" "$f" | grep -vE '^[0-9]+:[[:space:]]*#' | head -n1 | cut -d: -f1)"
    if [ -n "$first" ]; then
      gate="$(grep -nE '^[^#]*leak_check_post[^#]*\|\|[[:space:]]*exit' "$f" | head -n1 | cut -d: -f1)"
      if [ -z "$gate" ] || [ "$gate" -gt "$first" ]; then echo "$name:$first posts text without leak_check_post before it"; fi
    fi
    # 3. only clickup.sh runs curl (doctor.sh's tool loop only names it)
    [ "$name" = clickup.sh ] && continue
    grep -nE '(^|[;&|(`{[:space:]])curl[[:space:]]+[^[:space:]]' "$f" | grep -vE '^[0-9]+:[[:space:]]*(#|for [a-z]+ in )' | sed "s|^\([0-9]*\):.*|$name:\1 runs curl; only clickup.sh talks to ClickUp|"
  done
  # 2. every forge-lib function that writes is on one of the two lists, and every
  #    listed function still writes
  local writers
  writers="$(awk '
    /^[[:space:]]*#/ { next }
    /^[a-z_]+\(\)[[:space:]]*\{/ { fn = $1; sub(/\(\).*/, "", fn) }
    /glab[[:space:]]+mr[[:space:]]+(create|update|merge|close|approve|revoke|note|delete)/ || /glab[[:space:]]+api.*(-X|--method)[[:space:]]*(POST|PUT|PATCH|DELETE)/ { print fn }' "$dir/forge-lib.sh" | sort -u)"
  for fn in $writers; do
    case " $FORGE_TEXT $FORGE_NO_TEXT " in *" $fn "*) ;; *) echo "forge-lib.sh: $fn writes to GitLab but isn't on the carries-text or no-text list in test-leak.sh" ;; esac
  done
  for fn in $FORGE_TEXT $FORGE_NO_TEXT; do
    grep -qx "$fn" <<<"$writers" || echo "forge-lib.sh: $fn is listed in test-leak.sh but no longer writes"
  done
}
post_problems "$ROOT/payload/scripts/agent" > "$T/out.txt"
check "#197: every post runs the leak gate first, forge-lib's writes are classified, only clickup.sh runs curl" '[ ! -s "$T/out.txt" ]'

# The check bites: each mutation of a scratch copy is caught, naming the file.
mutant() { rm -rf "$T/mut"; cp -r "$ROOT/payload/scripts/agent" "$T/mut"; }
mutant; sed -i '/leak_check_post/d' "$T/mut/reply-thread.sh"; post_problems "$T/mut" > "$T/out.txt"
check "#197: a poster without leak_check_post is caught" 'grep -q "^reply-thread.sh:[0-9]* posts text without leak_check_post" "$T/out.txt"'
mutant; awk '/^leak_check_post/ { print "forge_reply \"$MR_IID\" \"$DID\" early" } { print }' "$ROOT/payload/scripts/agent/reply-thread.sh" > "$T/mut/reply-thread.sh"; post_problems "$T/mut" > "$T/out.txt"
check "#197: a post before the leak gate is caught" 'grep -q "^reply-thread.sh:[0-9]* posts text without leak_check_post" "$T/out.txt"'
mutant; printf '\nforge_note() {\n  glab api -X POST "projects/:id/merge_requests/$1/notes" -f "body=$2" >/dev/null\n}\n' >> "$T/mut/forge-lib.sh"; post_problems "$T/mut" > "$T/out.txt"
check "#197: a new forge-lib write that isn't classified is caught" 'grep -q "^forge-lib.sh: forge_note writes to GitLab" "$T/out.txt"'
mutant; printf '\ncurl -sS -X POST https://example.test/comment -d @x\n' >> "$T/mut/create-mr.sh"; post_problems "$T/mut" > "$T/out.txt"
check "#197: curl outside clickup.sh is caught" 'grep -q "^create-mr.sh:[0-9]* runs curl" "$T/out.txt"'
mutant; sed -i 's/glab api -X PUT "projects\/:id\/merge_requests\/$1\/discussions\/$2" -f "resolved=true"/true/' "$T/mut/forge-lib.sh"; post_problems "$T/mut" > "$T/out.txt"
check "#197: a listed function that no longer writes is caught" 'grep -q "^forge-lib.sh: forge_resolve is listed" "$T/out.txt"'

echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
