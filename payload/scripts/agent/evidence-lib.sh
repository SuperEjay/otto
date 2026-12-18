#!/usr/bin/env bash
# Evidence helpers and the evidence approval record. Source after config.sh;
# don't run. The approval record (evidence/APPROVED) is written and checked only
# here: next-stage.sh approve (the user's reply at the pre-ship stop, ADR 0011)
# and approve-evidence.sh write it, upload-evidence.sh and the ship gate check it.
# Callers never open it: upload-evidence.sh keys its upload record on
# approval_id (#224).

sha256() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1
  else shasum -a 256 "$1" | cut -d' ' -f1; fi
}

# manifest_items <manifest>: print "<id>\t<file>\t<caption>" for each evidence
# item in the manifest, a plain list since #212:
#   - AC-1 · `export-button-on-invoice-list.png` · Export button on the invoice list
# A line from before #212, with a checkbox ("- [ ] AC-1 · ..." or "- [x] ..."),
# reads the same: the mark means nothing now. Other lines, such as "Not
# captured" notes ("- AC-4: covered by `tests/x.test.ts`"), aren't items.
manifest_items() {
  local t=$'\t'   # a literal tab: BSD sed (macOS) has no \t
  sed -nE "s/^-[[:space:]]+(\[[ xX]\][[:space:]]+)?([^[:space:]\`·]+)[[:space:]]+·[[:space:]]+\`([^\`]+)\`([[:space:]]+·[[:space:]]*(.*))?[[:space:]]*\$/\\2$t\\3$t\\5/p" "$1"
}

# approval_select <task> [ids]: the evidence files to approve, one per line:
# every item in the manifest except those whose id is in <ids> (separated by
# commas or spaces, any case). Fails, printing nothing and saying why on
# stderr, when there's no manifest, an id isn't in it, or an item to approve
# points to a missing file. Used by approve-evidence.sh and by next-stage.sh
# approve at the pre-ship stop (ADR 0011).
approval_select() {
  local ev man id file caption want all out="" unknown="" missing="" skip
  ev="$(task_dir "$1")/evidence"; man="$ev/evidence.md"
  [ -f "$man" ] || { echo "No evidence manifest at ${man#"$REPO_ROOT"/}." >&2; return 1; }
  read -r -a skip <<<"$(printf '%s' "${2:-}" | tr ',\t\n' '   ' | tr '[:lower:]' '[:upper:]')"
  all="$(manifest_items "$man" | cut -f1 | tr '[:lower:]' '[:upper:]')"
  for want in ${skip[@]+"${skip[@]}"}; do
    grep -qxF -- "$want" <<<"$all" || unknown="$unknown $want"
  done
  if [ -n "$unknown" ]; then
    echo "Not an evidence item in ${man#"$REPO_ROOT"/}:$unknown. Its items: $(tr '\n' ' ' <<<"$all")" >&2
    return 1
  fi
  while IFS=$'\t' read -r id file caption; do
    id="$(tr '[:lower:]' '[:upper:]' <<<"$id")"
    case " ${skip[*]-} " in *" $id "*) continue ;; esac
    if [ -f "$ev/$file" ]; then out="$out$file"$'\n'; else missing="$missing $file"; fi
  done < <(manifest_items "$man")
  if [ -n "$missing" ]; then
    echo "An evidence item points to a missing file:$missing. Retake it, or leave it out with --without." >&2
    return 1
  fi
  printf '%s' "$out"
}

# approval_write <task> [file...]
# Record the user's approval of the manifest and these evidence files at HEAD.
# Any earlier upload record is dropped, since the approved set is new.
approval_write() {
  local task="$1"; shift
  local ev f
  ev="$(task_dir "$task")/evidence"
  {
    echo "# approved $(date -u +%Y-%m-%dT%H:%M:%SZ) by $(git config user.name || echo unknown) at commit $(git rev-parse HEAD)"
    echo "$(sha256 "$ev/evidence.md")  evidence.md"
    for f in "$@"; do echo "$(sha256 "$ev/$f")  $f"; done
  } > "$ev/APPROVED"
  rm -f "$ev/UPLOADED"
}

# approval_verify <task> [<commit>]
# Succeeds when the approval exists, was given at <commit> (any rev; default
# HEAD), and no approved file changed since. next-stage.sh --peek passes the
# task branch's tip (#209, #224). Prints the approved evidence files (not the
# manifest), one per line, relative to the evidence folder. On failure, prints
# why to stderr and returns 1. Approvals that recorded a short sha (v1.1.0)
# still match.
approval_verify() {
  local ev approved at head hash name files="" commit="${2:-HEAD}"
  ev="$(task_dir "$1")/evidence"; approved="$ev/APPROVED"
  if [ ! -f "$approved" ]; then
    echo "Evidence is not approved yet. Review ${ev#"$REPO_ROOT"/}/evidence.md, then reply approve at the pre-ship stop, or run:" >&2
    echo "  scripts/agent/approve-evidence.sh $1 [--without AC-2,...]" >&2
    return 1
  fi
  at="$(sed -nE '1s/.* at commit ([0-9a-f]{7,40}).*/\1/p' "$approved")"
  head="$(git rev-parse --verify --quiet "$commit^{commit}")" ||
    { echo "Not a commit: $commit." >&2; return 1; }
  if [ -z "$at" ] || [ "${head#"$at"}" = "$head" ]; then
    echo "Evidence was approved at commit ${at:-(unknown)}, but HEAD is now ${head:0:7}." >&2
    echo "The screenshots may not show the code that ships. Re-capture with the evidence agent and approve again." >&2
    return 1
  fi
  while read -r hash name; do
    case "$hash" in "#"*|"") continue ;; esac
    [ -f "$ev/$name" ] || { echo "Approved file is gone: $name. Re-approve." >&2; return 1; }
    if [ "$(sha256 "$ev/$name")" != "$hash" ]; then
      echo "$name changed after approval. Review it again and approve again." >&2
      return 1
    fi
    [ "$name" = "evidence.md" ] || files="$files$name"$'\n'
  done < "$approved"
  printf '%s' "$files"
}

# approval_id <task>: the approval's id, the sha256 of evidence/APPROVED. A
# new approval gets a new id. Fails, printing nothing, when there's none.
approval_id() {
  local approved; approved="$(task_dir "$1")/evidence/APPROVED"
  [ -f "$approved" ] || return 1
  sha256 "$approved"
}

# approval_copied <task> <file>: succeeds when <file> is a byte copy of
# evidence/APPROVED, as UPLOADED was before #213 for an approved set already up.
approval_copied() {
  local approved; approved="$(task_dir "$1")/evidence/APPROVED"
  [ -f "$approved" ] && [ -f "$2" ] && cmp -s "$2" "$approved"
}

# approval_summary <task>: the approval's header, e.g. "approved <time> by <name> at commit <sha>".
approval_summary() { head -n1 "$(task_dir "$1")/evidence/APPROVED" | sed 's/^# //'; }
