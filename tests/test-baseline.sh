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

echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
