#!/usr/bin/env bash
# Tests doctor.sh, which checks a project's pipeline setup and changes nothing,
# in a scratch repo with a PATH made only of the tools each case allows.
# Usage: tests/test-doctor.sh     (exit 0 = all passed)
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
. "$ROOT/tests/lib/portable.sh"
pass=0; fail=0
check() {
  if eval "$2"; then pass=$((pass + 1)); else
    fail=$((fail + 1)); echo "FAIL: $1"; sed 's/^/      /' "$T/out.txt" 2>/dev/null
  fi
}

# ---------- a PATH with only what we allow ----------
# Real system tools the scripts need, linked into $T/sys. Fakes for the tools a
# case turns on or off go in $T/fake: glab (the shared fake), code (a version),
# node, npx, curl, pdftotext, pandoc.
mkdir -p "$T/sys" "$T/fake"
for t in bash sh env git jq sed awk grep cat head tail tr sort uniq cut find xargs wc mktemp rm mkdir dirname basename date uname printf sha256sum shasum od ls; do
  p="$(command -v "$t" 2>/dev/null)" && [ -x "$p" ] && ln -sf "$p" "$T/sys/$t"
done
fake() {   # fake <name> <exit code> [stdout]
  printf '#!/bin/sh\n[ -n "%s" ] && printf "%%s\\n" "%s"\nexit %s\n' "${3:-}" "${3:-}" "$2" > "$T/fake/$1"; chmod +x "$T/fake/$1"
}
unfake() { rm -f "$T/fake/$1"; }
for t in node npx curl; do fake "$t" 0; done
# glab is the shared fake (tests/lib/fake-glab), its state in $T/forge:
# logged in as "me" until a case adds logged-out.
export FAKE_FORGE="$T/forge"; mkdir -p "$FAKE_FORGE"; echo me > "$FAKE_FORGE/me"
glab_on() { cp "$ROOT/tests/lib/fake-glab/glab" "$T/fake/glab"; rm -f "$FAKE_FORGE/logged-out"; }
glab_logged_out() { glab_on; touch "$FAKE_FORGE/logged-out"; }
glab_on
fake code 0 "1.146.0"

# ---------- scratch project with the pipeline installed ----------
git init -q -b main "$T/proj"; cd "$T/proj"
git config user.email t@t; git config user.name t
mkdir -p scripts .github; cp -r "$ROOT/payload/scripts/agent" scripts/
cp -r "$ROOT/payload/.github/hooks" .github/
cp "$ROOT/payload/.agent.env.example" .agent.env.example; cp .agent.env.example .agent.env
printf '.work/\n.agent.env\n' > .gitignore
git add -A; git commit -qm init

# doc [env...]: run doctor.sh with the allowed PATH and a token exported, unless
# the case says otherwise. Output in $T/out.txt, exit code in $rc.
doc() {
  env -i HOME="$T" PATH="$T/fake:$T/sys" FAKE_FORGE="${FAKE_FORGE:-}" CLICKUP_API_TOKEN="pk_test_123" OTTO_WINDOWS_USERS="$T/win" "$@" \
    bash scripts/agent/doctor.sh > "$T/out.txt" 2>&1; rc=$?
}
line() { grep -E "^$1 +$2" "$T/out.txt"; }   # line <PASS|WARN|FAIL|INFO> <ERE>: a result line
snapshot() { find . -path ./.git -prune -o -type f -print | sort | xargs sha256sum; }

# ---------- all good ----------
snapshot > "$T/before"
doc
check "a good setup: exit 0, no FAIL" '[ $rc -eq 0 ] && ! grep -q "^FAIL" "$T/out.txt"'
for t in git curl jq glab node npx; do
  check "PASS: $t found" 'line PASS "$t\\b"'
done
check "PASS: glab logged in" 'line PASS "glab is logged in"'
check "PASS: the token is exported" 'line PASS "CLICKUP_API_TOKEN is exported"'
check "PASS: .agent.env sets every setting" 'line PASS "\.agent\.env sets every setting"'
check "both ClickUp status settings set: no line about them (#205)" '! grep -q "CLICKUP_START_STATUS isn.t set\|CLICKUP_REVIEW_STATUS isn.t set" "$T/out.txt"'
check "PASS: no CRLF in the scripts" 'line PASS "no CRLF"'
check "PASS: the guard blocked a test git push" 'line PASS "hook guard works"'
check "PASS: VS Code 1.146.0" 'line PASS "VS Code 1\.146\.0"'
check "INFO: a blank MODEL_CHECK is named (ADR 0012)" 'line INFO "MODEL_CHECK is blank"'
check "no override set, no pin left: no other model line" '! grep -q "model overrides\|pins a model" "$T/out.txt"'
sed -i.bak 's/^MODEL_DEEP=.*/MODEL_DEEP="Big One"/; s/^MODEL_CHECK=.*/MODEL_CHECK="Other One"/' .agent.env; doc
check "INFO: overrides are listed, unverified" 'line INFO "model overrides: MODEL_DEEP=Big One, MODEL_CHECK=Other One .*can.t verify"'
check "MODEL_CHECK set: not called blank" '! grep -q "MODEL_CHECK is blank" "$T/out.txt"'
mv .agent.env.bak .agent.env
mkdir -p .github/agents; printf -- '---\nname: planner\nmodel: Old One\n---\nmodel: in the body\n' > .github/agents/planner.agent.md
printf -- '---\nname: shipper\n---\nmodel: in the body\n' > .github/agents/shipper.agent.md
printf -- '---\nname: mine\nmodel: Mine\n---\n' > .github/agents/mine.agent.md; doc
check "WARN: a pin left in one of Otto's agent files, exit 0" '[ $rc -eq 0 ] && line WARN "\.github/agents/planner\.agent\.md pins a model"'
check "no warning for the body, or for your own agents" '[ "$(grep -c "pins a model" "$T/out.txt")" -eq 1 ]'
rm -r .github/agents
check "the optional tools missing are WARN, not FAIL" 'line WARN "pdftotext" && line WARN "pandoc"'
check "every line is PASS, WARN, FAIL or INFO" '! grep -vqE "^(PASS|WARN|FAIL|INFO) " "$T/out.txt"'
check "it changes no file in the project" 'snapshot | cmp -s - "$T/before"'
check "the guard test leaves no .work/hooks.log behind" '[ ! -e .work ]'
check "it never prints the token" '! grep -q "pk_test_123" "$T/out.txt"'

