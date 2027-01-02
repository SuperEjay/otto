#!/usr/bin/env bash
# Checks the orchestrator's file (pipeline.agent.md) against the auto run's
# contract: next-stage.sh's verbs and stop ids (ADR 0001, issue #4).
# Usage: tests/test-orchestrator.sh     (exit 0 = all passed)
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
A="$ROOT/payload/.github/agents"
O="$A/pipeline.agent.md"
NS="$ROOT/payload/scripts/agent/next-stage.sh"
pass=0; fail=0
check() { if eval "$2"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $1"; fi; }

[ -f "$O" ] || { echo "FAIL: $O is missing"; echo "passed=0 failed=1"; exit 1; }

# frontmatter: the lines between the file's first two "---" lines.
frontmatter() { awk 'NR == 1 && $0 == "---" { on = 1; next } on && $0 == "---" { exit } on' "$O"; }
# section <heading>: the lines under "## <heading>", up to the next "## ".
section() { awk -v h="## $1" '/^## / { on = ($0 == h); next } on' "$O"; }
# sec <heading> <ERE>: that section matches the pattern.
sec() { section "$1" | grep -qE -- "$2"; }

# ---------- frontmatter ----------
check "name: pipeline" 'frontmatter | grep -qx "name: pipeline"'
check "no model pinned in any agent file: stages follow the model picker (ADR 0012)" '! grep -q "^model:" "$A"/*.agent.md'
check "tools: read, search, execute, agent, and no edit" 'frontmatter | grep -qx "tools: \[.read., .search., .execute., .agent.\]"'
check "no handoffs: it drives the stages as subagents" '! frontmatter | grep -q "^handoffs:"'

# ---------- the loop ----------
check "runs next-stage.sh <task-id> and acts on the one line" 'sec "The loop" "scripts/agent/next-stage.sh <task-id>\`"'
check "run: the prompt goes on word for word" 'sec "The loop" "^- \`run <agent> <prompt>\`" && sec "The loop" "word for word"'
check "run: calls the stage by name, never vscode-agent-<hash>" 'sec "The loop" "by name" && sec "The loop" "vscode-agent-"'
check "run: asks stage-model.sh before every call, and names only what it prints" 'sec "The loop" "scripts/agent/stage-model.sh <agent>" && sec "The loop" "every call" && sec "The loop" "name no model" && sec "Rules" "stage-model.sh"'
check "run: one progress line with the stage's Result line" 'sec "The loop" "▶ <agent>: <its \`\*\*Result:\*\*\` line>"'
check "run: one stage at a time" 'sec "The loop" "one at a time"'
check "run: no loop guard of its own; the stalled stop covers it" 'sec "The loop" "\`stalled\`"'
check "exit 1: pass on the script's message" 'sec "The loop" "exits 1"'

# ---------- stops ----------
check "stop: shows the DECISION NEEDED block, then ends the turn" 'sec "Stops" "^⏸ DECISION NEEDED: <stop-id>" && sec "Stops" "end your turn"'
check "stop: the reason word for word, with the files it names" 'sec "Stops" "<reason, word for word>"'
check "stop: the last stage's Result line, the only place a stalled stage says why" 'sec "Stops" "Last stage result: <" && sec "Stops" "stalled"'
check "stop: lists the replies it accepts" 'sec "Stops" "^- \`approve\`" && sec "Stops" "^- anything else"'
check "approval: only a reply that is nothing but an approval" 'sec "Answering a stop" "nothing but an approval" && sec "Answering a stop" "\`lgtm\`"'
check "approval: runs next-stage.sh <task-id> approve, then next-stage.sh again" 'sec "Answering a stop" "\`scripts/agent/next-stage.sh <task-id> approve\`" && sec "Answering a stop" "then run \`scripts/agent/next-stage.sh <task-id>\`"'
check "approval refused: its message word for word and the stop again" 'sec "Answering a stop" "exits 1" && sec "Answering a stop" "word for word" && sec "Answering a stop" "same stop block again"'
check "never approves for the user" 'sec "Answering a stop" "Never run .approve. without"'

# ---------- feedback: every stop the router raises has a stage to send it to ----------
# stop_ids: each stop id next-stage.sh can print (from its _stop and _unreadable calls).
stop_ids() { grep -oE '_(stop|unreadable) [a-z-]+ ' "$NS" | awk '{ print $2 }' | sort -u; }
# feedback_agent <stop-id>: the agent in that stop's row of the Feedback table.
feedback_agent() { section "Feedback" | awk -F'|' -v id="\`$1\`" '{ c = $2; gsub(/^ +| +$/, "", c) } c == id { print $3 }' | grep -oE '[a-z-]+' | head -n1; }
check "the router raises stops (the cross-check reads them)" '[ "$(stop_ids | wc -l)" -ge 9 ]'
for id in $(stop_ids); do
  check "feedback: the $id stop has a row" '[ -n "$(feedback_agent $id)" ]'
done
# feedback_agents_exist: each row's agent has an agent file (stalled names no fixed agent).
feedback_agents_exist() { local id a; for id in $(stop_ids); do [ "$id" = stalled ] && continue; a="$(feedback_agent "$id")"; [ -f "$A/$a.agent.md" ] || return 1; done; }
check "feedback: every agent in the table exists" 'feedback_agents_exist'
check "feedback: the stalled stop goes back to the agent its reason names" 'section Feedback | grep -E "^\| \`stalled\`" | grep -q "named at the start of the reason"'
check "feedback: pre-ship goes to evidence, or the shipper writing mr.md" 'section Feedback | grep -E "^\| \`pre-ship\`" | grep -q evidence && sec Feedback "Write mr.md for <task-id>. Don.t push or create the MR."'
check "feedback: the prompt carries the reply word for word" 'sec Feedback "AUTO RUN. The user replied at the <stop-id> stop for <task-id>: \"<reply, word for word>\""'

# ---------- the docs' stop table matches the router ----------
DOC="$ROOT/payload/docs/agent-pipeline.md"
# unapprovable_row: the doc's row for stops no approval passes (an unreadable file).
unapprovable_row() { grep -E '^\| .*\| .*No approval passes it' "$DOC"; }
for id in $(grep -oE '_unreadable [a-z-]+ ' "$NS" | awk '{ print $2 }' | sort -u); do
  check "docs: the $id stop is listed as one no approval passes" 'unapprovable_row | cut -d"|" -f2 | grep -q "\`$id\`"'
done
check "docs: the run also ends when a Duo round is answered" 'grep -q "^The run ends when the MR is open.*Duo round is answered" "$DOC"'
# diagram: the first fenced block in the guide, its pipeline diagram (#56).
diagram() { awk '/^```/ { if (on) exit; on = 1; next } on' "$DOC"; }
for id in $(grep -oE '_stop [a-z-]+ ' "$NS" | awk '{ print $2 }' | sort -u); do
  check "diagram: shows the $id stop" 'diagram | grep -qE "⏸ $id:| $id \("'   # "⏸ plan: …", or "stalled (…)" in the key
done
for a in $(sed -n 's/^STAGE_AGENTS="\(.*\)"$/\1/p' "$NS"); do
  check "diagram: shows the $a stage" 'diagram | grep -qw "$a"'
done
check "diagram: names the orchestrator and the router" 'diagram | grep -q "pipeline agent" && diagram | grep -q "next-stage.sh"'
check "diagram: the fail and quick-fix loops back to the implementer" 'diagram | grep -q "fail" && diagram | grep -q "quick fix"'
check "diagram: the Duo round loops from /fetch-review" '[ "$(diagram | grep -c "/fetch-review")" -ge 2 ]'
check "feedback: then next-stage.sh again" 'sec Feedback "run \`scripts/agent/next-stage.sh <task-id>\` again"'
check "retry or continue: next-stage.sh again, nothing sent to a stage" 'sec Feedback "\`retry\` or \`continue\`"'

# ---------- starting and resuming ----------
check "start: /start-task hands over, then the loop" 'sec "Starting a run" "/start-task <task-id> <slug>"'
check "resume: /fetch-review, or Run/Continue <task-id>" 'sec "Starting a run" "/fetch-review <task-id>" && sec "Starting a run" "\`Run <task-id>\` or \`Continue <task-id>\`"'
check "start: /review-mr starts an MR review, the loop runs on mr-<iid>" 'sec "Starting a run" "/review-mr <iid> \[clickup-id\]" && sec "Starting a run" "mr-<iid>"'
check "no warning against Auto: nothing is pinned for it to cancel" '! grep -q "pinned model" "$O"'
check "start: --branch-only is no run: the skill ends after the push (#202)" 'sec "Starting a run" "/start-task <task-id> --branch-only \[name\]" && sec "Starting a run" "no auto run"'
check "route: a --branch-only route pushes the branch, then the router ends the run (#202)" 'sec "The loop" "\`--branch-only\`.*pushes" && sec "The loop" "prints \`end"'

# ---------- rules ----------
check "rules: never writes product code or any file" 'sec "Rules" "never write product code" && sec "Rules" "any file"'
check "rules: status.md is the script's, read only" 'sec "Rules" "status.md" && sec "Rules" "only read"'
check "rules: no auto-decisions of its own" 'sec "Rules" "auto-decisions.md"'
check "rules: publishing stays with the stages" 'sec "Rules" "create-mr.sh" && sec "Rules" "push-branch.sh"'
check "rules: no stage work of its own" 'sec "Rules" "never do a stage.s work"'

# ---------- the skills hand an auto run over to the orchestrator ----------
SK="$ROOT/payload/.github/skills"
check "/start-task: the pipeline agent starts the auto run" 'grep -q "If you are the \*\*pipeline\*\* agent, start the auto run" "$SK/start-task/SKILL.md"'
check "/start-task: takes --branch-only [name] (#202), and the id or its URL (#208)" 'grep -qx "argument-hint: \"<clickup-task-id | task-url> \[<short-slug> | --mr <iid> | --branch <branch> | --branch-only \[name\]\]\"" "$SK/start-task/SKILL.md"'
check "/start-task: a URL goes to the script in single quotes, and its printed id is used from then on (#208)" 'grep -q "in single quotes" "$SK/start-task/SKILL.md" && grep -q "ClickUp task id: <id> (from the URL)" "$SK/start-task/SKILL.md" && grep -q "never the URL" "$SK/start-task/SKILL.md"'
check "/start-task: --branch-only ends the skill before the fetch and the hand-over, for every agent (#202)" 'awk "/--branch-only.*end your turn/ { b = NR } /clickup.sh fetch/ { f = NR } END { exit !(b && f && b < f) }" "$SK/start-task/SKILL.md"'
check "/fetch-review: the pipeline agent continues the auto run" 'grep -q "If you are the \*\*pipeline\*\* agent, continue the auto run" "$SK/fetch-review/SKILL.md"'
check "/fetch-review: the round limit comes before the hand-over" 'awk "/round limit/ { r = NR } /pipeline\*\* agent/ { p = NR } END { exit !(r && p && r < p) }" "$SK/fetch-review/SKILL.md"'
# stops_before <skill> <n>: n script steps say "If it fails … pass on its message
# and end your turn here", all before the pipeline hand-over, so no failure
# reaches the loop. ("Stop" is kept for the auto run's stops.)
stops_before() { awk '/If it fails.*pass on its message and end your turn here/ { if (!p) n++ } /pipeline\*\* agent/ { p = 1 } END { exit !(p && n == '"$2"') }' "$SK/$1/SKILL.md"; }
check "/start-task: either script failing stops before the hand-over" 'stops_before start-task 2'
check "/fetch-review: the fetch failing stops before the hand-over" 'stops_before fetch-review 1'
check "/fetch-review: takes an optional --force" 'grep -qx "argument-hint: \"<clickup-task-id> \[--force\]\"" "$SK/fetch-review/SKILL.md"'
check "/fetch-review: passes --force on only when the user typed it" 'grep -q "fetch-duo-review.sh <task-id> \[--force\]\`.*only when the user typed it" "$SK/fetch-review/SKILL.md" && grep -q "Never add \`--force\` yourself" "$SK/fetch-review/SKILL.md"'
check "/fetch-review: the round limit isn't an auto-run stop: no decision block, no router" 'grep "round limit" "$SK/fetch-review/SKILL.md" | grep "isn.t an auto-run stop" | grep "DECISION NEEDED" | grep -q "don.t run \`next-stage.sh\`"'
check "/fetch-review: at the round limit, the exact --force command, task id first" 'grep "round limit" "$SK/fetch-review/SKILL.md" | grep -q "\`/fetch-review <task-id> --force\` (the task id first)"'
check "/fetch-review: a failure doesn't go on to step 2" 'grep -q "end your turn here, without step 2" "$SK/fetch-review/SKILL.md"'
check "/review-mr: the pipeline agent starts the auto run on mr-<iid>" 'grep -q "If you are the \*\*pipeline\*\* agent, start the auto run for \`mr-<iid>\`" "$SK/review-mr/SKILL.md"'
check "/review-mr: the script failing stops before the hand-over" 'stops_before review-mr 1'
check "/review-mr: takes an iid and an optional ClickUp id, or --done" 'grep -qx "argument-hint: \"<mr-iid> \[clickup-task-id | --done\]\"" "$SK/review-mr/SKILL.md"'
check "/review-mr --done: runs start-review.sh --done and ends, no auto run" 'grep -q "start-review.sh <iid> --done" "$SK/review-mr/SKILL.md" && grep "\-\-done" "$SK/review-mr/SKILL.md" | grep -q "don.t start the auto run"'
check "/review-mr: its description names the auto run" 'grep "^description:" "$SK/review-mr/SKILL.md" | grep -q "pipeline agent, start the auto run"'
check "/cleanup: only the user starts it" 'grep -qx "disable-model-invocation: true" "$SK/cleanup/SKILL.md"'
check "/cleanup: takes a task id with --force/--drop-debt, or --finished" 'grep -qx "argument-hint: \"<task-id | mr-iid> \[--force\] \[--drop-debt\] | --finished\"" "$SK/cleanup/SKILL.md"'
check "/cleanup: runs cleanup-task.sh and passes on its message" 'grep -q "scripts/agent/cleanup-task.sh <what the user gave>" "$SK/cleanup/SKILL.md" && grep -q "Pass on its message and end your turn" "$SK/cleanup/SKILL.md"'
check "/cleanup: never adds --force or --drop-debt itself" 'grep -q "Never add either yourself" "$SK/cleanup/SKILL.md"'
check "/cleanup: no auto run, any agent" 'grep -q "don.t start an auto run" "$SK/cleanup/SKILL.md"'
check "/tasks: only the user starts it, no arguments (#209)" 'grep -qx "disable-model-invocation: true" "$SK/tasks/SKILL.md" && ! grep -q "^argument-hint:" "$SK/tasks/SKILL.md"'
check "/tasks: runs tasks.sh, shows its lines as they are, nothing else (#209)" 'grep -q "scripts/agent/tasks.sh" "$SK/tasks/SKILL.md" && grep -q "exactly as it prints them" "$SK/tasks/SKILL.md" && grep -q "don.t start an auto run" "$SK/tasks/SKILL.md"'
check "/sync: only the user starts it, with a task id and maybe --abort (#247)" 'grep -qx "disable-model-invocation: true" "$SK/sync/SKILL.md" && grep -qx "argument-hint: \"<clickup-task-id> \[--abort\]\"" "$SK/sync/SKILL.md"'
check "/sync: runs sync-task.sh, --abort only when the user typed it" 'grep -q "scripts/agent/sync-task.sh <task-id> \[--abort\]" "$SK/sync/SKILL.md" && grep -q "Never add \`--abort\` yourself" "$SK/sync/SKILL.md"'
check "/sync: an agent never resolves a conflict, and never pushes" 'grep -q "Never resolve a conflict" "$SK/sync/SKILL.md" && grep -q "[Nn]ever push" "$SK/sync/SKILL.md"'
check "/sync: a failure (conflicts too) ends the turn before the hand-over" 'stops_before sync 1'
check "/sync: the pipeline agent continues the auto run" 'grep -q "If you are the \*\*pipeline\*\* agent, continue the auto run" "$SK/sync/SKILL.md" && sec "Starting a run" "/sync <task-id>" && sec "Rules" "/sync"'
check "feedback: a reply at the sync stop is about the code: the implementer" '[ "$(feedback_agent sync)" = implementer ]'
check "rules for every agent: the user merges with /sync; an agent never merges or resolves a conflict" 'grep -A4 "^## Merging the base branch" "$ROOT/payload/pipeline-instructions.md" | grep "/sync <task-id>" | grep -q "[Nn]ever .*resolve a conflict"'
check "/review-mr --done: removes the worktree and the work folder once the MR is finished" 'grep "\-\-done" "$SK/review-mr/SKILL.md" | grep -q "removes the review worktree and \`.work/mr-<iid>/\`"'
check "/start-task: its description names the auto run" 'grep "^description:" "$SK/start-task/SKILL.md" | grep -q "pipeline agent, start the auto run"'
check "/fetch-review: its description names the auto run" 'grep "^description:" "$SK/fetch-review/SKILL.md" | grep -q "pipeline agent, resume the auto run"'

# ---------- the MR review route is documented (ADR 0003, #88) ----------
# guide_sec <heading> <ERE>: the guide's "## <heading>" section matches.
# (The section is read into a variable first: grep -q stopping early would
# break awk's pipe, which pipefail turns into a random failure.)
guide_sec() { local t; t="$(awk -v h="## $1" '/^```/ { f = !f } !f && /^## / { on = ($0 == h); next } on' "$DOC")"; grep -qE -- "$2" <<<"$t"; }
G="MR review (a teammate's MR)"
check "guide: an MR review section" 'grep -qx "## $G" "$DOC"'
check "guide: how it starts, the iid explained" 'guide_sec "$G" "/review-mr <iid> \[clickup-id\]" && guide_sec "$G" "!142"'
check "guide: the stages and its three stops" 'guide_sec "$G" "\`spec\`" && guide_sec "$G" "\`focus\`" && guide_sec "$G" "\`findings\`"'
check "guide: read-only, in a review worktree" 'guide_sec "$G" "read-only" && guide_sec "$G" "\.git/pipeline-reviews/mr-<iid>"'
check "guide: posting, each confirmed, with the header (#206: no pipeline marker or CR id)" 'guide_sec "$G" "post-review-thread\.sh" && guide_sec "$G" "\*\*<severity> · <category>\*\*" && ! grep -q "\[pipeline" "$DOC"'
check "guide: re-review, never resolving a thread" 'guide_sec "$G" "[Rr]e-review" && guide_sec "$G" "never resolves"'
check "guide: --done and the doctor warning" 'guide_sec "$G" "/review-mr <iid> --done" && guide_sec "$G" "doctor\.sh"'
check "guide: the new settings" 'guide_sec "$G" "INSTALL_CMD" && guide_sec "$G" "MR_REVIEW_MAX_FILES" && guide_sec "$G" "MR_REVIEW_SKIP_PATTERN"'
W="What's in here"
check "guide: /cleanup is listed in What's in here" 'guide_sec "$W" "skills/cleanup/SKILL\.md"'
check "guide: /tasks is listed in What's in here (#209)" 'guide_sec "$W" "skills/tasks/SKILL\.md"'
check "guide: /sync is listed in What's in here, with its own section (#247)" 'guide_sec "$W" "skills/sync/SKILL\.md" && guide_sec "Daily use: auto run" "^### Syncing with the base branch" && guide_sec "Daily use: auto run" "/sync <id> --abort"'
check "guide: a Cleanup section for delivery tasks" 'guide_sec "Daily use: auto run" "/cleanup <id>" && guide_sec "Daily use: auto run" "--finished"'
check "guide: the guard asks before a cleanup" 'guide_sec "Hooks (enforced rules)" "cleanup-task\.sh"'
check "guide: the skill is listed in What's in here" 'guide_sec "$W" "skills/review-mr/SKILL\.md"'
check "guide: the guard table has the MR review rules" 'guide_sec "Hooks (enforced rules)" "pipeline-reviews" && guide_sec "Hooks (enforced rules)" "post-review-thread\.sh"'
README="$ROOT/README.md"
for f in "$ROOT"/tests/test-*.sh; do
  check "README: the Development list names $(basename "$f")" 'grep -q "^tests/$(basename "$f") " "$README"'
done
check "guide: says which ClickUp writes the guard denies in an MR review" 'guide_sec "$G" "only for an .mr-<iid>. task id"'
check "README: a Review a teammate's MR section with /review-mr" 'grep -qx "## Review a teammate.s MR" "$README" && grep -q "/review-mr <iid>" <<<"$(awk "/^## Review a teammate/ { on = 1; next } /^## / { on = 0 } on" "$README")"'
check "rules for every agent: an MR review is read-only" 'grep -q "/review-mr" "$ROOT/payload/pipeline-instructions.md" && grep -q "read-only" "$ROOT/payload/pipeline-instructions.md"'

echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
