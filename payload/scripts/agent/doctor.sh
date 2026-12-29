#!/usr/bin/env bash
# Checks this project's pipeline setup and changes nothing (ADR 0002).
# Usage: scripts/agent/doctor.sh      (from anywhere in the project)
#
# One line per check: PASS, WARN (works, but something's missing or unknown),
# FAIL (fix it before you run the pipeline) or INFO (to check by hand). Exits 1
# if any check FAILs. Run it after install.sh (which runs it at the end), after
# changing your shell profile or .agent.env, or when a teammate's setup acts up.
#
# It never writes a project file and never prints a secret: the guard test runs
# in a temporary directory, and the ClickUp token is only tested, not shown.
set -uo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "FAIL  not inside a git repository"; exit 1; }
cd "$REPO_ROOT"
MIN_CODE="1.106"
failed=0
result() {   # result <PASS|WARN|FAIL|INFO> <message>
  printf '%-5s %s\n' "$1" "$2"
  [ "$1" = FAIL ] && failed=1
  return 0
}
has() { command -v "$1" >/dev/null 2>&1; }

# ---------- platform ----------
case "$(uname -s 2>/dev/null)" in
  MINGW*|MSYS*|CYGWIN*) result FAIL "Windows with Git Bash is unsupported, and the hook guard may not run there: use WSL (see the README)" ;;
esac

# ---------- tools ----------
for t in git curl jq glab node npx; do
  if has "$t"; then result PASS "$t"; else result FAIL "$t is missing (see the README's Requirements)"; fi
done
for t in pdftotext pandoc; do
  has "$t" && result PASS "$t (optional)" || result WARN "$t (optional) not found: ClickUp PDF and Word attachments won't be converted to text"
done
[ -x node_modules/.bin/jscpd ] && result PASS "jscpd (optional)" || result WARN "jscpd (optional) not in this project: the reviewer gets no duplication signals"

# ---------- GitLab login ----------
if has glab; then
  if glab auth status >/dev/null 2>&1; then result PASS "glab is logged in"
  else result FAIL "glab isn't logged in: run glab auth login (add --hostname for a self-managed GitLab)"; fi
fi

# ---------- the ClickUp token: exported, never in a file ----------
token="${CLICKUP_API_TOKEN:-}"
if [ -n "$token" ]; then result PASS "CLICKUP_API_TOKEN is exported"
else result FAIL "CLICKUP_API_TOKEN isn't exported: add export CLICKUP_API_TOKEN=\"pk_...\" to your shell profile and open a new terminal"; fi
if [ -f .agent.env ] && grep -qE '^[[:space:]]*(export[[:space:]]+)?CLICKUP_API_TOKEN=' .agent.env; then
  result FAIL "CLICKUP_API_TOKEN is set in .agent.env, which the agents can read: move it to your shell profile"
fi
if [ -n "$token" ]; then
  in_files="$(git grep -lF -e "$token" 2>/dev/null | tr '\n' ' ')"
  [ -n "$in_files" ] && result FAIL "CLICKUP_API_TOKEN's value is in a tracked file: ${in_files% }. Remove it and create a new token in ClickUp"
fi
unset token

# ---------- settings ----------
if [ ! -f .agent.env ]; then
  result FAIL "no .agent.env: copy .agent.env.example to .agent.env and fill in your project's values"
elif [ -f .agent.env.example ]; then
  unset_keys="$(sed -nE 's/^[[:space:]]*(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)=.*/\2/p' .agent.env.example | while read -r k; do
    grep -qE "^[[:space:]]*(export[[:space:]]+)?$k=" .agent.env || printf '%s ' "$k"; done)"
  if [ -n "$unset_keys" ]; then result WARN ".agent.env doesn't set: ${unset_keys% } (defaults apply; copy any you want from .agent.env.example)"
  else result PASS ".agent.env sets every setting in .agent.env.example"; fi
fi
# The ClickUp status settings (#205): unset or empty, that step leaves the
# task's status alone. install.sh seeds only a new .agent.env (ADR 0007), so an
# existing one doesn't get a new setting: name each, with the line to add.
if [ -f .agent.env ]; then
  for pair in 'CLICKUP_START_STATUS|in progress|/start-task' 'CLICKUP_REVIEW_STATUS|in review|the shipper, once the MR is open,' 'CLICKUP_DONE_STATUS|done|cleaning up a task with a merged MR'; do
    IFS='|' read -r key example who <<<"$pair"
    value="$(sed -nE "s/^[[:space:]]*(export[[:space:]]+)?$key=[\"']?([^\"']*)[\"']?[[:space:]]*\$/\2/p" .agent.env | tail -n1)"
    [ -n "$value" ] || result INFO "$key isn't set, so $who leaves the ClickUp task's status alone. To have it move the task, add to .agent.env: $key=\"$example\" (your status's exact name)"
  done
