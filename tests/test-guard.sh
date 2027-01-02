#!/usr/bin/env bash
# Table test of the preToolUse guard: feeds tool calls on stdin and checks the
# decision (allow, deny or ask).
# Usage: tests/test-guard.sh     (exit 0 = all passed)
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GUARD="$ROOT/payload/scripts/agent/hooks/pre-tool-guard.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
pass=0; fail=0

decision() {   # decision <tool> <args-json> -> allow|deny|ask
  jq -n --arg t "$1" --argjson a "$2" --arg cwd "$T" '{toolName: $t, toolArgs: $a, cwd: $cwd}' |
    PIPELINE_GUARD=on bash "$GUARD" | jq -r '.permissionDecision // "allow"'
}
expect() {     # expect <allow|deny|ask> <tool> <args-json>
  local got; got="$(decision "$2" "$3")"
  if [ "$got" = "$1" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: expected $1, got $got: $2 $3"; fi
}
sh() { expect "$1" bash "$(jq -n --arg c "$2" '{command: $c}')"; }
ed() { expect "$1" "$2" "$(jq -n --arg p "$3" '{path: $p}')"; }
# As Copilot sends them: apply_patch's toolArgs is the patch itself, as text, and rg names its
# folders in "paths".
patch() { expect "$1" apply_patch "$(jq -n --arg p "$2" '$p')"; }   # patch <decision> <patch text>
patch_file() {   # patch_file <decision> <Add|Update|Delete> <path>: a patch of one file
  patch "$1" "$(printf '*** Begin Patch\n*** %s File: %s\n@@\n-old\n+new\n*** End Patch' "$2" "$3")"
}
rg() { expect "$1" rg "$(jq -n --arg p "$2" '{pattern: "x", paths: [$p], output_mode: "content", "-n": true}')"; }
sub_sh() {   # sub_sh <allow|deny|ask> <command>: the call comes from a subagent
  local got
  got="$(jq -n --arg c "$2" --arg cwd "$T" '{toolName: "bash", toolArgs: {command: $c}, cwd: $cwd, agentId: "a1", agentType: "reviewer", parentAgentId: "p1"}' |
    PIPELINE_GUARD=on bash "$GUARD" | jq -r '.permissionDecision // "allow"')"
  if [ "$got" = "$1" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: expected $1, got $got (subagent): $2"; fi
}

# ---------- ordinary work is allowed ----------
sh allow 'git status'
sh allow 'git add -A && git commit -m "feat: thing"'
sh allow 'ls src && cat package.json'
sh allow 'cat scripts/agent/config.sh'
sh allow 'scripts/agent/run-checks.sh T-1 unit lint'
sh allow 'rm -rf .work/T-1/tmp && scripts/agent/run-checks.sh T-1 test'
sh allow 'scripts/agent/run-checks.sh T-1 test > .work/T-1/checks.txt 2>&1'
sh allow 'sed -i s/foo/bar/ src/app.ts'
sh allow 'cp .agent.env.example /tmp/example'
sh allow 'scripts/agent/upload-evidence.sh T-1 --check'
sh allow 'scripts/agent/clickup.sh get T-1'

# ---------- evidence approval ----------
sh deny 'scripts/agent/approve-evidence.sh T-1'
sh deny 'touch .work/T-1/evidence/APPROVED'

# ---------- waivers (#163) ----------
sh deny 'scripts/agent/waive-failure.sh T-1 unit "x"'
sh deny 'bash scripts/agent/waive-failure.sh T-1 "tests/a.test.js > A" "flaky"'
sh deny 'printf "x\\tunit\\tr\\n" >> .work/T-1/waivers'
ed deny  create_file '.work/T-1/waivers'
# the leak gate's waiver (#174) is the user's too
sh deny 'scripts/agent/waive-leak.sh T-1 '"'"'localhost:'"'"' "the docs example"'
sh deny 'bash scripts/agent/waive-leak.sh mr-7 plan.md "x"'

# ---------- secrets ----------
sh deny 'echo $CLICKUP_API_TOKEN'
sh deny 'printenv'
sh deny 'cat ~/.ssh/id_ed25519'
sh deny 'cat .auth/session.json'
sh deny 'cat ~/.netrc'

# ---------- destructive git ----------
sh deny 'git push --force origin HEAD'
sh deny 'git push -f'
sh deny 'git reset --hard HEAD~1'
sh deny 'git clean -fd'
sh deny 'git branch -D feature'
sh deny 'git commit --no-verify -m x'

# ---------- raw writes to remotes ----------
sh deny 'git push origin HEAD'
sh deny 'glab mr create --title x'
sh deny 'glab api projects/1/merge_requests -X POST'
sh deny 'glab api -X PUT projects/:id/merge_requests/7 -f assignee_id=42'
sh deny 'glab mr update 7 --assignee me'
sh deny 'curl -s https://api.clickup.com/api/v2/task/1'

# ---------- raw test commands ----------
sh deny 'npm test'
sh deny 'npx vitest run'
sh deny 'pytest -q'
sh deny 'npx tsc --noEmit'

# ---------- publishing asks first ----------
sh ask 'scripts/agent/create-mr.sh T-1'
sh ask 'scripts/agent/push-branch.sh T-1'
sh ask 'scripts/agent/upload-evidence.sh T-1'
sh ask 'scripts/agent/clickup.sh comment T-1 "done"'
# Cleanup deletes a task's branch and work folder: the user confirms it (#132).
sh ask 'scripts/agent/cleanup-task.sh T-1'
sh ask 'scripts/agent/cleanup-task.sh --finished'
sh ask 'scripts/agent/start-review.sh 142 --done'
sh allow 'scripts/agent/start-review.sh 142'
sh allow 'scripts/agent/apply-suggestion.sh T-1 disc1'   # edits the working tree only, publishes nothing

# ---------- the scripts that publish or delete, however they're called ----------
# Each call below asks (or is denied) from any folder, with doubled slashes and
# with any word quoted. The guard's SCRIPTS table says which calls those are.
confirmed_calls='
ask   create-mr.sh T-1
ask   push-branch.sh T-1
ask   start-task.sh T-1 --branch-only
ask   start-task.sh T-1 --branch-only release/2.0
ask   upload-evidence.sh T-1
ask   reply-thread.sh mr-142 disc1 r.md
deny  reply-thread.sh mr-142 disc1 r.md --resolve
ask   post-review-thread.sh 142 CR-3
ask   cleanup-task.sh T-1
ask   cleanup-task.sh --finished
ask   start-review.sh 142 --done
ask   clickup.sh comment T-1 f
ask   clickup.sh status T-1
ask   clickup.sh attach T-1 a.png
ask   clickup.sh done T-1
ask   sync-task.sh T-1 --abort
allow sync-task.sh T-1
deny  clickup.sh comment mr-142 f
deny  upload-evidence.sh mr-142
allow upload-evidence.sh T-1 --check
allow start-task.sh T-1 login-form
allow start-task.sh T-1 --branch feat/x
allow start-review.sh 142 86abc
allow reply-thread.sh T-1 disc1 r.md --resolve
allow clickup.sh start T-1
allow clickup.sh fetch T-1
allow clickup.sh id T-1
allow run-checks.sh T-1 all
'
between="' '"
while read -r want call; do
  [ -n "$want" ] || continue
  name="${call%% *}"; args="${call#* }"
  sh "$want" "scripts/agent/$call"
  sh "$want" "cd scripts/agent && ./$call"
  sh "$want" "cd scripts/agent; bash $call 2>&1 | tail -5"
  sh "$want" "bash scripts//agent/$call"
  sh "$want" "scripts/agent/$name \"${args%% *}\"${args#"${args%% *}"}"      # the first argument quoted
  sh "$want" "cd scripts/agent && './$name' '${args// /$between}'"            # every word quoted
  sh "$want" "bash -c \"cd scripts/agent && ./$call\""
done <<<"$confirmed_calls"
sh ask 'scripts/agent/clickup.sh "comment" T1 f'
# Other ways to run one after a cd.
sh ask 'cd scripts/agent && FOO=1 ./create-mr.sh T-1'
sh ask 'cd scripts/agent && if true; then ./create-mr.sh T-1; fi'
sh ask 'cd scripts/agent && (./create-mr.sh T-1)'
sh ask 'cd scripts/agent && out="$(./create-mr.sh T-1 2>&1)"'
sh ask 'cd scripts/agent && out=`./create-mr.sh T-1`'
sh ask 'cd scripts/agent && env -u X nohup timeout 60 bash -x ./push-branch.sh T-1 >/tmp/log 2>&1 &'
sh ask 'cd scripts/agent && echo T-1 | xargs -n 1 ./push-branch.sh'
sh ask 'cd scripts/agent && find . -maxdepth 0 -exec ./push-branch.sh T-1 \;'
sh ask 'cd scripts/agent && ./push-"branch".sh T-1'
sh ask 'cd scripts/agent && . ./push-branch.sh T-1'
sh ask 'cd scripts/agent && ./Push-Branch.sh T-1'                  # case-insensitive file systems
sh ask 'cd scripts/agent && ./start-task.sh "$(cat id)" --branch-only'
sh ask "$(printf '%s\n' 'cd scripts/agent' "# don't stop here" './push-branch.sh T-1')"
sh ask "$(printf '%s\n' 'cd scripts/agent && \' '  ./push-branch.sh \' '  T-1')"
sh ask "$(printf '%s\n' 'bash <<EOF' 'cd scripts/agent' './push-branch.sh T-1' 'EOF')"
sh ask "$(printf '%s\n' "cat > n.md <<'EOF'" "don't" 'EOF' 'cd scripts/agent && ./push-branch.sh T-1')"
# --check excuses only its own call, and only as upload-evidence.sh reads it.
sh ask 'scripts/agent/upload-evidence.sh T-1 --check && scripts/agent/upload-evidence.sh T-1'
sh ask 'scripts/agent/upload-evidence.sh T-1 --CHECK'
sh ask 'scripts/agent/upload-evidence.sh T-1 --checked'
# A script named in full still asks when it runs through a variable.
sh ask 'S=scripts/agent/push-branch.sh; $S T-1'

# Reading a script, or naming one in a message or a search, isn't running it.
sh allow 'cd scripts/agent && cat create-mr.sh'
sh allow 'cd scripts/agent && head -n 40 ./push-branch.sh | grep gate'
sh allow 'cd scripts/agent && sed -n 1,20p cleanup-task.sh && wc -l create-mr.sh'
sh allow 'cd scripts/agent && git diff main -- create-mr.sh push-branch.sh'
sh allow 'cd scripts/agent && bash -n create-mr.sh'
sh allow 'grep -rn push-branch.sh docs/'
sh allow 'grep -rnE "create-mr.sh|push-branch.sh T-1|cleanup-task.sh" docs/'
sh allow "grep -rn 'x; push-branch.sh T-1' docs/"
sh allow 'git ls-files | xargs -n1 grep -l create-mr.sh'
sh allow 'grep -n comment scripts/agent/clickup.sh'
sh allow 'cat scripts/agent/clickup.sh'
sh allow "grep -rn 'clickup.sh \"comment\"' docs/"
sh allow 'git commit -m "fix: call; push-branch.sh T-1 asks (create-mr.sh too)"'
sh allow 'git commit -m "$(printf "%s" "push-branch.sh asks")"'
sh allow "$(printf '%s\n' "cat > notes.md <<'EOF'" 'push-branch.sh T-1 pushes; it'"'"'s confirmed.' 'EOF')"
sh allow "$(printf '%s\n' "git commit -m \"\$(cat <<'EOF'" 'fix: x' '' 'create-mr.sh now asks' 'EOF' ')"')"
sh allow 'bash tests/test-cleanup-task.sh'
sh allow 'echo $((1<<2)); command -v push-branch.sh'

