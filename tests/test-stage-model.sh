#!/usr/bin/env bash
# Tests stage-model.sh: the model a team set for a stage in .agent.env (ADR 0012).
# Usage: tests/test-stage-model.sh     (exit 0 = all passed)
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
pass=0; fail=0
check() { if eval "$2"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $1"; fi; }

git init -q -b main "$T/proj"; cd "$T/proj"
mkdir -p scripts; cp -r "$ROOT/payload/scripts/agent" scripts/
sm() { env -u MODEL_DEEP -u MODEL_BUILD -u MODEL_CHECK -u MODEL_CHEAP bash scripts/agent/stage-model.sh "$@" > "$T/out.txt" 2>&1; rc=$?; out="$(cat "$T/out.txt")"; }
STAGES="requirements planner implementer evidence review-responder verifier reviewer shipper"

for a in $STAGES; do
  sm "$a"; check "no .agent.env: no model for $a" '[ $rc -eq 0 ] && [ -z "$out" ]'
done
cp "$ROOT/payload/.agent.env.example" .agent.env
sm planner; check "the example's blank settings: no model" '[ $rc -eq 0 ] && [ -z "$out" ]'

printf 'MODEL_DEEP="Deep One"\nMODEL_BUILD="Build One"\nMODEL_CHECK="Check One"\nMODEL_CHEAP="Cheap One"\n' > .agent.env
for pair in requirements:Deep planner:Deep implementer:Build evidence:Build review-responder:Build verifier:Check reviewer:Check shipper:Cheap; do
  sm "${pair%:*}"; check "${pair%:*}: the ${pair#*:} group's model, as written" '[ $rc -eq 0 ] && [ "$out" = "${pair#*:} One" ]'
done
printf 'MODEL_DEEP="Deep One"\r\n' > .agent.env
sm planner; check "an .agent.env with CRLF endings: no carriage return in the name" '[ "$out" = "Deep One" ]'

for a in pipeline gap-checker nobody ""; do
  sm "$a"; check "not a stage the orchestrator runs ('$a'): exit 1, says so" '[ $rc -eq 1 ] && grep -q "stage agent" "$T/out.txt"'
done

echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
