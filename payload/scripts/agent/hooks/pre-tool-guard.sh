#!/usr/bin/env bash
# preToolUse hook: runs before every agent tool call, reads the call as JSON on
# stdin and prints one decision: {} (allow), "deny" (blocked, with a reason
# the agent sees) or "ask" (VS Code asks you to confirm).
#
# It turns the pipeline's rules into enforced ones:
#   deny  approving evidence, touching evidence/APPROVED|UPLOADED or verified-head
#   deny  running next-stage.sh from a subagent (only the orchestrator runs the router)
#   deny  agent changes to the task state (.work/<id>/state.env) or the auto run's record
#         (.work/<id>/status.md, which holds stop approvals, and run.log) or of its syncs
#         (.work/<id>/sync.md, #247); reading them is fine
#   deny  sourcing the pipeline's scripts (their functions would skip the scripts' checks)
#   deny  reading or printing secrets (tokens, .auth/ sessions, ~/.ssh)
#   deny  destructive git (force push, reset --hard, clean -f, branch -D, --no-verify)
#   deny  raw git push / glab write calls (scripts must be used)
#   deny  raw test commands (run-checks.sh / capture-evidence.sh must be used)
#   deny  agent edits to pipeline config (agents, hooks, prompts, skills, instructions, scripts,
#         .agent.env, the install manifest),
#         through edit tools or the shell
#   deny  in an MR review (ADR 0003): changing the review worktree (pipeline-reviews/mr-<iid>/ in
#         the git folder, whatever it's named: .git/, or another with --separate-git-dir),
#         committing or pushing there, and any ClickUp write for an mr-<iid> task
#   ask   anything that publishes: create-mr, push-branch, start-task --branch-only (#202),
#         upload-evidence, ClickUp writes,
#         post-review-thread (a finding posted on someone else's MR), and a reply on
#         an MR review's thread (never --resolve)
#   ask   a cleanup (cleanup-task.sh, start-review.sh <iid> --done): it deletes a task's
#         local branch, work folder or review worktree
#   ask   cancelling a merge (sync-task.sh <id> --abort, #247): it throws away the
#         conflicts you resolved
# The scripts that ask are one table, SCRIPTS below.
#
# Every decision other than allow is logged to .work/hooks.log.
# To switch the guard off for a session, start VS Code with PIPELINE_GUARD=off.
# `pre-tool-guard.sh --list-protected` prints the protected-path table, and
# `--list-scripts` the table of scripts that ask.

# ---------- protected paths ----------
# Paths agents may not change. What each kind blocks is written once, below:
# A text search (rg, grep) counts as a read tool: it prints the lines it finds.
#   kind    shell                        edit tool  read tool
#   secret  denied if mentioned at all   denied     denied
#   record  denied if mentioned at all   denied     allowed
#   config  denied when a write targets  denied     allowed
#   state   denied when a write targets  denied     allowed
#   review  denied when a write targets  denied     allowed
# Entries are literal paths; a folder ends in "/" and covers itself and
# everything in it. A "*" segment stands for any one path segment (a task id).
# A match starts at a path segment, anywhere in the path.
# Paths are squashed first (squash_path), so "//", "/./" and "<dir>/.." don't
# hide one. An entry of more than one segment still can't see a write made
# after a cd (cd .work/T-1 && echo x >> status.md) or through a variable
# (d=.work/T-1; echo x >> $d/status.md): the guard is a backstop, not a sandbox.
PROTECTED='
secret  .auth/
secret  .ssh/
secret  .netrc
secret  .npmrc
record  verified-head
record  evidence/APPROVED
record  evidence/UPLOADED
record  .work/*/waivers
config  .github/agents/
config  .github/hooks/
config  .github/prompts/
config  .github/skills/start-task/
config  .github/skills/fetch-review/
config  .github/skills/review-mr/
config  .github/skills/cleanup/
config  .github/skills/tasks/
config  .github/skills/sync/
config  .github/agent-pipeline.manifest
config  .github/copilot-instructions.md
config  .github/instructions/agent-pipeline.instructions.md
config  scripts/agent/
config  .agent.env
state   state.env
state   .work/*/status.md
state   .work/*/run.log
state   .work/*/sync.md
review  pipeline-reviews/mr-*/
'
REASON_secret="That file holds credentials or a saved login session. Agents never need to read or change it."
REASON_record="verified-head, evidence/APPROVED|UPLOADED and .work/<id>/waivers are written only by the pipeline's scripts: run-checks.sh records the verified commit, the user approves evidence at the pre-ship stop (next-stage.sh approve) or with approve-evidence.sh, the user waives a failing test with waive-failure.sh and a leak gate hit with waive-leak.sh. Run scripts/agent/run-checks.sh <task-id> all to re-verify."
REASON_state="state.env (the task's state), .work/<id>/status.md (the auto run's record, including stop approvals), .work/<id>/run.log (the run log) and .work/<id>/sync.md (its syncs) are written only by the pipeline's scripts: start-task.sh, start-review.sh, set-review-spec.sh, create-mr.sh, fetch-duo-review.sh and review-signals.sh --mark-reviewed write state.env, next-stage.sh writes status.md and run.log, sync-task.sh writes sync.md. Read them if you need to; don't change them. Only the user approves a stop."
REASON_review="That's an MR review's worktree: the MR's code, checked out read-only (ADR 0003). An MR review never changes, commits or pushes it. Write what you found in .work/mr-<iid>/code-review.md instead."
REASON_config="Pipeline config (agents and their models, hooks, prompts, skills, instructions, scripts, .agent.env, the install manifest) is user-owned, from the shell too. Tell the user what you'd change and why."

