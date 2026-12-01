#!/usr/bin/env bash
# Tests the base-branch comparison (#162, ADR 0008): baseline-lib.sh's parsers
# on real runner output (tests/fixtures/baseline/README.md says where each
# sample came from) and its comparison of failing tests.
# Usage: tests/test-baseline.sh     (exit 0 = all passed)
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FX="$ROOT/tests/fixtures/baseline"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
pass=0; fail=0
check() { if eval "$2"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $1"; sed 's/^/      /' "$T/out.txt" 2>/dev/null; fi; }
# shellcheck source=/dev/null
source "$ROOT/payload/scripts/agent/baseline-lib.sh"
TAB=$'\t'

# parsed <log> [root]: baseline_parse's output, also kept in out.txt for a failure.
parsed() { baseline_parse "$@" > "$T/out.txt" 2>&1; cat "$T/out.txt"; }
# want <line>...: the lines, one per argument, sorted the way baseline_parse sorts.
want() { printf '%s\n' "$@" | LC_ALL=C sort -u; }

# ---------- AC-1: the parsers, on real output ----------
check "Jest: each failing test with the file from its FAIL header; a file that won't load counts" \
  '[ "$(parsed "$FX/jest.log" /app)" = "$(want "jest/math.test.js${TAB}Math › nested › multiplies" "jest/math.test.js${TAB}Math › subtracts numbers" "jest/sub/broken.test.js${TAB}(test file failed to run)" "jest/sub/top.test.js${TAB}top level fails")" ]'
check "Vitest: file and name from each FAIL line; a file that won't load counts" \
  '[ "$(parsed "$FX/vitest.log" /app)" = "$(want "math.test.js${TAB}Math > nested > multiplies" "math.test.js${TAB}Math > subtracts numbers" "sub/broken.test.js${TAB}(test file failed to run)" "sub/top.test.js${TAB}top level fails")" ]'
D=tests/end-to-end/_files
check "PHPUnit: each failure with its file, made relative to the root" \
  '[ "$(parsed "$FX/phpunit-failures.log" /app)" = "$(want "$D/registered-failure-type/RegisteredFailureTypeTest.php${TAB}PHPUnit\\TestFixture\\RegisteredFailureType\\RegisteredFailureTypeTest::testFailsAfterPerformingAssertion" "$D/registered-failure-type/RegisteredFailureTypeTest.php${TAB}PHPUnit\\TestFixture\\RegisteredFailureType\\RegisteredFailureTypeTest::testFailsWithoutPerformingAssertions")" ]'
check "PHPUnit: an error outside a test method is named by its class" \
  '[ "$(parsed "$FX/phpunit-error.log" /app)" = "$D/ExceptionInBeforeClassMethodOfTestClassWithThreeTestsTest.php${TAB}PHPUnit\\TestFixture\\ExceptionInBeforeClassMethodOfTestClassWithThreeTestsTest" ]'
check "PHPUnit: a risky test isn't a failure" '[ -z "$(parsed "$FX/phpunit-risky.log" /app)" ]'
check "Pest: the FAILED line, with the file from its at/trace lines" \
  '[ "$(parsed "$FX/pest.log" /app)" = "tests/LaravelApp/tests/Unit/ExampleTest.php${TAB}Tests\\Unit\\ExampleTest > fail example" ]'
check "PHPUnit without a root: the file stays as printed" \
  '[ "$(parsed "$FX/phpunit-error.log" | cut -f1)" = "/app/$D/ExceptionInBeforeClassMethodOfTestClassWithThreeTestsTest.php" ]'

# ---------- the parsers: shapes the samples don't have (written for this test) ----------
printf 'sh: 1: jest: not found\nnpm ERR! code 127\nError: Cannot find module "vitest"\n' > "$T/crash.log"
check "output with no test names: nothing" '[ -z "$(parsed "$T/crash.log" /app)" ]'
: > "$T/empty.log"
check "an empty log: nothing" '[ -z "$(parsed "$T/empty.log" /app)" ]'
check "a missing log: nothing" '[ -z "$(parsed "$T/nope.log" /app)" ]'
printf 'PASS src/a.test.js\n  ● Console\n\nTests:       1 passed, 1 total\n' > "$T/jest-pass.log"
check "Jest: a ● line under a PASS header isn't a failure" '[ -z "$(parsed "$T/jest-pass.log" /app)" ]'
printf 'FAIL src/slow.test.js (6.21 s)\n  ● slow › times out\n' > "$T/jest-slow.log"
check "Jest: a FAIL header with the suite's time" '[ "$(parsed "$T/jest-slow.log" /app)" = "src/slow.test.js${TAB}slow › times out" ]'
printf ' FAIL  |unit| src/a.test.ts > a > b\n' > "$T/vitest-project.log"
check "Vitest: a project label is dropped" '[ "$(parsed "$T/vitest-project.log" /app)" = "src/a.test.ts${TAB}a > b" ]'
printf 'There was 1 failure:\n\n1) Tests\\Unit\\MathTest::testAdd with data set "two" (2, 2)\nFailed.\n\n/app/tests/Unit/MathTest.php:12\n\nFAILURES!\n' > "$T/phpunit-dataset.log"
check "PHPUnit: a data set stays in the name" '[ "$(parsed "$T/phpunit-dataset.log" /app)" = "tests/Unit/MathTest.php${TAB}Tests\\Unit\\MathTest::testAdd with data set \"two\" (2, 2)" ]'
printf 'There was 1 error:\n\n1) Tests\\Unit\\MathTest::testAdd\nError: boom\n\n/app/app/Math.php:3\n/app/tests/Unit/MathTest.php:9\n\nERRORS!\n' > "$T/phpunit-trace.log"
check "PHPUnit: the test file, not the first file in the trace" '[ "$(parsed "$T/phpunit-trace.log" /app)" = "tests/Unit/MathTest.php${TAB}Tests\\Unit\\MathTest::testAdd" ]'
printf 'There was 1 failure:\n\n1) Tests\\Unit\\MathTest::testAdd\nFailed.\n\nFAILURES!\n' > "$T/phpunit-nofile.log"
check "PHPUnit: no file line, so the file is empty" '[ "$(parsed "$T/phpunit-nofile.log" /app)" = "${TAB}Tests\\Unit\\MathTest::testAdd" ]'
printf '   FAILED  Tests\\Feature\\UserTest > it saves   QueryException\n  boom\n\n  at vendor/laravel/framework/src/Database/Connection.php:825\n\n  1   app/Models/User.php:20\n  2   tests/Feature/UserTest.php:9\n\n  Tests:    1 failed (0 assertions)\n' > "$T/pest-exception.log"
check "Pest: the exception class on the right is dropped; the file is the test's, not the at line's" '[ "$(parsed "$T/pest-exception.log" /app)" = "tests/Feature/UserTest.php${TAB}Tests\\Feature\\UserTest > it saves" ]'

# ---------- the comparison ----------
# branch failures, base failures, files the branch changed
printf 'a.test.js\told\nb.test.js\tnew one\nc.test.js\ttouched\n\tno file\n' > "$T/branch"
printf 'a.test.js\told\nc.test.js\ttouched\nd.test.js\tfixed on the branch\n' > "$T/base"
printf 'src/c.ts\ntests/c.test.js\n' > "$T/changed"
baseline_compare "$T/branch" "$T/base" "$T/changed" > "$T/out.txt" 2>&1
check "compare: also fails on base, file unchanged: pre-existing" 'grep -qx "pre-existing${TAB}a.test.js${TAB}old" "$T/out.txt"'
check "compare: passes on base: new" 'grep -qx "new${TAB}b.test.js${TAB}new one" "$T/out.txt"'
check "compare: fails on base, but the branch changed its file: touched" 'grep -qx "touched${TAB}c.test.js${TAB}touched" "$T/out.txt"'
check "compare: no file read: unknown" 'grep -qx "unknown${TAB}${TAB}no file" "$T/out.txt"'
check "compare: a base-only failure isn't listed" '[ "$(wc -l < "$T/out.txt")" -eq 4 ]'
printf '/app/tests/c.test.js\tabs\n' > "$T/branch"; printf '/app/tests/c.test.js\tabs\n' > "$T/base"
baseline_compare "$T/branch" "$T/base" "$T/changed" > "$T/out.txt" 2>&1
check "compare: an absolute file that ends in a changed path counts as touched" 'grep -qx "touched${TAB}/app/tests/c.test.js${TAB}abs" "$T/out.txt"'

# ---------- AC-8: the agents' words ----------
A="$ROOT/payload/.github/agents"
: > "$T/out.txt"
check "verifier: PRE-EXISTING lines become '- pre-existing:' gaps; never runs the waiver" 'grep -q "^- every \`PRE-EXISTING\` line run-checks.sh printed, as \"- pre-existing: " "$A/verifier.agent.md" && grep -q "never run \`waive-failure.sh\` yourself" "$A/verifier.agent.md"'
check "reviewer: pre-existing failures aren't findings" 'grep -q "\`- pre-existing:\` Gap lines .* they aren.t findings" "$A/reviewer.agent.md"'
check "shipper: the mr.md template has a Pre-existing failures section" 'awk "/^## mr.md template/,/^## In an auto run/" "$A/shipper.agent.md" | grep -q "^## Pre-existing failures$"'
check "the guide, the glossary and ADR 0008" 'grep -q "pre-existing failure" "$ROOT/payload/docs/agent-pipeline.md" && grep -q "^\*\*Pre-existing failure\*\*:" "$ROOT/GLOSSARY.md" && ls "$ROOT"/docs/adr/0008-*.md > /dev/null'

# ---------- AC-2 to AC-7: run-checks.sh <task> all, in a scratch repo ----------
# runner.sh stands in for a test runner. It prints a Vitest FAIL line for each
# "<file>|<name>" line in the tracked failing.txt, exits 1 when there are any,
# and writes where it ran, and what it saw there, to $OUT. failing.txt may say
# CRASH (a runner that dies before any test) or NONAMES (fails, no names).
export OUT="$T/runs"; mkdir -p "$OUT"
git init -q --bare -b main "$T/remote.git"
git init -q -b main "$T/proj"; cd "$T/proj" || exit 1
git config user.email t@t; git config user.name t
git remote add origin "$T/remote.git"
mkdir -p scripts; cp -r "$ROOT/payload/scripts/agent" scripts/
cat > runner.sh <<'EOF'
pwd >> "$OUT/ran-in"
{ cat .env 2>/dev/null || echo no-env; [ -L node_modules ] && echo node_modules-linked; [ -L vendor ] && echo vendor-linked; } > "$OUT/seen"
case "$(head -n 1 failing.txt)" in
  CRASH) echo "PHP Fatal error: Class not found"; exit 255 ;;
  NONAMES) echo "1 test failed"; exit 1 ;;
