#!/usr/bin/env bash
# End-to-end test of install.sh against a scratch git repo.
# Usage: tests/test-install.sh     (exit 0 = all passed)
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
. "$ROOT/tests/lib/portable.sh"
pass=0; fail=0
check() { if eval "$2"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $1"; fi; }
run() { "$ROOT/install.sh" --yes "$@" "$T/proj" > "$T/out.txt" 2>&1; }
unset CLICKUP_API_TOKEN   # so doctor.sh, run at the end of each install, has a FAIL to report

git init -q -b main "$T/proj"; cd "$T/proj"
git config user.email t@t; git config user.name t
mkdir -p .github
printf '# Our team rules\n- Use TypeScript strict mode.\n' > .github/copilot-instructions.md
printf 'node_modules/\n' > .gitignore
git add -A; git commit -qm init

# 1. fresh install
run; check "install exits 0" '[ $? -eq 0 ]'
check "the /cleanup skill and its script are installed, in the manifest (#132)" '[ -f .github/skills/cleanup/SKILL.md ] && [ -x scripts/agent/cleanup-task.sh ] && grep -q ".github/skills/cleanup/SKILL.md" .github/agent-pipeline.manifest'
check "the /tasks skill and its script are installed, in the manifest (#209)" '[ -f .github/skills/tasks/SKILL.md ] && [ -x scripts/agent/tasks.sh ] && grep -q ".github/skills/tasks/SKILL.md" .github/agent-pipeline.manifest'
check "the /sync skill and its scripts are installed, in the manifest (#247)" '[ -f .github/skills/sync/SKILL.md ] && [ -x scripts/agent/sync-task.sh ] && [ -f scripts/agent/sync-lib.sh ] && [ -f scripts/agent/commit-lib.sh ] && grep -q ".github/skills/sync/SKILL.md" .github/agent-pipeline.manifest && grep -q "scripts/agent/sync-task.sh" .github/agent-pipeline.manifest'
check "agents copied" '[ -f .github/agents/reviewer.agent.md ]'
check "orchestrator copied" '[ -f .github/agents/pipeline.agent.md ]'
check "gap-checker copied, listed in the manifest (#123)" '[ -f .github/agents/gap-checker.agent.md ] && grep -q ".github/agents/gap-checker.agent.md" .github/agent-pipeline.manifest'
check "hooks copied" '[ -f .github/hooks/pipeline-guard.json ]'
check "scripts executable" '[ -x scripts/agent/run-checks.sh ] && [ -x scripts/agent/hooks/pre-tool-guard.sh ]'
check "every payload script is 100755 in git" '[ -z "$(git -C "$ROOT" ls-files -s -- "payload/*.sh" | awk "\$1 != \"100755\" { print \$4 }")" ]'
check "manifest written" '[ -f .github/agent-pipeline.manifest ]'
check "team rules kept" 'grep -q "TypeScript strict" .github/copilot-instructions.md'
check "pipeline rules appended once" '[ "$(grep -c "BEGIN agent-pipeline" .github/copilot-instructions.md)" -eq 1 ]'
check "gitignore kept + block added" 'grep -q node_modules .gitignore && grep -q "^.work/$" .gitignore'
check "the block was added: warns to commit .gitignore before the first /start-task (#161 AC-3)" 'grep -q "^  ! \.gitignore changed: commit it before your first /start-task" "$T/out.txt"'
check ".agent.env created" '[ -f .agent.env ]'
check "guard smoke test passed" 'grep -q "hook guard works" "$T/out.txt"'
check "the installer ends by running doctor.sh" 'grep -q "^Checking the setup (scripts/agent/doctor.sh)" "$T/out.txt" && grep -qE "^(PASS|WARN|FAIL|INFO) " "$T/out.txt"'
check "a FAIL from doctor.sh doesn't fail the install, and says to run it again" 'grep -q "^FAIL " "$T/out.txt" && grep -q "run scripts/agent/doctor.sh again" "$T/out.txt"'
check "the installer has no guard test of its own (doctor.sh does it)" '! grep -q "permissionDecision" "$ROOT/install.sh"'
check "a fresh install shows doctor's test tooling section, and step 1 points at it (#131)" 'grep -q "^INFO  test tooling: unknown stack" "$T/out.txt" && grep -q "1\. Check \.agent\.env.*test tooling" "$T/out.txt"'
check "a fresh install prints the detected BASE_BRANCH, and step 1 points at it (#156)" 'grep -q "^INFO  BASE_BRANCH=\"main\"   (origin" "$T/out.txt" && grep -q "1\. Check \.agent\.env.*BASE_BRANCH" "$T/out.txt"'
check "step 1 no longer says to fill in .agent.env (#157)" '! grep -q "1\. Fill in" "$T/out.txt"'
# #157: a fresh install seeds .agent.env from detection (ADR 0007).
# seeded <key> <value>: .agent.env sets the key to exactly that value.
seeded() { (set +u; source ./.agent.env >/dev/null 2>&1; eval "[ \"\${$1+set}\" = set ] && [ \"\${$1}\" = \"\$2\" ]"); }
# comment_above <key> <text>: the line above the key's line holds the text.
comment_above() { awk -v k="$1" -v t="$2" 'index($0, k "=") == 1 { exit !(index(prev, t) == 1) } { prev = $0 } END { }' .agent.env && grep -q "^$1=" .agent.env; }
check "unknown stack: install says it created .agent.env from detection (#157 AC-4)" 'grep -q "created .agent.env from detection (unknown stack)" "$T/out.txt"'
for k in LINT_CMD TYPECHECK_CMD UNIT_CMD INTEGRATION_CMD; do
  check "unknown stack: $k is empty, under \"set this by hand\", not the Node default (#157 AC-4)" 'seeded $k "" && comment_above $k "# not detected: set this by hand"'
done
check "unknown stack: the summary lists the skipped checks (#157 AC-2)" 'grep -q "skipped checks (empty in .agent.env): LINT_CMD TYPECHECK_CMD UNIT_CMD INTEGRATION_CMD" "$T/out.txt"'
check "unknown stack: BASE_BRANCH is the detected main (#157)" 'grep -qx "BASE_BRANCH=main" .agent.env'
check "the rest of the example is kept: comments and other keys (#157)" 'grep -qx "BRANCH_PREFIX=feature" .agent.env && grep -q "^# Your project.s commands" .agent.env && grep -qx "MAX_AUTO_FIX_ROUNDS=2" .agent.env'
check "E2E_CMD is not set in the seeded .agent.env (#157 AC-6)" '! grep -qE "^[[:space:]]*(export[[:space:]]+)?E2E_CMD=" .agent.env'
check "the seeded .agent.env sources cleanly through config.sh (#157 AC-7)" 'bash -c "set -u; source scripts/agent/config.sh" >/dev/null 2>&1'
scripts/agent/run-checks.sh seed-check lint types unit integration > "$T/checks.txt" 2>&1
check "run-checks.sh skips the empty checks (#157 AC-7)" '[ $? -eq 0 ] && [ "$(grep -c "^SKIP  " "$T/checks.txt")" -eq 4 ]'
rm -rf .work

# 1b. #157 AC-1, AC-2, AC-6, AC-7: a fresh install in a Laravel project with
# PHPUnit (Unit and Feature suites), a build script, and an origin whose
# default branch is develop.
git init -q -b main "$T/lara"; cd "$T/lara"
git config user.email t@t; git config user.name t
echo '{"require":{"laravel/framework":"^11.0"},"require-dev":{"phpunit/phpunit":"^11.0"}}' > composer.json
touch artisan
echo '{"scripts":{"build":"vite build"}}' > package.json
cat > phpunit.xml <<'EOF'
<phpunit><testsuites>
<testsuite name="Unit"><directory>tests/Unit</directory></testsuite>
<testsuite name="Feature"><directory>tests/Feature</directory></testsuite>
</testsuites></phpunit>
EOF
git add -A; git commit -qm init
git init -q --bare -b develop "$T/lara-origin.git"
git remote add origin "$T/lara-origin.git"
git push -q origin HEAD:develop 2>/dev/null
git fetch -q origin && git remote set-head origin -a >/dev/null 2>&1
"$ROOT/install.sh" --yes . > "$T/out.txt" 2>&1
check "Laravel: install exits 0" '[ $? -eq 0 ]'
check "Laravel: install says it created .agent.env from detection (Laravel) (#157)" 'grep -q "created .agent.env from detection (Laravel)" "$T/out.txt"'
check "Laravel: BASE_BRANCH=develop, origin's default (#157 AC-1)" 'grep -qx "BASE_BRANCH=develop" .agent.env'
check "Laravel: UNIT_CMD runs PHPUnit's Unit suite (#157 AC-1)" 'seeded UNIT_CMD "vendor/bin/phpunit --testsuite=Unit"'
check "Laravel: INTEGRATION_CMD runs PHPUnit's Feature suite (#157 AC-1)" 'seeded INTEGRATION_CMD "vendor/bin/phpunit --testsuite=Feature"'
check "Laravel: PHPUnit wins over the Pest recommendation: no comment above UNIT_CMD (#157)" '! comment_above UNIT_CMD "#"'
check "Laravel: EVIDENCE_START_CMD builds, then serves (#157 AC-1)" 'seeded EVIDENCE_START_CMD "npm run build && php artisan serve"'
check "Laravel: EVIDENCE_BASE_URL is artisan serve's (#157 AC-1)" 'seeded EVIDENCE_BASE_URL "http://127.0.0.1:8000"'
check "Laravel: INSTALL_CMD is composer install (#157)" 'seeded INSTALL_CMD "composer install"'
check "Laravel: TYPECHECK_CMD is empty, under a Larastan recommendation (#157 AC-1)" 'seeded TYPECHECK_CMD "" && comment_above TYPECHECK_CMD "# not detected: recommended Larastan (composer require larastan/larastan --dev" && grep -B1 "^TYPECHECK_CMD=" .agent.env | head -n1 | grep -q "), then set this$"'
check "Laravel: LINT_CMD is empty, under a Pint recommendation (#157 AC-1)" 'seeded LINT_CMD "" && comment_above LINT_CMD "# not detected: recommended Pint (composer require laravel/pint --dev), then set this"'
check "Laravel: a missing tool's command is never written (#157)" '! grep -q "pint --test\"\|phpstan analyse\"" .agent.env'
check "Laravel: the summary lists the skipped checks (#157 AC-2)" 'grep -q "skipped checks (empty in .agent.env): LINT_CMD TYPECHECK_CMD$" "$T/out.txt"'
check "Laravel: E2E_CMD is not set (#157 AC-6)" '! grep -qE "^[[:space:]]*(export[[:space:]]+)?E2E_CMD=" .agent.env'
check "Laravel: the seeded .agent.env sources cleanly through config.sh (#157 AC-7)" '[ "$(bash -c "source scripts/agent/config.sh >/dev/null 2>&1; printf %s \"\$UNIT_CMD|\$LINT_CMD|\$BASE_BRANCH\"")" = "vendor/bin/phpunit --testsuite=Unit||develop" ]'
scripts/agent/run-checks.sh seed-check lint types > "$T/checks.txt" 2>&1
check "Laravel: run-checks.sh skips lint and types (#157 AC-7)" 'grep -q "^SKIP  lint" "$T/checks.txt" && grep -q "^SKIP  types" "$T/checks.txt"'

# 1c. #157 AC-3: a fresh install in a Node project writes the detected scripts
# with its package manager.
git init -q -b main "$T/node"; cd "$T/node"
git config user.email t@t; git config user.name t
echo '{"scripts":{"lint":"eslint .","typecheck":"tsc","test":"vitest","dev":"vite"},"devDependencies":{"vite":"^5"}}' > package.json
touch pnpm-lock.yaml
git add -A; git commit -qm init
"$ROOT/install.sh" --yes . > "$T/out.txt" 2>&1
check "Node: install says it created .agent.env from detection (Node) (#157)" 'grep -q "created .agent.env from detection (Node)" "$T/out.txt"'
check "Node: the scripts run with pnpm (#157 AC-3)" 'seeded LINT_CMD "pnpm run lint" && seeded TYPECHECK_CMD "pnpm run typecheck" && seeded UNIT_CMD "pnpm run test"'
check "Node: INSTALL_CMD uses the lockfile's package manager (#157 AC-3)" 'seeded INSTALL_CMD "pnpm install --frozen-lockfile"'
check "Node: the evidence start command and URL (#157 AC-3)" 'seeded EVIDENCE_START_CMD "pnpm run dev" && seeded EVIDENCE_BASE_URL "http://localhost:5173"'
check "Node: no test:integration script, so INTEGRATION_CMD is empty, set by hand (#157)" 'seeded INTEGRATION_CMD "" && comment_above INTEGRATION_CMD "# not detected: set this by hand"'
check "Node: the summary lists only the skipped check (#157 AC-2)" 'grep -q "skipped checks (empty in .agent.env): INTEGRATION_CMD$" "$T/out.txt"'
check "Node: E2E_CMD is not set (#157 AC-6)" '! grep -qE "^[[:space:]]*(export[[:space:]]+)?E2E_CMD=" .agent.env'

# 1d. #157 AC-5: a fresh install where .agent.env already exists leaves it as is.
git init -q -b main "$T/kept"; cd "$T/kept"
git config user.email t@t; git config user.name t
echo '{"scripts":{"lint":"eslint ."}}' > package.json
printf 'LINT_CMD="my lint"\n' > .agent.env; cp .agent.env "$T/env.kept"
git add package.json; git commit -qm init
"$ROOT/install.sh" --yes . > "$T/out.txt" 2>&1
check "an existing .agent.env: a fresh install leaves it byte for byte (#157 AC-5)" 'cmp -s .agent.env "$T/env.kept" && grep -q ".agent.env exists: left untouched" "$T/out.txt"'
check "an existing .agent.env: no seeding summary (#157 AC-5)" '! grep -q "from detection\|skipped checks" "$T/out.txt"'
cd "$T/proj"

# 2. second install refused
run; check "reinstall refused" 'grep -q "already installed" "$T/out.txt"'

# 3. update with no changes
echo 'MY_SETTING=1' >> .agent.env
echo '{}' > composer.json; touch artisan; cp .agent.env "$T/env.before"
run --update; check "update ok" 'grep -q "0 written" "$T/out.txt"'
check ".agent.env untouched" 'grep -q MY_SETTING .agent.env && cmp -s .agent.env "$T/env.before"'
check "--update shows the test tooling section for the stack (#131)" 'grep -q "^INFO  test tooling: Laravel" "$T/out.txt" && grep -q "1\. Check \.agent\.env.*test tooling" "$T/out.txt"'
check "--update installs nothing the section recommends (#131)" '[ ! -e vendor ] && [ ! -e node_modules ] && [ ! -e composer.lock ]'
rm composer.json artisan
check "rules block not duplicated" '[ "$(grep -c "BEGIN agent-pipeline" .github/copilot-instructions.md)" -eq 1 ]'
check "gitignore block not duplicated" '[ "$(grep -c "BEGIN agent-pipeline" .gitignore)" -eq 1 ]'
check "the block was already up to date: no .gitignore warning (#161 AC-3)" '! grep -q "\.gitignore changed" "$T/out.txt"'
sedi '/^\*\.new$/d' .gitignore   # an older block, without a line added since
run --update
check "an update that changes the block: the .gitignore warning (#161 AC-3)" 'grep -qx "\*\.new" .gitignore && grep -q "\.gitignore changed: commit it" "$T/out.txt"'

# 4. user changes a file, then a new version changes the same file
echo "# my tweak" >> .github/agents/planner.agent.md
cp -r "$ROOT" "$T/v2"; echo "# v2 change" >> "$T/v2/payload/.github/agents/planner.agent.md"
echo "# v2 change" >> "$T/v2/payload/.github/agents/shipper.agent.md"
rm "$T/v2/payload/scripts/agent/push-branch.sh"; echo v9.9.9 > "$T/v2/VERSION"
rm -r "$T/v2/payload/.github/hooks"   # a whole folder dropped, one no hand-kept list names (#189)
"$T/v2/install.sh" --yes --update "$T/proj" > "$T/out.txt" 2>&1
check "changed file kept" 'grep -q "my tweak" .github/agents/planner.agent.md && ! grep -q "v2 change" .github/agents/planner.agent.md'
check "unchanged file updated" 'grep -q "v2 change" .github/agents/shipper.agent.md'
check "dropped file removed" '[ ! -f scripts/agent/push-branch.sh ]'
check "a dropped folder is removed once it's empty (#189)" '[ ! -e .github/hooks ]'
check "manifest version bumped" 'head -n1 .github/agent-pipeline.manifest | grep -q v9.9.9'

# 5. --force replaces the changed file and keeps a backup
"$T/v2/install.sh" --yes --update --force "$T/proj" > "$T/out.txt" 2>&1
check "forced update applied" 'grep -q "v2 change" .github/agents/planner.agent.md'
check "backup kept" 'grep -q "my tweak" .github/agents/planner.agent.md.bak'

# 6. uninstall
mkdir -p .github/skills/mine; echo "# mine" > .github/skills/mine/SKILL.md; echo "echo mine" > scripts/agent/my.sh   # the user's own files
"$T/v2/install.sh" --yes --uninstall "$T/proj" > "$T/out.txt" 2>&1
check "uninstall leaves no empty folder under .github/, scripts/ or docs/ (#189)" '[ -z "$(find .github scripts docs -type d -empty 2>/dev/null)" ]'
check "uninstall keeps a folder that holds the user's own file (#189)" '[ -f .github/skills/mine/SKILL.md ] && [ -f scripts/agent/my.sh ]'
check "agents removed" '[ ! -d .github/agents ] || [ -z "$(ls -A .github/agents | grep -v .bak)" ]'
check "orchestrator removed" '[ ! -f .github/agents/pipeline.agent.md ]'
check "scripts removed" '[ ! -f scripts/agent/run-checks.sh ]'
check "manifest removed" '[ ! -f .github/agent-pipeline.manifest ]'
check "team rules survive uninstall" 'grep -q "TypeScript strict" .github/copilot-instructions.md && ! grep -q "agent-pipeline" .github/copilot-instructions.md'
check "gitignore restored" 'grep -q node_modules .gitignore && ! grep -q "agent-pipeline" .gitignore'
check ".agent.env kept" '[ -f .agent.env ]'

# 6b. #189: uninstall from a repo with nothing of the user's in .github/, scripts/ or docs/
git init -q -b main "$T/bare189"; cd "$T/bare189"
git config user.email t@t; git config user.name t
echo x > README.md; git add -A; git commit -qm init
"$ROOT/install.sh" --yes . > "$T/out.txt" 2>&1
"$ROOT/install.sh" --yes --uninstall . > "$T/out.txt" 2>&1
check "uninstall with nothing of yours there: no empty folder left behind, scripts/ and .github/ included (#189)" '[ -z "$(find . -path ./.git -prune -o -type d -empty -print)" ] && [ ! -e scripts ]'
cd "$T/proj"

# 7. not a git repo
mkdir "$T/plain"; "$ROOT/install.sh" --yes "$T/plain" > "$T/out.txt" 2>&1
check "non-git target refused" 'grep -q "not inside a git repository" "$T/out.txt"'

# 7b. run by a relative path from the clone: it installs from the clone's payload, not a download
git init -q -b main "$T/rel"
mkdir "$T/nocurl"; printf '#!/bin/sh\necho "fake curl: no network" >&2\nexit 1\n' > "$T/nocurl/curl"; chmod +x "$T/nocurl/curl"
(cd "$ROOT" && PATH="$T/nocurl:$PATH" PIPELINE_REPO=nobody/unreachable ./install.sh --yes "$T/rel") > "$T/out.txt" 2>&1
check "relative-path run exits 0" '[ $? -eq 0 ]'
check "relative-path run doesn't download" '! grep -q "Downloading" "$T/out.txt"'
check "relative-path run installs the clone's payload" 'cmp -s "$T/rel/.github/agents/pipeline.agent.md" "$ROOT/payload/.github/agents/pipeline.agent.md"'

# 7c. piped like curl | bash: the script arrives on stdin, so no step may read
# stdin, or it eats the rest of the script. A fake npx that reads stdin (as the
# real one can) and a fake curl that serves this clone's payload as the release.
git init -q -b main "$T/piped"; git -C "$T/piped" commit -q --allow-empty -m init
mkdir -p "$T/pipebin" "$T/rel-src/otto-x"
cp -r "$ROOT/install.sh" "$ROOT/VERSION" "$ROOT/payload" "$T/rel-src/otto-x/"
tar -czf "$T/release.tgz" -C "$T/rel-src" otto-x
printf '#!/bin/sh\ncat "%s"\n' "$T/release.tgz" > "$T/pipebin/curl"
printf '#!/bin/sh\ncat > /dev/null\nexit 0\n' > "$T/pipebin/npx"
printf '#!/bin/sh\ncat > /dev/null\nexit 1\n' > "$T/pipebin/glab"
chmod +x "$T/pipebin/curl" "$T/pipebin/npx" "$T/pipebin/glab"
(cd "$T/piped" && PATH="$T/pipebin:$PATH" bash -s -- --yes --with-skills < "$ROOT/install.sh") > "$T/out.txt" 2>&1
check "piped install: the skills step doesn't eat the rest of the script" 'grep -q "^Checking the setup (scripts/agent/doctor.sh)" "$T/out.txt"'
check "piped install: doctor.sh doesn't eat it either, the install reaches Done" 'grep -q "^Done. Next steps:" "$T/out.txt"'

# 7d. the skills on a first install, run by a person (no agent detected): with
# stdin not a terminal, the real `skills add` stops at its "Select skills" prompt
# and installs nothing unless it gets -y. This fake npx does the same.
git init -q -b main "$T/skilled"; git -C "$T/skilled" commit -q --allow-empty -m init
mkdir -p "$T/skillbin"
cat > "$T/skillbin/npx" <<'EOF'
#!/bin/sh
[ "$1" = -y ] && shift
[ "$1" = skills ] && [ "$2" = add ] || exit 1
repo="$3"; shift 3; yes=false
for a in "$@"; do case "$a" in -y|--yes) yes=true ;; esac; done
$yes || { echo "[SKILLS_PROMPT_REQUIRES_TTY] Nothing was installed." >&2; exit 1; }
mkdir -p ".agents/skills/${repo#*/}"
EOF
chmod +x "$T/skillbin/npx"
PATH="$T/skillbin:$PATH" "$ROOT/install.sh" --yes --with-skills "$T/skilled" > "$T/out.txt" 2>&1
check "first install: the ponytail skill is installed" '[ -d "$T/skilled/.agents/skills/ponytail" ] && grep -q "✓ ponytail" "$T/out.txt"'
check "first install: the caveman skill is installed" '[ -d "$T/skilled/.agents/skills/caveman" ] && grep -q "✓ caveman" "$T/out.txt"'
check "first install: no skill install failed" '! grep -q "install failed" "$T/out.txt"'