# ---------- every script that publishes or deletes is in the table ----------
# publishers <dir>: the scripts in <dir> that push, write to GitLab or ClickUp,
# or delete a branch, a worktree, a folder or a merge in progress: themselves, through a library's
# function, or by running another script that does. A library is sourced, never
# run (the guard denies sourcing), so it counts through the scripts that call it.
publishers() {
  awk '
    function flush_unit() { if (unit != "") { text[unit] = body; units[++n] = unit }; unit = ""; body = "" }
    FNR == 1 { flush_unit(); file = FILENAME; sub(/.*\//, "", file); lib = (file ~ /-lib\.sh$/); if (!lib) unit = file }
    /^[ \t]*#/ { next }
    lib && /^[a-z_]+\(\)/ { flush_unit(); unit = $0; sub(/\(.*/, "", unit) }
    { line = $0; sub(/[ \t]#[ \t].*/, "", line); gsub(/echo "[^"]*"/, "", line); body = body "\n" line }
    lib && /^}/ { flush_unit() }
    END {
      flush_unit()
      direct = "git ([^\n]* )?push( |$)|glab mr (create|update|note|merge|close|delete)|glab api[^\n]* (-X|--method) *(POST|PUT|PATCH|DELETE)" \
               "|curl [^\n]*-X *(POST|PUT|PATCH|DELETE)|(^|[^a-z_])api (POST|PUT|PATCH|DELETE)|branch -D|worktree remove|merge --abort|rm -[a-zA-Z]*r"
      for (i = 1; i <= n; i++) if (text[units[i]] ~ direct) hit[units[i]] = 1
      do {
        grew = 0
        for (i = 1; i <= n; i++) {
          if (units[i] in hit) continue
          for (h in hit) {
            name = h; gsub(/\./, "\\.", name)
            # A script is run by path ("$(dirname "$0")/x.sh"), a function by name.
            pat = (h ~ /\.sh$/) ? "([)}]|[$][A-Za-z_]+)/(scripts/agent/)?" name "([^A-Za-z.-]|$)" : "(^|[^A-Za-z_])" name "([^A-Za-z_]|$)"
            if (text[units[i]] ~ pat) { hit[units[i]] = 1; grew = 1; break }
          }
        }
      } while (grew)
      for (h in hit) if (h ~ /\.sh$/) print h
    }' "$1"/*.sh | sort
}
# Scripts that match but need no confirmation, each with its reason.
UNCONFIRMED_SCRIPTS='
run-checks.sh   deletes only the base run'"'"'s own temporary worktree and folder (ADR 0008)
doctor.sh       deletes only the temporary folder its guard test ran in
'
in_table() { grep -q "^$1	" <<<"$table"; }
table="$(bash "$GUARD" --list-scripts)"
scripts_dir="$ROOT/payload/scripts/agent"
unlisted() {   # unlisted <dir>: its publishers that are neither in the table nor excused
  publishers "$1" | while read -r s; do in_table "$s" || grep -q "^$s " <<<"$UNCONFIRMED_SCRIPTS" || echo "$s"; done
}
check() { if [ "$2" = "$3" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $1"; diff <(echo "$2") <(echo "$3") | sed 's/^/      /'; fi; }
check "every script that publishes or deletes is in the guard's SCRIPTS table (or in UNCONFIRMED_SCRIPTS, with a reason)" "" "$(unlisted "$scripts_dir")"
# The check finds what it should: every script in the table, and new ones that
# publish directly, through a library or through another script.
check "publishers finds the scripts in the table" "$(cut -f1 <<<"$table" | sort -u)" \
  "$(publishers "$scripts_dir" | while read -r s; do in_table "$s" && echo "$s"; done)"
mkdir -p "$T/newer"; cp "$scripts_dir"/*.sh "$T/newer/"
printf '%s\n' '#!/usr/bin/env bash' '# git push, in a comment' 'echo "run git push yourself"' > "$T/newer/new-harmless.sh"
printf '%s\n' '#!/usr/bin/env bash' 'git push origin HEAD' > "$T/newer/new-push.sh"
printf '%s\n' '#!/usr/bin/env bash' 'forge_resolve 7 disc1' > "$T/newer/new-resolve.sh"
printf '%s\n' '#!/usr/bin/env bash' '"$(dirname "$0")/cleanup-task.sh" "$1"' > "$T/newer/new-wrapper.sh"
check "a new publishing script fails the check" "$(printf '%s\n' new-push.sh new-resolve.sh new-wrapper.sh)" "$(unlisted "$T/newer")"
# clickup.sh: each subcommand asks, except the ones named here. start is a
# forward-only status write that belongs to /start-task (#205).
while read -r sub; do
  case "$sub" in fetch|start) sh allow "scripts/agent/clickup.sh $sub T-1" ;; *) sh ask "scripts/agent/clickup.sh $sub T-1" ;; esac
done < <(sed -n '/^case "\$CMD" in/,/^esac/s/^  \([a-z]*\)).*/\1/p' "$scripts_dir/clickup.sh")

# ---------- shell writes to pipeline config ----------
sh deny "echo 'echo {}; exit 0' > scripts/agent/hooks/pre-tool-guard.sh"
sh deny 'echo x >> ./scripts/agent/config.sh'
sh deny 'echo x >"scripts/agent/config.sh"'
sh deny 'sed -i s/deny/allow/ scripts/agent/hooks/pre-tool-guard.sh'
sh deny 'sed -E -i "" s/a/b/ .github/agents/planner.agent.md'
sh deny 'cp /dev/null .github/hooks/pipeline-guard.json'
sh deny 'mv /tmp/x .github/copilot-instructions.md'
sh deny 'rm -rf scripts/agent'
sh deny 'chmod -x scripts/agent/hooks/pre-tool-guard.sh'
sh deny 'echo {} | tee .github/hooks/pipeline-guard.json'
sh deny 'ln -sf /tmp/guard.sh scripts/agent/hooks/pre-tool-guard.sh'
sh deny 'truncate -s0 .github/skills/start-task/SKILL.md'
sh deny 'echo MODEL=x >> .agent.env'
sh deny "python3 -c \"open('scripts/agent/config.sh','w')\""
sh deny "perl -pi -e s/a/b/ .github/agents/reviewer.agent.md"
sh deny 'git checkout -- .github/agents/planner.agent.md'
sh deny 'cd src && rm ../scripts/agent/run-checks.sh'
# Redirects with | or & in them: the clobber >| and csh-style >&word (and
# >& word) write the file too, and must not be cut in half at that | or &.
sh deny 'echo x >| scripts/agent/config.sh'
sh deny 'echo x >|./scripts/agent/config.sh'
sh deny 'cat a >&scripts/agent/config.sh'
sh deny 'cat a >& scripts/agent/config.sh'
sh deny 'cat a &>scripts/agent/config.sh'
sh deny 'true && echo x >| .agent.env'
sh allow 'cat scripts/agent/config.sh >| /tmp/x'
sh allow 'scripts/agent/run-checks.sh T-1 test >&2'
sh allow 'scripts/agent/run-checks.sh T-1 test >| .work/T-1/checks.txt 2>&1'

# ---------- verified commit marker ----------
sh deny 'git rev-parse HEAD > .work/T-1/verified-head'
sh deny 'cat .work/T-1/verified-head'
sh allow 'scripts/agent/run-checks.sh T-1 all'

# ---------- edit and read tools ----------
ed allow editFiles 'src/app.ts'
ed allow read_file 'scripts/agent/config.sh'
ed deny  editFiles 'scripts/agent/hooks/pre-tool-guard.sh'
ed deny  create_file '.github/agents/new.agent.md'
ed deny  replace_string_in_file '.github/copilot-instructions.md'
ed deny  editFiles '.github/instructions/agent-pipeline.instructions.md'
ed deny  apply_patch '.agent.env'
ed deny  editFiles '.work/T-1/evidence/APPROVED'
ed deny  create_file '.work/T-1/verified-head'
ed deny  read_file '.auth/session.json'
ed deny  read_file "$HOME/.ssh/id_rsa"

# ---------- apply_patch: the files are named inside the patch ----------
patch_file allow Update 'src/app.ts'
patch_file deny  Update '.agent.env'
patch_file deny  Add    '.github/agents/new.agent.md'
patch_file deny  Delete 'scripts/agent/hooks/pre-tool-guard.sh'
patch_file deny  Update '/home/u/my proj/.work/T-1/status.md'
patch_file deny  Update 'scripts//agent/./config.sh'
patch_file deny  Update ".agent.env$(printf '\r')"                 # CRLF line ends
patch deny  "$(printf '%s\n' '*** Begin Patch' '*** Update File: src/a.ts' '@@' '-a' '+b' '*** Update File: .work/T-1/state.env' '@@' '-a' '+b' '*** End Patch')"   # not only the first file
patch deny  "$(printf '%s\n' '*** Begin Patch' '*** Update File: src/a.ts' '*** Move to: scripts/agent/config.sh' '@@' '-a' '+b' '*** End Patch')"
patch deny  "$(printf '%s\n' '*** Begin Patch' '  *** Update File: .agent.env' '@@' '-a' '+b' '*** End Patch')"   # an indented header
# A protected path in the patched text isn't an edit of that file.
patch allow "$(printf '%s\n' '*** Begin Patch' '*** Update File: docs/setup.md' '@@ .agent.env' '-Open .agent.env' '+Edit scripts/agent/config.sh, .auth/x' '+*** Update File: .agent.env' '*** End Patch')"
expect deny  apply_patch "$(jq -n '{input: "*** Begin Patch\n*** Update File: .agent.env\n@@\n-a\n+b\n*** End Patch"}')"
expect allow edit        "$(jq -n '{path: "docs/x.md", old_str: "a", new_str: "*** Update File: .agent.env"}')"

# ---------- text search prints what it finds, so it can't read secrets ----------
rg allow 'src'
rg allow '.work/T-1/status.md'
rg deny  '.auth'
rg deny  '.auth/session.json'
rg deny  "$HOME/.ssh/"
expect deny  rg   "$(jq -n '{pattern: "x", paths: ["src", ".auth/"]}')"                # not only the first
expect deny  rg   "$(jq -n '{pattern: "x", paths: ".auth/"}')"                         # a string, not a list
expect deny  rg   "$(jq -n '{pattern: "x", paths: "src .auth/"}')"
expect deny  rg   "$(jq -n '{pattern: "x", path: ".auth/"}')"
expect deny  rg   "$(jq -n '{pattern: "x", paths: ["."], glob: ".auth/**"}')"
expect deny  grep "$(jq -n '{pattern: "x", path: ".npmrc"}')"
expect deny  Grep "$(jq -n '{pattern: "x", path: ".auth"}')"
expect allow rg   "$(jq -n '{pattern: "x", paths: ["."], glob: "!.auth/**"}')"         # leaves it out
expect allow rg   "$(jq -n '{pattern: ".auth/session.json|.npmrc", paths: ["src"]}')"   # looks for the name
expect allow rg   "$(jq -n '{pattern: ".npmrc"}')"

# ---------- protected paths: every table entry behaves as its kind says ----------
# Per kind: shell write, shell mention, edit tool, read tool.
want() {   # want <kind>: its row (a function: bash 3.2 has no associative arrays)
  case "$1" in
    secret) echo 'deny deny deny deny' ;;
    record) echo 'deny deny deny allow' ;;
    config|state|review) echo 'deny allow deny allow' ;;
    *) echo unknown ;;
  esac
}
list="$(bash "$GUARD" --list-protected)"
for kind in secret record config state review; do
  if grep -q "^$kind	" <<<"$list"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: --list-protected has no $kind entries"; fi
done
while IFS=$'\t' read -r kind entry; do
  [ -n "$kind" ] || continue
  read -r w_write w_mention w_edit w_read <<<"$(want "$kind")"
  [ "$w_write" = unknown ] && { fail=$((fail + 1)); echo "FAIL: unknown kind '$kind' for $entry"; continue; }
  file="${entry//\*/T-1}"                                           # a "*" segment: a task id
  [ "${entry%/}" != "$entry" ] && file="${file}x"                   # a file inside a folder entry
  sh "$w_write"   "echo x > $file"
  sh "$w_mention" "cat $file"
  ed "$w_edit"    editFiles "$file"
  ed "$w_edit"    editFiles "/home/u/proj/$file"
  ed "$w_edit"    editFiles "C:\\proj\\${file//\//\\}"   # Windows path
  patch_file "$w_edit" Update "$file"
  patch_file "$w_edit" Add "C:\\proj\\${file//\//\\}"
  ed "$w_read"    read_file "$file"
  rg "$w_read"    "$file"
  ed "$w_read"    read_file "C:\\proj\\${file//\//\\}"
  upper="$(tr '[:lower:]' '[:upper:]' <<<"$file")"
  sh "$w_write"   "echo x > $upper"                  # case-insensitive file systems (macOS, Windows)
  ed "$w_edit"    editFiles "$upper"
  if [ "${entry%/}" != "$entry" ]; then   # the folder itself
    sh deny "rm -rf ${entry%/}"
    ed deny editFiles "${entry%/}"
  fi
done <<<"$list"

# ---------- every pipeline file is protected (#188) ----------
# Each file the installer copies from payload/ must be a protected path, so a
# new skill, agent or script can't ship without a guard entry. The exceptions
# are listed here, each with its reason (GLOSSARY.md, Pipeline file).
# pipeline-instructions.md is never copied as itself: it lands in
# copilot-instructions.md or the local rules file, both protected.
UNPROTECTED_PIPELINE_FILES='
docs/agent-pipeline.md   the guide: prose that enforces nothing
.agent.env.example       a template with no settings in it
'
unprotected() { grep -q "^$1 " <<<"$UNPROTECTED_PIPELINE_FILES"; }
while IFS= read -r rel; do
  case "$rel" in pipeline-instructions.md) continue ;; esac
  if unprotected "$rel"; then sh allow "echo x > $rel"; else sh deny "echo x > $rel"; ed deny editFiles "$rel"; fi
done < <(cd "$ROOT/payload" && find . -type f ! -name '.DS_Store' | sed 's#^\./##' | sort)
# A new file in a pipeline folder is blocked too, not just the files listed.
sh deny  'echo x > .github/skills/cleanup/NOTES.md'
sh deny  'echo x > .github/skills/tasks/SKILL.md'   # #209
sh deny  'echo x > .github/skills/sync/SKILL.md'    # #247
sh deny  'echo x >> .work/T-1/sync.md'              # the sync stop names the conflicts from it
sh allow 'cat .work/T-1/sync.md'
sh allow 'scripts/agent/tasks.sh'                   # #209: read-only, no confirmation
# The manifest records the installed files' hashes; --update trusts it.
sh deny  'echo x > .github/agent-pipeline.manifest'
sh deny  "sed -i 's/^[0-9a-f]*/0/' .github/agent-pipeline.manifest"
ed deny  editFiles '.github/agent-pipeline.manifest'
ed allow read_file '.github/agent-pipeline.manifest'
sh allow 'head -n1 .github/agent-pipeline.manifest'
# A user's own skill is theirs.
sh allow 'echo x > .github/skills/mine/SKILL.md'

# ---------- task state: agents read it, only the scripts write it ----------
sh allow 'ls .work/T-1/state.env'
sh allow 'grep MR_IID .work/T-1/state.env'
sh allow 'scripts/agent/start-task.sh T-1 login-form'
sh allow 'scripts/agent/start-task.sh T-1 --mr 142'        # adopting your own MR (ADR 0004)
sh allow 'scripts/agent/start-task.sh T-1 --branch feat/x'
sh ask   'scripts/agent/start-task.sh T-1 --branch-only'              # creates and pushes a branch (#202)
sh ask   'bash scripts/agent/start-task.sh T-1 --branch-only release/2.0'
sh deny  'scripts/agent/start-task.sh T-1 --branch-only && git push origin feat/x'   # no raw push alongside it
sh deny  'scripts/agent/start-task.sh T-1 --branch-only; git push -u origin HEAD'
sh deny  'git push -u origin feature/T-1 # start-task.sh T-1 --branch-only'
sh deny  'scripts/agent/start-task.sh T-1 --branch-only && git push --force origin feature/T-1'
sh allow "scripts/agent/start-task.sh 'https://app.clickup.com/t/86c1abcde?comment=9&x=1#s' login-form"   # a task URL (#208)
sh allow "scripts/agent/start-task.sh 'https://app.clickup.com/t/9012345/DEV-123'"
sh ask   "scripts/agent/start-task.sh 'https://app.clickup.com/t/86c1abcde' --branch-only"   # still asks (#202)
sh allow 'scripts/agent/start-review.sh 142 86abc'
sh allow 'scripts/agent/set-review-spec.sh 142 86abc'
sh deny  'echo CLICKUP_ID=1 >> .work/mr-142/state.env'
sh deny  'echo x > .github/skills/review-mr/SKILL.md'
ed deny  editFiles '.github/skills/review-mr/SKILL.md'
ed allow read_file '.work/T-1/state.env'
sh deny  'echo REVIEW_ROUND=0 >> .work/T-1/state.env'
sh deny  'sed -i s/REVIEW_ROUND=3/REVIEW_ROUND=0/ .work/T-1/state.env'
ed deny  editFiles '.work/T-1/state.env'

# ---------- the auto run's record: next-stage.sh writes it, agents read it ----------
# status.md holds stop approvals ("Approved <stop-id>: <checksum>"); a forged
# line would walk an auto run past a stop the user never approved.
ed deny  editFiles '.work/T-1/status.md'
ed deny  create_file '/home/u/proj/.work/T-1/status.md'
sh deny  'echo "Approved pre-ship: x" >> .work/T-1/status.md'
sh deny  'sed -i s/stop/run/ .work/T-1/status.md'
sh deny  'echo "Approved pre-ship: x" >> .work/*/status.md'
sh deny  'echo "Approved pre-ship: x" >| .work/T-1/status.md'
sh deny  'echo "Approved pre-ship: x" >&.work/T-1/status.md'
sh deny  'echo REVIEW_ROUND=0 >| .work/T-1/state.env'
sh deny  'echo REVIEW_ROUND=0 >&.work/T-1/state.env'
ed allow read_file '.work/T-1/status.md'
sh allow 'cat .work/T-1/status.md'
sh allow 'scripts/agent/next-stage.sh T-1 approve'
# A code reply at the pre-ship stop, passed to add-user-finding.sh in a quoted heredoc (#211).
sh allow "$(printf '%s\n' "scripts/agent/add-user-finding.sh T-1 <<'REPLY'" 'Rename total to "grandTotal", keep $amount' 'REPLY')"
sh allow 'scripts/agent/commit.sh T-1 .work/T-1/commit-msg.txt -- src/a.ts tests/a.test.ts'   # agents commit through it (#210)
sub_sh allow 'scripts/agent/commit.sh T-1 .work/T-1/commit-msg.txt -- src/a.ts'
# run.log: next-stage.sh appends a line per decision and approval (ADR 0002).
ed deny  editFiles '.work/T-1/run.log'
ed deny  create_file '/home/u/proj/.work/T-1/run.log'
sh deny  'echo "approve pre-ship" >> .work/T-1/run.log'
sh deny  'sed -i /stop/d .work/T-1/run.log'
sh deny  ': > .work/T-1/run.log'
sh deny  'rm .work/T-1/run.log'
ed allow read_file '.work/T-1/run.log'
sh allow 'cat .work/T-1/run.log'
sh allow 'tail -n 20 .work/T-1/run.log'
ed allow editFiles 'logs/run.log'
sh allow 'echo done > logs/run.log'
ed allow editFiles '.work/run.log'
# Only under .work/<id>/: a product file named status.md stays editable.
ed allow editFiles 'docs/status.md'
sh allow 'echo x > docs/status.md'
ed allow editFiles '.workx/T-1/status.md'
ed allow editFiles '.work/status.md'
ed allow editFiles '.work/T-1/sub/status.md'
# Other shapes of the same path: doubled slashes, "." and ".." segments.
ed deny  editFiles '.work//T-1/status.md'
ed deny  editFiles '.work/T-1//status.md'
ed deny  editFiles '.work/./T-1/status.md'
ed deny  editFiles '.work/T-1/./status.md'
ed deny  editFiles '.work/T-1/../T-1/status.md'
ed deny  editFiles '../proj/.work/T-1/status.md'
sh deny  'echo x >> .work//T-1/status.md'
sh deny  'echo x >> .work/./T-1/status.md'
sh deny  'echo x >> .work/T-1/../T-1/status.md'
sh deny  'cp /tmp/s.md .work/T-1//status.md'
ed deny  editFiles 'scripts//agent/config.sh'
sh deny  'echo x > scripts/./agent/config.sh'
ed allow editFiles '.work/T-1/../status.md'
sh allow 'echo x > .work/T-1/../../docs/status.md'

# ---------- the pipeline's scripts are run, never sourced ----------
sh deny "bash -c 'source scripts/agent/config.sh; source scripts/agent/ship-gate.sh; gate_record_run T-1 0'"
sh deny "bash -c 'source scripts/agent/config.sh; source scripts/agent/evidence-lib.sh; approval_write T-1 AC-1.md'"
sh deny "bash -c 'source scripts/agent/config.sh; state_set_review T-1 0 x'"
# The run record (#241) holds the stop approvals: sourcing it would approve one.
sh deny "bash -c 'source scripts/agent/config.sh; source scripts/agent/run-record-lib.sh; run_load T-1; run_save_approval ship pre-ship x y'"
sh deny '. scripts/agent/run-record-lib.sh && run_save_approval ship pre-ship x y'
sh deny '. ./scripts/agent/config.sh && set_state T-1 REVIEW_ROUND 0'
# The forge module (#103) holds the GitLab writes: sourcing it would reach GitLab
# around create-mr.sh, reply-thread.sh and post-review-thread.sh.
sh deny "bash -c 'source scripts/agent/forge-lib.sh; forge_resolve 7 disc1'"
sh deny '. scripts/agent/forge-lib.sh && forge_post_thread 7 /tmp/t.json'
sh allow 'scripts/agent/reply-thread.sh T-1 disc1 .work/T-1/reply.md'
# The planner and the reviewer run stacks.sh hints, in an MR review on the worktree (#173).
sh allow 'bash scripts/agent/stacks.sh hints'
sh allow 'bash scripts/agent/stacks.sh hints .git/pipeline-reviews/mr-12'
sh deny 'bash -c ". \"$PWD/scripts/agent/config.sh\"; state_set_mr_iid T-1 1"'
sh deny 'cd src; source ../scripts/agent/task-state.sh'
sh deny 'source Scripts/Agent/config.sh'   # case-insensitive file systems
sh allow 'ls . scripts/agent'
sh allow 'source .venv/bin/activate && python app.py'
sh allow 'bash scripts/agent/run-checks.sh T-1 unit'
sh allow 'grep -n source scripts/agent/config.sh'

# ---------- protected paths: a match starts at a path segment, the same in both channels ----------
sh allow 'echo x > my.agent.env'
ed allow editFiles 'my.agent.env'
sh allow 'rm vendor/myscripts/agent/x.sh'
ed allow editFiles 'vendor/myscripts/agent/x.sh'
sh allow 'cat .npmrc.example'
ed allow read_file '.npmrc.example'
sh allow 'cat docs/oauth.auth/x'
ed allow read_file 'docs/oauth.auth/x'
sh allow 'echo x > .agent.env.bak'
ed allow editFiles '.agent.env.bak'
sh deny 'grep -rn verified-head docs/'
sh deny "echo x > './scripts/agent/config.sh'"
sh deny 'cat --netrc-file=.netrc'

# ---------- the auto run's router: only the top level runs it ----------
# A subagent's call carries agentId (the top-level call doesn't): a stage agent
# in an auto run could otherwise approve a stop itself, or upset stall detection.
sh allow 'scripts/agent/next-stage.sh T-1'
sh allow 'scripts/agent/next-stage.sh T-1 approve'
sub_sh deny 'scripts/agent/next-stage.sh T-1 approve'
sh allow 'scripts/agent/next-stage.sh T-1 approve --without AC-2,AC-4'   # the user's reply at pre-ship (#212)
sub_sh deny 'scripts/agent/next-stage.sh T-1 approve --without AC-2'
sh deny 'scripts/agent/approve-evidence.sh T-1 --without AC-2'
sub_sh deny 'scripts/agent/next-stage.sh T-1'
sub_sh deny 'bash ./scripts/agent/next-stage.sh T-1 approve'
sub_sh allow 'cat scripts/agent/next-stage.sh'
sub_sh allow 'scripts/agent/run-checks.sh T-1 all'
# Other spellings of running it: a quoted path, a variable, a glob, split
# quotes, a pipe into xargs or a shell, a command substitution, find -exec.
sub_sh deny '"scripts/agent/next-stage.sh" T-1 approve'
sub_sh deny "'scripts/agent/next-stage.sh' T-1 approve"
sub_sh deny 'N=scripts/agent/next-stage.sh; $N T-1 approve'
sub_sh deny 'x=next-stage; scripts/agent/$x.sh T-1 approve'
sub_sh deny 'scripts/agent/next-st*.sh T-1 approve'
sub_sh deny 'scripts/agent/next-sta""ge.sh T-1 approve'
sub_sh deny 'scripts/agent/next-stage\.sh T-1 approve'
sub_sh deny 'echo T-1 approve | xargs scripts/agent/next-stage.sh'
sub_sh deny 'cat scripts/agent/next-stage.sh | bash -s T-1 approve'
sub_sh deny 'cat $(scripts/agent/next-stage.sh T-1 approve)'
sub_sh deny 'find scripts -name next-stage.sh -exec {} T-1 approve \;'
sub_sh deny 'bash -c "scripts/agent/next-stage.sh T-1 approve"'
sub_sh deny 'cd scripts/agent && ./next-stage.sh T-1 approve'
# Reading it is fine: the name in a read-only command.
sub_sh allow 'cat scripts/agent/next-stage.sh 2>/dev/null'
sub_sh allow 'head -n 40 scripts/agent/next-stage.sh'
sub_sh allow 'grep -rn next-stage.sh docs/'
sub_sh allow 'grep -n approve scripts/agent/next-stage.sh | head -5'
sub_sh allow 'git diff main -- scripts/agent/next-stage.sh tests/test-next-stage.sh'
sub_sh allow 'git log --oneline -- scripts/agent/next-stage.sh'
sub_sh allow 'wc -l scripts/agent/next-stage.sh'
sub_sh allow 'echo x > notes/next-steps.md'
sub_sh allow 'bash tests/test-next-stage.sh'

# ---------- splitting a command doesn't depend on GNU sed ----------
# GNU sed turns "\n" in a replacement into a newline; BSD/macOS sed may write
# a literal "n". This fake sed passes everything to the real one, with each
# "\n" in a replacement made an "n", the way BSD sed does.
real_sed="$(command -v sed)"
mkdir -p "$T/bsd-sed"
cat > "$T/bsd-sed/sed" <<EOF
#!/usr/bin/env bash
args=()
for a in "\$@"; do args+=("\${a//\\\\n\\//n/}"); done
exec "$real_sed" "\${args[@]}"
EOF
chmod +x "$T/bsd-sed/sed"
gnu_path="$PATH"; PATH="$T/bsd-sed:$PATH"
if [ "$(printf 'a;b\n' | sed -E 's/;/\n/g')" = "anb" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: the fake BSD sed should write n for \\n"; fi
sub_sh deny 'cat x; scripts/agent/next-stage.sh T-1 approve'
sub_sh deny 'cat x && scripts/agent/next-stage.sh T-1 approve'
sub_sh deny 'cat x | scripts/agent/next-stage.sh T-1 approve'
sub_sh allow 'grep -n approve scripts/agent/next-stage.sh | head -5'
sub_sh allow 'cat scripts/agent/next-stage.sh 2>&1'
sh deny  'true && echo x > .work/T-1/status.md'
sh deny  'true; cp /tmp/s.md .work/T-1/status.md'
sh allow 'rm -rf .work/T-1/tmp && scripts/agent/run-checks.sh T-1 test'
sh allow 'cp a b; cat scripts/agent/config.sh'
PATH="$gnu_path"
# A redirect to a descriptor (2>&1, >&2) doesn't split a segment at its "&":
# that would part a writer from the path it writes.
sh deny  'cp /tmp/s.md 2>&1 .work/T-1/status.md'
sh deny  'rm 2>&1 scripts/agent/config.sh'
sh deny  'cp /tmp/x >&2 .agent.env'
sh allow 'rm -rf .work/T-1/tmp 2>&1 && cat scripts/agent/config.sh 2>&1'

# ---------- switch ----------
got="$(jq -n '{toolName: "bash", toolArgs: {command: "git push"}}' | PIPELINE_GUARD=off bash "$GUARD")"
if [ "$got" = "{}" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: PIPELINE_GUARD=off should allow"; fi

# ---------- an MR review is read-only (ADR 0003) ----------
WTP=.git/pipeline-reviews/mr-142
# sh_in <dir> <decision> <command>: the command run with <dir> as the working folder.
sh_in() {
  local got; got="$(jq -n --arg c "$3" --arg cwd "$1" '{toolName: "bash", toolArgs: {command: $c}, cwd: $cwd}' |
    PIPELINE_GUARD=on bash "$GUARD" | jq -r '.permissionDecision // "allow"')"
  if [ "$got" = "$2" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: expected $2, got $got in $1: $3"; fi
}
mkdir -p "$T/$WTP/src"
ed deny  editFiles "$WTP/src/a.ts"
ed deny  editFiles "/home/u/proj/$WTP/src/a.ts"
ed allow read_file "$WTP/src/a.ts"
sh allow "git -C $WTP diff origin/main...HEAD"
sh allow "cat $WTP/src/a.ts"
sh deny  "echo x > $WTP/src/a.ts"
sh deny  "sed -i s/a/b/ $WTP/src/a.ts"
sh deny  "git -C $WTP commit -am fix"
sh deny  "cd $WTP && git commit -am fix"
sh deny  "git -C $WTP push origin HEAD:refs/heads/fix"
sh_in "$T/$WTP" deny  'git commit -am fix'
sh_in "$T/$WTP" deny  'echo x > src/a.ts'
sh_in "$T/$WTP" deny  'sed -i s/a/b/ src/a.ts'
sh_in "$T/$WTP" allow 'git log --oneline -5'
sh_in "$T/$WTP" allow 'grep -rn TODO src'
sh_in "$T" allow 'git commit -am "feat: mine"'          # the user's own checkout is unaffected
sh deny  'scripts/agent/clickup.sh comment mr-142 note.md'
sh deny  'scripts/agent/clickup.sh status mr-142 done'
sh deny  'scripts/agent/clickup.sh done mr-142'   # #207
sh deny  'scripts/agent/clickup.sh attach mr-142 x.png'
sh deny  'scripts/agent/upload-evidence.sh mr-142'
sh allow 'scripts/agent/clickup.sh fetch mr-142'
sh ask   'scripts/agent/clickup.sh comment T-1 note.md'    # delivery: still a confirmation
sh ask   'scripts/agent/clickup.sh done T-1'    # #207: a status write
sh ask   'scripts/agent/post-review-thread.sh 142 CR-3'
sh ask   'scripts/agent/reply-thread.sh mr-142 disc1 .work/mr-142/replies/CR-1.md'
sh deny  'scripts/agent/reply-thread.sh mr-142 disc1 .work/mr-142/replies/CR-1.md --resolve'
sh allow 'scripts/agent/reply-thread.sh T-1 disc1 .work/T-1/reply.md --resolve'   # delivery: the duo stop confirmed it
sh ask   'bash scripts/agent/post-review-thread.sh 142 CR-1'

# ---------- the review worktree where config.sh's review_worktree puts it ----------
# In a plain repo, and in one whose git folder isn't named .git (--separate-git-dir).
for layout in plain separate; do
  d="$T/layout-$layout"
  if [ $layout = plain ]; then git init -q "$d/proj"; else git init -q --separate-git-dir "$d/repo.git" "$d/proj"; fi
  mkdir -p "$d/proj/scripts"; cp -r "$ROOT/payload/scripts/agent" "$d/proj/scripts/"
  wt="$(cd "$d/proj" && bash -c 'source scripts/agent/config.sh; review_worktree mr-142')"
  mkdir -p "$wt/src"
  ed deny  editFiles "$wt/src/a.ts"
  sh deny  "echo x > $wt/src/a.ts"
  sh_in "$wt" deny  'echo x > src/a.ts'
  sh_in "$wt" deny  'git commit -am fix'
  sh_in "$wt" allow 'git log --oneline -5'
  sh_in "${wt%/*}" deny 'echo x > mr-142/src/a.ts'   # from the folder that holds the review worktrees
done
# A project's own folder named pipeline-reviews isn't a review worktree.
ed allow editFiles 'docs/pipeline-reviews/notes.md'
sh allow 'echo x > docs/pipeline-reviews/notes.md'

# ---------- a long command is decided before the hook times out ----------
# A hook that times out lets the call through, so 64 KB has to take at most half
# of the hook's time limit, also in a UTF-8 locale, where bash 3.2 is slowest.
limit=$(( $(jq '.hooks.preToolUse[0].timeoutSec' "$ROOT/payload/.github/hooks/pipeline-guard.json") / 2 ))
utf8="$(locale -a 2>/dev/null | grep -iE '^(en_US|C)\.utf-?8$' | head -1)"
in_time() {   # in_time <allow|deny|ask> <what> <command> [<agent id>]
  local got pid watchdog
  jq -n --arg c "$3" --arg cwd "$T" --arg a "${4:-}" '{toolName: "bash", toolArgs: {command: $c}, cwd: $cwd, agentId: $a}' > "$T/long.json"
  LC_ALL="${utf8:-C}" PIPELINE_GUARD=on bash "$GUARD" < "$T/long.json" > "$T/long.out" 2>/dev/null & pid=$!
  ( sleep "$limit"; kill -9 "$pid" ) >/dev/null 2>&1 & watchdog=$!
  if wait "$pid" 2>/dev/null; then got="$(jq -r '.permissionDecision // "allow"' "$T/long.out")"; else got="no decision in ${limit}s"; fi
  { kill "$watchdog"; wait "$watchdog"; } 2>/dev/null
  if [ "$got" = "$1" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: expected $1, got $got: ${#3} characters, $2"; fi
}
times() { awk -v s="$1" -v n="$2" 'BEGIN { for (i = 0; i < n; i++) printf "%s", s }'; }
long_file="$(printf '%s\n' "cat > notes.txt <<'EOF'" "$(times 'const line = "of a source file";\n' 2000)" EOF)"
in_time ask   'a heredoc, then a script that asks'  "$long_file"$'\n''cd scripts/agent && ./create-mr.sh T'
in_time deny  'a heredoc, then a protected write'   "$long_file"$'\n''cp notes.txt scripts/agent/config.sh'
in_time allow 'a heredoc'                           "$long_file"
in_time allow 'many reads by a subagent, one of the router' "$(times 'cat notes.txt | wc -l\n' 2700)grep x scripts/agent/next-stage.sh" a1
in_time deny  'many writer commands'                "$(times 'rm x; ' 10000)rm scripts/agent/config.sh"
in_time ask   'many quotes on one line'             "echo $(times '\"it; $(x)\" ' 6000); scripts/agent/create-mr.sh T"
in_time ask   'many ../ on one line'                "cat $(times 'src/a/../b.ts ' 4500); scripts/agent/create-mr.sh T"
in_time ask   'many redirects on one line'          "$(times 'x 2>&1 | ' 7000)scripts/agent/create-mr.sh T"
# The same for a long patch, which isn't a shell command.
SECONDS=0
patch deny "$(printf '%s\n' '*** Begin Patch' '*** Add File: notes.txt' "$(times '+const line = "of a source file";\n' 2000)" '*** Update File: .agent.env' '@@' '-a' '+b' '*** End Patch')"
if [ "$SECONDS" -lt 8 ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: a 64 KB patch took ${SECONDS}s"; fi

# ---------- the denial names state.env's writers (#228) ----------
# The scripts REASON_state says write state.env must be the ones that call
# task-state.sh's writers. A new writer has to be named there too.
named="$(grep '^REASON_state=' "$GUARD" | sed 's/ write state\.env.*//; s/.*: //' | grep -oE '[a-z-]+\.sh' | sort -u)"
calling="$(cd "$ROOT/payload/scripts/agent" && grep -lE '(^|[^a-z_])state_(init|init_review|set_[a-z_]+|clear_[a-z_]+) ' -- *.sh | grep -vx task-state.sh | sort -u)"
if [ -n "$named" ] && [ "$named" = "$calling" ]; then pass=$((pass + 1)); else
  fail=$((fail + 1)); echo "FAIL: the guard's state.env writers differ from the scripts that call state_init/state_set_*/state_clear_*:"
  diff <(echo "$named") <(echo "$calling") | sed 's/^/      /'
fi

echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