fi

# ---------- personal rules (ADR 0009) ----------
# Which master install, /start-task and /review-mr copy your rules from. A
# git-excluded root AGENTS.md is the old hand-copied way: only reported, never
# changed or deleted.
source "$(dirname "$0")/personal-rules-lib.sh"
if master="$(personal_rules_master "$REPO_ROOT")"; then
  if [ -f "$master" ]; then result PASS "personal rules: $master (copied to $PERSONAL_RULES_COPY at install, --update, /start-task and /review-mr)"
  else result WARN "personal rules: OTTO_PERSONAL_RULES is $master, but there's no file there (offline, or a typo?). The last copy stays until it's back"; fi
else
  master=""
  result INFO "personal rules: none. To use one master file in every project, set OTTO_PERSONAL_RULES (or create ~/.config/otto/AGENTS.md), see docs/agent-pipeline.md"
fi
if [ -f AGENTS.md ] && ! git ls-files --error-unmatch AGENTS.md >/dev/null 2>&1 && git check-ignore -q AGENTS.md 2>/dev/null; then
  if [ -n "$master" ]; then
    result WARN "AGENTS.md here is git-excluded: your personal rules now come from $master; delete AGENTS.md here once you've moved anything project-specific"
  else
    result WARN "AGENTS.md here is git-excluded: move your personal rules into one master file (OTTO_PERSONAL_RULES, or ~/.config/otto/AGENTS.md), then delete AGENTS.md here once you've moved anything project-specific"
  fi
fi