# 7e. --local: the pipeline stays on this machine. The ignores go in
# .git/info/exclude, the rules in their own ignored file, and no tracked file
# changes, so start-task.sh and the ship gate see a clean tree.
git init -q -b main "$T/loc"; cd "$T/loc"
git config user.email t@t; git config user.name t
mkdir -p .github scripts
printf '# Our team rules\n' > .github/copilot-instructions.md
printf 'node_modules/\n' > .gitignore
printf 'echo build\n' > scripts/build.sh
git add -A; git commit -qm init
EXCLUDE="$(git rev-parse --git-path info/exclude)"
LOCAL_RULES=.github/instructions/agent-pipeline.instructions.md
PATH="$T/skillbin:$PATH" "$ROOT/install.sh" --yes --local --with-skills . > "$T/out.txt" 2>&1
check "local: install exits 0" '[ $? -eq 0 ]'
check "local: pipeline files installed" '[ -x scripts/agent/run-checks.sh ] && [ -f .github/agents/pipeline.agent.md ]'
check "local: git status shows nothing, not even untracked files" '[ -z "$(git status --porcelain)" ]'
check "local: no .gitignore warning (#161 AC-3)" '! grep -q "\.gitignore changed" "$T/out.txt"'
check "local: copilot-instructions.md and .gitignore untouched" 'git diff --quiet HEAD -- .github/copilot-instructions.md .gitignore'
check "local: the rules are in their own file, applied to every chat" 'head -n3 "$LOCAL_RULES" | grep -q "^applyTo: \"\*\*\"" && grep -q "Delivery pipeline" "$LOCAL_RULES"'
check "local: the ignores are in .git/info/exclude, once" '[ "$(grep -c "BEGIN agent-pipeline" "$EXCLUDE")" -eq 1 ] && grep -qx "/scripts/agent/run-checks.sh" "$EXCLUDE" && grep -qx ".work/" "$EXCLUDE"'
check "local: the project's own scripts/ files aren't ignored" '! git check-ignore -q scripts/new.sh && ! git check-ignore -q .github/agents/ours.agent.md'
check "local: the manifest records local mode" 'grep -qx "# local" .github/agent-pipeline.manifest'
check "local: the next steps don't say to commit the pipeline" 'grep -q "kept out of git" "$T/out.txt"'
mkdir -p .agents/skills/grilling; echo x > .agents/skills/grilling/SKILL.md
check "local: the whole .agents/ is excluded, so any other skill stays out of git (#115)" 'grep -qx "/.agents/" "$EXCLUDE" && ! grep -q "ponytail" "$EXCLUDE" && [ -z "$(git status --porcelain)" ]'
# An install from before #115 excluded only the ponytail and caveman folders.
sedi 's#^/\.agents/$#/.agents/skills/ponytail*/\n/.agents/skills/caveman*/#' "$EXCLUDE"
"$ROOT/install.sh" --yes --update . > "$T/out.txt" 2>&1
check "local: --update stays local without the flag" '[ -z "$(git status --porcelain)" ] && [ "$(grep -c "BEGIN agent-pipeline" "$EXCLUDE")" -eq 1 ] && grep -qx "# local" .github/agent-pipeline.manifest'
check "local: --update replaces the old ponytail/caveman lines with /.agents/" 'grep -qx "/.agents/" "$EXCLUDE" && ! grep -q "ponytail" "$EXCLUDE"'
"$ROOT/install.sh" --yes --uninstall . > "$T/out.txt" 2>&1
check "local: uninstall removes the rules file and the exclude block" '[ ! -f "$LOCAL_RULES" ] && ! grep -q "agent-pipeline" "$EXCLUDE"'
check "local: uninstall leaves the tracked files as they were" 'git diff --quiet HEAD'

