#!/bin/sh
# agent-os frontmatter linter.
#
#   sh check-prompts.sh                 lint every doc. Missing keys FAIL; bad values WARN.
#   sh check-prompts.sh --strict        bad values FAIL too.
#   sh check-prompts.sh FILE...         lint only these docs, with bad values FAILING.
#   sh check-prompts.sh --report        everything, never exit non-zero; also lists
#                                       completed tasks still sitting in tasks/, and
#                                       closed tasks whose ## Lessons went nowhere.
#
# Duplicate ids: every run also compares ids across the whole tree (tasks incl.
# completed/ and superseded/, errors separately). In the file-list form a listed doc
# whose id another file already holds FAILS; in the full scan duplicates only WARN, so
# an old collision does not block commits that never touch it. Parallel sessions in
# one working tree pick the same number -- next-id.sh cannot be atomic, this is what
# catches it (field survey 2026-12, R11). Translation pairs are allowed: names that
# differ only by a _ko/_ja/_en (or .ko ...) suffix before .md.
#
# The file-list form is what the pre-commit hook uses: a document you are touching is
# held to the enum, while legacy documents you did not touch only warn. Enum drift is
# real -- 18 distinct task `status` values across the installs -- but failing all of
# them at once would block every commit until a bulk migration happened, and that
# migration is deliberately not part of this check.
#
# Performance: one awk process per kind. See task 12 -- the per-file shell version
# spent ~13 processes per document and took 32s for 13 documents on Windows.

# See reindex.sh: awk is byte-oriented on macOS and character-oriented under GNU awk
# in a UTF-8 locale, and glob order follows LC_COLLATE. Pinned so the same repo lints
# to the same report on every machine. Task 17.
export LC_ALL=C

AOS=".agent-os"
root=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
cd "$root" || exit 2

STRICT=0
REPORT=0
FILES=""
while [ $# -gt 0 ]; do
  case "$1" in
    --strict) STRICT=1; shift ;;
    --report) REPORT=1; shift ;;     # list everything, never exit non-zero
    # An unknown --option used to fall through to the file list, where a path that
    # does not exist is skipped -- so `check-prompts.sh --all` linted nothing and
    # printed "OK". A linter that reports success for work it never did is worse
    # than one that crashes. Reject the flag instead. See E0003.
    --*) echo "check-prompts.sh: unknown option $1 (there is no --all; run with no arguments to lint everything)" >&2; exit 2 ;;
    *) FILES="$FILES $1"; STRICT=1; shift ;;
  esac
done