# ---------- each FAIL ----------
unfake glab; doc
check "glab missing: FAIL, exit 1" '[ $rc -eq 1 ] && line FAIL "glab is missing"'
glab_logged_out; doc
check "glab not logged in: FAIL, says how" '[ $rc -eq 1 ] && line FAIL "glab isn.t logged in" && grep -q "glab auth login" "$T/out.txt"'
glab_on
env -i HOME="$T" PATH="$T/fake:$T/sys" bash scripts/agent/doctor.sh > "$T/out.txt" 2>&1; rc=$?
check "token not exported: FAIL, says where to put it" '[ $rc -eq 1 ] && line FAIL "CLICKUP_API_TOKEN isn.t exported" && grep -q "shell profile" "$T/out.txt"'
echo 'CLICKUP_API_TOKEN="pk_test_123"' >> .agent.env; doc
check "token in .agent.env: FAIL, value not printed" '[ $rc -eq 1 ] && line FAIL "CLICKUP_API_TOKEN is set in \.agent\.env" && ! grep -q "pk_test_123" "$T/out.txt"'
sedi '/CLICKUP_API_TOKEN/d' .agent.env
echo 'token: pk_test_123' > notes.txt; git add notes.txt; git commit -qm notes; doc
check "token value in a tracked file: FAIL, names the file, not the value" '[ $rc -eq 1 ] && line FAIL "CLICKUP_API_TOKEN.s value is in a tracked file" && grep -q "notes.txt" "$T/out.txt" && ! grep -q "pk_test_123" "$T/out.txt"'
git rm -q notes.txt; git commit -qm rm
sedi '/^MAX_AUTO_FIX_ROUNDS=/d' .agent.env; doc
check ".agent.env missing a setting: WARN naming it, exit 0" '[ $rc -eq 0 ] && line WARN "\.agent\.env doesn.t set: MAX_AUTO_FIX_ROUNDS"'
mv .agent.env "$T/env.keep"; doc
check "no .agent.env: FAIL" '[ $rc -eq 1 ] && line FAIL "no \.agent\.env"'
mv "$T/env.keep" .agent.env
printf 'echo hi\r\n' >> scripts/agent/clickup.sh; doc
check "CRLF in a script: FAIL naming it" '[ $rc -eq 1 ] && line FAIL "CRLF" && grep -q "scripts/agent/clickup.sh" "$T/out.txt"'
git checkout -q scripts/agent/clickup.sh
doc PIPELINE_GUARD=off
check "PIPELINE_GUARD=off in this shell: FAIL, the guard is off" '[ $rc -eq 1 ] && line FAIL "hook guard" && grep -q "PIPELINE_GUARD=off" "$T/out.txt"'
mv scripts/agent/hooks/pre-tool-guard.sh "$T/guard.keep"; doc
check "the guard script missing: FAIL" '[ $rc -eq 1 ] && line FAIL "hook guard"'
mv "$T/guard.keep" scripts/agent/hooks/pre-tool-guard.sh
fake code 0 "1.99.2"; doc
check "VS Code older than 1.106: FAIL" '[ $rc -eq 1 ] && line FAIL "VS Code 1\.99\.2 is older than 1\.106"'
unfake code; doc
check "no code on PATH: WARN, can't tell" '[ $rc -eq 0 ] && line WARN "can.t tell the VS Code version"'
fake code 0 "1.146.0"