# ---------- project standards (#176) ----------
# The team's own standards, which the planner, implementer and reviewer read.
# Otto never creates or changes them: listed only.
standards=""
for f in CODING_STANDARDS.md CONTRIBUTING.md docs/standards/*.md; do
  [ -f "$f" ] && standards="$standards $f"
done
if [ -n "$standards" ]; then
  result PASS "project standards:$standards (the planner, implementer and reviewer follow them over Otto's defaults)"
else
  result INFO "project standards: none (CODING_STANDARDS.md, CONTRIBUTING.md, docs/standards/*.md). The agents follow Otto's defaults; Otto never writes these files"
fi

# ---------- e2e without Playwright (ADR 0005) ----------
has_playwright=false
grep -qs '"@playwright/test"' package.json && has_playwright=true
e2e="$(bash -c 'source scripts/agent/config.sh >/dev/null 2>&1; printf "%s" "$E2E_CMD"' 2>/dev/null)"
if [ -z "$e2e" ]; then
  result INFO "e2e: skipped (E2E_CMD is empty, or package.json has no @playwright/test). run-checks.sh prints SKIP and the verifier records it as a gap"
elif ! $has_playwright && printf '%s' "$e2e" | grep -q 'playwright'; then
  result WARN "E2E_CMD runs Playwright, but package.json has no @playwright/test, so e2e will fail and block the push. Remove the E2E_CMD line from .agent.env, or set E2E_CMD= to skip e2e"
fi

# ---------- line endings ----------
crlf="$(find scripts/agent -name '*.sh' -type f 2>/dev/null | sort | while read -r f; do
  grep -q $'\r' "$f" && printf '%s ' "$f"; done)"
if [ -n "$crlf" ]; then
  result FAIL "CRLF line endings, which bash can't run: ${crlf% }. Add '*.sh text eol=lf' to .gitattributes, then check the files out again"
else
  result PASS "no CRLF line endings in scripts/agent/"
fi

# ---------- the hook guard ----------
GUARD="$REPO_ROOT/scripts/agent/hooks/pre-tool-guard.sh"
if [ "${PIPELINE_GUARD:-on}" = off ]; then
  result FAIL "hook guard: PIPELINE_GUARD=off in this shell switches it off. Unset it and restart VS Code"
elif [ ! -x "$GUARD" ]; then
  result FAIL "hook guard: $GUARD is missing or not executable. Run install.sh --update"
elif ! has jq; then
  result FAIL "hook guard: can't test it without jq"
else
  # In a temporary directory: the guard logs denials to .work/hooks.log there.
  tmp="$(mktemp -d)"
  d="$(cd "$tmp" && jq -n --arg c "$tmp" '{toolName:"bash",toolArgs:{command:"git push origin main"},cwd:$c}' \
       | "$GUARD" 2>/dev/null | jq -r '.permissionDecision // "allow"' 2>/dev/null)"
  rm -rf "$tmp"
  if [ "$d" = deny ]; then result PASS "hook guard works (a test 'git push' was blocked)"
  else result FAIL "hook guard: a test 'git push' got '${d:-no answer}' instead of deny"; fi
fi

# ---------- VS Code ----------
# version_ge <a> <b>: a >= b, both X.Y[.Z].
version_ge() {
  local a1 a2 b1 b2
  a1="${1%%.*}"; a2="${1#*.}"; a2="${a2%%.*}"; b1="${2%%.*}"; b2="${2#*.}"; b2="${b2%%.*}"
  [ "$a1" -gt "$b1" ] || { [ "$a1" -eq "$b1" ] && [ "$a2" -ge "$b2" ]; }
}
code_version="$(has code && code --version 2>/dev/null | head -n1 | tr -d '\r')"
if printf '%s' "$code_version" | grep -qE '^[0-9]+\.[0-9]+(\.[0-9]+)?$'; then
  if version_ge "$code_version" "$MIN_CODE"; then result PASS "VS Code $code_version"
  else result FAIL "VS Code $code_version is older than $MIN_CODE: update it (agents, skills and hooks need $MIN_CODE+)"; fi
else
  result WARN "can't tell the VS Code version (no code on PATH): it needs $MIN_CODE or later"
fi

# ---------- VS Code's Co-authored-by trailer (#210) ----------
# VS Code (1.117+) adds "Co-authored-by: Copilot" to agent commits unless
# git.addAICoAuthor is "off". commit.sh takes it out of Otto's commits; turning
# it off keeps it out of every commit. The user settings.json is in one of
# these. Under WSL, VS Code runs on Windows, so it's in the Windows profile.
# OTTO_WINDOWS_USERS stands in for /mnt/c/Users (for the tests).
coauthor_off='"git.addAICoAuthor": "off"'
vs_settings=()
for f in "$HOME/.config/Code/User/settings.json" "$HOME/Library/Application Support/Code/User/settings.json" \
         "${OTTO_WINDOWS_USERS:-/mnt/c/Users}"/*/AppData/Roaming/Code/User/settings.json; do
  [ -f "$f" ] && vs_settings+=("$f")
done
if [ "${#vs_settings[@]}" -eq 0 ]; then
  result INFO "no VS Code settings.json found (in ~/.config/Code/User, ~/Library/Application Support/Code/User or a Windows profile under /mnt/c/Users): make sure your user settings have $coauthor_off, or VS Code adds a Co-authored-by trailer to agent commits"
