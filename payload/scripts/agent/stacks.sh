#!/usr/bin/env bash
# The test tooling table: per stack, how to detect it and, per check, the
# command to use or the tool to recommend. Source this file; don't run it.
# Usage (from the project root):
#   stack_scan      the table's answer for this project, as data (below)
#   stack_tooling   one message per line, for people
#   stack_seed      the values install.sh seeds a new .agent.env with
#   stack_hints     data that changes outside the code, one line per hint row
# Or run it:  bash scripts/agent/stacks.sh hints [dir]   prints stack_hints for
# the project in dir (default: here), e.g. a review worktree. The planner and
# the reviewer run it; doctor.sh prints the same lines (#173).
#
# doctor.sh prints stack_tooling's lines in its "test tooling" section, and
# install.sh shows them through doctor.sh. A check that .agent.env sets to
# something other than .agent.env.example's value (an empty value included)
# shows that command and no recommendation. install.sh writes stack_seed's
# values into .agent.env only when it creates the file, and never E2E_CMD
# (ADR 0007, ADR 0005). Nothing here writes a file or installs anything.
#
# One row per line, fields split by "|":  stack | check | probe | tool | command | install
#   check    detect, or install, lint, types, unit, integration, e2e, start, url.
#            start and url are EVIDENCE_START_CMD and EVIDENCE_BASE_URL.
#            hint: paths that people or other systems change, so no test may
#            assert on them (tests own their data). A hint row holds whatever
#            the stack: tool is what was found, command the paths, install why.
#   probe    space-separated conditions, all of which must hold:
#              file:<path>           the path exists
#              dep:<npm package>     it's in package.json
#              script:<name>         package.json has that script
#              composer:<package>    composer.json requires it (require or require-dev)
#              contains:<file>:<text>  the file exists and contains the text (no
#                                    spaces). <file> can be a comma list: the first
#                                    one that exists is read, as PHPUnit picks
#                                    phpunit.xml over phpunit.xml.dist
#              always                always holds
#              -                     a recommendation row
#   tool     the name shown; on a detect row, the stack's name.
#   command  what goes in .agent.env. {pm} is the tool of the stack's install
#            row that holds (npm, pnpm, yarn or bun, from the lockfile). An empty
#            command on a row that holds means the check gets no line. On an e2e
#            row, "auto" means run-checks.sh finds it by itself (Playwright,
#            config.sh), and empty means the team sets E2E_CMD by hand.
#   install  how to install a recommended tool (recommendation rows only).
#
# The first stack whose detect row holds wins, so a more specific stack comes
# first (a Laravel project has a package.json too). Per check, rows are in order
# of preference: the first row whose probe holds is used, and the recommendation
# rows above it are printed as recommended. When no row holds, every
# recommendation row is printed, the first one as the pick; a check with no
# rows at all prints nothing.
#
# To add a stack: add its detect row above any stack it overlaps, then its rows
# for each check. No code changes. A row can't hold a single quote: it would
# end the table's string.
STACKS_TABLE='
laravel|detect|file:composer.json file:artisan|Laravel (composer.json, artisan)||
laravel|install|file:package-lock.json|Composer and npm|composer install && npm ci|
laravel|install|always|Composer|composer install|
laravel|lint|composer:laravel/pint|Pint|vendor/bin/pint --test|
laravel|lint|-|Pint|vendor/bin/pint --test|composer require laravel/pint --dev
laravel|types|composer:phpstan/phpstan|PHPStan|vendor/bin/phpstan analyse|
laravel|types|composer:larastan/larastan|Larastan|vendor/bin/phpstan analyse|
laravel|types|-|Larastan|vendor/bin/phpstan analyse|composer require larastan/larastan --dev, then add a phpstan.neon that includes vendor/larastan/larastan/extension.neon
laravel|unit|composer:pestphp/pest contains:phpunit.xml,phpunit.xml.dist:name="Unit"|Pest|vendor/bin/pest --testsuite=Unit|
laravel|unit|composer:pestphp/pest|Pest|vendor/bin/pest|
laravel|unit|-|Pest|vendor/bin/pest --testsuite=Unit|composer require pestphp/pest --dev --with-all-dependencies && vendor/bin/pest --init
laravel|unit|composer:phpunit/phpunit contains:phpunit.xml,phpunit.xml.dist:name="Unit"|PHPUnit|vendor/bin/phpunit --testsuite=Unit|
laravel|unit|composer:phpunit/phpunit|PHPUnit|vendor/bin/phpunit|
laravel|integration|composer:pestphp/pest contains:phpunit.xml,phpunit.xml.dist:name="Feature"|Pest|vendor/bin/pest --testsuite=Feature|
laravel|integration|composer:pestphp/pest|Pest||
laravel|integration|-|Pest|vendor/bin/pest --testsuite=Feature|composer require pestphp/pest --dev --with-all-dependencies && vendor/bin/pest --init
laravel|integration|composer:phpunit/phpunit contains:phpunit.xml,phpunit.xml.dist:name="Feature"|PHPUnit|vendor/bin/phpunit --testsuite=Feature|
laravel|integration|composer:phpunit/phpunit|PHPUnit||
laravel|e2e|dep:@playwright/test|Playwright|auto|
laravel|e2e|composer:pestphp/pest-plugin-browser|the Pest browser plugin||
laravel|e2e|-|the Pest browser plugin||composer require pestphp/pest-plugin-browser --dev && npm install playwright@latest && npx playwright install, then set E2E_CMD to the command that runs your browser tests (screenshots go to tests/Browser/Screenshots)
laravel|e2e|-|Playwright|auto|npm i -D @playwright/test && npx playwright install (run-checks.sh then finds it by itself)
laravel|start|script:build|artisan serve|npm run build && php artisan serve|
laravel|start|always|artisan serve|php artisan serve|
laravel|url|always|artisan serve|http://127.0.0.1:8000|
node|detect|file:package.json|Node (package.json)||
node|install|file:pnpm-lock.yaml|pnpm|pnpm install --frozen-lockfile|
node|install|file:yarn.lock|yarn|yarn install --frozen-lockfile|
node|install|file:bun.lockb|bun|bun install --frozen-lockfile|
node|install|file:bun.lock|bun|bun install --frozen-lockfile|
node|install|always|npm|npm ci|
node|lint|script:lint|lint script|{pm} run lint|
node|types|script:typecheck|typecheck script|{pm} run typecheck|
node|types|script:type-check|type-check script|{pm} run type-check|
node|types|file:tsconfig.json|TypeScript|npx tsc --noEmit|
node|unit|script:test:unit|test:unit script|{pm} run test:unit|
node|unit|script:test|test script|{pm} run test|
node|integration|script:test:integration|test:integration script|{pm} run test:integration|
node|e2e|dep:@playwright/test|Playwright|auto|
node|e2e|-|Playwright|auto|npm i -D @playwright/test && npx playwright install (run-checks.sh then finds it by itself)
node|start|script:dev|dev script|{pm} run dev|
node|start|script:start|start script|{pm} start|
node|url|dep:vite|Vite|http://localhost:5173|
node|url|always|default|http://localhost:3000|
any|hint|composer:statamic/cms|Statamic|content/ resources/blueprints/|editors change them through the control panel, and the Statamic Git automation commits them
'