# ---------- VS Code's git.addAICoAuthor (#210) ----------
# HOME is $T, so the Linux user settings are $T/.config/Code/User; the Windows
# profiles (WSL) are under $T/win, through OTTO_WINDOWS_USERS.
VS="$T/.config/Code/User"; WINVS="$T/win/ann/AppData/Roaming/Code/User"; OFF='"git.addAICoAuthor": "off"'
doc
check "no VS Code settings.json: INFO, says so, and prints the line to add" 'line INFO "no VS Code settings.json" && grep -qF "$OFF" "$T/out.txt"'
mkdir -p "$VS"; printf '{\n  "editor.fontSize": 14\n}\n' > "$VS/settings.json"; doc
check "the setting missing: WARN, names the file, prints the line to add" 'line WARN "git.addAICoAuthor is not set" && grep -qF "$VS/settings.json" "$T/out.txt" && grep -qF "$OFF" "$T/out.txt"'
printf '{\n  // "git.addAICoAuthor": "off",\n  "git.addAICoAuthor": "all"\n}\n' > "$VS/settings.json"; doc
check "\"all\" (with \"off\" only in a comment): WARN" 'line WARN "git.addAICoAuthor is \"all\"" && [ $rc -eq 0 ]'
printf '{\n  "git.addAICoAuthor": "off"\n}\n' > "$VS/settings.json"; doc
check "\"off\": PASS" 'line PASS "git.addAICoAuthor is off" && ! line WARN "git.addAICoAuthor"'
rm -r "$T/.config"; mkdir -p "$WINVS"; printf '{ "git.addAICoAuthor": "all" }\n' > "$WINVS/settings.json"; doc
check "under WSL: the Windows profile's settings.json is read" 'line WARN "git.addAICoAuthor is \"all\"" && grep -qF "$WINVS/settings.json" "$T/out.txt"'
printf '{ "git.addAICoAuthor": "off" }\n' > "$WINVS/settings.json"; doc
check "... and \"off\" there: PASS" 'line PASS "git.addAICoAuthor is off"'
rm -r "$T/win"
# ---------- unset ClickUp status settings (#205) ----------
cp .agent.env "$T/env.keep"
sedi '/^CLICKUP_START_STATUS=/d; s/^CLICKUP_REVIEW_STATUS=.*/CLICKUP_REVIEW_STATUS=""/' .agent.env; doc
check "CLICKUP_START_STATUS missing: named, with the line to add" 'line INFO "CLICKUP_START_STATUS isn.t set" && grep -qF "CLICKUP_START_STATUS=\"in progress\"" "$T/out.txt"'
check "CLICKUP_REVIEW_STATUS empty: named, with the line to add" 'line INFO "CLICKUP_REVIEW_STATUS isn.t set" && grep -qF "CLICKUP_REVIEW_STATUS=\"in review\"" "$T/out.txt"'
check "CLICKUP_DONE_STATUS empty (the default, #207): named, with the line to add" 'line INFO "CLICKUP_DONE_STATUS isn.t set" && grep -qF "CLICKUP_DONE_STATUS=\"done\"" "$T/out.txt" && grep "CLICKUP_DONE_STATUS isn" "$T/out.txt" | grep -q "cleaning up a task with a merged MR"'
sedi 's/^CLICKUP_DONE_STATUS=.*/CLICKUP_DONE_STATUS="done"/' .agent.env; doc
check "CLICKUP_DONE_STATUS set: no line about it" '! grep -q "CLICKUP_DONE_STATUS isn.t set" "$T/out.txt"'
cp "$T/env.keep" .agent.env

fake uname 0 "MINGW64_NT-10.0"; doc
check "Windows with Git Bash: FAIL, unsupported, use WSL" '[ $rc -eq 1 ] && line FAIL "Windows with Git Bash is unsupported" && grep -q "WSL" "$T/out.txt"'
unfake uname

# ---------- finished tasks to clean up (ADR 0003, #87, #132) ----------
# mrstate <iid> <state>: the MR as the fake forge has it.
mrstate() { jq -n --argjson i "$1" --arg s "$2" '{iid: $i, state: $s, target_branch: "main"}' > "$FAKE_FORGE/mr-$1.json"; }
# work_task <task> <state.env lines>: a task's work folder, as the scripts leave it.
work_task() { mkdir -p ".work/$1"; printf '%b' "$2" > ".work/$1/state.env"; }
doc
check "no tasks: no line about cleaning up" '! grep -q "/cleanup" "$T/out.txt"'
work_task mr-5 'TASK=mr-5\nKIND=MR_REVIEW\nMR_IID=5\n'
work_task T6 'TASK=T6\nBRANCH=feature/T6-x\nMR_IID=6\n'
work_task mr-8 'TASK=mr-8\nKIND=MR_REVIEW\nMR_IID=8\n'
work_task T9 'TASK=T9\nBRANCH=feature/T9-x\n'
mrstate 5 merged; mrstate 6 closed; mrstate 8 opened
doc
check "an MR review whose MR is merged: WARN with the /cleanup command" '[ $rc -eq 0 ] && line WARN "mr-5 is finished: MR !5 is merged" && grep -q "/cleanup mr-5" "$T/out.txt"'
check "a delivery task whose MR is closed: WARN too" 'line WARN "T6 is finished: MR !6 is closed" && grep -q "/cleanup T6" "$T/out.txt"'
check "an open MR's task is fine: no line" '! grep -q "MR !8" "$T/out.txt"'
check "a task with no MR yet: no line" '! grep -q "T9" "$T/out.txt"'
mrstate 6 merged; echo 'CLICKUP_DONE_STATUS="done"' >> .agent.env; doc
check "a merged delivery task with CLICKUP_DONE_STATUS (#207): the same WARN, its state read right" 'line WARN "T6 is finished: MR !6 is merged" && ! grep -q "can.t tell whether MR !6" "$T/out.txt"'
check "... and it says /cleanup moves its ClickUp task to that status (#228)" 'line WARN "T6 is finished: MR !6 is merged.*/cleanup also moves its ClickUp task to \"done\""'
check "an MR review's merged WARN says nothing about ClickUp" '! grep "mr-5 is finished" "$T/out.txt" | grep -q ClickUp'
sedi '/^CLICKUP_DONE_STATUS="done"$/d' .agent.env
rm "$FAKE_FORGE/mr-6.json"; doc
check "an MR glab can't read: INFO, not a guess" 'line INFO "can.t tell whether MR !6 .T6. is finished"'
glab_logged_out
work_task T10 'TASK=T10\nBRANCH=release/2.0\nBRANCH_ONLY=yes\n'
doc
check "glab not logged in: the states are ignored, one INFO with the count" 'line INFO "tasks with an MR: 3" && ! grep -q "is merged" "$T/out.txt" && grep -q "/cleanup <task-id>" "$T/out.txt"'
check "a branch-only task (#202): WARN it's finished, even without glab" 'line WARN "T10 is finished: a branch-only task" && grep -q "/cleanup T10" "$T/out.txt" && ! grep -q "MR !-" "$T/out.txt"'
glab_on; doc
check "a branch-only task with glab: the same WARN, no MR line" 'line WARN "T10 is finished: a branch-only task" && ! grep -q "MR !-" "$T/out.txt"'
rm -rf .work/mr-5 .work/T6 .work/mr-8 .work/T9 .work/T10