# 7f. --update --local on a shared install whose files are committed: ignoring
# doesn't untrack them, so the installer says how.
git init -q -b main "$T/sw"; cd "$T/sw"; git config user.email t@t; git config user.name t
git commit -q --allow-empty -m init
"$ROOT/install.sh" --yes . > /dev/null 2>&1; git add -A; git commit -qm pipeline
check "shared install: .gitignore doesn't ignore .agents/ (#115)" '! grep -q "agents" .gitignore'
mkdir -p .agents/skills/team; echo x > .agents/skills/team/SKILL.md; git add -A; git commit -qm "team skill"
"$ROOT/install.sh" --yes --update --local . > "$T/out.txt" 2>&1
check "switch to local: warns that committed .agents/ files stay tracked" 'grep -q "under .agents/ are committed" "$T/out.txt"'
check "switch to local: says how to untrack the committed pipeline files" 'grep -q "git rm -r --cached" "$T/out.txt"'
check "switch to local: says the old rules block is still in copilot-instructions.md" 'grep -q "copilot-instructions.md still has the pipeline block" "$T/out.txt"'

# 7g. personal rules (#175, ADR 0009): one master file, copied into the project
# on install and --update, always git-excluded, never in the manifest.
git init -q -b main "$T/pr"; cd "$T/pr"; git config user.email t@t; git config user.name t
git commit -q --allow-empty -m init
COPY=.github/instructions/personal.instructions.md
EXCLUDE="$(git rev-parse --git-path info/exclude)"
PHOME="$T/prhome"; mkdir -p "$PHOME"
header() { printf 'Copied from %s by Otto; edit the master, this file is overwritten.' "$1"; }
prun() { env -u OTTO_PERSONAL_RULES HOME="$PHOME" "$ROOT/install.sh" --yes "$@" . > "$T/out.txt" 2>&1; }
prun
check "personal rules: none configured and no fallback: no copy, no warning (AC-4)" '[ $? -eq 0 ] && [ ! -e "$COPY" ] && ! grep -qiE "^(  !|WARN).*personal" "$T/out.txt"'
git add -A; git commit -qm pipeline
mkdir -p "$PHOME/.config/otto"; printf '# My rules\n- Use the MR template.\n' > "$PHOME/.config/otto/AGENTS.md"
prun --update
check "personal rules: --update copies the fallback ~/.config/otto/AGENTS.md (AC-1)" '[ $? -eq 0 ] && grep -qxF "$(header "$PHOME/.config/otto/AGENTS.md")" "$COPY" && grep -qx -- "- Use the MR template." "$COPY"'
check "personal rules: the copy starts with applyTo front matter (AC-1)" '[ "$(head -n3 "$COPY")" = "$(printf -- "---\napplyTo: \"**\"\n---")" ]'
check "personal rules: the install says where the copy came from" 'grep -q "personal rules.*$PHOME/.config/otto/AGENTS.md" "$T/out.txt"'
check "personal rules: shared mode, the copy is in .git/info/exclude, not .gitignore, and the tree stays clean (AC-3)" 'grep -qx "/$COPY" "$EXCLUDE" && ! grep -q personal .gitignore && git check-ignore -q "$COPY" && [ -z "$(git status --porcelain --ignored=no -- .github/instructions)" ]'
check "personal rules: the copy isn't in the manifest" '! grep -qF "$COPY" .github/agent-pipeline.manifest'
mkdir -p "$T/onedrive"; echo "- From OneDrive." > "$T/onedrive/AGENTS.md"
OTTO_PERSONAL_RULES="$T/onedrive/AGENTS.md" HOME="$PHOME" "$ROOT/install.sh" --yes --update . > "$T/out.txt" 2>&1
check "personal rules: OTTO_PERSONAL_RULES wins over the fallback (AC-1)" '[ $? -eq 0 ] && grep -qxF "$(header "$T/onedrive/AGENTS.md")" "$COPY" && grep -qx -- "- From OneDrive." "$COPY" && ! grep -q "MR template" "$COPY"'
printf 'OTTO_PERSONAL_RULES="%s"\n' "$T/onedrive/AGENTS.md" >> .agent.env
echo "- hand edit" >> "$COPY"
prun --update
check "personal rules: OTTO_PERSONAL_RULES is read from .agent.env too, and a hand edit is overwritten (AC-1)" '[ $? -eq 0 ] && grep -qx -- "- From OneDrive." "$COPY" && ! grep -q "hand edit" "$COPY" && [ ! -e "$COPY.new" ]'
check "personal rules: the exclude line is written once" '[ "$(grep -cx "/$COPY" "$EXCLUDE")" -eq 1 ]'
cp "$COPY" "$T/copy.kept"; mv "$T/onedrive" "$T/onedrive-offline"
prun --update
check "personal rules: a master that's set but missing warns with its path and keeps the copy (AC-4)" '[ $? -eq 0 ] && grep -q "^  ! .*$T/onedrive/AGENTS.md" "$T/out.txt" && cmp -s "$COPY" "$T/copy.kept"'
mv "$T/onedrive-offline" "$T/onedrive"; cp "$T/onedrive/AGENTS.md" "$T/master.kept"
prun --uninstall
check "personal rules: uninstall removes the copy and its exclude line (AC-5)" '[ ! -e "$COPY" ] && ! grep -q personal "$EXCLUDE"'
check "personal rules: uninstall never touches the master (AC-5)" 'cmp -s "$T/onedrive/AGENTS.md" "$T/master.kept" && [ -f "$PHOME/.config/otto/AGENTS.md" ]'
# --local: the copy is excluded the same way, and nothing shows in git status.
git init -q -b main "$T/prl"; cd "$T/prl"; git config user.email t@t; git config user.name t
git commit -q --allow-empty -m init
prun --local
check "personal rules: --local copies the master and excludes it; git status shows nothing (AC-1, AC-3)" '[ $? -eq 0 ] && grep -qx -- "- Use the MR template." "$COPY" && grep -qx "/$COPY" "$(git rev-parse --git-path info/exclude)" && [ -z "$(git status --porcelain)" ]'
prun --update
check "personal rules: --local --update keeps the line once, outside the pipeline block" '[ "$(grep -cx "/$COPY" "$(git rev-parse --git-path info/exclude)")" -eq 1 ] && [ -z "$(git status --porcelain)" ]'
prun --uninstall
check "personal rules: --local uninstall removes the copy and every exclude line it added (AC-5)" '[ ! -e "$COPY" ] && ! grep -q "personal\|agent-pipeline" "$(git rev-parse --git-path info/exclude)"'
cd "$T/proj"