# _stack_holds <probe>: every condition in the probe holds here.
_stack_holds() {
  local c conds f found
  read -r -a conds <<<"$1"   # split on spaces without globbing
  for c in ${conds[@]+"${conds[@]}"}; do   # bash 3.2-safe when empty, under set -u
    case "$c" in
      always) ;;
      file:*) [ -e "${c#file:}" ] || return 1 ;;
      dep:*) grep -qs "\"${c#dep:}\"" package.json || return 1 ;;
      script:*) jq -e --arg s "${c#script:}" '.scripts[$s] != null' package.json >/dev/null 2>&1 || return 1 ;;
      composer:*) jq -e --arg p "${c#composer:}" 'any((.require, ."require-dev") | objects; has($p))' \
                    composer.json >/dev/null 2>&1 || return 1 ;;
      contains:*)   # the first existing file of the comma list holds the text
        c="${c#contains:}"; found=false
        for f in $(printf '%s' "${c%%:*}" | tr ',' ' '); do
          [ -e "$f" ] || continue
          grep -qF -- "${c#*:}" "$f" && found=true; break
        done
        $found || return 1 ;;
      *) return 1 ;;
    esac
  done
}

# _stack_value <file> <key>: the key's value once the file is sourced.
_stack_value() {
  ( set +u; source "./$1" >/dev/null 2>&1; eval "printf '%s' \"\${$2-}\"" )
}

