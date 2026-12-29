#!/usr/bin/env bash
# Shared settings for the agent pipeline scripts. Source this file; don't run it.
# Override any value in .agent.env at the repo root (see .agent.env.example).

REPO_ROOT="$(git rev-parse --show-toplevel)"
if [ -f "$REPO_ROOT/.agent.env" ]; then
  # shellcheck disable=SC1091
  source "$REPO_ROOT/.agent.env"
fi

: "${BASE_BRANCH:=main}"
: "${BRANCH_PREFIX:=feature}"
: "${WORK_DIR:=$REPO_ROOT/.work}"
: "${LINT_CMD=npm run lint --silent}"
: "${TYPECHECK_CMD=npx tsc --noEmit}"
: "${UNIT_CMD=npm run test:unit --silent}"
: "${INTEGRATION_CMD=npm run test:integration --silent}"
# has_playwright: the project has Playwright (@playwright/test in package.json).
has_playwright() { grep -qs '"@playwright/test"' "$REPO_ROOT/package.json"; }

# e2e runs Playwright only when the project has it; otherwise it's skipped, and
# the verifier records the gap (ADR 0005). Setting E2E_CMD, even to empty, wins.
if [ -z "${E2E_CMD+set}" ]; then
  if has_playwright; then
    E2E_CMD="npx playwright test --reporter=line"
  else
    E2E_CMD=""
  fi
fi
: "${FAIL_TAIL_LINES:=40}"
: "${DUO_USERNAMES:=}"
: "${MAX_REVIEW_ROUNDS:=3}"
: "${MAX_AUTO_FIX_ROUNDS:=2}"
: "${MR_DRAFT:=true}"
: "${EVIDENCE_BASE_URL:=http://localhost:3000}"
: "${EVIDENCE_START_CMD=}"
: "${EVIDENCE_STORAGE_STATE:=}"
: "${EVIDENCE_VIEWPORT:=1440x900}"
: "${INSTALL_CMD=npm ci}"
: "${MR_REVIEW_MAX_FILES:=40}"
# The model for each group of stages (stage-model.sh, ADR 0012). Empty: the
# stage follows the model picker.
: "${MODEL_DEEP:=}"
: "${MODEL_BUILD:=}"
: "${MODEL_CHECK:=}"
: "${MODEL_CHEAP:=}"
# The leak gate (#174, leak-lib.sh): extra patterns, one extended regex per
# line, added to the built-in workflow words and environment details.
: "${LEAK_WORKFLOW_PATTERNS:=}"
: "${LEAK_ENV_PATTERNS:=}"
: "${MR_REVIEW_SKIP_PATTERN:=(^|/)(package-lock\.json|npm-shrinkwrap\.json|yarn\.lock|pnpm-lock\.yaml|bun\.lockb?|Gemfile\.lock|poetry\.lock|Cargo\.lock|composer\.lock|go\.sum)$|\.min\.(js|css)$|\.map$|\.snap$|(^|/)(dist|build|__generated__)/}"

task_dir() { echo "$WORK_DIR/$1"; }

# _git_common_dir: the repo's git folder (the main checkout's .git).
_git_common_dir() { (cd "$REPO_ROOT" && cd "$(git rev-parse --git-common-dir)" && pwd); }

# review_worktree <task>: the MR review's worktree (ADR 0003). It lives in the
# git folder, where test runners and linters run in the checkout can't see it.
review_worktree() { echo "$(_git_common_dir)/pipeline-reviews/$1"; }

# baseline_worktree <task>: the temporary worktree where failing test checks
# run again on the base branch (ADR 0008), next to the review worktrees.
baseline_worktree() { echo "$(_git_common_dir)/pipeline-baselines/$1"; }

# check_cmd <check>: the command configured for a run-checks.sh check, empty
# when it isn't configured. Status 1 for an unknown check.
check_cmd() {
  case "$1" in
    lint)        printf '%s' "$LINT_CMD" ;;
    types)       printf '%s' "$TYPECHECK_CMD" ;;
    unit)        printf '%s' "$UNIT_CMD" ;;
    integration) printf '%s' "$INTEGRATION_CMD" ;;
    e2e)         printf '%s' "$E2E_CMD" ;;
    *)           return 1 ;;
  esac
}

# check_run <dir> <check> <log>: runs the check's command in <dir>, without
# colours, its output (colour codes stripped) in <log>. Status: the command's.
# Callers check first that the check exists and has a command (check_cmd).
check_run() {
  local cmd
  cmd="$(check_cmd "$2")" || return 2
  (cd "$1" && CI=1 NO_COLOR=1 FORCE_COLOR=0 bash -c "$cmd") 2>&1 | sed -E 's/\x1B\[[0-9;]*[A-Za-z]//g' > "$3"
  return "${PIPESTATUS[0]}"
}

require() {
  for bin in "$@"; do
    command -v "$bin" >/dev/null 2>&1 || { echo "Missing dependency: $bin" >&2; exit 1; }
  done
}

# The task state readers and writers (.work/<id>/state.env).
# shellcheck disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/task-state.sh"
