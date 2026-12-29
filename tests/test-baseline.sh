#!/usr/bin/env bash
# Tests the base-branch comparison (#162, ADR 0008): baseline-lib.sh's parsers
# on real runner output (tests/fixtures/baseline/README.md says where each
# sample came from) and its comparison of failing tests.
# Usage: tests/test-baseline.sh     (exit 0 = all passed)
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FX="$ROOT/tests/fixtures/baseline"
T="$(cd "$(mktemp -d)" && pwd -P)"; trap 'rm -rf "$T"' EXIT
. "$ROOT/tests/lib/portable.sh"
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

# ---------- the triage: the user's waivers, on fixture files (#193) ----------
# A waivers file as waivers_at_head writes it: "<key><TAB><reason>".
mkdir -p "$T/logs"
printf 'unit\twhole suite broken\nintegration-x\tunused\ntests/b.test.js > B new\tknown\ntests/q.test.js > it'"'"'s \\Weird\\ "x"\tquotes\nNo file here\tno file in the output\n' > "$T/waivers"
printf ' FAIL  /app/tests/x.test.js > X one\n FAIL  /app/tests/y.test.js > Y two\n' > "$T/logs/unit.log"
printf ' FAIL  tests/c.test.js > C new\n FAIL  tests/b.test.js > B new\n FAIL  tests/q.test.js > it'"'"'s \\Weird\\ "x"\n' > "$T/logs/integration.log"
printf '1 test failed\n' > "$T/logs/e2e.log"
triage() { baseline_triage "$T/waivers" "$T/logs" /app "$T/plan" "$@" > "$T/out.txt" 2>&1; trc=$?; }
triage unit integration e2e
check "triage: a whole-check waiver lists each of its tests" \
  '[ $trc -eq 0 ] && [ "$(sed -n 1,2p "$T/out.txt")" = "$(printf "WAIVED        unit: tests/x.test.js > X one (whole suite broken)\nWAIVED        unit: tests/y.test.js > Y two (whole suite broken)")" ]'
check "triage: a single test waived by its label, quotes and backslashes too" \
  '[ "$(sed -n 3,4p "$T/out.txt")" = "$(printf "%s\n" "WAIVED        integration: tests/b.test.js > B new (known)" "WAIVED        integration: tests/q.test.js > it'"'"'s \\Weird\\ \"x\" (quotes)")" ] && [ "$(wc -l < "$T/out.txt")" -eq 4 ]'
check "triage: the plan has what's left to compare and the checks with no test names, in check order" \
  '[ "$(cat "$T/plan")" = "$(printf "compare\tintegration\ttests/c.test.js\tC new\nnonames\te2e")" ]'
printf '1 test failed\n' > "$T/logs/unit.log"
triage unit
check "triage: a whole-check waiver with no test names" \
  '[ "$(cat "$T/out.txt")" = "WAIVED        unit: (the whole check) (whole suite broken)" ] && [ ! -s "$T/plan" ]'
printf 'There was 1 failure:\n\n1) No file here\nFailed.\n\nFAILURES!\n' > "$T/logs/integration.log"
triage integration
check "triage: a test with no file is waived by its name" \
  '[ "$(cat "$T/out.txt")" = "WAIVED        integration: No file here (no file in the output)" ] && [ ! -s "$T/plan" ]'
rm -f "$T/logs/integration.log"
triage integration
check "triage: a missing log has no test names" '[ ! -s "$T/out.txt" ] && [ "$(cat "$T/plan")" = "nonames${TAB}integration" ]'