# _stack_set <key>: .agent.env sets the key to something other than
# .agent.env.example's value (empty included). Prints the value.
_stack_set() {
  local re="^[[:space:]]*(export[[:space:]]+)?$1=" v
  [ -f .agent.env ] && grep -qE "$re" .agent.env || return 1
  v="$(_stack_value .agent.env "$1")"
  if [ -f .agent.env.example ] && grep -qE "$re" .agent.env.example \
     && [ "$v" = "$(_stack_value .agent.env.example "$1")" ]; then
    return 1
  fi
  printf '%s' "$v"
}

# The checks, in the order they're printed and seeded.
_STACK_CHECKS="install lint types unit integration e2e start url"

# _stack_key <check>: the .agent.env key the check sets.
_stack_key() {
  case "$1" in
    install) echo INSTALL_CMD ;; lint) echo LINT_CMD ;; types) echo TYPECHECK_CMD ;;
    unit) echo UNIT_CMD ;; integration) echo INTEGRATION_CMD ;; e2e) echo E2E_CMD ;;
    start) echo EVIDENCE_START_CMD ;; url) echo EVIDENCE_BASE_URL ;;
  esac
}

# stack_scan: the table's answer for this project, one "|"-split line each.
# It doesn't look at .agent.env. Prints nothing for an unknown stack, else:
#   stack|<id>|<name>                           first
#   <check>|rec|<tool>|<command>|<install>      each recommendation row above the
#                                               row used (all of them when none holds)
#   <check>|used|<tool>|<command>|              the first row whose probe holds
# with {pm} already replaced.
stack_scan() {
  local stack="" s c p t cmd inst pm="" check
  while IFS='|' read -r s c p t cmd inst; do
    [ "$c" = detect ] && _stack_holds "$p" && { stack="$s"; echo "stack|$s|$t"; break; }
  done <<EOF
$STACKS_TABLE
EOF
  [ -n "$stack" ] || return 0
  # {pm}: the tool of the stack's install row that holds.
  while IFS='|' read -r s c p t cmd inst; do
    [ "$s" = "$stack" ] && [ "$c" = install ] && [ "$p" != - ] && _stack_holds "$p" && { pm="$t"; break; }
  done <<EOF
$STACKS_TABLE
EOF
  for check in $_STACK_CHECKS; do
    while IFS='|' read -r s c p t cmd inst; do
      [ "$s" = "$stack" ] && [ "$c" = "$check" ] || continue
      cmd="${cmd//\{pm\}/$pm}"
      if [ "$p" = - ]; then echo "$check|rec|$t|$cmd|$inst"
      elif _stack_holds "$p"; then echo "$check|used|$t|$cmd|"; break
      fi
    done <<EOF
$STACKS_TABLE
EOF
  done
}

stack_tooling() {
  local scan kind stack name check key set_v c t cmd inst used_t used_cmd recs
  scan="$(stack_scan)"
  IFS='|' read -r kind stack name <<EOF
$scan
EOF
  if [ "$kind" != stack ]; then
    echo "test tooling: unknown stack: set the commands in .agent.env by hand"
    return 0
  fi
  echo "test tooling: $name. Paste the lines you want into .agent.env (nothing is written or installed for you)"
  for check in $_STACK_CHECKS; do
    key="$(_stack_key "$check")"
    if set_v="$(_stack_set "$key")"; then
      echo "  $key is set in .agent.env: ${set_v:-(empty, so $check is skipped)}"
      continue
    fi
    used_t=""; used_cmd=""; recs=""
    while IFS='|' read -r c kind t cmd inst; do
      [ "$c" = "$check" ] || continue
      case "$kind" in
        rec) recs="$recs$t|$cmd|$inst