esac
n=0
while IFS='|' read -r f name; do [ -n "$f" ] || continue; echo " FAIL  $f > $name"; n=$((n + 1)); done < failing.txt
[ "$n" -eq 0 ]
EOF
printf '.work/\n.agent.env\n.env\nnode_modules/\nvendor/\n' > .gitignore
mkdir -p tests; echo a > tests/a.test.js; echo b > tests/b.test.js; : > failing.txt
echo '{"lock":1}' > composer.lock
git add -A; git commit -qm init; git push -q origin main
mkdir -p node_modules/dep vendor/pkg; echo main-env > .env
S=scripts/agent
env_with() { printf 'LINT_CMD="%s"\nTYPECHECK_CMD=true\nUNIT_CMD="bash runner.sh"\nINTEGRATION_CMD=\nE2E_CMD=\nINSTALL_CMD="%s"\n' "${1:-true}" "${2:-true}" > .agent.env; }
env_with
mkdir -p .work/T1; W=.work/T1
BWT="$(cd "$(git rev-parse --git-common-dir)" && pwd)/pipeline-baselines/T1"

# scenario <base failing.txt> <branch failing.txt> [file the branch also changes]:
# main gets the base list (pushed), a fresh task branch the branch list, then a full run.
scenario() {
  git checkout -q main; printf '%b' "$1" > failing.txt; git commit -qam base --allow-empty; git push -q origin main
  git checkout -q -B feature/T1 main; printf '%b' "$2" > failing.txt
  [ -z "${3:-}" ] || echo changed >> "$3"
  git add -A; git commit -qm branch --allow-empty
  : > "$OUT/ran-in"; rm -f "$OUT/seen"
  HEAD_BEFORE="$(git rev-parse HEAD)"
  $S/run-checks.sh T1 all > "$T/out.txt" 2>&1; rc=$?
}
verified() { [ "$(cat $W/verified-head 2>/dev/null)" = "$(git rev-parse HEAD)" ]; }
# untouched: the base worktree is gone, and the checkout is as it was.
untouched() { [ ! -e "$BWT" ] && [ "$(git worktree list | wc -l)" -eq 1 ] && [ "$(git branch --show-current)" = feature/T1 ] && [ "$(git rev-parse HEAD)" = "$HEAD_BEFORE" ] && [ -z "$(git status --porcelain)" ] && [ -d node_modules/dep ] && [ -d vendor/pkg ]; }
MB() { git rev-parse --short "$(git merge-base HEAD origin/main)"; }