if [ "${1:-}" = "--list-protected" ]; then
  while read -r kind entry; do [ -n "$kind" ] && printf '%s\t%s\n' "$kind" "$entry"; done <<<"$PROTECTED"
  exit 0
fi

# ---------- scripts that publish or delete ----------
# Every pipeline script that publishes or deletes, and which of its calls ask
# (or are denied). The first row that matches decides, so the deny rows come
# first. A script missing here runs without a confirmation; tests/test-guard.sh
# fails when one that publishes or deletes is.
#   script   its file name. A call counts from any folder, with any slashes and
#            quoting (script_runs, below).
#   named    a command that only names the script (reads it, or keeps it in a
#            variable) asks too, when it's written like this: "path" is
#            scripts/agent/<script>, "name" is <script> with anything before it.
#   args     which calls: a regex on the arguments, from the first one, with a
#            "," for each space between them. "-" is every call, and a leading
#            "!" is every call but these.
#   reason   ASK_<reason>, below
SCRIPTS='
clickup.sh             name  (comment|status|attach|done),mr-[0-9]+  deny  review_clickup
upload-evidence.sh     name  mr-[0-9]+                               deny  review_clickup
reply-thread.sh        name  mr-[0-9]+,.*--resolve                   deny  review_resolve
create-mr.sh           path  -                                       ask   push
push-branch.sh         path  -                                       ask   push
start-task.sh          name  [^,]+,--branch-only                     ask   branch_only
upload-evidence.sh     name  ![^,]+,--check                          ask   evidence
reply-thread.sh        name  mr-[0-9]+                               ask   reply
post-review-thread.sh  name  -                                       ask   finding
cleanup-task.sh        path  -                                       ask   cleanup
start-review.sh        name  [^,]+,--done                            ask   cleanup
sync-task.sh           name  [^,]+,--abort                           ask   sync_abort
clickup.sh             name  (comment|status|attach|done)            ask   clickup
'
ASK_review_clickup="An MR review never writes to ClickUp (ADR 0003). The only thing it publishes is a finding, through scripts/agent/post-review-thread.sh."
ASK_review_resolve="An MR review never resolves a thread (ADR 0003): that stays with the author and the team. Reply without --resolve."
ASK_push="This pushes code to GitLab. Approve only if you've given the go-ahead."
ASK_branch_only="This creates a branch-only task's branch from the base branch and pushes it to GitLab (#202). Approve only if you asked for that branch."
ASK_evidence="This uploads your approved evidence to ClickUp."
ASK_reply="This replies on a thread of someone else's MR, under your GitLab account."
ASK_finding="This posts a review finding as a thread on the MR, under your GitLab account. Approve only if you marked it post."
ASK_cleanup="This deletes a finished task's local branch, work folder or review worktree. Approve only if you asked for the cleanup."
ASK_sync_abort="This cancels the merge in progress and throws away the conflicts you resolved in it. Approve only if you asked for it."
ASK_clickup="This writes to the ClickUp task (comment, status or attachment)."

