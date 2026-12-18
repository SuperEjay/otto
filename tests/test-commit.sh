#!/usr/bin/env bash
# Tests commit.sh (#210): it stages exactly the files given, commits with the
# message file, and takes out any Co-authored-by trailer something added (VS
# Code's git.addAICoAuthor), leaving the rest of the message as it was. A
# prepare-commit-msg hook in the scratch repo plays VS Code's part.
# Usage: tests/test-commit.sh     (exit 0 = all passed)
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
pass=0; fail=0
check() { if eval "$2"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $1"; cat "$T/out.txt" 2>/dev/null | sed 's/^/      /'; fi; }
S=scripts/agent

# ---------- scratch repo, on the task's branch ----------
git init -q --bare -b main "$T/remote.git"
git init -q -b main "$T/proj"; cd "$T/proj"
git config user.email t@t; git config user.name t
git remote add origin "$T/remote.git"
mkdir -p scripts; cp -r "$ROOT/payload/scripts/agent" scripts/
printf '.work/\n.agent.env\n' > .gitignore
echo one > a.txt; echo one > b.txt; git add -A; git commit -qm init; git push -q origin main
: > .agent.env
$S/start-task.sh T1 commits > "$T/out.txt" 2>&1
W=.work/T1

# The hook adds trailers as $T/hook-mode says: none, once (the first commit
# only), many (several, mixed case, once) or always (the amend too).
cat > .git/hooks/prepare-commit-msg <<EOF
#!/bin/sh
mode="\$(cat "$T/hook-mode" 2>/dev/null)"
case "\$mode" in
  once|many) [ -f "$T/hook-done" ] && exit 0; touch "$T/hook-done" ;;
esac
case "\$mode" in
  once|always) printf '\nCo-authored-by: Copilot <copilot@github.com>\n' >> "\$1" ;;
  many) printf '\nCo-Authored-By: Copilot <copilot@github.com>\nco-authored-by: Someone Else <s@e>\nCO-AUTHORED-BY: Third <t@t>\n' >> "\$1" ;;
esac
EOF
chmod +x .git/hooks/prepare-commit-msg
hook() { echo "$1" > "$T/hook-mode"; rm -f "$T/hook-done"; }

# commit <args>: commit.sh T1 <args>, output in $T/out.txt, exit code in $rc.
commit() { $S/commit.sh T1 "$@" > "$T/out.txt" 2>&1; rc=$?; }
# message: HEAD's message exactly as stored (everything after the header's blank line).
message() { git cat-file commit HEAD | sed '1,/^$/d'; }
msg() { printf '%s' "$1" > "$T/msg.txt"; }

# ---------- refusals ----------
hook none; head0="$(git rev-parse HEAD)"
msg $'feat(a): change a [T1]\n'; echo two >> a.txt
commit "$T/msg.txt"
check "no -- and no files: usage, nothing committed" '[ $rc -ne 0 ] && grep -q "usage" "$T/out.txt" && [ "$(git rev-parse HEAD)" = "$head0" ]'
commit "$T/msg.txt" --
check "-- with no files: usage, nothing committed" '[ $rc -ne 0 ] && [ "$(git rev-parse HEAD)" = "$head0" ]'
: > "$T/empty.txt"; commit "$T/empty.txt" -- a.txt
check "an empty message file: refused, nothing committed" '[ $rc -ne 0 ] && grep -qi "message" "$T/out.txt" && [ "$(git rev-parse HEAD)" = "$head0" ]'
git switch -q main; commit "$T/msg.txt" -- a.txt
check "not on the task's branch: refused, names the branch, nothing committed" '[ $rc -ne 0 ] && grep -q "feature/T1-commits" "$T/out.txt" && [ "$(git rev-parse HEAD)" = "$head0" ] && [ -z "$(git diff --cached --name-only)" ]'
git switch -q feature/T1-commits

# ---------- a commit with no trailer: not amended ----------
echo two >> b.txt; echo new > c.txt
msg $'feat(a): change a [T1]\n\nWhy it changed.\n'
commit "$T/msg.txt" -- a.txt c.txt
check "commits with the message file, exit 0" '[ $rc -eq 0 ] && [ "$(git log -1 --format=%s)" = "feat(a): change a [T1]" ]'
check "only the files given: a.txt and the new c.txt, not the changed b.txt" '[ "$(git show --name-only --format= HEAD | sort | tr "\n" " ")" = "a.txt c.txt " ] && git diff --name-only | grep -qx b.txt'
check "no trailer: the commit isn't amended" '[ "$(git reflog -1 --format=%gs)" = "commit: feat(a): change a [T1]" ]'
check "no trailer: the message is as written" 'cmp -s <(message) "$T/msg.txt"'

# ---------- a trailer added by something else: taken out ----------
hook once; msg $'fix(b): change b [T1]\n\nBody line one.\n# not a comment to git here\nBody line three.\n'
commit "$T/msg.txt" -- b.txt
check "a Co-authored-by trailer: taken out, exit 0" '[ $rc -eq 0 ] && ! message | grep -qi "co-authored-by"'
check "... the rest of the message is byte for byte as written" 'cmp -s <(message) "$T/msg.txt"'
check "... by amending that commit, with the same tree and parent" '[ "$(git reflog -1 --format=%gs)" = "commit (amend): fix(b): change b [T1]" ] && [ "$(git rev-parse HEAD^{tree})" = "$(git rev-parse HEAD@{1}^{tree})" ] && [ "$(git rev-parse HEAD^)" = "$(git rev-parse HEAD@{1}^)" ]'

hook many; echo three >> a.txt; msg $'fix(a): again [T1]\n'
commit "$T/msg.txt" -- a.txt
check "several trailers, any case: all taken out, the message as written" '[ $rc -eq 0 ] && ! message | grep -qi "co-authored-by" && cmp -s <(message) "$T/msg.txt"'

hook always; echo four >> a.txt; msg $'fix(a): once more [T1]\n'
commit "$T/msg.txt" -- a.txt
check "a trailer that comes back on the amend: fails with a message" '[ $rc -ne 0 ] && grep -q "Co-authored-by" "$T/out.txt" && grep -q "git.addAICoAuthor" "$T/out.txt"'

echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