# ---------- 8. updates accept v1.2.x and later only (ADR 0002) ----------
version="$(cat "$ROOT/VERSION")"
# old_install <tag> <dir>: a real install of that release, by its own installer.
# Old installers add skills by default through `npx skills add`, which would
# fetch from npm and GitHub (#133): a fake npx stands in, reading stdin as the
# real one can and logging each call to $T/old-npx.log.
mkdir -p "$T/oldbin"
printf '#!/bin/sh\necho "$*" >> "%s"\ncat > /dev/null\nexit 0\n' "$T/old-npx.log" > "$T/oldbin/npx"; chmod +x "$T/oldbin/npx"
old_install() {
  mkdir -p "$T/src-$1"; git -C "$ROOT" archive "$1" install.sh VERSION payload | tar -x -C "$T/src-$1"
  git init -q -b main "$2"; git -C "$2" config user.email t@t; git -C "$2" config user.name t
  printf 'node_modules/\n' > "$2/.gitignore"; git -C "$2" add -A; git -C "$2" commit -qm init
  PATH="$T/oldbin:$PATH" "$T/src-$1/install.sh" --yes "$2" < /dev/null > "$T/out.txt" 2>&1
}
# snapshot <dir>: every file and its content, to check nothing changed.
snapshot() { (cd "$1" && find . -path ./.git -prune -o -type f -print | sort | xargs sha256sum); }
up() { "$ROOT/install.sh" --yes --update "$@" > "$T/out.txt" 2>&1; }
tags_present() { for t in "$@"; do git -C "$ROOT" cat-file -e "$t^{commit}" 2>/dev/null || return 1; done; }