# ---------- e2e without Playwright (#112) ----------
doc
check "no @playwright/test, E2E_CMD not set: INFO, e2e is skipped" '[ $rc -eq 0 ] && line INFO "e2e: skipped"'
echo '{"devDependencies":{"@playwright/test":"^1.50.0"}}' > package.json; doc
check "@playwright/test in package.json: no skip line" '! line INFO "e2e: skipped"'
rm package.json
echo 'E2E_CMD="npx playwright test --reporter=line"' >> .agent.env; doc
check "E2E_CMD runs Playwright, but no @playwright/test: WARN, says how to skip" '[ $rc -eq 0 ] && line WARN "E2E_CMD runs Playwright" && grep -q "E2E_CMD=" "$T/out.txt"'
sedi '/^E2E_CMD=/d' .agent.env; echo 'E2E_CMD="npm run e2e"' >> .agent.env; doc
check "E2E_CMD set to something else: no e2e skip or WARN line" '! line INFO "e2e: skipped" && ! line WARN "E2E_CMD runs"'
sedi '/^E2E_CMD=/d' .agent.env

# ---------- test tooling per stack (#131) ----------
# tooling: the lines of the test tooling section.
tooling() { sed -n '/test tooling/,$p' "$T/out.txt"; }
doc
check "unknown stack: one line, set the commands by hand" 'line INFO "test tooling: unknown stack: set the commands in \.agent\.env by hand" && [ "$(grep -c "test tooling" "$T/out.txt")" -eq 1 ]'

# has <line>: the section prints that line (after "INFO    "). no <KEY>: it prints no KEY= line.
has() { tooling | grep -qF "INFO    $1"; }
no() { ! tooling | grep -q "$1="; }

# #131 AC-1, #155: Node. .agent.env is the example's copy, so no check counts as set.
# A package.json without scripts: only install and the URL have something to say.
echo '{"name":"app"}' > package.json; doc
check "Node: the section names the stack" 'line INFO "test tooling: Node \(package\.json\)"'
check "Node without a lockfile: install is npm ci" 'has "INSTALL_CMD=\"npm ci\""'
for k in LINT_CMD TYPECHECK_CMD UNIT_CMD INTEGRATION_CMD EVIDENCE_START_CMD; do
  check "Node without scripts or tsconfig: no $k line (#155)" 'no $k'
done
check "Node without vite: the URL is port 3000 (#155)" 'has "EVIDENCE_BASE_URL=\"http://localhost:3000\""'
check "Node without @playwright/test: recommends Playwright, with its install commands" 'line INFO " +e2e: none found\. Recommended: Playwright: npm i -D @playwright/test && npx playwright install"'
check "a recommendation is never a WARN or FAIL" '[ $rc -eq 0 ] && ! tooling | grep -qE "^(WARN|FAIL)"'
echo '{"devDependencies":{"@playwright/test":"^1.50.0"}}' > package.json; doc
check "Node with @playwright/test: no recommendation, found by itself" '! tooling | grep -q "ecommended" && line INFO " +e2e: Playwright, which run-checks\.sh finds by itself"'

# #155 AC-4: pnpm, scripts lint, typecheck, test and dev, and vite.
cat > package.json <<'EOF'
{"scripts":{"lint":"eslint .","typecheck":"tsc","test":"vitest","dev":"vite"},"devDependencies":{"vite":"^6.0.0"}}
EOF
touch pnpm-lock.yaml; doc
for l in 'INSTALL_CMD="pnpm install --frozen-lockfile"' 'LINT_CMD="pnpm run lint"' 'TYPECHECK_CMD="pnpm run typecheck"' \
         'UNIT_CMD="pnpm run test"' 'EVIDENCE_START_CMD="pnpm run dev"' 'EVIDENCE_BASE_URL="http://localhost:5173"'; do
  check "Node with pnpm: prints $l" 'has "$l"'
