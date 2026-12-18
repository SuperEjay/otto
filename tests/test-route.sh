#!/usr/bin/env bash
# Tests the route module (scripts/agent/route-lib.sh, #226): route_parse is the
# one reading of ADR 0010's route grammar, for the router's Route: line and for
# /start-task's arguments alike. It prints "<kind> <value>", or refuses with a
# reason on stderr and nothing on stdout.
# Usage: tests/test-route.sh     (exit 0 = all passed)
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
pass=0; fail=0
check() {
  if eval "$2"; then pass=$((pass + 1)); else
    fail=$((fail + 1)); echo "FAIL: $1"
    { echo "stdout:"; cat "$T/out.txt"; echo "stderr:"; cat "$T/err.txt"; } 2>/dev/null | sed 's/^/      /'
  fi
}

git init -q -b main "$T/proj"; cd "$T/proj"
mkdir -p scripts; cp -r "$ROOT/payload/scripts/agent" scripts/
# rp <args...>: route_parse the way a script calls it; rc holds its status.
rp() { bash -c 'source scripts/agent/config.sh; source scripts/agent/route-lib.sh; route_parse "$@"' _ "$@" > "$T/out.txt" 2> "$T/err.txt"; rc=$?; }
out() { [ "$(cat "$T/out.txt")" = "$1" ]; }
refused() { [ $rc -ne 0 ] && [ ! -s "$T/out.txt" ] && [ -s "$T/err.txt" ]; }

# ---------- the routes, and the branch each one names ----------
rp T1;                               check "only the id: none"                                  '[ $rc -eq 0 ] && out none'
rp T1 export-csv;                    check "a slug: a new <prefix>/<task>-<slug>"               '[ $rc -eq 0 ] && out "new feature/T1-export-csv"'
rp T1 --branch feat/mine;            check "--branch: that branch, as given"                    '[ $rc -eq 0 ] && out "branch feat/mine"'
rp T1 --branch release/2.1_fix;      check "--branch: dots and underscores pass"                '[ $rc -eq 0 ] && out "branch release/2.1_fix"'
rp T1 --mr 142;                      check "--mr: the iid"                                      '[ $rc -eq 0 ] && out "mr 142"'
rp T1 --branch-only;                 check "--branch-only alone: <prefix>/<task>"               '[ $rc -eq 0 ] && out "branch-only feature/T1"'
rp T1 --branch-only export-csv;      check "--branch-only <slug>: <prefix>/<task>-<slug>"       '[ $rc -eq 0 ] && out "branch-only feature/T1-export-csv"'
rp T1 --branch-only release/2.0;     check "--branch-only <name/with/slash>: as given"          '[ $rc -eq 0 ] && out "branch-only release/2.0"'
printf 'BRANCH_PREFIX=team\n' > .agent.env
rp T1 x;                             check "the prefix comes from BRANCH_PREFIX"                '[ $rc -eq 0 ] && out "new team/T1-x"'
rm .agent.env

# ---------- refusals: each names the shape it wanted ----------
rp T1 Feat_Thing;                    check "a slug with capitals or _: refused, saying what a slug is" 'refused && grep -q "lowercase" "$T/err.txt" && grep -q "Feat_Thing" "$T/err.txt"'
for bad in "x y" '$(id)' 'x;rm' "-x"; do
  rp T1 "$bad";                      check "slug '$bad': refused"                               'refused'
done
rp T1 export csv;                    check "a slug and another word: refused with the usage"    'refused && grep -q "usage" "$T/err.txt"'
rp T1 --branch;                      check "--branch with no name: refused"                     'refused'
for bad in 'feat/$(id)' "-x" "feat/a+b" "feat/a b" "feat/a;b" '`id`'; do
  rp T1 --branch "$bad";             check "--branch '$bad': refused, with the rename hint"     'refused && grep -q "git branch -m" "$T/err.txt"'
done
for bad in "feat/..x" "feat/x.lock" "feat/" "feat//x" "./x" "x."; do
  rp T1 --branch "$bad";             check "--branch '$bad': refused by git check-ref-format"   'refused'
done
rp T1 --branch feat/a feat/b;        check "--branch with two names: refused"                   'refused'
rp T1 --mr abc;                      check "--mr abc: refused, saying it is a number"           'refused && grep -q "number" "$T/err.txt"'
rp T1 --mr;                          check "--mr with no iid: refused"                          'refused'
rp T1 --mr 7 8;                      check "--mr 7 8: refused"                                  'refused'
for bad in "Bad_Name" "-x" 'feat/$(id)' "a b" "feat/x.lock"; do
  rp T1 --branch-only "$bad";        check "--branch-only '$bad': refused"                      'refused'
done
rp T1 --branch-only a b;             check "--branch-only with two names: refused"              'refused'
rp T1 --branch-onlyx;                check "an unknown option: refused with the usage"          'refused && grep -q "usage" "$T/err.txt"'
printf 'BRANCH_PREFIX=bad..prefix\n' > .agent.env
rp T1 x;                             check "a slug whose branch git refuses (the prefix): refused" 'refused'
rm .agent.env

echo "route: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