if [ "${1:-}" = "--list-scripts" ]; then
  while read -r script named args decision reason; do
    [ -n "$script" ] && printf '%s\t%s\t%s\n' "$script" "$args" "$decision"
  done <<<"$SCRIPTS"
  exit 0
fi

# script_runs <command>: the .sh scripts a shell command runs, one per line, as
# "<file name, lowercase> <arguments>", without folders and quotes. A name that is only an
# argument (cat create-mr.sh), or is inside a message, a comment or a heredoc,
# isn't a run. It follows quotes, $( ), ( ), backticks, sh -c "...", eval, and
# wrappers such as env, xargs and find -exec; not variables or globs.
script_runs() {
  LC_ALL=C awk '
    # A frame is a quote or a bracket being read, up to its end character: text
    # (a quoted string, part of the word around it) or code, which gathers its
    # own command in buf.
    function push(code, end) { d++; is_code[d] = code; stop[d] = end; if (code) buf[++b] = "" }
    function pop() { if (is_code[d]) { flush(); b--; put("_") }; d-- }
    function put(t) { buf[b] = buf[b] t }
    function flush() { run(buf[b]); buf[b] = "" }

    # run <command>: print the script it runs, if any.
    function run(command,   w, n, i, word, name, sh, out) {
      n = split(command, w, " "); i = 1
      while (i <= n) {
        word = w[i]; name = tolower(word); sub(/.*\//, "", name)
        if (word ~ /^[A-Za-z_][A-Za-z0-9_]*=/ || word ~ /^(!|if|then|elif|else|do|while|until|time|[{])$/) i++
        else if (word ~ /^[0-9&]*[<>]/) i += (word ~ /[<>&|]$/) ? 2 : 1       # a redirect before the command
        else if (name == "find") { while (i <= n && w[i] !~ /^-(exec|execdir|ok|okdir)$/) i++; i++ }
        else if (name ~ SHELL || name ~ WRAPPER) {
          sh = (name ~ SHELL)
          for (i++; i <= n; i++) {                                            # its options, and their values
            if (sh && w[i] ~ /^-[a-z]*n/) return                              # bash -n only checks the syntax
            if (name == "command" && w[i] ~ /^-[vV]/) return                  # command -v only looks it up
            if (w[i] !~ /^[-+]./ && w[i] !~ /^[0-9.]+[smhd]?$/) break
            if ((sh ? w[i] ~ /^[-+][oO]$/ : w[i] ~ /^-[nIPLskuCagd]$/) && w[i + 1] !~ /\.sh$/) i++
          }
        } else break
      }
      if (i > n || name !~ /\.sh$/) return
      out = name; for (i++; i <= n; i++) out = out " " w[i]
      print out
    }

    BEGIN {
      SHELL = "^(ba|da|z|k)?sh$"
      WRAPPER = "^([.]|source|exec|command|builtin|eval|env|nohup|sudo|nice|timeout|stdbuf|setsid|caffeinate|xargs|parallel)$"
      CODE_STRING = "(^|[ /])((ba|da|z|k)?sh( .*)? -[a-z]*c|eval) $"          # the quoted string after it is code
      d = 0; b = 0; is_code[0] = 1; stop[0] = ""; buf[0] = ""
    }
    heredoc != "" {
      end = $0; sub(/^\t+/, "", end)
      if (end == heredoc) { heredoc = ""; next }
      if (!heredoc_code) next
    }
    {
      line = $0 "\n"; len = length(line)
      for (i = 1; i <= len; i++) {
        rest = substr(line, i, 64)                                           # enough to tell what comes next
        if (match(rest, /^[A-Za-z0-9_.,:@%+\/-]+/)) { put(substr(rest, 1, RLENGTH)); i += RLENGTH - 1; continue }
        c = substr(rest, 1, 1); two = substr(rest, 1, 2)
        if (c == stop[d]) { pop(); continue }
        literal = (!is_code[d] && stop[d] == "\047")                         # single quotes: every character is itself
        if (c == "\\" && !literal) {                                # an escaped character; at the end of a line, none
          i++; c = substr(line, i, 1)
          if (c != "\n") put(c ~ /[ \t"\047]/ ? "_" : c)
        }
        else if (c == "`" && !literal) push(1, "`")
        else if (!is_code[d]) {
          if (two == "$(" && !literal) { push(1, ")"); i++ }
          else put(c ~ /[ \t\n]/ ? "_" : c)
        }
        else if (c == "\"" || c == "\047") push(buf[b] ~ CODE_STRING, c)
        else if (c == "(") push(1, ")")
        else if (c == "#" && buf[b] ~ /(^| )$/) { flush(); break }
        else if (substr(rest, 1, 3) == "<<<") { put(" <<<"); i += 2 }
        else if (two == "<<" && match(rest = substr(line, i), /^<<-?[ \t]*[\\"\047]?[A-Za-z_][A-Za-z0-9_.-]*["\047]?/)) {
          next_heredoc = substr(rest, 1, RLENGTH); gsub(/^<<-?[ \t]*|[\\"\047]/, "", next_heredoc)
          heredoc_code = (buf[b] ~ /(^|[ \/])(ba|da|z|k)?sh( |$)/)             # bash <<EOF: the text is code
          i += RLENGTH - 1
        }
        else if (c == "<" || c == ">") put(buf[b] ~ /(^|[ <>])[0-9&]*$/ ? c : " " c)
        else if (c == "&" && (buf[b] ~ /[<>]$/ || two == "&>")) put(two == "&>" ? " &" : "&")
        else if (c == "|" && buf[b] ~ />$/) put("|")
        else if (c ~ /[;&|)\n]/ || (c == "{" && rest ~ /^[{][ \t\n]/)) flush()
        else put(c == "\t" ? " " : c)
      }
      if (next_heredoc != "") { heredoc = next_heredoc; next_heredoc = "" }
    }
    END { while (b >= 0) { flush(); b-- } }' <<<"$1"
}

# PATHS_<kind>: one regex per kind matching any of its entries, from the start
# of the entry to the end of a path segment. The caller adds the start boundary.
re_escape() {   # re_escape <text>: escape ERE metacharacters into $REPLY (no subshell, it's per call)
  local s="$1" c i; REPLY=""
  for ((i = 0; i < ${#s}; i++)); do
    c="${s:i:1}"
    case "$c" in [].\\[*^\$+?\(\)\{\}\|/]) REPLY+="\\$c" ;; *) REPLY+="$c" ;; esac
  done
}
PATHS_secret=''; PATHS_record=''; PATHS_config=''; PATHS_state=''; PATHS_review=''
ANY_SEG='[^/[:space:]]+'   # what a "*" entry segment matches
while read -r kind entry; do
  [ -n "$kind" ] || continue
  re_escape "${entry%/}"; alt="${REPLY//\\\*/$ANY_SEG}"
  case "$kind" in
    secret) PATHS_secret+="${PATHS_secret:+|}$alt" ;;
    record) PATHS_record+="${PATHS_record:+|}$alt" ;;
    config) PATHS_config+="${PATHS_config:+|}$alt" ;;
    state)  PATHS_state+="${PATHS_state:+|}$alt" ;;
    review) PATHS_review+="${PATHS_review:+|}$alt" ;;
  esac
done <<<"$PROTECTED"
SEG_END='([^A-Za-z0-9._-]|$)'
for kind in secret record config state review; do
  v="PATHS_$kind"; printf -v "$v" '(%s)%s' "${!v}" "$SEG_END"
done
SHELL_START='(^|[/[:space:]"'"'"'=<>(`])'   # where a path can start inside a command
PATH_START='(^|/)'                         # where a segment starts inside a path

# squash_path <text>: the paths in a path or command in one shape, into $REPLY,
# so .work//T-1/./status.md or .work/T-1/../T-1/status.md match their entry:
# "//" becomes "/", "/./" becomes "/", and "<dir>/../" is folded away. One pass
# over the parts between slashes, so a long line of them stays quick.
squash_path() {
  REPLY="$1"
  [[ $1 == *//* || $1 == */./* || $1 == */../* ]] || return 0
  REPLY="$(LC_ALL=C awk '{
    # item[1..top] is the text kept so far, gap[k] what goes before item[k], and
    # sep what goes before the next one: "/", or "" at the start of a path.
    n = split($0, part, "/"); top = 0; sep = ""
    for (i = 1; i <= n; i++) {
      p = part[i]; inner = (i > 1 && i < n)               # inner: a slash on both sides
      if (inner && (p == "" || p == ".")) continue
      if (inner && p == ".." && sep == "/") {
        match(item[top], /[^ \t\r\v\f"\047=<>(`]*$/)       # the folder: back to where a path can start
        if (substr(item[top], RSTART) ~ /[^.]/) {           # ".." itself is never folded away
          if (RSTART > 1) { item[top] = substr(item[top], 1, RSTART - 1); sep = "" }
          else sep = gap[top--]
          continue
        }
      }
      item[++top] = p; gap[top] = sep; sep = "/"
    }
    for (i = 1; i <= top; i++) printf "%s%s", gap[i], item[i]
    print ""
  }' <<<"$1")"
}

# split_segments <command>: the command's segments, one per line, into $REPLY.
# It splits at ; | & (so && and || too). Redirects to a descriptor (2>&1, >&2,
# 2>&-) are taken out first, so their "&" doesn't split; taking one out can
# leave another (>>&1&2), which goes too. In awk, because bash 3.2's
# ${s//[;|&]/x} takes minutes on a command of 64 KB, and a hook that times out
# lets the call through. Not in sed: BSD/macOS sed may write a literal "n" for
# "\n" in a replacement, which would leave the command whole.
split_segments() {
  REPLY="$1"
  [[ $1 == *[\;\|\&]* ]] || return 0
  REPLY="$(LC_ALL=C awk '{
    rest = $0; kept = ""
    while (match(rest, /[0-9]*>&[0-9-]+/)) {
      kept = kept substr(rest, 1, RSTART - 1); rest = substr(rest, RSTART + RLENGTH)
      if (kept !~ />$/) { gsub(/[;|&]/, "\n", kept); printf "%s", kept; kept = "" }
      else if (substr(rest, 1, 1) == "&") {                 # the two sides make a new ">&": read it again
        for (k = length(kept); k > 1 && substr(kept, k - 1, 1) ~ /[0-9]/; k--) ;
        rest = substr(kept, k) rest; kept = substr(kept, 1, k - 1)
      }
    }
    rest = kept rest; gsub(/[;|&]/, "\n", rest); print rest
  }' <<<"$1")"
}

input="$(cat)"

decide() {   # decide <allow|deny|ask> [reason]
  if [ "$1" != "allow" ]; then
    mkdir -p .work 2>/dev/null && printf '%s\t%s\t%s\t%s\n' "$(date -u +%FT%TZ)" "$1" "$tool" "${2:-}" >> .work/hooks.log 2>/dev/null
    jq -n --arg d "$1" --arg r "${2:-}" '{permissionDecision: $d, permissionDecisionReason: $r}'
  else
    echo '{}'
  fi
  exit 0
}

[ "${PIPELINE_GUARD:-on}" = "off" ] && { echo '{}'; exit 0; }
command -v jq >/dev/null 2>&1 || { echo '{"permissionDecision":"deny","permissionDecisionReason":"Pipeline guard needs jq installed."}'; exit 0; }

cwd="$(jq -r '.cwd // empty' <<<"$input" 2>/dev/null)"
[ -n "$cwd" ] && cd "$cwd" 2>/dev/null

tool="$(jq -r '.toolName // .tool_name // ""' <<<"$input")"
# Set only for a call made inside a subagent; a top-level call names no agent.
subagent="$(jq -r '.agentId // empty' <<<"$input")"
args="$(jq -c '(.toolArgs // .tool_input // {}) | if type == "string" then (fromjson? // {command: .}) else . end' <<<"$input")"

# Tool families, covering Copilot harness names and older/alternate names.
is_shell=false; is_edit=false; is_read=false; is_search=false
case "$tool" in
  bash|powershell|shell|Bash|runInTerminal|run_in_terminal|execute*|terminal*) is_shell=true ;;
  edit|create|Edit|Write|MultiEdit|NotebookEdit|editFiles|createFile|create_file|insert_edit_into_file|replace_string_in_file|multi_replace_string_in_file|apply_patch|str_replace*) is_edit=true ;;
  view|Read|readFile|read_file|NotebookRead) is_read=true ;;
  rg|grep|Grep|grep_search) is_search=true ;;