done
check "Node without a test:integration script: no integration line" 'no INTEGRATION_CMD'
rm pnpm-lock.yaml
# The other lockfiles set the package manager too; test:unit beats test; start without dev.
cat > package.json <<'EOF'
{"scripts":{"type-check":"tsc","test":"jest","test:unit":"jest unit","test:integration":"jest int","start":"node server.js"}}
EOF
touch yarn.lock; doc
for l in 'INSTALL_CMD="yarn install --frozen-lockfile"' 'TYPECHECK_CMD="yarn run type-check"' 'UNIT_CMD="yarn run test:unit"' \
         'INTEGRATION_CMD="yarn run test:integration"' 'EVIDENCE_START_CMD="yarn start"'; do
  check "Node with yarn: prints $l" 'has "$l"'
done
rm yarn.lock
for f in bun.lockb bun.lock; do
  touch $f; doc
  check "Node with $f: bun" 'has "INSTALL_CMD=\"bun install --frozen-lockfile\"" && has "UNIT_CMD=\"bun run test:unit\""'
  rm $f
done
doc
check "Node without a lockfile: npm runs the scripts" 'has "UNIT_CMD=\"npm run test:unit\"" && has "EVIDENCE_START_CMD=\"npm start\""'
# AC-5: types falls back to tsc only with a tsconfig.json.
echo '{"name":"app"}' > package.json; touch tsconfig.json; doc
check "Node with tsconfig.json and no typecheck script: tsc" 'has "TYPECHECK_CMD=\"npx tsc --noEmit\""'
rm tsconfig.json package.json

# #131 AC-2, #155 AC-1: Laravel (composer.json + artisan) with only Pest, and no
# vendor/ (a fresh clone). It has a package.json too: Laravel wins over Node.
cat > composer.json <<'EOF'
{"require":{"laravel/framework":"^11.0"},"require-dev":{"pestphp/pest":"^3.0"}}
EOF
echo '{"name":"app"}' > package.json; touch artisan
cat > phpunit.xml <<'EOF'
<phpunit><testsuites>
  <testsuite name="Unit"><directory>tests/Unit</directory></testsuite>
  <testsuite name="Feature"><directory>tests/Feature</directory></testsuite>
</testsuites></phpunit>
EOF
doc
check "Laravel: the section names the stack, not Node" 'line INFO "test tooling: Laravel \(composer\.json, artisan\)" && ! grep -q "Node" "$T/out.txt"'
check "Laravel with Pest: unit runs Pest's Unit suite" 'has "UNIT_CMD=\"vendor/bin/pest --testsuite=Unit\""'
check "Laravel with Pest: integration runs Pest's Feature suite" 'has "INTEGRATION_CMD=\"vendor/bin/pest --testsuite=Feature\""'
check "Laravel with Pest: Pest isn't recommended" '! tooling | grep -q "Recommended: Pest\|recommended: Pest"'
check "Laravel without Pint: recommends it, with its install command" 'has "LINT_CMD=\"vendor/bin/pint --test\"   (recommended: Pint, not installed: composer require laravel/pint --dev)"'
check "Laravel without PHPStan: recommends Larastan, with its install command" 'has "TYPECHECK_CMD=\"vendor/bin/phpstan analyse\"   (recommended: Larastan, not installed: composer require larastan/larastan --dev"'
check "Laravel without e2e: recommends the Pest browser plugin first, with its install commands" 'line INFO " +e2e: none found\. Recommended: the Pest browser plugin: composer require pestphp/pest-plugin-browser --dev && npm install playwright@latest && npx playwright install"'
check "Laravel without e2e: Playwright as the alternative" 'line INFO " +or Playwright: npm i -D @playwright/test && npx playwright install"'
check "Laravel: never suggests Dusk" '! grep -qi "dusk" "$T/out.txt"'
check "Laravel without package-lock.json: install is composer install" 'has "INSTALL_CMD=\"composer install\""'
# AC-3: no build script: artisan serve alone.
check "Laravel without a build script: start is artisan serve" 'has "EVIDENCE_START_CMD=\"php artisan serve\""'
check "Laravel: the URL is artisan serve's" 'has "EVIDENCE_BASE_URL=\"http://127.0.0.1:8000\""'
touch package-lock.json; echo '{"scripts":{"build":"vite build","dev":"vite"}}' > package.json; doc
check "Laravel with package-lock.json: install adds npm ci" 'has "INSTALL_CMD=\"composer install && npm ci\""'
check "Laravel with a build script: build, then artisan serve" 'has "EVIDENCE_START_CMD=\"npm run build && php artisan serve\""'
cat > composer.json <<'EOF'
{"require-dev":{"pestphp/pest":"^3.0","laravel/pint":"^1.0","phpstan/phpstan":"^2.0"}}
EOF
doc
check "Laravel with Pint and PHPStan: no recommendation for them" 'has "LINT_CMD=\"vendor/bin/pint --test\"" && has "TYPECHECK_CMD=\"vendor/bin/phpstan analyse\"" && ! tooling | grep -q "Pint,\|Larastan"'
cat > composer.json <<'EOF'
{"require-dev":{"pestphp/pest":"^3.0","laravel/pint":"^1.0","larastan/larastan":"^3.0","pestphp/pest-plugin-browser":"^4.0"}}
EOF
doc
check "Laravel with Larastan: PHPStan runs it" 'has "TYPECHECK_CMD=\"vendor/bin/phpstan analyse\"" && ! tooling | grep -q "recommended: Larastan"'
check "Laravel with the Pest browser plugin: set E2E_CMD yourself" 'line INFO " +e2e: the Pest browser plugin is installed"'
echo '{"devDependencies":{"@playwright/test":"^1.50.0"}}' > package.json; doc
check "Laravel with @playwright/test: found by itself, nothing recommended" 'line INFO " +e2e: Playwright, which run-checks\.sh finds by itself" && ! tooling | grep -q "ecommended"'
echo '{"name":"app"}' > package.json

