#!/usr/bin/env bash
# Failing tests that already fail on the base branch (#162, ADR 0008).
# Source it; don't run it. Needs nothing else sourced.
#
#   baseline_parse <log> [root]   the failing tests in a test run's output, one
#                                 "<file><TAB><name>" line each, sorted, no
#                                 repeats. Reads Jest, Vitest, PHPUnit and Pest
#                                 (also php artisan test) output. <file> is made
#                                 relative to <root> when it starts with it, and
#                                 is empty when the output doesn't say which file
#                                 the test is in. Prints nothing when no test
#                                 name can be read.
#   baseline_compare <branch> <base> <changed>
#                                 sorts each failure in <branch> (a
#                                 baseline_parse list) into one of:
#                                   pre-existing  also in <base>, file unchanged
#                                   new           not in <base>
#                                   touched       its file is in <changed> (the
#                                                 files the branch changed), so it
#                                                 counts as the branch's own even
#                                                 when it also fails on base
#                                   unknown       no file was read, so it can't
#                                                 be checked against <changed>
#                                 as "<kind><TAB><file><TAB><name>" lines.

# Jest: "FAIL <file>" heads each file's failures, "  ● Suite › name" each test.
_baseline_jest() {
  awk '
    /^(FAIL|PASS) / {
      file = ""
      if ($1 == "FAIL") for (i = 2; i <= NF; i++) if ($i ~ /\.[cm]?[jt]sx?$/) { file = $i; break }
      next
    }
    /^Test Suites:/ { file = "" }
    file != "" && /^  ● / {
      name = $0; sub(/^  ● /, "", name)
      if (name == "Test suite failed to run") name = "(test file failed to run)"
      print file "\t" name
    }' "$1"
}

# Vitest: " FAIL  <file> > Suite > name", or " FAIL  <file> [ <file> ]" for a
# file that failed to load. A project label "|name| " may come first.
_baseline_vitest() {
  awk '
    /^ FAIL  / {
      line = $0; sub(/^ FAIL  /, "", line); sub(/^\|[^|]*\| /, "", line)
      i = index(line, " > ")
      if (i > 0) { print substr(line, 1, i - 1) "\t" substr(line, i + 3) }
      else { sub(/ \[.*\]$/, "", line); print line "\t(test file failed to run)" }
    }' "$1"
}

# PHPUnit: "N) Class::method" under "There was/were N failure(s)/error(s):",
# its file the first "<path>/Class.php:<line>" line below it (a trace may
# list other files first). Risky, skipped and other sections are skipped.
_baseline_phpunit() {
  awk '
    function flush() { if (name != "") print file "\t" name; name = "" }
    /^There (was|were) [0-9]+ (failure|error)s?:$/ { flush(); on = 1; next }
    /^There (was|were) / || /^(FAILURES!|ERRORS!|OK)/ { flush(); on = 0; next }
    on && /^[0-9]+\) / {
      flush(); name = $0; sub(/^[0-9]+\) /, "", name)
      base = name; sub(/::.*/, "", base); sub(/ with data set .*/, "", base); sub(/.*\\/, "", base)
      file = ""; next
    }
    on && name != "" && file == "" && base != "" {
      line = $0; sub(/[ \t]+$/, "", line)
      if (line ~ ("(^|/)" base "\\.php:[0-9]+$")) { file = line; sub(/:[0-9]+$/, "", file) }
    }
    END { flush() }' "$1"
}

# Pest / Collision: "  FAILED  Class > description", maybe an exception class
# on the right, its file the first "<path>/Class.php:<line>" below it.
_baseline_pest() {
  awk '
    function flush() { if (name != "") print file "\t" name; name = "" }
    /^ +FAILED  / {
      flush(); name = $0; sub(/^ +FAILED  /, "", name); sub(/  +.*$/, "", name); sub(/ +$/, "", name)
      base = name; sub(/ > .*/, "", base); sub(/.*\\/, "", base)
      file = ""; next
    }
    /^  Tests: / { flush(); next }
    name != "" && file == "" && base != "" {
      n = split($0, w, /[ \t]+/)
      for (i = 1; i <= n; i++) if (w[i] ~ ("(^|/)" base "\\.php:[0-9]+$")) { file = w[i]; sub(/:[0-9]+$/, "", file); break }
    }
    END { flush() }' "$1"
}

baseline_parse() {
  local log="$1" root="${2:-}"
  [ -f "$log" ] || return 0
  { _baseline_jest "$log"; _baseline_vitest "$log"; _baseline_phpunit "$log"; _baseline_pest "$log"; } |
    awk -F'\t' -v root="$root" 'BEGIN { OFS = "\t" }
      { f = $1
        if (root != "" && index(f, root "/") == 1) f = substr(f, length(root) + 2)
        sub(/^\.\//, "", f)
        $1 = f; print }' |
    LC_ALL=C sort -u
}

baseline_compare() {
  awk -F'\t' '
    FILENAME == ARGV[1] { base[$0] = 1; next }
    FILENAME == ARGV[2] { if ($0 != "") changed[$0] = 1; next }
    function touched(f,   c, lf, lc) {
      for (c in changed) {
        if (c == f) return 1
        lf = length(f); lc = length(c)
        if (lf > lc && substr(f, lf - lc) == "/" c) return 1
        if (lc > lf && substr(c, lc - lf) == "/" f) return 1
      }
      return 0
    }
    $0 == "" { next }
    $1 == ""     { print "unknown\t" $0; next }
    touched($1)  { print "touched\t" $0; next }
    ($0 in base) { print "pre-existing\t" $0; next }
                 { print "new\t" $0 }' "$2" "$3" "$1"
}