AWK_LINT='
function q(s) { return sprintf("%c%s%c", 39, s, 39) }
function bad(path, msg) {
  if (strict) { printf "FAIL  %s : %s\n", path, msg; fail = 1 }
  else        { printf "WARN  %s : %s\n", path, msg; warned = 1 }
}
function hint(path, msg) {
  # Never fatal, not even under --strict. Thin tags cost recall, but blocking a
  # commit over them would push people to type three throwaway words to get past
  # the gate, and bad tags in the highest-weighted search field are worse than none.
  printf "WARN  %s : %s\n", path, msg
}
function gettags(   i, j, t, v) {
  # tags: plus the lines continuing it -- a block list (- a) or a [ ] wrapped or opened
  # on the next line -- as reindex.sh reads it. The first line alone warned "tags is
  # empty" on every such document (field survey 2026-12, R1).
  for (i = 1; i <= nfm; i++) if (fm[i] ~ /^tags:/) {
    v = fm[i]; sub(/^tags:[ \t]*/, "", v); sub(/[ \t]+$/, "", v)
    if (v ~ /^#/) v = ""
    if (v != "" && v !~ /^\[/ || v ~ /\]/) return v
    for (j = i + 1; j <= nfm && fm[j] !~ /^[A-Za-z_][A-Za-z0-9_-]*:/; j++) {
      t = fm[j]; gsub(/^[ \t]+|[ \t]+$/, "", t)
      if (t == "" || t ~ /^#/) continue
      if (t ~ /^-/) { sub(/^-[ \t]*/, "", t); sub(/[ \t]+#.*$/, "", t); v = v (v == "" ? "" : ",") t }
      else v = v " " t
    }
    return v
  }
  return ""
}
function checktags(path,   v, n, a, i, c) {
  v = gettags()
  sub(/^[ \t]*\[/, "", v); sub(/\][ \t]*(#.*)?$/, "", v)
  gsub(/"/, "", v)
  if (v ~ /^[ \t]*$/) {
    hint(path, "tags is empty -- it is the highest-weighted search field, so this document is only findable through its summary prose")
    return
  }
  n = split(v, a, ",")
  c = 0
  for (i = 1; i <= n; i++) { gsub(/^[ \t]+|[ \t]+$/, "", a[i]); if (a[i] != "") c++ }
  if (c < 3) hint(path, "tags has only " c " entry(s) -- aim for 3 to 8 words you would actually search for")
}
function get(name,   i, v) {
  for (i = 1; i <= nfm; i++) if (fm[i] ~ ("^" name ":")) {
    v = fm[i]
    sub("^" name ":[ \t]*", "", v)
    sub(/[ \t]+$/, "", v)
    return v
  }
  return ""
}
function unquote(v) {
  sub(/^"/, "", v); sub(/"$/, "", v)
  return v
}
function inlist(v, list) { return index(" " list " ", " " v " ") > 0 }
function checkenum(path, field, list,   v) {
  v = unquote(get(field))
  if (v == "") return                       # absence is the key check-s job, not this
  if (inlist(v, list)) return
  if (index(v, "#") > 0)      { bad(path, field " keeps the template comment: " q(v) " -- leave only the value"); return }
  if (index(v, "|") > 0)      { bad(path, field " kept the choice list itself: " q(v)); return }
  if (index(v, "_") > 0 && inlist(gensub_dash(v), list)) {
                                bad(path, field " is " q(v) " -- this schema uses hyphens: " q(gensub_dash(v))); return }
  bad(path, field " is " q(v) " -- allowed: " list)
}
function gensub_dash(v) { gsub(/_/, "-", v); return v }
function checkdate(path, field,   v) {
  v = unquote(get(field))
  if (v == "") return
  if (v ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/) return
  bad(path, field " is not a bare YYYY-MM-DD date: " q(v))
}
function checkcount(path, field,   i, j, v, c) {
  # A count, never a list. The list form of recurrence (earlier error ids) was retired
  # in task 47, and reindex.sh reads anything but a bare number as 1 -- a list copied
  # from an old template would lose its weight without a word.
  i = 1; while (i <= nfm && fm[i] !~ ("^" field ":")) i++
  if (i > nfm) return
  v = fm[i]; sub("^" field ":[ \t]*", "", v); sub(/^#.*/, "", v); sub(/[ \t]+#.*$/, "", v); sub(/[ \t]+$/, "", v)
  if (v == "") {   # a list or a value on a later line, past blank and comment lines
    j = i + 1; while (j <= nfm && fm[j] ~ /^[ \t]*(#.*)?$/) j++
    if (j <= nfm && fm[j] ~ /^([ \t]+[^ \t#]|-|\[)/) v = fm[j]
  }
  c = substr(v, 1, 1)
  if (length(v) > 1 && (c == "\"" || c == SQ) && substr(v, length(v), 1) == c) v = substr(v, 2, length(v) - 2)
  if (v == "" || v ~ /^[0-9]+$/) return
  bad(path, field " is not a count: " q(v) " -- write how many times this has bitten. Same root cause as an earlier error? Bump that doc instead of listing it")
}
function checkplaceholder(path,   v) {
  v = unquote(get("title"))
  if (v == "short-kebab-slug") bad(path, "title is still the template placeholder")
  v = unquote(get("summary"))
  if (v ~ /^one-line summary/) bad(path, "summary is still the template placeholder")
  v = unquote(get("id"))
  if (v == "E0000" || v == "00") bad(path, "id is still the template placeholder: " q(v))
}
$0 != "" {
  path = $0
  ln = 0; nfm = 0; first = ""
  while ((getline line < path) > 0) {
    gsub(/\r/, "", line)
    ln++
    if (ln == 1) { first = line; continue }
    if (line ~ /^---/) break
    fm[++nfm] = line
  }
  close(path)
  if (first != "---") {
    printf "FAIL  %s : no frontmatter (first line is not %s)\n", path, q("---")
    fail = 1
    next
  }
  # required keys -- unchanged, always fatal
  for (i = 1; i <= nk; i++) {
    found = 0
    for (j = 1; j <= nfm; j++) if (fm[j] ~ ("^" K[i] ":")) { found = 1; break }
    if (!found) { printf "FAIL  %s : missing %s\n", path, q(K[i]); fail = 1 }
  }
  # values
  checkenum(path, "type", typelist)
  checkenum(path, "status", statuslist)
  if (kind == "error") {
    checkenum(path, "severity", "low medium high critical")
    checkenum(path, "category", catlist)
    checkcount(path, "recurrence")
  }
  checkdate(path, "date"); checkdate(path, "created"); checkdate(path, "updated"); checkdate(path, "last_seen")
  checkplaceholder(path)
  checktags(path)
  if (report && kind == "task" && path !~ /\/completed\// && unquote(get("status")) == "completed")
    printf "WARN  %s : status is completed but the doc is still in tasks/ -- move it to tasks/completed/\n", path
}
BEGIN { nk = split(keys, K, " "); SQ = sprintf("%c", 39) }
END { exit fail }
'

# Enum contents come from a census of 700 documents, not from the template guess.
# category gained process / verification / design, which the field invented and uses
# often enough to be real (9 / 8 / 4 uses). The long tail of one-off categories is
# deliberately not adopted -- a category with a single use is a tag, not a category.
TYPES="task error reference"
TASK_STATUS="planned in-progress completed blocked superseded"
ERROR_STATUS="open resolved"
CATEGORIES="assumption tooling logic env regression security data process verification design"

lint() { # kind keys statuslist catlist  (paths on stdin)
  awk -v keys="$2" -v kind="$1" -v strict="$STRICT" -v report="$REPORT" \
      -v typelist="$TYPES" -v statuslist="$3" -v catlist="$CATEGORIES" "$AWK_LINT"
}

# stdin = every doc of one kind in the tree; targets = the listed docs ("" = full scan).
AWK_DUP='
function base(p) { sub(/.*\//, "", p); return p }
{
  f = $0
  if (f ~ /\*/) next
  b = base(f)
  if (b == "_TEMPLATE.md" || b ~ /^manual-/ || b == "README.md") next
  v = ""; ln = 0
  while ((getline line < f) > 0) {
    gsub(/\r/, "", line)
    if (++ln == 1 && line != "---") break
    if (ln > 1 && line ~ /^---/) break
    if (line ~ /^id:/) { v = line; sub(/^id:[ \t]*/, "", v); sub(/[ \t]*(#.*)?$/, "", v); gsub(/"/, "", v); break }
  }
  close(f)
  if (v ~ /^[0-9]+$/) k = v + 0
  else if (v ~ /^E[0-9]+$/) k = "E" (substr(v, 2) + 0)
  else next                                   # handoff, ERR-<date>-..., empty: not numbered
  st = b; sub(/([._](ko|ja|en))?\.md$/, "", st)
  c = ++cnt[k]; P[k, c] = f; B[k, c] = b; S[k, c] = st
}
END {
  nt = split(ENVIRON["AOS_TARGETS"], T, "\n")
  for (i = 1; i <= nt; i++) { sub(/^\.\//, "", T[i]); want[T[i]] = 1 }
  for (k in cnt) {
    if (cnt[k] < 2) continue
    for (i = 1; i <= cnt[k]; i++) for (j = 1; j <= cnt[k]; j++) if (i != j)
      # same stem + different name = translation pair; same name twice = a stale copy
      if (S[k, i] != S[k, j] || B[k, i] == B[k, j]) {
        if (nt == 0) { if (i < j) printf "WARN  %s : id %s is also used by %s\n", P[k, i], k, P[k, j] }
        else if (want[P[k, i]]) { printf "FAIL  %s : id %s is already used by %s -- take a free one: sh .agent-os/scripts/next-id.sh %s\n", P[k, i], k, P[k, j], kind; fail = 1 }
      }
  }
  exit fail
}
'
dupcheck() { # kind targets  (tree paths on stdin)
  # ENVIRON, not -v: macOS awk rejects a newline inside a -v value ("newline in string").
  AOS_TARGETS="$2" awk -v kind="$1" "$AWK_DUP"
}

tree_tasks()  { printf '%s\n' "$AOS"/prompts/tasks/*.md "$AOS"/prompts/tasks/completed/*.md "$AOS"/prompts/tasks/superseded/*.md; }
tree_errors() { printf '%s\n' "$AOS"/prompts/errors/*.md; }

fail=0
tfiles=""
efiles=""
# A gate that cannot tell "passed" from "linted nothing" is not a gate (E0003).
nchecked=0
if [ -n "$FILES" ]; then
  # explicit list: split by directory so each doc is checked against its own schema
  for f in $FILES; do
    [ -e "$f" ] || continue
    # Same set as the full scan below: direct children of tasks/, tasks/completed/ and
    # errors/ only. `case` lets * match /, so tasks/* used to catch attachments such as
    # tasks/assets/<dir>/notes.md that the full scan never reads, and the hook blocked
    # those commits (field survey 2026-12, R3). First match wins: completed/ before */*.
    case "$f" in
      "$AOS"/prompts/tasks/completed/*/*|"$AOS"/prompts/errors/*/*) continue ;;
      "$AOS"/prompts/tasks/completed/*) ;;
      "$AOS"/prompts/tasks/*/*) continue ;;
    esac
    case "$f" in
      # Skips come FIRST, before any kind branch. They sat BETWEEN them, so a path
      # matched errors/* and never reached the manual-* line under it: tasks skipped
      # their index document and errors linted theirs. Two installs reported the
      # asymmetry independently, which is what made it ordering rather than intent.
      # manual-*.md are hand-kept contents pages. Forcing a type: onto one to satisfy
      # the linter would file a table of contents as an error.
      */_TEMPLATE.md|*/manual-*.md|*/README.md) continue ;;
      "$AOS"/prompts/errors/*) efiles="$efiles$f
" ;;
      "$AOS"/prompts/tasks/*)  tfiles="$tfiles$f
" ;;
    esac
  done
  # One awk per kind, not per document (the per-document loop cost a process each).
  if [ -n "$tfiles" ]; then
    nchecked=$((nchecked + $(printf '%s' "$tfiles" | grep -c .)))
    printf '%s' "$tfiles" | lint task "type id title status created updated summary" "$TASK_STATUS" || fail=1
    tree_tasks | dupcheck task "$tfiles" || fail=1
  fi
  if [ -n "$efiles" ]; then
    nchecked=$((nchecked + $(printf '%s' "$efiles" | grep -c .)))
    printf '%s' "$efiles" | lint error "type id date severity category status summary" "$ERROR_STATUS" || fail=1
    tree_errors | dupcheck error "$efiles" || fail=1
  fi
else
  set --
  for f in "$AOS"/prompts/tasks/*.md "$AOS"/prompts/tasks/completed/*.md; do
    [ -e "$f" ] || continue
    case "$f" in */_TEMPLATE.md|*/manual-*.md|*/README.md) continue ;; esac
    set -- "$@" "$f"
  done
  nchecked=$((nchecked + $#))
  [ $# -eq 0 ] || printf '%s\n' "$@" | lint task "type id title status created updated summary" "$TASK_STATUS" || fail=1

  set --
  for f in "$AOS"/prompts/errors/*.md; do
    [ -e "$f" ] || continue
    case "$f" in */_TEMPLATE.md|*/manual-*.md|*/README.md) continue ;; esac
    set -- "$@" "$f"
  done
  nchecked=$((nchecked + $#))
  [ $# -eq 0 ] || printf '%s\n' "$@" | lint error "type id date severity category status summary" "$ERROR_STATUS" || fail=1

  # Full scan: duplicates are reported, never fatal (an old collision must not block).
  tree_tasks | dupcheck task "" || true
  tree_errors | dupcheck error "" || true
fi

# Lessons that stayed in a closed task (field survey 2026-12, R8 B): half the recent
# incidents were written into task bodies, outside the index, the recurrence count and
# promotion. The closing rule says promote them; this lists the completed tasks whose
# `## Lessons` has content while neither known-risks nor any error doc names the task.
# Only the fixed heading is read -- no guessing from body wording. Report mode only.
if [ "$REPORT" -eq 1 ] && [ -z "$FILES" ]; then
  printf '%s\n' "$AOS"/docs/07_known-risks.md "$AOS"/prompts/errors/*.md "#--tasks--" "$AOS"/prompts/tasks/completed/*.md | awk '
    $0 == "#--tasks--" { t = 1; next }
    !t { while ((getline l < $0) > 0) cited = cited "\n" tolower(l); close($0); next }
    {
      f = $0; b = f; sub(/.*\//, "", b)
      if (!match(b, /^[0-9]+/)) next
      id = substr(b, 1, RLENGTH) + 0
      in_l = 0; com = 0; has = 0
      while ((getline l < f) > 0) {
        gsub(/\r/, "", l)
        if (l ~ /^## /) { in_l = (l ~ /^## Lessons/); continue }
        if (!in_l) continue
        if (com) { if (l ~ /-->/) com = 0; continue }
        if (l ~ /^[ \t]*<!--/) { if (l !~ /-->/) com = 1; continue }
        gsub(/^[ \t*-]+|[ \t]+$/, "", l)
        if (l != "" && tolower(l) !~ /^(none|n\/a)\.?$/) has = 1
      }
      close(f)
      if (!has) next
      # "task 30", "Task 30", "tasks/30_", "task: 30", Korean or Japanese for task
      pat = "(task|tasks/|\355\203\234\354\212\244\355\201\254|\343\202\277\343\202\271\343\202\257)[ :#_\"-]*0*" id "([^0-9]|$)"
      if (cited !~ pat) printf "WARN  %s : ## Lessons is not promoted -- neither known-risks nor an error doc names task %s\n", f, id
    }'
fi

if [ "$REPORT" -eq 1 ]; then
  echo "(--report: findings above are informational; exiting 0)"
  exit 0
fi
[ "$fail" -eq 0 ] && echo "OK: prompts frontmatter valid ($nchecked docs)"
exit $fail