esac

# From here on, [[ =~ ]] ignores case: on macOS and Windows, Scripts/Agent/x.sh
# is the same file as scripts/agent/x.sh. (grep-based command rules don't change.)
shopt -s nocasematch

# ---------- shell commands ----------
if $is_shell; then
  cmd="$(jq -r '.command // .cmd // .script // ([.. | strings] | join(" "))' <<<"$args")"
  has() { grep -qE -- "$1" <<<"$cmd"; }
  unquoted() { tr -d "\"'\\\\" <<<"$cmd"; }   # the command without quotes and backslashes (tr: see split_segments)
  squash_path "$cmd"; path_cmd="$REPLY"   # the command, for matching protected paths

  has 'approve-evidence\.sh' &&
    decide deny "Evidence approval is the user's job. In an auto run they reply approve at the pre-ship stop; otherwise ask them to review evidence.md and run approve-evidence.sh themselves."
  has 'waive-failure\.sh' &&
    decide deny "Waiving a failing test is the user's call. Tell them which failure blocks and why you think it isn't this branch's doing, and ask them to run the waive-failure.sh command run-checks.sh printed themselves."
  has 'waive-leak\.sh' &&
    decide deny "Letting a workflow word or an environment detail through the leak gate is the user's call. Reword it first. If it's meant to be there, tell them where it is and why, and ask them to run the waive-leak.sh command the refusal printed themselves."
  [[ $path_cmd =~ $SHELL_START$PATHS_record ]] && decide deny "$REASON_record"

  # Only the top level (the orchestrator) runs the auto run's router. A call
  # from a subagent carries agentId; a stage agent running next-stage.sh could
  # approve a stop itself or upset the stall detection. Any spelling counts: the
  # name is matched with quotes and backslashes taken out, a glob (next-st*.sh)
  # or a variable holding it (x=next-stage) too. A subagent's command that names
  # it is denied unless every part of it only reads (cat, grep, git diff ...)
  # and nothing is substituted into it.
  if [ -n "$subagent" ]; then
    bare="$(unquoted)"
    router_name='(^|[/[:space:]=<>(`])next-(stage|s[a-z]*[*?[])'
    if [[ $bare =~ $router_name ]]; then
      reader='^[[:space:]]*(cat|head|tail|less|more|grep|egrep|fgrep|wc|ls|stat|file|nl|diff|git[[:space:]]+(diff|log|show|blame|grep|status))([[:space:]]|$)'
      substituted='\$\(|`|[<>]\('
      only_reads=true
      [[ $cmd =~ $substituted ]] && only_reads=false
      split_segments "$cmd"; cmd_segs="$REPLY"
      while IFS= read -r seg; do
        [[ ! $seg =~ [^[:space:]] || $seg =~ $reader ]] || only_reads=false
      done <<<"$cmd_segs"
      $only_reads ||
        decide deny "Only the orchestrator runs next-stage.sh. Finish your stage, end with your **Result:** line and return. (Reading it with cat, grep or git diff is fine.)"
    fi
  fi

  # `source` or `.` in command position (start, after ;&|({ or a backtick, or
  # just inside a quote as in bash -c '. x'), then a path into scripts/agent/.
  # Sourcing gives the shell functions like gate_record_run, approval_write and
  # state_set_review, which write records and task state without the scripts' checks.
  sourced="(^|[;&|({\`\"'])[[:space:]]*(source|\.)[[:space:]]+[\"']?([^[:space:];&|]*/)?scripts/agent/"
  [[ $cmd =~ $sourced ]] &&
    decide deny "Run the pipeline's scripts (scripts/agent/<name>.sh); don't source them. Their functions write the verified commit, evidence approvals and task state, which only the scripts and the user may change."

  # Shell writes to pipeline config and task state. A redirect is checked on
  # the whole command: splitting at ; | & first would cut the clobber `>|` and
  # the csh-style `>&word` in half. It may put a relative prefix (./, ../,
  # dir/) before the path. A writer command (cp, rm, sed -i ...) is checked per
  # segment, so `rm -rf x && scripts/agent/...` is fine.
  for kind in config state review; do
    v="PATHS_$kind"; r="REASON_$kind"
    redirect=">[|&]?[[:space:]]*[\"']?([^[:space:];&|]*/)?${!v}"
    [[ $path_cmd =~ $redirect ]] && decide deny "${!r}"
  done
  split_segments "$path_cmd"; path_segs="$REPLY"
  writer='(^|[[:space:]/(])(tee|cp|mv|rm|rmdir|ln|chmod|chown|truncate|install|dd|patch|unlink|shred|rsync|sed[[:space:]]+([^|;&]*[[:space:]])?(-[a-zA-Z]*i|--in-place)|perl[[:space:]]+-[a-zA-Z]*i|(python[0-9.]*|node|ruby|perl)[[:space:]]+-[a-zA-Z]*[ce]|git[[:space:]]+(checkout|restore|rm|mv|apply|stash))([[:space:]]|$)'
  writes="$(grep -aiE -- "$writer" <<<"$path_segs")"   # the segments that run one; a [[ =~ ]] on each segment is slow
  [ -z "$writes" ] || while IFS= read -r seg; do
    for kind in config state review; do
      v="PATHS_$kind"; r="REASON_$kind"
      [[ $seg =~ $SHELL_START${!v} ]] && decide deny "${!r}"
    done
  done <<<"$writes"

  # An MR review's worktree: no commit or push that names it, and nothing
  # changed from inside it (a relative path there names no protected segment).
  in_review=false
  [[ $cwd =~ $PATH_START$PATHS_review || $cwd =~ /pipeline-reviews$ ]] && in_review=true   # or the folder holding them
  vcs_write='git[[:space:]].*(commit|push|merge|rebase|cherry-pick|revert|am|tag|reset|switch)([[:space:]]|$)'
  if $in_review || [[ $path_cmd =~ $SHELL_START$PATHS_review ]]; then
    has "$vcs_write" && decide deny "$REASON_review"
  fi
  if $in_review; then
    [[ $path_cmd =~ \>[|\&]?[[:space:]]*[^[:space:]\&] && ! $path_cmd =~ \>[|]?[[:space:]]*/dev/(null|stdout|stderr) ]] && decide deny "$REASON_review"
    [ -n "$writes" ] && decide deny "$REASON_review"
  fi

  [[ $path_cmd =~ $SHELL_START$PATHS_secret ]] && decide deny "$REASON_secret"
  has '(\$\{?[A-Za-z_]*(TOKEN|SECRET|PASSWORD|API_KEY)|(^|[;&|[:space:]])(printenv|env|set|export -p)([[:space:]]*($|[;&|>]))|pk_[A-Za-z0-9]{6,}|glpat-)' &&
    decide deny "This command could read or print a secret (token, saved login session or credentials). Agents never need those values; the scripts use them directly."

  has 'git[[:space:]]+push.*(--force|[[:space:]]-f([[:space:]]|$)|--force-with-lease|--delete|[[:space:]]:[^[:space:]])' &&
    decide deny "Force pushes and remote deletes are not allowed."
  has 'git[[:space:]]+(reset[[:space:]]+--hard|clean[[:space:]]+-[a-zA-Z]*f|branch[[:space:]]+-D|checkout[[:space:]]+--[[:space:]]+\.|restore[[:space:]]+\.)' &&
    decide deny "Destructive git commands that throw away work are not allowed. Ask the user."
  has 'git[[:space:]].*--no-verify' &&
    decide deny "Skipping git hooks (--no-verify) is not allowed. Fix what the hook reports instead."

  has '(^|[;&|(][[:space:]]*)git[[:space:]]+push' &&
    decide deny "Don't push directly. Use scripts/agent/create-mr.sh (shipper) or scripts/agent/push-branch.sh <task-id> (after the user approved the triage)."
  has 'glab[[:space:]]+(mr[[:space:]]+(create|update|merge|close|approve|revoke|note|delete)|api.*-X[[:space:]]*(POST|PUT|PATCH|DELETE)|api.*--method[[:space:]]*(POST|PUT|PATCH|DELETE))' &&
    decide deny "Don't write to GitLab directly. Use scripts/agent/create-mr.sh, scripts/agent/reply-thread.sh or, in an MR review, scripts/agent/post-review-thread.sh."
  has 'curl.*api\.clickup\.com' &&
    decide deny "Don't call the ClickUp API directly. Use scripts/agent/clickup.sh."

  has '(^|[;&|(][[:space:]]*)((npm|pnpm|yarn|bun)[[:space:]]+(run[[:space:]]+)?test|npx[[:space:]]+(jest|vitest|mocha|playwright[[:space:]]+test|cypress[[:space:]]+run)|pytest|go[[:space:]]+test|cargo[[:space:]]+test|dotnet[[:space:]]+test|(npm|pnpm|yarn)[[:space:]]+(run[[:space:]]+)?(lint|typecheck|type-check)|npx[[:space:]]+(eslint|tsc))' &&
    decide deny "Run tests, lint and typechecks only through scripts/agent/run-checks.sh <task-id> <checks> (or capture-evidence.sh for evidence). It keeps the output short."

  # The scripts that publish or delete: the SCRIPTS table, matched on what the
  # command runs and, as each row's "named" says, on the command as written.
  bare="$(unquoted)"; runs=""; as_written=""
  while read -r script named args decision reason; do
    [ -n "$script" ] && [[ $bare == *"$script"* ]] || continue
    [ -n "$as_written" ] || { runs="$(script_runs "$cmd")"; as_written="$(tr -s '[:blank:]' ' ' <<<"$cmd")"; }
    except=false; case "$args" in !*) except=true; args="${args#!}" ;; esac
    if [ "$args" = - ]; then args=""; else args=" ${args//,/ }"; fi
    name="${script//./\\.}"
    calls="$(grep -E "^$name( |$)" <<<"$runs")"
    prefix=""; [ "$named" = path ] && prefix='scripts/agent/'
    matched=false
    if $except; then
      [ -n "$calls" ] && grep -qvE -- "^$name$args( |$)" <<<"$calls" && matched=true
      [ -z "$calls" ] && grep -qE -- "$prefix$name" <<<"$as_written" && ! grep -qE -- "$prefix$name$args$SEG_END" <<<"$as_written" && matched=true
    else
      grep -qE -- "^$name$args( |$)" <<<"$calls" && matched=true
      grep -qE -- "$prefix$name$args${args:+$SEG_END}" <<<"$as_written" && matched=true
    fi
    r="ASK_$reason"
    $matched && decide "$decision" "${!r}"
  done <<<"$SCRIPTS"
  decide allow
