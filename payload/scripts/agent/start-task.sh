#!/usr/bin/env bash
# Usage: start-task.sh <clickup-task-id>      (or the task's URL, #208)
#        start-task.sh <clickup-task-id> <short-slug>
#        start-task.sh <clickup-task-id> --branch <branch>
#        start-task.sh <clickup-task-id> --mr <iid>
#        start-task.sh <clickup-task-id> --branch-only [<slug> | <name/with/slash>]
# Creates (or switches to) the task branch and the .work/<task-id>/ folder, and
# refreshes your personal rules from their master (personal-rules-lib.sh).
#
# With a slug, the branch is <BRANCH_PREFIX>/<task-id>-<slug>, made from
# origin/<BASE_BRANCH>. --branch and --mr adopt work you started outside the
# pipeline (ADR 0004): the branch keeps its name and its commits, and the task
# runs the whole delivery route on top of them. --mr takes the source branch of
# your own open MR. The MR's iid is not recorded here: the shipper finds and
# updates that MR, so verify, review and evidence all run first. It writes
# adopted-commits.md (the branch's commits and changed files) for the planner,
# and with --mr adopted-mr.md (the MR's title and description) for the shipper.
#
# With only the task id (ADR 0010), it writes a task state with no branch and
# touches nothing in git: the requirements agent reads the task first and
# proposes a route in requirements.md. Run this again with that route (a slug,
# --branch, --mr or --branch-only) to apply it: the branch is made or adopted
# then, with every check below, and filled in. Until then the task may only
# fetch and analyse requirements; the router, the push scripts and clickup.sh's
# writes refuse it.
#
# --branch-only (#202, ADR 0010) makes a starting branch and nothing more: you
# build on it by hand. The branch is <name> when it has a "/" (release/2.0),
# <BRANCH_PREFIX>/<task-id>-<slug> for a slug, or <BRANCH_PREFIX>/<task-id>
# with neither. It is made from origin/<BASE_BRANCH>, switched to, pushed with
# `git push -u origin <branch>` (never forced) and recorded with BRANCH_ONLY=yes.
# That push is the only one outside the ship gate, and it's safe only because
# the branch's tip must equal origin/<BASE_BRANCH>: it publishes no commit of
# its own. Its only ClickUp write is the start below, and the router ends the
# run for such a task.
# --branch (or a slug, or --mr) on it later hands it to the pipeline and clears
# BRANCH_ONLY.
#
# Refuses: uncommitted changes; a task already on another branch; the base
# branch; a branch that has diverged from origin (pushes are never forced); with
# --branch-only, a branch that already exists, here or on origin, at a commit
# other than origin/<BASE_BRANCH>; with --mr, an MR that
# isn't yours (use /review-mr), isn't open, comes from a fork or targets a
# branch other than BASE_BRANCH. A branch behind origin/<branch> is
# fast-forwarded. One behind origin/<BASE_BRANCH> is only reported: rebasing or
# merging it stays your call.
set -euo pipefail
source "$(dirname "$0")/config.sh"