" ;;
        used) used_t="$t"; used_cmd="$cmd" ;;
      esac
    done <<EOF
$scan
EOF
    _stack_print "$check" "$key" "$used_t" "$used_cmd" "$recs"
  done
}

# stack_seed: what install.sh writes into a .agent.env it creates (ADR 0007).
# Prints "stack|<name>" (the stack's short name, or "unknown stack"), then one
# KEY|value|comment line per check but e2e, which is never written (ADR 0005):
#   the command of the row used           KEY|<command>|
#   else the first recommendation         KEY||not detected: recommended <tool> (<install>), then set this
#   else                                  KEY||not detected: set this by hand
# A row used with no command (e.g. PHPUnit without a Feature suite) counts as
# nothing to run: set by hand. A recommended tool's command is never written.
stack_seed() {
  local scan kind stack name check c t cmd inst used used_cmd rec
  scan="$(stack_scan)"
  IFS='|' read -r kind stack name <<EOF
$scan
EOF
  if [ "$kind" = stack ]; then echo "stack|${name%% (*}"; else echo "stack|unknown stack"; fi
  for check in $_STACK_CHECKS; do
    [ "$check" = e2e ] && continue
    used=false; used_cmd=""; rec=""
    while IFS='|' read -r c kind t cmd inst; do
      [ "$c" = "$check" ] || continue
      case "$kind" in
        rec) [ -n "$rec" ] || rec="$t ($inst)" ;;
        used) used=true; used_cmd="$cmd" ;;
      esac
    done <<EOF
$scan
EOF
    if [ -n "$used_cmd" ]; then echo "$(_stack_key "$check")|$used_cmd|"
    elif ! $used && [ -n "$rec" ]; then echo "$(_stack_key "$check")||not detected: recommended $rec, then set this"
    else echo "$(_stack_key "$check")||not detected: set this by hand"
    fi
  done
}

# stack_hints: one line per hint row whose probe holds, any stack.
stack_hints() {
  local s c p t cmd inst
  while IFS='|' read -r s c p t cmd inst; do
    [ "$c" = hint ] && _stack_holds "$p" || continue
    echo "tests own their data: $t found, so no test may read ${cmd// / or }: $inst. Create the data in the test"
  done <<EOF
$STACKS_TABLE
EOF
}

# _stack_print <check> <key> <used tool> <used command> <recommendation rows>
_stack_print() {
  local check="$1" key="$2" used_t="$3" used_cmd="$4" recs="$5" first=true t cmd inst
  if [ -n "$used_t" ]; then
    # A row that holds with no command: nothing to run or recommend for this check.
    [ "$check" != e2e ] && [ -z "$used_cmd" ] && return 0
    if [ "$check" != e2e ]; then echo "  $key=\"$used_cmd\""
    elif [ "$used_cmd" = auto ]; then echo "  e2e: $used_t, which run-checks.sh finds by itself (no E2E_CMD line needed)"
    else echo "  e2e: $used_t is installed: set E2E_CMD to the command that runs your browser tests"
    fi
  fi
  while IFS='|' read -r t cmd inst; do
    [ -n "$t" ] || continue
    if $first; then
      first=false
      if [ -n "$used_t" ]; then echo "    recommended: $t: $inst"
      elif [ "$check" != e2e ]; then echo "  $key=\"$cmd\"   (recommended: $t, not installed: $inst)"
      else echo "  e2e: none found. Recommended: $t: $inst"
      fi
    else
      echo "    or $t: $inst"
    fi
  done <<EOF
$recs
EOF
}

# Run, not sourced: bash stacks.sh hints [dir]
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  case "${1:-}" in
    hints)
      if [ -n "${2:-}" ]; then
        cd "$2" 2>/dev/null || { echo "stacks.sh: no such directory: $2" >&2; exit 2; }
      fi
      stack_hints ;;
    *) echo "usage: bash scripts/agent/stacks.sh hints [dir]" >&2; exit 2 ;;
  esac
fi