# #131 AC-3, #155 AC-1: only PHPUnit in composer.json, no vendor/: PHPUnit, Pest recommended.
echo '{"require-dev":{"phpunit/phpunit":"^11.0"}}' > composer.json; doc
check "Laravel with PHPUnit only: unit and integration run PHPUnit" 'has "UNIT_CMD=\"vendor/bin/phpunit --testsuite=Unit\"" && has "INTEGRATION_CMD=\"vendor/bin/phpunit --testsuite=Feature\""'
check "Laravel with PHPUnit only: recommends Pest, with its install command" '[ "$(tooling | grep -cF "recommended: Pest: composer require pestphp/pest --dev")" -eq 2 ]'
# The suites can be in phpunit.xml.dist instead.
mv phpunit.xml phpunit.xml.dist; doc
check "Laravel: suites in phpunit.xml.dist count too" 'has "UNIT_CMD=\"vendor/bin/phpunit --testsuite=Unit\"" && has "INTEGRATION_CMD=\"vendor/bin/phpunit --testsuite=Feature\""'
# PHPUnit reads phpunit.xml over phpunit.xml.dist: the .dist suites don't count then.
echo '<phpunit><testsuites><testsuite name="All"><directory>tests</directory></testsuite></testsuites></phpunit>' > phpunit.xml; doc
check "Laravel: phpunit.xml wins over phpunit.xml.dist" 'has "UNIT_CMD=\"vendor/bin/phpunit\"" && no INTEGRATION_CMD'
rm phpunit.xml
# composer.json can write an empty require as [] (PHP's json_encode).
echo '{"require":[],"require-dev":{"phpunit/phpunit":"^11.0"}}' > composer.json; doc
check "Laravel: an empty require written as [] still finds PHPUnit in require-dev" 'has "UNIT_CMD=\"vendor/bin/phpunit --testsuite=Unit\""'
echo '{"require-dev":{"phpunit/phpunit":"^11.0"}}' > composer.json
rm phpunit.xml.dist
# #155 AC-2: no Unit or Feature suite: unit runs everything, integration has no command.
echo '<phpunit><testsuites><testsuite name="All"><directory>tests</directory></testsuite></testsuites></phpunit>' > phpunit.xml; doc
check "Laravel without a Unit suite: unit runs the whole suite" 'has "UNIT_CMD=\"vendor/bin/phpunit\""'
check "Laravel without a Feature suite: no integration line" 'no INTEGRATION_CMD'
echo '{"require-dev":{"pestphp/pest":"^3.0"}}' > composer.json; doc
check "Laravel with Pest and no suites: unit runs all of Pest, no integration line" 'has "UNIT_CMD=\"vendor/bin/pest\"" && no INTEGRATION_CMD'
rm phpunit.xml
echo '{}' > composer.json; doc
check "Laravel with neither: recommends Pest and prints its command" 'has "UNIT_CMD=\"vendor/bin/pest --testsuite=Unit\"   (recommended: Pest, not installed:"'

# AC-4: a command .agent.env sets (to other than the example's value) wins.
# The example's Node defaults, as install.sh copies them, don't count as set.
echo 'E2E_CMD="vendor/bin/pest tests/Browser"' >> .agent.env
sedi 's#^LINT_CMD=.*#LINT_CMD="vendor/bin/phpcs"#; s#^TYPECHECK_CMD=.*#TYPECHECK_CMD=#' .agent.env
snapshot > "$T/before"; doc
check "E2E_CMD set: shows it, recommends no e2e tool" 'line INFO " +E2E_CMD is set in \.agent\.env: vendor/bin/pest tests/Browser" && ! tooling | grep -q "Pest browser\|Playwright"'
check "LINT_CMD set: shows it, doesn't recommend Pint" 'line INFO " +LINT_CMD is set in \.agent\.env: vendor/bin/phpcs" && ! tooling | grep -q "Pint"'
check "TYPECHECK_CMD set to empty: shown as skipped, no Larastan" 'line INFO " +TYPECHECK_CMD is set in \.agent\.env: \(empty, so types is skipped\)" && ! tooling | grep -q "Larastan"'
check "UNIT_CMD at the example's Node value: not counted as set, Pest recommended" '! grep -q "UNIT_CMD is set" "$T/out.txt" && tooling | grep -q "UNIT_CMD=\"vendor/bin/pest"'
check "the section changes no file (.agent.env included)" 'snapshot | cmp -s - "$T/before"'
cp .agent.env.example .agent.env
rm -rf composer.json artisan package.json package-lock.json