else
  for f in "${vs_settings[@]}"; do
    # The last uncommented "git.addAICoAuthor" line wins, as in VS Code.
    v="$(grep -E '^[[:space:]]*[{,]?[[:space:]]*"git\.addAICoAuthor"[[:space:]]*:' "$f" | tail -n1 | sed -E 's/.*"git\.addAICoAuthor"[[:space:]]*:[[:space:]]*"([^"]*)".*/\1/')"
    if [ "$v" = off ]; then result PASS "git.addAICoAuthor is off in $f"
    else
      [ -n "$v" ] && what="\"$v\"" || what="not set"
      result WARN "git.addAICoAuthor is $what in $f: add $coauthor_off, or VS Code adds a Co-authored-by trailer to agent commits (commit.sh takes it out of Otto's)"
    fi
  done
fi

# ---------- finished tasks to clean up (ADR 0003, #132) ----------
# A task's branch, work folder and (in an MR review) review worktree stay until
# /cleanup removes them, once its MR is merged or closed. Only asks GitLab when
# glab is logged in. A task with no MR yet isn't finished. cleanup-task.sh
# --finished --list says which tasks have an MR and its state (#140).
# A branch-only task (#202) is finished at once, so no glab is needed for it.
finished_tasks=()
while IFS= read -r l; do
  [ -n "$l" ] || continue
  read -r task _ st _ <<<"$l"
  if [ "$st" = branch-only ]; then
    result WARN "$task is finished: a branch-only task, its branch pushed. Run /cleanup $task to remove its work folder (the branch is kept)"
  else
    finished_tasks+=("$l")
  fi
done < <(bash scripts/agent/cleanup-task.sh --finished --list 2>/dev/null)
if [ "${#finished_tasks[@]}" -gt 0 ]; then
  if has glab && glab auth status >/dev/null 2>&1; then
    for entry in "${finished_tasks[@]}"; do
      read -r task iid st note <<<"$entry"
      # The rest of the line, on a merged delivery task with CLICKUP_DONE_STATUS
      # set: '(moves to "<status>" on ClickUp)' (#207).
      clickup=""
      [[ $note =~ ^\(moves\ to\ \"(.*)\"\ on\ ClickUp\)$ ]] && clickup="; /cleanup also moves its ClickUp task to \"${BASH_REMATCH[1]}\""
      case "$st" in
        merged|closed) result WARN "$task is finished: MR !$iid is $st. Run /cleanup $task to remove its branch, work folder or review worktree$clickup" ;;
        opened|locked) ;;
        *) result INFO "can't tell whether MR !$iid ($task) is finished: if it's merged or closed, run /cleanup $task" ;;
      esac
    done
  else
    result INFO "tasks with an MR: ${#finished_tasks[@]}. Without glab logged in, it can't tell which are finished; clean one up with /cleanup <task-id>"
  fi
fi

# ---------- the base branch (base-branch.sh, #156) ----------
# Origin's default branch, to paste into .agent.env, and a WARN when the
# configured BASE_BRANCH isn't on origin. Silent when it can't tell (offline).
source "$(dirname "$0")/base-branch.sh"
detected_base="$(detect_base_branch)"
result INFO "BASE_BRANCH=\"$detected_base\"   (origin's default branch; change it in .agent.env if your MRs target another branch, e.g. develop)"
base="$(bash -c 'source scripts/agent/config.sh >/dev/null 2>&1; printf "%s" "$BASE_BRANCH"' 2>/dev/null)"
base="${base:-main}"
base_branch_on_origin "$base"
case $? in
  0) result PASS "BASE_BRANCH $base is on origin" ;;
  1) hint=""
     [ "$detected_base" != "$base" ] && hint=". Set BASE_BRANCH=$detected_base in .agent.env (origin's default branch)"
     result WARN "BASE_BRANCH is $base, but origin has no $base branch: tasks would branch from it and MRs target it$hint" ;;
esac

# ---------- test tooling per stack (stacks.sh) ----------
# The commands for this project's stack, or the tools to install: advice only.
source "$(dirname "$0")/stacks.sh"
while IFS= read -r l; do result INFO "$l"; done < <(stack_tooling)
# Paths that change outside the code, which no test may read (#173).
while IFS= read -r l; do result INFO "$l"; done < <(stack_hints)

# ---------- to check by hand ----------
# ---------- models (ADR 0012) ----------
overrides=""; check_model=""
for k in MODEL_DEEP MODEL_BUILD MODEL_CHECK MODEL_CHEAP; do
  v="$(bash -c 'source scripts/agent/config.sh >/dev/null 2>&1; k="$1"; printf "%s" "${!k%$'"'"'\r'"'"'}"' _ "$k" 2>/dev/null)"
  [ -n "$v" ] || continue
  overrides="${overrides:+$overrides, }$k=$v"
  [ "$k" = MODEL_CHECK ] && check_model="$v"
done
[ -n "$overrides" ] && result INFO "model overrides: $overrides (a script can't verify the names: check each stage's model in the chat's subagent details)"
[ -n "$check_model" ] || result INFO "MODEL_CHECK is blank: the verifier and reviewer follow the model picker, maybe the same model family as the implementer. Set it in .agent.env for an independent check"
# A model: line left in one of Otto's agent files (an edited one, kept by
# --update) still pins that agent.
for a in pipeline requirements planner implementer verifier evidence reviewer shipper review-responder gap-checker; do
  f=".github/agents/$a.agent.md"
  [ -f "$f" ] || continue
  awk '{ sub(/\r$/, "") } NR == 1 && $0 == "---" { on = 1; next } on && $0 == "---" { exit } on && /^model:/ { found = 1 } END { exit !found }' "$f" &&
    result WARN "$f pins a model: delete its model: line so it follows the model picker or .agent.env (ADR 0012)"
done

exit "$failed"
