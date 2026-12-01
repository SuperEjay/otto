# Test runner output samples (#162)

`tests/test-baseline.sh` reads these logs with `baseline_parse`
(`payload/scripts/agent/baseline-lib.sh`). Each sample says below where it came
from. None of them was written from memory.

| File | Source | What was changed |
|---|---|---|
| `jest.log` | Jest 30.5.2, run for real on 2026-12-01 (Node 26) with `CI=1 NO_COLOR=1 npx jest` on three small test files: two failing tests in nested `describe`s, a failing top-level test, and a file that fails to load. | The scratch folder's absolute path was replaced with `/app`. |
| `vitest.log` | Vitest 5.1.2, run for real the same way (`npx vitest run`) on the same three files. | The same: path replaced with `/app`. |
| `phpunit-failures.log` | PHPUnit's own end-to-end test `tests/end-to-end/test-outcome/test-that-fails-because-of-exception-of-registered-failure-type.phpt` (sebastianbergmann/phpunit, `main`), its `--EXPECTF--` section. | The `%s` and `%d` placeholders were filled in: a version, a runtime, `/app/tests/end-to-end/_files/registered-failure-type/` for the folder, and line numbers. |
| `phpunit-error.log` | The same repo, `tests/end-to-end/test-outcome/exception-in-before-class-method-of-test-class-with-three-tests.phpt`. The error is in `setUpBeforeClass`, so the name is the class alone. | Placeholders filled in as above. |
| `phpunit-risky.log` | The same repo, `tests/end-to-end/test-outcome/report-useless-tests.phpt`: a risky test, which isn't a failure. | Placeholders filled in as above. |
| `pest.log` | Pest and `php artisan test` print through Collision (nunomaduro/collision, `v8.x`). The body of the failure (message, `at` line, code excerpt, trace line) is verbatim from Collision's own test `tests/Unit/Adapters/PhpunitTest.php` (`it_has_failure`). The `FAILED  <class> > <description>` header is rendered from the template in `src/Adapters/Phpunit/Style.php` (`writeErrorsSummary`). | The header, the progress lines above it and the summary were put together from that template and Collision's other expected outputs: no PHP was available to run Pest. |