# ---------- data that changes outside the code (#173) ----------
# Statamic (statamic/cms in composer.json): editors change content/ through the
# control panel, so no test may assert on it. doctor.sh shows the hint, and
# stacks.sh hints prints it for the planner and the reviewer.
hints() { bash scripts/agent/stacks.sh hints "$@" > "$T/out.txt" 2>&1; rc=$?; }
doc
check "no Statamic: no data hint in doctor" '! grep -qi "statamic\|tests own their data" "$T/out.txt"'
hints
check "no Statamic: stacks.sh hints prints nothing, exit 0" '[ $rc -eq 0 ] && [ ! -s "$T/out.txt" ]'
cat > composer.json <<'EOF'
{"require":{"laravel/framework":"^11.0","statamic/cms":"^5.0"}}
EOF
touch artisan; doc
check "Statamic: still the Laravel stack" 'line INFO "test tooling: Laravel \(composer\.json, artisan\)"'
check "Statamic: an INFO hint naming content/ and resources/blueprints/" 'line INFO "tests own their data: Statamic.*content/.*resources/blueprints/"'
check "Statamic: the hint says why (editors, the control panel)" 'line INFO "tests own their data:.*control panel"'
hints
check "stacks.sh hints: the same line, without the INFO prefix" 'grep -q "^tests own their data: Statamic.*content/.*resources/blueprints/" "$T/out.txt" && [ "$(wc -l < "$T/out.txt")" -eq 1 ]'
mkdir -p "$T/other"; cp composer.json "$T/other/"; rm composer.json artisan
hints "$T/other"
check "stacks.sh hints <dir>: reads that directory (the review worktree)" 'grep -q "Statamic" "$T/out.txt"'
hints "$T/nope"
check "stacks.sh hints <missing dir>: exit 2 with a message" '[ $rc -eq 2 ] && grep -q "no such directory" "$T/out.txt"'
bash scripts/agent/stacks.sh > "$T/out.txt" 2>&1; rc=$?
check "stacks.sh without a command: usage, exit 2" '[ $rc -eq 2 ] && grep -q "usage" "$T/out.txt"'
check "doctor.sh names no Statamic path: the hint rows are in stacks.sh" '! grep -qiE "statamic|blueprints" "$ROOT/payload/scripts/agent/doctor.sh"'

# AC-7: the stacks live in one table in stacks.sh, which says how to add one.
check "doctor.sh names no stack's tools: they're all in stacks.sh" '! grep -qiE "composer|artisan|pest|phpunit|pint|larastan" "$ROOT/payload/scripts/agent/doctor.sh"'
check "stacks.sh says how to add a stack" 'grep -q "^# To add a stack" "$ROOT/payload/scripts/agent/stacks.sh"'
# doctor.sh runs under set -u, where bash before 4.4 calls an empty "${arr[@]}"
# unbound. An empty probe holds, and the array is expanded the 3.2-safe way.
check "stacks.sh: an empty probe holds under set -u" 'bash -uc "source \"$ROOT/payload/scripts/agent/stacks.sh\"; _stack_holds \"\" && _stack_holds \"  \""'
check "stacks.sh: arrays expand the bash 3.2-safe way under set -u" '! grep -qE "in \"\\\$\{[a-z]+\[@\]\}\"" "$ROOT/payload/scripts/agent/stacks.sh"'

# ---------- BASE_BRANCH from origin's default branch (#156) ----------
BB="$ROOT/payload/scripts/agent/base-branch.sh"
detect() { (cd "$T/proj" && bash -c "source \"$BB\"; detect_base_branch"); }
bbline() { grep -E '^INFO +BASE_BRANCH="' "$T/out.txt"; }
bbwarn() { grep -E '^WARN +BASE_BRANCH' "$T/out.txt"; }

# AC-3: no remote at all.
check "no remote: detects main" '[ "$(detect)" = main ]'
doc
check "no remote: doctor prints BASE_BRANCH=\"main\" with the hint, no warning" 'bbline | grep -qF "BASE_BRANCH=\"main\"   (origin'"'"'s default branch; change it in .agent.env if your MRs target another branch, e.g. develop)" && ! bbwarn'
check "the BASE_BRANCH line comes before the test tooling section" '! tooling | grep -q "BASE_BRANCH"'

# An origin whose default branch is develop, with only develop on it.
git init -q --bare -b develop "$T/origin.git"
git remote add origin "$T/origin.git"
git push -q origin HEAD:develop 2>/dev/null
git fetch -q origin && git remote set-head origin -a >/dev/null 2>&1

# AC-1: origin/HEAD is set.
check "origin/HEAD -> origin/develop: detects develop" '[ "$(detect)" = develop ]'
check "the helper prints only the branch name" '[ "$(detect | wc -l | tr -d " ")" = 1 ]'

# AC-4: BASE_BRANCH=main (the example's) where origin has only develop.
snapshot > "$T/before"
doc
check "BASE_BRANCH=main, origin has only develop: WARN naming develop" 'bbwarn | grep -q "main" && bbwarn | grep -q "BASE_BRANCH=develop"'
check "the missing base branch is a WARN, not a FAIL" '! grep -qE "^FAIL +BASE_BRANCH" "$T/out.txt"'
check "doctor prints the detected develop" 'bbline | grep -qF "BASE_BRANCH=\"develop\""'
check "the base branch checks change no file" 'snapshot | cmp -s - "$T/before"'
echo 'BASE_BRANCH=develop' >> .agent.env
doc
check "BASE_BRANCH=develop, which origin has: no warning" '! bbwarn && line PASS "BASE_BRANCH develop is on origin"'

# AC-2: no origin/HEAD ref, so only ls-remote answers.
git symbolic-ref --delete refs/remotes/origin/HEAD
check "no origin/HEAD, ls-remote answers: detects develop" '[ "$(detect)" = develop ]'
git update-ref -d refs/remotes/origin/develop
doc
check "BASE_BRANCH=develop with no local origin/develop: ls-remote finds it, no warning" '! bbwarn && line PASS "BASE_BRANCH develop is on origin"'