if tags_present v1.1.0 v1.2.0 v1.2.1 v1.2.2; then
  old_install v1.1.0 "$T/old110"
  check "v1.1.0 installs (by its own installer)" 'head -n1 "$T/old110/.github/agent-pipeline.manifest" | grep -q "agent-pipeline v1.1.0 installed"'
  snapshot "$T/old110" > "$T/before"
  for force in "" --force; do
    up $force "$T/old110"; rc=$?
    check "update ${force:-without --force} from v1.1.0 is refused" '[ $rc -ne 0 ] && grep -q "v1.1.0" "$T/out.txt" && grep -q "v1.2.0 or later" "$T/out.txt"'
    check "the refusal ${force:+(--force) }says how to update to v1.2.2 first" 'grep -qF "SuperEjay/otto/v1.2.2/install.sh | bash -s -- --update" "$T/out.txt"'
    check "a refused update ${force:+(--force) }changes no file" 'snapshot "$T/old110" | cmp -s - "$T/before"'
  done
  # The refusal comes before the payload is fetched: the installer alone, as
  # curl | bash runs it, with a curl that only records it was called.
  mkdir -p "$T/lone" "$T/fakebin"; cp "$ROOT/install.sh" "$T/lone/"
  printf '#!/bin/sh\necho called > "%s/curl-called"\nexit 1\n' "$T" > "$T/fakebin/curl"; chmod +x "$T/fakebin/curl"
  PATH="$T/fakebin:$PATH" "$T/lone/install.sh" --yes --update "$T/old110" > "$T/out.txt" 2>&1
  check "a refused update downloads nothing" 'grep -q "v1.2.0 or later" "$T/out.txt" && [ ! -f "$T/curl-called" ]'
  sedi '1s/.*/# hand-edited/' "$T/old110/.github/agent-pipeline.manifest"
  up "$T/old110"; rc=$?
  check "a manifest with no readable version is refused, saying so" '[ $rc -ne 0 ] && grep -q "can.t tell which version" "$T/out.txt"'

  for tag in v1.2.0 v1.2.1 v1.2.2; do
    old_install $tag "$T/old-$tag"
    up "$T/old-$tag"; rc=$?
    check "update from $tag works" '[ $rc -eq 0 ] && head -n1 "$T/old-$tag/.github/agent-pipeline.manifest" | grep -q "agent-pipeline $version installed"'
  done

  # Kept files and .new copies, on a real v1.2.2 install.
  P="$T/old-v1.2.2b"; old_install v1.2.2 "$P"; cd "$P"
  cp .agent.env "$T/env.v122"
  sedi 's/^model: .*/model: my-pinned-model/' .github/agents/planner.agent.md   # a pinned model, say
  echo "# my tweak" >> scripts/agent/clickup.sh
  up "$P"
  check "update from v1.2.2: .agent.env untouched" 'cmp -s .agent.env "$T/env.v122"'
  check "update from v1.2.2: changed agent kept" 'grep -q "my-pinned-model" .github/agents/planner.agent.md'
  check "update from v1.2.2: the new version next to it as .new" 'cmp -s .github/agents/planner.agent.md.new "$ROOT/payload/.github/agents/planner.agent.md"'
  check "update from v1.2.2: the warning names the .new and auto run" 'grep "planner.agent.md" "$T/out.txt" | grep -q "planner.agent.md.new" && grep "planner.agent.md.new" "$T/out.txt" | grep -qi "auto run"'
  check "a kept script gets a .new too, but no auto-run warning (only agent files need it)" '[ -x scripts/agent/clickup.sh.new ] && grep -q "clickup.sh.new" "$T/out.txt" && ! grep "clickup.sh" "$T/out.txt" | grep -qi "auto run"'
  check "update from v1.2.2: no .new for a file you didn't change" '[ ! -f .github/agents/shipper.agent.md.new ]'
  check "update from v1.2.2: *.new in the .gitignore block" 'awk "/^# BEGIN agent-pipeline/,/^# END agent-pipeline/" .gitignore | grep -qx "\*.new"'
  check "update from v1.2.2: .gitignore block still once" '[ "$(grep -c "BEGIN agent-pipeline" .gitignore)" -eq 1 ] && grep -q node_modules .gitignore'
  echo stale >> .github/agents/planner.agent.md.new
  up "$P"
  check "a second update refreshes a stale .new" 'cmp -s .github/agents/planner.agent.md.new "$ROOT/payload/.github/agents/planner.agent.md"'
  sedi '/^MAX_AUTO_FIX_ROUNDS=/d' .agent.env; up "$P"
  check "a setting .agent.env doesn't set is listed" 'grep -q "MAX_AUTO_FIX_ROUNDS" "$T/out.txt"'
  echo "MAX_AUTO_FIX_ROUNDS=3" >> .agent.env; up "$P"
  check "a setting you added isn't listed as missing" '! grep -q "MAX_AUTO_FIX_ROUNDS" "$T/out.txt"'
  up --force "$P"
  check "--force replaces the changed agent" 'cmp -s .github/agents/planner.agent.md "$ROOT/payload/.github/agents/planner.agent.md"'
  check "--force deletes the .new" '[ ! -f .github/agents/planner.agent.md.new ]'
  cd "$T/proj"
  check "the old installers added skills through the fake npx, never npm or GitHub (#133)" 'grep -q "skills add" "$T/old-npx.log"'