# ---------- the verdict, on fixture files (#193) ----------
cmd_line() { printf '  scripts/agent/waive-failure.sh T1 %s "<reason>"' "$1"; }
verdict() { baseline_verdict "$@" > "$T/out.txt" 2>&1; vrc=$?; }
printf 'compare\tunit\ttests/a.test.js\tA old\nnonames\te2e\ncompare\tunit\ttests/b.test.js\tB new\ncompare\tintegration\ttests/c.test.js\tC\n' > "$T/plan"
verdict T1 main "$T/plan" --why "the reason"
check "verdict --why: can't compare, blocks, a command for each check with no names first, then each compared check" \
  '[ $vrc -eq 1 ] && [ "$(cat "$T/out.txt")" = "$(printf "%s\n" "BASELINE  can'"'"'t compare with main: the reason. These failures block as usual. $BASELINE_WAIVER" "$(cmd_line e2e)" "$(cmd_line unit)" "$(cmd_line integration)")" ]'

printf 'compare\tunit\t\tno file\ncompare\tunit\ta.test.js\told\ncompare\tunit\tb.test.js\tnew one\ncompare\tunit\tc.test.js\ttouched\n' > "$T/plan"
printf 'unit\ta.test.js\told\nunit\tc.test.js\ttouched\nunit\td.test.js\tfixed on the branch\n' > "$T/basefail"
printf 'src/c.ts\ntests/c.test.js\n' > "$T/changed"
verdict T1 main "$T/plan" abc1234 "$T/basefail" "$T/changed"
check "verdict: unknown, pre-existing, new and touched lines, and the command for the unknown one; blocks" \
  '[ $vrc -eq 1 ] && [ "$(cat "$T/out.txt")" = "$(printf "%s\n" "UNKNOWN       unit: no file (the output doesn'"'"'t say its file, so it can'"'"'t be compared)" "PRE-EXISTING  unit: a.test.js > old (also fails on main at abc1234)" "NEW           unit: b.test.js > new one (doesn'"'"'t fail on main)" "TOUCHED       unit: c.test.js > touched (its file changed on this branch)" "BASELINE  can'"'"'t compare every failure with main. $BASELINE_WAIVER" "$(cmd_line "'"'"'no file'"'"'")")" ]'

printf 'compare\tunit\ta.test.js\told\ncompare\tintegration\ti.test.js\tI old\n' > "$T/plan"
printf 'unit\ta.test.js\told\nintegration\ti.test.js\tI old\n' > "$T/basefail"
: > "$T/changed"
verdict T1 main "$T/plan" abc1234 "$T/basefail" "$T/changed"
check "verdict: every failure pre-existing, in two checks: passes, no waive command" \
  '[ $vrc -eq 0 ] && [ "$(cat "$T/out.txt")" = "$(printf "%s\n" "PRE-EXISTING  unit: a.test.js > old (also fails on main at abc1234)" "PRE-EXISTING  integration: i.test.js > I old (also fails on main at abc1234)")" ]'
printf 'compare\tunit\tb.test.js\tnew one\n' > "$T/plan"
verdict T1 main "$T/plan" abc1234 "$T/basefail" "$T/changed"
check "verdict: a NEW failure blocks, and its message doesn't suggest waiving it" \
  '[ $vrc -eq 1 ] && [ "$(cat "$T/out.txt")" = "NEW           unit: b.test.js > new one (doesn'"'"'t fail on main)" ]'
printf 'compare\tintegration\ti.test.js\tI old\n' > "$T/plan"
verdict T1 main "$T/plan" abc1234 "$T/basefail" "$T/changed"
check "verdict: a base failure in another check doesn't count" '[ $vrc -eq 0 ] && grep -q "^PRE-EXISTING  integration: i.test.js > I old" "$T/out.txt"'
printf 'unit\ti.test.js\tI old\n' > "$T/basefail"
verdict T1 main "$T/plan" abc1234 "$T/basefail" "$T/changed"
check "verdict: the same test failing on base under another check is NEW" '[ $vrc -eq 1 ] && grep -q "^NEW           integration: i.test.js > I old" "$T/out.txt"'