scenario '' ''
check "a passing run doesn't run the base" '[ $rc -eq 0 ] && verified && [ "$(wc -l < "$OUT/ran-in")" -eq 1 ] && ! grep -q BASELINE "$T/out.txt"'

scenario 'tests/a.test.js|A old\n' 'tests/a.test.js|A old\n'
check "AC-2: one failure on both: VERIFIED, listed as pre-existing" '[ $rc -eq 0 ] && verified && grep -q "^VERIFIED $(git rev-parse --short HEAD) (1 pre-existing failure, see verification.md)" "$T/out.txt" && grep -q "^PRE-EXISTING  unit: tests/a.test.js > A old (also fails on main at $(MB))" "$T/out.txt"'
check "AC-2: the base ran in the base worktree, with the main checkout's .env and dependencies" '[ "$(sed -n 2p "$OUT/ran-in")" = "$BWT" ] && [ "$(cat "$OUT/seen")" = "$(printf "main-env\nnode_modules-linked\nvendor-linked")" ]'
check "AC-2: the logs" '[ -s $W/logs/baseline.log ] && grep -q "A old" $W/logs/baseline-unit.log'
check "AC-7: the base worktree is gone, the checkout untouched" 'untouched'

scenario 'tests/a.test.js|A old\n' 'tests/a.test.js|A old\ntests/b.test.js|B new\n'
check "AC-3: a new failure beside a pre-existing one blocks" '[ $rc -eq 1 ] && [ ! -f $W/verified-head ] && grep -q "^NEW           unit: tests/b.test.js > B new" "$T/out.txt" && grep -q "^PRE-EXISTING  unit: tests/a.test.js > A old" "$T/out.txt" && ! grep -q "^VERIFIED" "$T/out.txt"'
scenario '' 'tests/b.test.js|B new\n'
check "AC-3: a new failure alone blocks" '[ $rc -eq 1 ] && [ ! -f $W/verified-head ] && grep -q "^NEW           unit: tests/b.test.js > B new" "$T/out.txt"'