fi

# ---------- file edits and reads ----------
if $is_edit || $is_read; then
  paths=""
  # apply_patch names its files inside the patch, on "*** Update File: <path>"
  # lines. Copilot sends the patch as plain text, not as a field. A line of the
  # patched text starts with "+", "-" or a space, so a header quoted in a "+"
  # or "-" line isn't one; an indented header counts, to be safe.
  [ "$tool" = apply_patch ] && paths="$(jq -r '.. | strings' <<<"$args" 2>/dev/null |
    LC_ALL=C sed -nE 's/^[[:space:]]*\*\*\*[[:space:]]*(Add File|Update File|Delete File|Move to):[[:space:]]*//p' | tr -d '\r')"
  [ -z "$paths" ] && paths="$(jq -r '[.path, .file_path, .filePath, .filename, .uri, (.files // [] | .[]?), (.filePaths // [] | .[]?)] | map(select(type == "string")) | .[]' <<<"$args" 2>/dev/null)"
  [ -z "$paths" ] && paths="$(jq -r '[.. | strings | select(test("^[./~A-Za-z0-9_-]+/|\\.[A-Za-z0-9]{1,6}$"))] | .[]' <<<"$args" 2>/dev/null)"
  while IFS= read -r p; do
    [ -z "$p" ] && continue
    p="${p//\\//}"   # Windows paths (C:\repo\scripts\agent\x) match like any other
    squash_path "$p"; p="$REPLY"
    [[ $p =~ $PATH_START$PATHS_secret ]] && decide deny "$REASON_secret"
    if $is_edit; then
      [[ $p =~ $PATH_START$PATHS_record ]] && decide deny "$REASON_record"
      [[ $p =~ $PATH_START$PATHS_config ]] && decide deny "$REASON_config"
      [[ $p =~ $PATH_START$PATHS_state ]] && decide deny "$REASON_state"
      [[ $p =~ $PATH_START$PATHS_review ]] && decide deny "$REASON_review"
    fi
  done <<<"$paths"
fi

# ---------- text searches ----------
# Only where it looks counts, not what it looks for: searching src/ for
# ".npmrc" is fine. A glob starting with "!" leaves files out.
if $is_search; then
  paths="$(jq -r '[.path, .paths, .file_path, .filePath, .glob, .include, .includePattern] | flatten | map(select(type == "string" and (startswith("!") | not))) | .[]' <<<"$args" 2>/dev/null)"
  squash_path "${paths//\\//}"
  [[ $REPLY =~ $SHELL_START$PATHS_secret ]] && decide deny "$REASON_secret"
fi

decide allow