USAGE="usage: start-task.sh <clickup-task-id> [<short-slug> | --branch <branch> | --mr <iid> | --branch-only [<slug> | <name/with/slash>]]"
TASK="${1:?$USAGE}"
# A ClickUp task URL in place of the id (#208): anything with :// or
# clickup.com in it is read as one. Accepted: app.clickup.com/t/<id> and
# app.clickup.com/t/<team-id>/<CUSTOM-ID>, with or without http(s)://, any
# ?query or #fragment ignored. Everything after this uses the id, never the URL.
if [[ $TASK == *://* || $TASK == *clickup.com* ]]; then
  _u="${TASK%%#*}"; _u="${_u%%\?*}"
  case "$_u" in https://*) _u="${_u#https://}" ;; http://*) _u="${_u#http://}" ;; esac
  _rest="${_u#app.clickup.com/t/}"; _id=""
  if [ "$_rest" != "$_u" ]; then
    _rest="${_rest%/}"
    if [[ $_rest =~ ^[A-Za-z0-9_-]+$ ]]; then _id="$_rest"
    elif [[ $_rest =~ ^[A-Za-z0-9_-]+/([A-Za-z0-9_-]+)$ ]]; then _id="${BASH_REMATCH[1]}"; fi
  fi
  if [ -z "$_id" ]; then
    echo "Not a ClickUp task URL: $TASK" >&2
    echo "Give the task id, or its URL in one of these forms (with or without https://):" >&2
    echo "  app.clickup.com/t/<id>" >&2
    echo "  app.clickup.com/t/<team-id>/<CUSTOM-ID>" >&2
    exit 1
  fi
  TASK="$_id"
  echo "ClickUp task id: $TASK (from the URL)"
fi
MODE="${2:-}"
ADOPT=""; MR=""; ONLY=""
case "$MODE" in
  --branch) BRANCH="${3:?$USAGE}"; ADOPT=branch ;;
  --branch-only)
            [ $# -le 3 ] || { echo "$USAGE" >&2; exit 1; }
            ONLY=yes; NAME="${3:-}"
            # The router lets only safe characters through (route_args in
            # next-stage.sh); this tells a slug from a full name, and refuses the rest.
            if [ -z "$NAME" ]; then BRANCH="$BRANCH_PREFIX/$TASK"
            elif [[ $NAME == */* && $NAME =~ ^[A-Za-z0-9._][A-Za-z0-9._/-]*$ ]]; then BRANCH="$NAME"
            elif [[ $NAME =~ ^[a-z0-9][a-z0-9-]*$ ]]; then BRANCH="$BRANCH_PREFIX/$TASK-$NAME"
            else
              echo "--branch-only takes a slug (lowercase words joined by -, for $BRANCH_PREFIX/$TASK-<slug>) or a branch name with a / (release/2.0). Got: $NAME" >&2; exit 1
            fi
            git check-ref-format --branch "$BRANCH" > /dev/null 2>&1 || { echo "$BRANCH isn't a valid branch name." >&2; exit 1; } ;;
  --mr)     MR="${3:?$USAGE}"; ADOPT=mr
            case "$MR" in ''|*[!0-9]*) echo "The MR iid must be a number, the 142 in !142. Got: $MR" >&2; exit 1 ;; esac ;;
  "")       ;;   # only the id: requirements first, no branch (ADR 0010)
  -*)       echo "$USAGE" >&2; exit 1 ;;
  *)        BRANCH="$BRANCH_PREFIX/$TASK-$MODE" ;;
esac
DIR="$(task_dir "$TASK")"
MR_TITLE=""; MR_DESC=""   # for --mr: the MR's title and description
source "$(dirname "$0")/personal-rules-lib.sh"

# The ClickUp task (#205): moved forward to CLICKUP_START_STATUS and assigned
# to you, on every route and every run (clickup.sh start leaves a task at or
# past that status alone). It's the one ClickUp write a task with no branch
# yet, or a branch-only one, makes. Unset: nothing. A failure only warns: the
# branch and the work folder matter more.
clickup_start() {
  [ -n "${CLICKUP_START_STATUS:-}" ] || return 0
  "$(dirname "$0")/clickup.sh" start "$TASK" ||
    echo "Warning: couldn't fully update ClickUp task $TASK (see above). The start goes on: move or assign the task yourself if needed." >&2
}

# Only the id: a task state with no branch, and nothing done in git, so a dirty
# tree doesn't matter yet. Its checks run when the route is applied.
if [ -z "$MODE" ]; then
  personal_rules_sync "$REPO_ROOT" > /dev/null
  if [ -f "$DIR/state.env" ] && have="$(state_branch "$TASK" 2>/dev/null)"; then
    echo "Task $TASK is already on branch $have. Work folder: ${DIR#"$REPO_ROOT"/}"
    clickup_start
    exit 0
  fi
  mkdir -p "$DIR/logs"
  state_init "$TASK"
  echo "Task $TASK has no branch yet: requirements first, then the route they propose (ADR 0010). Work folder: ${DIR#"$REPO_ROOT"/}"
  clickup_start
  exit 0
fi

# A task that starts dirty would commit your changes along with its own, and the
# ship gate won't record VERIFIED over uncommitted changes (#161). So refuse,
# naming each tracked file and how to set it aside.
shell_quote() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }
if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
  lines=""; paths=""; gitignore=""; whole=""
  while IFS= read -r -d '' entry; do
    xy="${entry:0:2}"; path="${entry:3}"
    case "$xy" in R*|C*) IFS= read -r -d '' _ ;; esac   # -z: a rename's old path follows
    # git stash push -- <path> refuses a path that left the index (a staged
    # delete, a rename's old path): then stash all of them, which is the same set.
    case "$xy" in D*|R*) whole=1 ;; esac
    case "$xy" in
      ?' ') how=staged ;;
      ' '?) how=modified ;;
      *)    how="staged+modified" ;;
    esac
    lines="$lines$(printf '  %-16s %s' "$how" "$path")"$'\n'
    paths="$paths $(shell_quote "$path")"
    [ "$path" = .gitignore ] && gitignore=1
  done < <(git status --porcelain -z --untracked-files=no)
  {
    echo "You have uncommitted changes to tracked files:"
    printf '%s' "$lines"
    echo "A task would commit them along with its own work. Set them aside first:"
    if [ -n "$whole" ]; then echo "  git stash push"; else echo "  git stash push --$paths"; fi
    echo "and run \`git stash pop\` once you're back on your own branch."
    if [ -n "$gitignore" ]; then
      echo ".gitignore is one of them: commit it on its own (for example on $BASE_BRANCH, through your usual MR) before starting tasks."
    fi
  } >&2
  exit 1
fi

# Your personal rules (ADR 0009): refreshed from the master at every start, so
# an edit to the master reaches the next task. A missing master only warns.
personal_rules_sync "$REPO_ROOT" > /dev/null

if [ "$ADOPT" = mr ]; then
  require glab jq
  source "$(dirname "$0")/forge-lib.sh"
  ME="$(forge_me)" || { echo "Can't look up your glab user (glab api user). Check glab auth status." >&2; exit 1; }
  MR_TEXT="$(forge_mr "$MR" --with-text)" || { echo "Can't read MR !$MR (see above)." >&2; exit 1; }
  MR_LINE="$(head -n1 <<<"$MR_TEXT")"; MR_TITLE="$(sed -n 2p <<<"$MR_TEXT")"; MR_DESC="$(tail -n +3 <<<"$MR_TEXT")"
  IFS=$'\037' read -r _ state author source target _ <<<"$MR_LINE"
  if ! why="$(forge_eligible adopt "$MR_LINE" "$ME" "$BASE_BRANCH")"; then
    case "$why" in
      not-mine) echo "MR !$MR is by $author, not you ($ME). The pipeline only fixes your own MRs. To review a teammate's, run /review-mr $MR." >&2 ;;
      fork) echo "MR !$MR comes from a fork. The pipeline pushes to origin, so it can't adopt it." >&2 ;;
      wrong-target) echo "MR !$MR targets $target, but BASE_BRANCH is $BASE_BRANCH. Adopt only MRs into $BASE_BRANCH." >&2 ;;
      *) echo "MR !$MR is $state, not open. Only an open MR can be adopted." >&2 ;;
    esac
    exit 1
  fi
  BRANCH="$source"
fi

if [ "$BRANCH" = "$BASE_BRANCH" ]; then
  echo "$BRANCH is the base branch (BASE_BRANCH). The pipeline never works on it directly: adopt your feature branch instead." >&2
  exit 1
fi

if [ -f "$DIR/state.env" ]; then
  have="$(state_branch "$TASK" 2>/dev/null || true)"
  if [ -n "$have" ] && [ "$have" != "$BRANCH" ]; then
    echo "Task $TASK is already on branch $have. Run /start-task with that branch, or use a new task id." >&2
    exit 1
  fi
fi

git fetch origin "$BASE_BRANCH" --quiet

# A branch-only task (#202): the branch at origin/<BASE_BRANCH>, pushed once, and
# nothing more. The push skips the ship gate, so its tip must be exactly
# origin/<BASE_BRANCH>: it then publishes no commit that isn't already there.
if [ -n "$ONLY" ]; then
  base="$(git rev-parse "origin/$BASE_BRANCH")"
  taken="already exists at a commit other than origin/$BASE_BRANCH. --branch-only only makes a new branch at origin/$BASE_BRANCH and pushes nothing else. Pick another name, or hand that branch to the pipeline with /start-task $TASK --branch $BRANCH."
  if git show-ref --verify --quiet "refs/heads/$BRANCH" && [ "$(git rev-parse "refs/heads/$BRANCH")" != "$base" ]; then
    echo "Your $BRANCH $taken" >&2; exit 1
  fi
  rc=0; on_origin="$(git ls-remote --exit-code --heads origin "refs/heads/$BRANCH")" || rc=$?
  case "$rc" in
    0) [ "$(cut -f1 <<<"$on_origin" | head -n1)" = "$base" ] || { echo "origin/$BRANCH $taken" >&2; exit 1; } ;;
    2) ;;
    *) echo "Can't ask origin about $BRANCH (git ls-remote exit $rc, see above). Check your connection and access, then run this again." >&2; exit 1 ;;
  esac
  if git show-ref --verify --quiet "refs/heads/$BRANCH"; then
    git switch --quiet "$BRANCH"
  else
    git switch --quiet --no-track -c "$BRANCH" "origin/$BASE_BRANCH"
  fi
  if [ "$(git rev-parse HEAD)" != "$base" ]; then   # the rule the push relies on, checked right before it
    echo "$BRANCH isn't at origin/$BASE_BRANCH, so it won't be pushed outside the ship gate." >&2; exit 1
  fi
  git push --quiet -u origin "$BRANCH" || { echo "Couldn't push $BRANCH (see above). Nothing was recorded; run this again once it's fixed." >&2; exit 1; }
  mkdir -p "$DIR/logs"
  state_init "$TASK" "$BRANCH"
  if state_branchless "$TASK"; then state_set_branch "$TASK" "$BRANCH"; fi   # the route applied (ADR 0010)
  state_set_branch_only "$TASK"
  echo "Task $TASK is branch-only: created $BRANCH from origin/$BASE_BRANCH and pushed it, and you're on it. Otto does nothing more for this task: build on it yourself. To hand it to the pipeline later: /start-task $TASK --branch $BRANCH. To remove its work folder (the branch stays): /cleanup $TASK."
  clickup_start
  exit 0
fi

if [ -z "$ADOPT" ]; then
  if git show-ref --verify --quiet "refs/heads/$BRANCH"; then
    git switch --quiet "$BRANCH"
  else
    git switch --quiet -c "$BRANCH" "origin/$BASE_BRANCH"
  fi
else
  # ls-remote --exit-code: 0 found, 2 not on origin, anything else an error
  # (network, auth), which must not pass for "only you have this branch".
  remote=no; rc=0
  git ls-remote --exit-code --heads origin "$BRANCH" > /dev/null || rc=$?
  case "$rc" in
    0) git fetch origin "+refs/heads/$BRANCH:refs/remotes/origin/$BRANCH" --quiet; remote=yes ;;
    2) ;;
    *) echo "Can't ask origin about $BRANCH (git ls-remote exit $rc, see above). Check your connection and access, then run this again." >&2; exit 1 ;;
  esac
  if git show-ref --verify --quiet "refs/heads/$BRANCH"; then
    if [ "$remote" = yes ]; then
      if ! git merge-base --is-ancestor "$BRANCH" "origin/$BRANCH" && ! git merge-base --is-ancestor "origin/$BRANCH" "$BRANCH"; then
        echo "Your $BRANCH and origin/$BRANCH have diverged. The pipeline never force-pushes: bring them together yourself, then run this again." >&2
        exit 1
      fi
    fi
    git switch --quiet "$BRANCH"
    if [ "$remote" = yes ] && ! git merge-base --is-ancestor "origin/$BRANCH" HEAD; then
      git merge --ff-only --quiet "origin/$BRANCH"
      echo "Fast-forwarded $BRANCH to origin/$BRANCH."
    fi
  elif [ "$remote" = yes ]; then
    git switch --quiet -c "$BRANCH" --track "origin/$BRANCH"
  else
    echo "No branch $BRANCH, here or on origin." >&2
    exit 1
  fi
fi

mkdir -p "$DIR/logs"
state_init "$TASK" "$BRANCH"
if state_branchless "$TASK"; then state_set_branch "$TASK" "$BRANCH"; fi   # the route applied (ADR 0010)
state_clear_branch_only "$TASK"   # a branch-only task handed to the pipeline (#202)
if [ -n "$ADOPT" ]; then
  state_set_adopted "$TASK" "$ADOPT"
  if [ "$ADOPT" = mr ]; then
    printf '# %s\n\n%s\n' "$MR_TITLE" "$MR_DESC" > "$DIR/adopted-mr.md"
  fi
  # What the branch already has, for the planner (it can't run git).
  base="$(git merge-base HEAD "origin/$BASE_BRANCH")"
  { echo "# Adopted branch $BRANCH"; echo
    echo "Commits since it left origin/$BASE_BRANCH:"; echo; echo '~~~'; git log --oneline "$base..HEAD"; echo '~~~'; echo
    echo "Files changed:"; echo; echo '~~~'; git diff --stat "$base" HEAD; echo '~~~'
  } > "$DIR/adopted-commits.md"
  behind="$(git rev-list --count "HEAD..origin/$BASE_BRANCH")"
  if [ "$behind" -gt 0 ]; then
    echo "Note: $BRANCH is $behind commit(s) behind origin/$BASE_BRANCH. The pipeline won't rebase or merge it; do that yourself if you want it up to date."
  fi
  echo "Adopted $BRANCH for task $TASK$([ "$ADOPT" = mr ] && echo " (MR !$MR)"). Work folder: ${DIR#"$REPO_ROOT"/}"
else
  echo "Task $TASK on branch $BRANCH. Work folder: ${DIR#"$REPO_ROOT"/}"
fi
clickup_start