# Offline (origin unreachable) with no origin/HEAD: main, silently.
git remote set-url origin "$T/gone.git"
check "origin unreachable, no origin/HEAD: detects main" '[ "$(detect)" = main ]'
check "origin unreachable: detection prints no error" '[ -z "$(cd "$T/proj" && bash -c "source \"$BB\"; detect_base_branch" 2>&1 >/dev/null)" ]'
doc
check "origin unreachable: no warning, no FAIL about BASE_BRANCH" '! bbwarn && ! grep -qE "^FAIL +BASE_BRANCH" "$T/out.txt"'
git remote remove origin; cp .agent.env.example .agent.env
check "base-branch.sh runs under set -u" 'bash -uc "cd \"$T/proj\"; source \"$BB\"; detect_base_branch" >/dev/null'
check "base-branch.sh: installed as a pipeline file, executable in git" '[ "$(git -C "$ROOT" ls-files -s payload/scripts/agent/base-branch.sh | cut -d" " -f1)" = 100755 ]'

# ---------- personal rules (#175, ADR 0009) ----------
COPY=.github/instructions/personal.instructions.md
doc
check "personal rules: none configured: an INFO, no warning (AC-6)" 'line INFO "personal rules: none" && ! grep -qE "^(WARN|FAIL) +personal" "$T/out.txt"'
mkdir -p "$T/sync"; echo "- mine" > "$T/sync/rules.md"
doc OTTO_PERSONAL_RULES="$T/sync/rules.md"
check "personal rules: shows the master from OTTO_PERSONAL_RULES (AC-6)" 'line PASS "personal rules: $T/sync/rules.md"'
check "personal rules: doctor writes no copy" '[ ! -e "$COPY" ]'
doc OTTO_PERSONAL_RULES="$T/offline/rules.md"
check "personal rules: a master that's set but missing is a WARN with its path (AC-6)" 'line WARN "personal rules: .*$T/offline/rules.md"'
printf 'OTTO_PERSONAL_RULES="%s"\n' "$T/sync/rules.md" >> .agent.env
doc
check "personal rules: OTTO_PERSONAL_RULES in .agent.env counts too" 'line PASS "personal rules: $T/sync/rules.md"'
cp .agent.env.example .agent.env
mkdir -p "$T/.config/otto"; echo "- fallback" > "$T/.config/otto/AGENTS.md"
doc
check "personal rules: shows the fallback ~/.config/otto/AGENTS.md (AC-6)" 'line PASS "personal rules: $T/.config/otto/AGENTS.md"'
echo "- old hand copy" > AGENTS.md; echo "/AGENTS.md" >> .git/info/exclude
doc
check "personal rules: a git-excluded root AGENTS.md is a WARN naming the master (AC-6)" 'line WARN "AGENTS.md here is git-excluded: your personal rules now come from $T/.config/otto/AGENTS.md; delete AGENTS.md here once you.ve moved anything project-specific"'
check "personal rules: doctor never changes AGENTS.md" '[ "$(cat AGENTS.md)" = "- old hand copy" ]'
sedi '/^\/AGENTS.md$/d' .git/info/exclude; git add AGENTS.md; git commit -qm "team AGENTS.md"
doc
check "personal rules: a tracked AGENTS.md is the team's: no warning" '! grep -q "AGENTS.md here" "$T/out.txt"'
git rm -q AGENTS.md; git commit -qm "drop AGENTS.md"; rm -rf "$T/.config"

# ---------- project standards (#176) ----------
# The planner, implementer and reviewer read them; doctor only lists them.
doc
check "project standards: none: an INFO naming the files it looks for" 'line INFO "project standards: none" && grep -q "CODING_STANDARDS.md, CONTRIBUTING.md, docs/standards/\*.md" "$T/out.txt" && ! grep -qE "^(WARN|FAIL) +project standards" "$T/out.txt"'
mkdir -p docs/standards
echo "# Coding standards" > CODING_STANDARDS.md; echo "# Contributing" > CONTRIBUTING.md
echo "# PHP" > docs/standards/php.md; echo "# CSS" > docs/standards/css.md; echo "not markdown" > docs/standards/notes.txt
snapshot > "$T/before"
doc
check "project standards: found: a PASS listing each file" 'line PASS "project standards: CODING_STANDARDS.md CONTRIBUTING.md docs/standards/css.md docs/standards/php.md \("'
check "project standards: only .md files under docs/standards/" '! grep -q "notes.txt" "$T/out.txt"'
check "project standards: doctor changes none of them" 'snapshot | cmp -s - "$T/before"'
rm -f CONTRIBUTING.md docs/standards/*.md
doc
check "project standards: just one file is listed alone" 'line PASS "project standards: CODING_STANDARDS.md \("'
rm -rf CODING_STANDARDS.md docs

# ---------- it's a pipeline script ----------
check "installed as a pipeline file, executable in git" '[ "$(git -C "$ROOT" ls-files -s payload/scripts/agent/doctor.sh | cut -d" " -f1)" = 100755 ]'
check "runs on bash 3.2: no bash 4 features" '! grep -nE "(declare|local) -A|mapfile|readarray|\$\{[A-Za-z_]+(,,|\^\^)\}" "$ROOT/payload/scripts/agent/doctor.sh"'

echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