# ---------- AC-8: the agents' words ----------
A="$ROOT/payload/.github/agents"
: > "$T/out.txt"
check "verifier: PRE-EXISTING lines become '- pre-existing:' gaps; never runs the waiver" 'grep -q "^- every \`PRE-EXISTING\` line run-checks.sh printed, as \"- pre-existing: " "$A/verifier.agent.md" && grep -q "never run \`waive-failure.sh\` yourself" "$A/verifier.agent.md"'
check "reviewer: pre-existing failures aren't findings" 'grep -q "\`- pre-existing:\` Gap lines .* they aren.t findings" "$A/reviewer.agent.md"'
check "shipper: the mr.md template has a Pre-existing failures section" 'awk "/^## mr.md template/,/^## In an auto run/" "$A/shipper.agent.md" | grep -q "^## Pre-existing failures$"'
check "#163 verifier: WAIVED lines become '- waived:' gaps" 'grep -q "^- every \`WAIVED\` line run-checks.sh printed, as \"- waived: " "$A/verifier.agent.md"'
check "#163 reviewer: waived failures aren't findings" 'grep -q "\`- waived:\` Gap lines" "$A/reviewer.agent.md"'
check "#163 shipper: the Pre-existing failures section lists waived ones with their reasons" 'grep -A4 "^## Pre-existing failures" "$A/shipper.agent.md" | grep -q "\`- waived:\`"'
check "#163 the guide, the glossary and ADR 0008 name the waiver" 'grep -q "waive-failure.sh <task-id>" "$ROOT/payload/docs/agent-pipeline.md" && grep -q "^\*\*Waiver\*\*:" "$ROOT/GLOSSARY.md" && grep -q "waive-failure.sh" "$ROOT"/docs/adr/0008-*.md'
check "the guide, the glossary and ADR 0008" 'grep -q "pre-existing failure" "$ROOT/payload/docs/agent-pipeline.md" && grep -q "^\*\*Pre-existing failure\*\*:" "$ROOT/GLOSSARY.md" && ls "$ROOT"/docs/adr/0008-*.md > /dev/null'

# ---------- AC-2 to AC-7: run-checks.sh <task> all, in a scratch repo ----------
# runner.sh stands in for a test runner. It prints a Vitest FAIL line for each
# "<file>|<name>" line in the tracked failing.txt, exits 1 when there are any,
# and writes where it ran, and what it saw there, to $OUT. failing.txt may say
# CRASH (a runner that dies before any test) or NONAMES (fails, no names).
# It reads failing.txt from vendor/'s project root, as PHPUnit loads app code
# through Composer's autoloader, so a vendor/ that points at the wrong checkout
# turns a NEW failure into a PRE-EXISTING one (#168).
export OUT="$T/runs"; mkdir -p "$OUT"
git init -q --bare -b main "$T/remote.git"
git init -q -b main "$T/proj"; cd "$T/proj" || exit 1
git config user.email t@t; git config user.name t
git remote add origin "$T/remote.git"
mkdir -p scripts; cp -r "$ROOT/payload/scripts/agent" scripts/
cat > runner.sh <<'EOF'
pwd >> "$OUT/ran-in"
{ cat .env 2>/dev/null || echo no-env; [ -L node_modules ] && echo node_modules-linked
  [ -d vendor ] && [ ! -L vendor ] && [ -L vendor/pkg ] && echo vendor-packages-linked
  [ "$(bash vendor/composer/root.sh)" = "$(pwd -P)" ] && echo autoload-root-here
  [ "$(bash vendor/bin/root)" = "$(pwd -P)" ] && echo bin-root-here; } > "$OUT/seen"
APP="$(bash vendor/composer/root.sh)"   # like Composer's $baseDir: where App\ classes load from
case "$(head -n 1 "$APP/failing.txt")" in
  CRASH) echo "PHP Fatal error: Class not found"; exit 255 ;;
  NONAMES) echo "1 test failed"; exit 1 ;;