else
  echo "skip: update-floor tests (the v1.1.0-v1.2.2 tags aren't in this clone, e.g. a shallow one)"
fi

# ---------- the README's install and update steps match the installer ----------
README="$ROOT/README.md"
GUIDE="$ROOT/payload/docs/agent-pipeline.md"
# readme_section <heading>: the lines under that "##"/"###" heading, up to the next heading of that level or higher.
readme_section() { awk -v h="$1" 'index($0, "#") == 1 { lvl = index($0, " ") - 1; if (on && lvl <= L) exit; if ($0 == h) { on = 1; L = lvl; next } } on' "$README"; }
# slug <heading text>: GitHub's anchor for a heading.
slug() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9 _-]//g; s/ /-/g'; }
version="$(sed -n 's/^PIPELINE_VERSION="\(.*\)"$/\1/p' "$ROOT/install.sh")"
check "README: the pinned curl install is this version" 'grep -q "SuperEjay/otto/$version/install.sh | bash$" "$README"'
check "README: the pinned curl update is this version" 'grep -q "SuperEjay/otto/$version/install.sh | bash -s -- --update$" "$README"'
via="$(sed -n 's/^UPDATE_VIA="\(.*\)".*/\1/p' "$ROOT/install.sh")"
check "README: every pinned release (clone --branch, checkout, curl URL) is this version" '[ -z "$(grep -oE "(--branch|checkout|SuperEjay/otto/) ?v[0-9]+\.[0-9]+\.[0-9]+" "$README" | grep -v "$version\$" | grep -v "SuperEjay/otto/$via\$")" ]'
check "README: the one other pin is the update-first step, to UPDATE_VIA ($via), with --update" '[ "$(grep -c "SuperEjay/otto/$via/install.sh | bash -s -- --update\$" "$README")" -eq 1 ] && readme_section "## Updating an existing install" | grep -q "v1.2.0 or later"'
check "README: the update links the CHANGELOG's Upgrading to v2" 'grep -q "(CHANGELOG.md#upgrading-to-v2)" "$README" && grep -qx "### Upgrading to v2" "$ROOT/CHANGELOG.md"'
check "VERSION, install.sh and the CHANGELOG's newest release agree" '[ "$(cat "$ROOT/VERSION")" = "$version" ] && [ "$(grep -m1 "^## v" "$ROOT/CHANGELOG.md")" = "## $version" ]'
for flag in $(sed -n 's/^    \(--[a-z-]*\)[)|].*/\1/p' "$ROOT/install.sh"); do
  check "README: the $flag option is documented" 'grep -q -- "\`install.sh [^\`]*$flag" "$README"'
