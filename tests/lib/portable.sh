# Where GNU/Linux and macOS differ, for the tests. Source it; don't run it.
# The sourcing test sets T, its scratch folder.

# sedi <script> <file>: edit <file> in place. GNU and BSD sed don't agree on -i.
sedi() {
  sed "$1" "$2" > "$T/sedi.tmp" && cat "$T/sedi.tmp" > "$2"   # cat keeps the file's mode
}

# tty_run <command> [<typed line>]: run the shell command in a terminal (script
# gives it one), typing <typed line>. Its status is the command's.
tty_run() {
  if script --version >/dev/null 2>&1; then   # util-linux
    if [ $# -gt 1 ]; then printf '%s\n' "$2" | script -qec "$1" /dev/null
    else script -qec "$1" /dev/null; fi
    return
  fi
  # BSD script passes end-of-input on as soon as it sees it: before the command
  # has read the typed line, or as a "^D" echoed ahead of the output. So its
  # input stays open until the command is done (or for 60s, if it never starts).
  local finished="$T/tty-finished"
  rm -f "$finished"
  {
    [ $# -lt 2 ] || printf '%s\n' "$2"
    local n=0
    while [ ! -e "$finished" ] && [ $n -lt 600 ]; do sleep 0.1; n=$((n + 1)); done
  } | script -q /dev/null bash -c "$1"'
rc=$?; : > "$0"; exit $rc' "$finished"
}