esac
n=0
while IFS='|' read -r f name; do [ -n "$f$name" ] || continue; echo " FAIL  $f > $name"; n=$((n + 1)); done < "$APP/failing.txt"
[ "$n" -eq 0 ]
EOF
printf '.work/\n.agent.env\n.env\nnode_modules/\nvendor/\n' > .gitignore
mkdir -p tests; echo a > tests/a.test.js; echo b > tests/b.test.js; : > failing.txt
echo '{"lock":1}' > composer.lock
git add -A; git commit -qm init; git push -q origin main
mkdir -p node_modules/dep vendor/pkg vendor/composer vendor/bin; echo main-env > .env
# vendor/ as Composer lays it out (#168): the autoloader and the bin proxies
# find the project root from their own location, symlinks resolved, as PHP's
# __DIR__ does.
echo main-pkg > vendor/pkg/src.php; echo '<?php // autoload' > vendor/autoload.php
echo 'cd -P "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P' > vendor/composer/root.sh
echo 'cd -P "$(dirname "$0")/../.." && pwd -P' > vendor/bin/root
VENDOR_SUM="$(find vendor | LC_ALL=C sort; cat vendor/pkg/src.php vendor/composer/root.sh vendor/bin/root vendor/autoload.php)"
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
untouched() { [ ! -e "$BWT" ] && [ "$(git worktree list | wc -l)" -eq 1 ] && [ "$(git branch --show-current)" = feature/T1 ] && [ "$(git rev-parse HEAD)" = "$HEAD_BEFORE" ] && [ -z "$(git status --porcelain)" ] && [ -d node_modules/dep ] && [ "$(find vendor | LC_ALL=C sort; cat vendor/pkg/src.php vendor/composer/root.sh vendor/bin/root vendor/autoload.php)" = "$VENDOR_SUM" ]; }
MB() { git rev-parse --short "$(git merge-base HEAD origin/main)"; }

scenario '' ''
check "a passing run doesn't run the base" '[ $rc -eq 0 ] && verified && [ "$(wc -l < "$OUT/ran-in")" -eq 1 ] && ! grep -q BASELINE "$T/out.txt"'

scenario 'tests/a.test.js|A old\n' 'tests/a.test.js|A old\n'
check "AC-2: one failure on both: VERIFIED, listed as pre-existing" '[ $rc -eq 0 ] && verified && grep -q "^VERIFIED $(git rev-parse --short HEAD) (1 pre-existing failure, see verification.md)" "$T/out.txt" && grep -q "^PRE-EXISTING  unit: tests/a.test.js > A old (also fails on main at $(MB))" "$T/out.txt"'
check "AC-2: the base ran in the base worktree, with the main checkout's .env and dependencies" '[ "$(sed -n 2p "$OUT/ran-in")" = "$BWT" ] && [ "$(cat "$OUT/seen")" = "$(printf "main-env\nnode_modules-linked\nvendor-packages-linked\nautoload-root-here\nbin-root-here")" ]'
check "AC-2: the logs" '[ -s $W/logs/baseline.log ] && grep -q "A old" $W/logs/baseline-unit.log'
check "AC-7: the base worktree is gone, the checkout untouched" 'untouched'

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

# ---------- #163: waive-failure.sh, the user's waiver ----------
# waive <args>: waive-failure.sh T1 <args>, in a terminal (script gives it one).
waive() { tty_run "$S/waive-failure.sh T1 $(printf '%q ' "$@")" > "$T/waive.txt" 2>&1; wrc=$?; }
rerun() { : > "$OUT/ran-in"; $S/run-checks.sh T1 all > "$T/out.txt" 2>&1; rc=$?; }
WF=$W/waivers