done
for platform in "### macOS" "### Linux" "### Windows with WSL" "### Windows with Git Bash"; do
  check "README: $platform has its own steps" '[ -n "$(readme_section "$platform")" ]'
  for t in git jq curl glab node; do
    check "README: $platform says how to get $t" 'readme_section "$platform" | grep -qw "$t"'
  done
done
check "README: Git Bash is marked unsupported (ADR 0002)" 'readme_section "### Windows with Git Bash" | grep -q "\*\*Unsupported"'
check "README: Git Bash says the guard may not run" 'readme_section "### Windows with Git Bash" | grep -qi "guard"'
check "README: WSL is the supported way on Windows" 'readme_section "### Windows with WSL" | grep -qi "the supported way"'
# ---------- auto run first, manual mode as the fallback (ADR 0002) ----------
# line_of <file> <fixed text>: the first line number containing it, or 99999.
line_of() { grep -nF -- "$2" "$1" | head -n1 | cut -d: -f1 | grep . || echo 99999; }
check "README: What it does leads with the pipeline agent, manual mode after" '[ "$(readme_section "## What it does" | grep -nF "**pipeline**" | head -n1 | cut -d: -f1)" -lt "$(readme_section "## What it does" | grep -nF "manual mode" | head -n1 | cut -d: -f1 || echo 0)" ]'
check "guide: Daily use: auto run comes before Manual mode (fallback)" '[ "$(line_of "$GUIDE" "## Daily use: auto run")" -lt "$(line_of "$GUIDE" "## Manual mode (fallback)")" ] && [ "$(line_of "$GUIDE" "## Manual mode (fallback)")" -lt 99999 ]'
check "guide: no section still named for the old modes" '! grep -qE "^## (Hands-off: auto run|Daily use: stage by stage)" "$GUIDE"'
check "guide: manual mode moves on through the Next: line" 'awk "/^## Manual mode \\(fallback\\)/{on=1;next} /^## /{on=0} on" "$GUIDE" | grep -q "\*\*Next:\*\*"'
check "guide: the diagram caption names the auto run first" 'sed -n "/^\`\`\`/,/^\`\`\`/p" "$GUIDE" | sed -n 2p | grep -q "^Auto run"'
check "README and guide: no handoff buttons" '! grep -qi "handoff button" "$README" "$GUIDE"'
check "guide: alerts are optional and unverified" 'awk "/^### /{on=(\$0 ~ /alerts/)} on" "$GUIDE" | grep -qi "optional" && awk "/^### /{on=(\$0 ~ /alerts/)} on" "$GUIDE" | grep -qi "unverified"'
check "README: Windows warns about CRLF in .sh files" 'readme_section "## Requirements" | grep -q "eol=lf"'
check "README: the update finds the installed version in the manifest" 'readme_section "## Updating an existing install" | grep -q "agent-pipeline.manifest"'
check "README: the update says to merge each .new" 'readme_section "## Updating an existing install" | grep -q "\.new"'
check "README: the update links the CHANGELOG's per-version steps" 'readme_section "## Updating an existing install" | grep -q "(CHANGELOG.md"'
# readme_guide_links_resolve: every link into the guide names a heading that exists there.
readme_guide_links_resolve() {
  local a slugs
  slugs="$(grep '^#' "$GUIDE" | sed -E 's/^#+ //' | while IFS= read -r h; do slug "$h"; echo; done)"
  for a in $(grep -oE 'payload/docs/agent-pipeline\.md#[a-z0-9_-]+' "$README" | sed 's/.*#//' | sort -u); do
    printf '%s\n' "$slugs" | grep -qx "$a" || { echo "  no heading for #$a" >&2; return 1; }
  done
}
check "README: links into the guide's Setup" 'grep -q "payload/docs/agent-pipeline.md#setup-about-15-minutes" "$README"'
check "README: every link into the guide resolves" 'readme_guide_links_resolve'

echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