scenario 'tests/a.test.js|A old\n' 'tests/a.test.js|A old\n' tests/a.test.js
check "AC-4: a failure in a test file the branch changed blocks, though it fails on base too" '[ $rc -eq 1 ] && [ ! -f $W/verified-head ] && grep -q "^TOUCHED       unit: tests/a.test.js > A old (its file changed on this branch)" "$T/out.txt"'

WAIVE="waive-failure.sh"
scenario 'CRASH\n' 'tests/a.test.js|A old\n'
check "AC-5: the base command crashes: blocks, points to the waiver" '[ $rc -eq 1 ] && [ ! -f $W/verified-head ] && grep -q "^BASELINE  can.t compare" "$T/out.txt" && grep -q "$WAIVE" "$T/out.txt"'
check "AC-7: the base worktree is gone after a crash too" 'untouched'
scenario 'tests/a.test.js|A old\n' 'NONAMES\n'
check "AC-5: no test names on the branch: blocks, points to the waiver" '[ $rc -eq 1 ] && [ ! -f $W/verified-head ] && grep -q "^BASELINE  can.t compare" "$T/out.txt" && grep -q "$WAIVE" "$T/out.txt"'
env_with false
scenario 'tests/a.test.js|A old\n' 'tests/a.test.js|A old\n'
check "AC-6: lint fails beside a pre-existing test failure: no comparison, blocks" '[ $rc -eq 1 ] && [ ! -f $W/verified-head ] && ! grep -q "BASELINE\|PRE-EXISTING" "$T/out.txt" && [ "$(wc -l < "$OUT/ran-in")" -eq 1 ]'
env_with true 'echo install boom; exit 3'
scenario 'tests/a.test.js|A old\n' 'tests/a.test.js|A old\n' composer.lock   # the branch changes a lockfile
check "AC-5: the install in the base worktree fails: blocks, points to the waiver" '[ $rc -eq 1 ] && [ ! -f $W/verified-head ] && grep -q "^BASELINE  can.t compare" "$T/out.txt" && grep -qi "install" "$T/out.txt" && grep -q "$WAIVE" "$T/out.txt"'
check "AC-7: the base worktree is gone after a failed install too" 'untouched'
env_with
git update-ref -d refs/remotes/origin/main
scenario_nobase() { : > "$OUT/ran-in"; HEAD_BEFORE="$(git rev-parse HEAD)"; $S/run-checks.sh T1 all > "$T/out.txt" 2>&1; rc=$?; }
printf 'tests/a.test.js|A old\n' > failing.txt; git commit -qam "fail" --allow-empty; scenario_nobase
check "AC-5: no origin/main to compare with: blocks, points to the waiver" '[ $rc -eq 1 ] && [ ! -f $W/verified-head ] && grep -q "^BASELINE  can.t compare" "$T/out.txt" && grep -q "$WAIVE" "$T/out.txt"'
git fetch -q origin

echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