scenario '' 'tests/b.test.js|B new\n'
check "a NEW failure's message doesn't suggest waiving it" '[ $rc -eq 1 ] && ! grep -q "waive-failure" "$T/out.txt"'
rm -f $WF
$S/waive-failure.sh T1 unit "x" < /dev/null > "$T/waive.txt" 2>&1; wrc=$?
check "the waiver needs a terminal" '[ $wrc -ne 0 ] && [ ! -e $WF ] && grep -q "needs a person" "$T/waive.txt"'
waive unit; check "the waiver needs a reason" '[ $wrc -ne 0 ] && [ ! -e $WF ] && grep -qi "reason" "$T/waive.txt"'
waive unit "   "; check "a blank reason isn't one" '[ $wrc -ne 0 ] && [ ! -e $WF ]'
waive lint "it was red already"; check "lint can't be waived" '[ $wrc -ne 0 ] && [ ! -e $WF ] && grep -q "lint" "$T/waive.txt"'
waive types "it was red already"; check "types can't be waived" '[ $wrc -ne 0 ] && [ ! -e $WF ]'
waive "tests/b.test.js > B new" "flaky since the upgrade"
check "the waiver records HEAD, the key and the reason" '[ $wrc -eq 0 ] && [ "$(cut -f1-3 $WF)" = "$(git rev-parse HEAD)${TAB}tests/b.test.js > B new${TAB}flaky since the upgrade" ] && grep -q "$(git rev-parse --short HEAD)" "$T/waive.txt"'
waive "tests/b.test.js > B new" "flaky since the PHP upgrade"
check "waiving the same test again at HEAD replaces it" '[ "$(wc -l < $WF)" -eq 1 ] && grep -q "PHP upgrade" $WF'
rerun
check "AC-1: a waived failure at HEAD: VERIFIED, listed as waived, the base isn't run" '[ $rc -eq 0 ] && verified && grep -q "^VERIFIED $(git rev-parse --short HEAD) (1 waived, see verification.md)" "$T/out.txt" && grep -q "^WAIVED        unit: tests/b.test.js > B new (flaky since the PHP upgrade)" "$T/out.txt" && [ "$(wc -l < "$OUT/ran-in")" -eq 1 ]'
git commit -qm next --allow-empty; rerun
check "AC-1: after a new commit the waiver no longer counts" '[ $rc -eq 1 ] && [ ! -f $W/verified-head ] && grep -q "^NEW           unit: tests/b.test.js > B new" "$T/out.txt" && ! grep -q "^WAIVED" "$T/out.txt"'

scenario '' 'tests/b.test.js|B new\ntests/c.test.js|C new\n'
waive "tests/b.test.js > B new" "known"; rerun
check "AC-2: an unwaived new failure still blocks beside a waived one" '[ $rc -eq 1 ] && [ ! -f $W/verified-head ] && grep -q "^WAIVED        unit: tests/b.test.js > B new (known)" "$T/out.txt" && grep -q "^NEW           unit: tests/c.test.js > C new" "$T/out.txt" && [ "$(wc -l < "$OUT/ran-in")" -eq 2 ]'

scenario 'tests/a.test.js|A old\n' 'tests/a.test.js|A old\ntests/b.test.js|B new\n'
waive "tests/b.test.js > B new" "known"; rerun
check "a pre-existing and a waived failure: VERIFIED with both counted" '[ $rc -eq 0 ] && verified && grep -q "^VERIFIED $(git rev-parse --short HEAD) (1 pre-existing failure, 1 waived, see verification.md)" "$T/out.txt" && grep -q "^PRE-EXISTING  unit: tests/a.test.js > A old" "$T/out.txt"'

git checkout -q feature/T1; mkdir -p $W; printf 'BRANCH=feature/other\n' > $W/state.env
waive unit "wrong branch"
check "the waiver refuses when not on the task's branch" '[ $wrc -ne 0 ] && grep -q "feature/other" "$T/waive.txt"'
rm -f $W/state.env $WF

git update-ref -d refs/remotes/origin/main
scenario_nobase() { : > "$OUT/ran-in"; HEAD_BEFORE="$(git rev-parse HEAD)"; $S/run-checks.sh T1 all > "$T/out.txt" 2>&1; rc=$?; }
printf 'tests/a.test.js|A old\n' > failing.txt; git commit -qam "fail" --allow-empty; scenario_nobase
check "AC-5: no origin/main to compare with: blocks, points to the waiver" '[ $rc -eq 1 ] && [ ! -f $W/verified-head ] && grep -q "^BASELINE  can.t compare" "$T/out.txt" && grep -q "$WAIVE" "$T/out.txt"'
git fetch -q origin

echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
