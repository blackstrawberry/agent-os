#!/bin/sh
# agent-os indexer. Builds .agent-os/prompts/index.jsonl (one compact line per task, error,
# and decision record)
# so routing skills scan ONE small file instead of globbing every doc.
# Each line carries the eviction signals: refs (inbound references), updated date, pin, status.
#
# Fields, in line order:
#   k id status cat area tags date refs pin   -- routing and eviction
#   date   last_seen, else date, else updated, else created  -- the LAST touch, not the first
#   sev    normalized severity, "" on tasks   -- low | medium | high | critical
#   rec    occurrence count, always >= 1      -- from `recurrence` (count or list form)
#   recof  prior error ids, "" when unused    -- the list form of `recurrence`
#   files  related paths, comma joined        -- path matching
#   kw     `keywords`, second search key      -- separate from tags
#   rc     `root_cause`                       -- first-pass recurrence matching
#   summary path                              -- summary is NOT truncated; see below
#
# A value may span lines: a block list (- a), a wrapped or next-line [ ], a > or |
# block, an indented plain scalar. All are joined into one value (task 32).
#
# Summary is kept whole on purpose. Capping it at 160 characters was measured on a
# 261-document repo: it damages 55% of the documents to save 27KB while the added
# signal fields cost 34KB, so the index grows either way. Index size is a context
# cost only when the whole file is read; the ranking step reads it in a process and
# returns a handful of lines.
#
# Usage:
#   sh .agent-os/scripts/reindex.sh              # rebuild the index
#   sh .agent-os/scripts/reindex.sh --emit FILE KIND   # print one JSON line (internal helper)
#
# Performance note (task 12): the whole index is produced by ONE grep and ONE awk.
# The previous version forked about 60 processes per document, which cost ~13s per
# document on Windows (MSYS2) where process creation is expensive -- 43 minutes for
# a 260-document repo.
#
# The file list is passed to awk on STDIN, never through xargs. xargs splits into
# several processes once the argument list is long enough, and each process would
# keep its own reference-count table, silently undercounting refs on large repos
# (observed on a 260-document repo: refs total 539 against a true 827). Entry count
# stays correct in that failure mode, so it does not show up in a line-count check.

# Locale is pinned in every agent-os script. Two things vary without it and both are
# silent. awk counts length()/substr() in BYTES on macOS and in CHARACTERS under GNU
# awk in a UTF-8 locale. And shell glob expansion sorts by LC_COLLATE, so the same
# repo indexed on two machines yields the same entries in a different ORDER -- where
# index.jsonl is tracked, that is a diff every contributor flips back. Task 17.
export LC_ALL=C

# The default action rewrites the index, so an argument this does not know must stop
# here. `--help` used to fall through to a full reindex (E0003, third occurrence).
case "${1-}" in
  ""|--emit) ;;
  -h|--help) echo "usage: reindex.sh              rebuild .agent-os/prompts/index.jsonl (WRITES)"
             echo "       reindex.sh --emit FILE KIND   print one JSON line, write nothing"
             echo "       AGENT_OS_INDEX_OUT=path      write the index somewhere else"; exit 0 ;;
  *) echo "reindex.sh: unknown option $1 (see --help; with no arguments it rewrites the index)" >&2; exit 2 ;;
esac

AOS=".agent-os"

# Marks the end of the reference-file list on awk stdin. Every line before it is a
# path from the globs below, and none can equal this string.
SEP="#--agent-os-file-list--"

# The files whose reference lines feed the pool. The awk reads them itself: a key such
# as `related_tasks:` followed by a block list (`- "28"` on the next lines) put nothing
# on the key line, and the grep that used to build the pool only saw that line, so the
# referenced document lost its inbound count (field survey 2026-12, R1). Builtins only.
# ponytail: four directory levels under prompts/; grep -r went deeper. Deeper .md files
# have not been seen in any install.
# An unmatched glob stays literal; awk getline on it fails and adds nothing, so no
# per-file test is needed (each one is a stat, and those are slow under MSYS).
relpool() {
  printf '%s\n' "$AOS"/prompts/*.md "$AOS"/prompts/*/*.md "$AOS"/prompts/*/*/*.md "$AOS"/prompts/*/*/*/*.md
}

# stdin = <pool lines> SEP <one "KIND PATH" line per document>
AWK_EMIT='
function esc(s,   out, i, c, L) {
  # JSON string escaping, byte-identical to the v1 sed pass: s/\\/\\\\/g; s/"/\\"/g
  # Written as a character loop on purpose: awk gsub replacement strings treat
  # backslash and & specially, and that handling varies between awk implementations.
  if (index(s, "\\") == 0 && index(s, "\"") == 0) return s
  out = ""; L = length(s)
  for (i = 1; i <= L; i++) {
    c = substr(s, i, 1)
    if (c == "\\") out = out "\\\\"
    else if (c == "\"") out = out "\\\""
    else out = out c
  }
  return out
}

function read_fm(path,   line, ln, t) {
  # Mirrors v1: line 1 must open with ---, then collect until the next --- line.
  # A file with no frontmatter yields zero fields rather than an error, and an
  # empty file still produces an entry.
  # fm[i] is a key line; fc[i] holds the lines that continue it (trimmed, newline
  # joined): block-list items, a wrapped [ ], a > or | block, an indented plain scalar.
  # Comment-only and blank lines are dropped; an unindented line that is none of those
  # is ignored, as before.
  nfm = 0; ln = 0
  while ((getline line < path) > 0) {
    gsub(/\r/, "", line)
    ln++
    if (ln == 1) { if (line !~ /^---/) break; else continue }
    if (line ~ /^---/) break
    if (line ~ /^[A-Za-z_][A-Za-z0-9_-]*:/) { fm[++nfm] = line; fc[nfm] = ""; continue }
    if (nfm == 0 || line ~ /^[ \t]*#/ || line ~ /^[ \t]*$/) continue
    if (line !~ /^[ \t]/ && line !~ /^-([ \t]|$)/ && line !~ /^\[/ && line !~ /^\]/) continue
    t = line; gsub(/^[ \t]+|[ \t]+$/, "", t)
    fc[nfm] = fc[nfm] (fc[nfm] == "" ? "" : "\n") t
  }
  close(path)
}

function islist(name) {
  return name ~ /^(files|keywords|tags|area|related_tasks|related|related_errors|task)$/
}

function uncomment(v,   i, c, q, L) {
  # A trailing " # note" outside double quotes. Only for list keys whose value is empty
  # or a block-list item: in prose (summary, root_cause) "issue #12" is content.
  if (index(v, "#") == 0) return v
  if (v ~ /^#/) return ""
  L = length(v); q = 0
  for (i = 2; i <= L; i++) {
    c = substr(v, i, 1)
    if (c == "\"") q = !q
    else if (c == "#" && !q && substr(v, i - 1, 1) ~ /[ \t]/) { v = substr(v, 1, i - 1); break }
  }
  sub(/[ \t]+$/, "", v)
  return v
}

function opened(s,   t, o) {
  # More [ than ] -- the list is still open. Counting, not "has a ]": a keyword such
  # as `[^/]+` carries its own pair, and stopping at it cut a list in one install in half.
  t = s; o = gsub(/\[/, "", t)
  t = s; return o > gsub(/\]/, "", t)
}

function unq(s,   a) {
  # One pair of surrounding quotes, double or single (SQ: a quote cannot sit in this
  # single-quoted shell string).
  a = substr(s, 1, 1)
  if (length(s) >= 2 && (a == "\"" || a == SQ) && substr(s, length(s), 1) == a) s = substr(s, 2, length(s) - 2)
  return s
}

function get(name,   i, v, n, L, j, t, out, lst, br) {
  # The value of the first frontmatter key `name`. A one-line value gets one layer of
  # [ ] and " " peeled off, in the order the v1 sed chain applied them -- unchanged.
  # Values spanning lines used to be cut to their first line: a block list became "",
  # `summary: >` became ">", a wrapped [a, b, became "a, b,". 142 documents across the
  # installs had an empty `files` in the index for this (field survey 2026-12, R1).
  for (i = 1; i <= nfm; i++) {
    if (fm[i] ~ ("^" name ":")) {
      v = fm[i]
      sub("^" name ":[ \t]*", "", v)
      lst = islist(name)
      if (lst && (v == "" || v ~ /^#/)) v = uncomment(v)
      # In [ ] only a comment after the closing bracket goes: "### heading" inside the
      # list is a keyword in one install, and the old reader kept it.
      if (lst && v ~ /^\[/ && match(v, /\][ \t]+#.*$/)) v = substr(v, 1, RSTART)
      if (fc[i] != "") {
        n = split(fc[i], L, "\n")
        if (v == "" && L[1] ~ /^-([ \t]|$)/) {                 # block list
          out = ""
          for (j = 1; j <= n && L[j] ~ /^-([ \t]|$)/; j++) {
            t = L[j]; sub(/^-[ \t]*/, "", t)
            if (lst) t = uncomment(t)
            t = unq(t)
            if (t != "") out = out (out == "" ? "" : ", ") t
          }
          return out
        }
        if (v ~ /^[>|][-+]?$/) {                              # folded / literal block
          out = L[1]
          for (j = 2; j <= n; j++) out = out " " L[j]
          return out
        }
        if ((v ~ /^\[/ && opened(v)) || (v == "" && L[1] ~ /^\[/)) {   # wrapped [ ]
          for (j = 1; j <= n && (v == "" || opened(v)); j++) {
            v = v (v == "" ? "" : " ") L[j]
          }
          sub(/^\[[ \t]*/, "[", v); sub(/,?[ \t]*\]$/, "]", v)
        } else if (v != "" && v !~ /^\[/) {                      # plain multi-line scalar
          for (j = 1; j <= n; j++) v = v " " L[j]
        }
      }
      br = (v ~ /^\[/)
      sub(/^\[/, "", v)
      sub(/\]$/, "", v)
      sub(/^"/, "", v)
      sub(/"$/, "", v)
      # A YAML single-quoted scalar (id: SQ 67 SQ) was indexed with its quotes and could
      # not be found by id (hibiki tasks/67, 2026-12). Scalars only: a [ ] list keeps its
      # quotes as before -- peeling a one-item list turned recurrence [SQ 12 SQ] into 12.
      if (!br && v ~ ("^" SQ "[^" SQ "]*" SQ "$")) v = substr(v, 2, length(v) - 2)
      return v
    }
  }
  return ""
}

function sevnorm(v) {
  # severity drifted to 9 values across the installs (measured 2026-08-12, 315 docs):
  # high 133 / medium 126 / low 32 / critical 16 / minor 3 / notice 2 / HIGH 1 /
  # medium-high 1 / M 1. Ranking multiplies by this, so normalize here instead of
  # letting unknown spellings fall through to a neutral weight.
  # Validating the raw frontmatter value is task 03; this only makes the index usable.
  v = tolower(v)
  if (v == "m") return "medium"
  if (v == "minor" || v == "notice") return "low"
  if (v == "medium-high") return "high"
  return v
}

function reccount(v,   n, a) {
  # `rec` means "how many times this has bitten", never below 1 -- it happened at
  # least once or the document would not exist.
  #
  # The installs do not agree on what `recurrence` counts, so this normalizes:
  #   absent / empty        -> 1
  #   0                     -> 1   (one install writes 0 for "never came back";
  #                                 taken literally that would rank a quiet error
  #                                 BELOW neutral, since rec_w = 1 + 0.5*(rec-1))
  #   N                     -> N   (some count occurrences, some count repeats. Both
  #                                 rise with severity, which is all ranking needs;
  #                                 reinterpreting either one would be guessing.)
  #   list of K prior ids   -> K+1 (this occurrence plus the ones it repeats)
  if (v == "") return 1
  if (v ~ /^[0-9]+$/) return (v + 0 < 1) ? 1 : v + 0
  n = split(v, a, ",")
  return n + 1
}

function unqlist(v) {
  # `keywords: ["a", "b"]` -- get() peels one outer bracket and one outer quote pair,
  # which leaves the INNER quotes sitting on every separator: `a", "b`. tags: is
  # usually written unquoted so it never showed, and matching still worked because the
  # scorer looks for substrings, so this sat there looking like a formatting quirk.
  # A multi-word keyword would not have matched, though. Only the separator sequence is
  # rewritten; an item that genuinely contains `", "` is the one case this flattens.
  gsub(/"[ 	]*,[ 	]*"/, ", ", v)
  return v
}

function recchain(v,   out) {
  # The list form only. Quotes and spaces are stripped so task 04 can consume it
  # directly; the unmodified value stays in the .md.
  if (v == "" || v ~ /^[0-9]+$/) return ""
  out = v
  gsub(/["[:space:]]/, "", out)
  return out
}

function wcount(s, pat,   n, P, L, pos, off, b, a) {
  # Whole-word occurrence count, matching `grep -ow PAT` on the joined pool.
  # Newline is a non-word character, so line-start and line-end boundaries fall out.
  # The leading index() is what keeps this cheap: ids absent from the pool cost one
  # C-level scan and nothing else.
  # ponytail: pat is compared literally, while grep would read it as a BRE. Only
  # diverges for ids carrying regex metacharacters; ids here are [0-9A-Za-z_-].
  if (pat == "") return 0
  n = 0; P = length(pat); L = length(s); off = 0
  while ((pos = index(substr(s, off + 1), pat)) > 0) {
    pos = off + pos
    b = (pos == 1)     ? "" : substr(s, pos - 1, 1)
    a = (pos + P > L)  ? "" : substr(s, pos + P, 1)
    if (b !~ /[A-Za-z0-9_]/ && a !~ /[A-Za-z0-9_]/) { n++; off = pos + P - 1 }
    else off = pos
  }
  return n
}

function emit(path, kind,   id, status, summary, area, tags, cat, pin, d, refs, pool,
                           sev, recraw, rec, recof, files, kw, rc) {
  read_fm(path)
  # No type: in the frontmatter means this is not a prompt document -- a directory
  # README, a scratch note, anything someone dropped in the folder. Indexing it
  # produced an entry with an empty id and an empty summary that matched nothing and
  # sat in the corpus forever. check-prompts still fails loudly on a REAL document
  # that lost its frontmatter, so nothing goes missing quietly; it just stops the
  # index from carrying blanks. Same rule the input counter uses, so the two agree
  # on what a document is.
  if (get("type") == "") return
  id = get("id"); status = get("status"); summary = get("summary")
  area = unqlist(get("area")); tags = unqlist(get("tags")); cat = get("category"); pin = get("pin")
  # last_seen wins so a trap that recurred recently does not read as stale. `date`
  # keeps the first occurrence in the .md; only the ranking and archival view moves.
  d = get("last_seen")
  if (d == "") d = get("date")
  if (d == "") d = get("updated")
  if (d == "") d = get("created")
  if (pin != "true") pin = "false"

  # Weighting signals (task 01). Every name here is one the installs already use --
  # none is invented. `last_seen` was considered and dropped: zero documents across
  # all installs carry it, and `date` above already resolves to the last touch.
  sev    = sevnorm(get("severity"))       # normalized; "" on tasks
  recraw = get("recurrence")
  rec    = reccount(recraw)               # occurrences, always >= 1
  recof  = recchain(recraw)               # prior error ids when the list form is used
  files  = unqlist(get("files"))                   # path matching -- the strongest single signal
  kw     = unqlist(get("keywords"))                # second search key, separate from tags
  rc     = get("root_cause")              # first-pass key for recurrence matching
  cby    = get("caught_by")               # self|review|user|runtime -- not scored, counted
  if (rc == "") rc = get("cause")         # installs that shortened the key still get indexed

  # An unknown kind sees both pools, as the v1 relpool fallback did. A `related:`
  # line is in both, so it is counted twice there -- same as v1.
  pool = (kind == "task") ? tpool : (kind == "error") ? epool : tpool epool
  refs = wcount(pool, id)

  # New keys sit between pin and summary. agent-os-compact.sh parses this line with
  # greedy sed patterns that take the LAST match of a key, so anything placed after
  # summary or path could be shadowed by prose; inserting before summary adds no
  # exposure that summary did not already have.
  printf "{\"k\":\"%s\",\"id\":\"%s\",\"status\":\"%s\",\"cat\":\"%s\",\"area\":\"%s\",\"tags\":\"%s\",\"date\":\"%s\",\"refs\":%d,\"pin\":%s,\"sev\":\"%s\",\"rec\":%d,\"recof\":\"%s\",\"files\":\"%s\",\"kw\":\"%s\",\"rc\":\"%s\",\"cby\":\"%s\",\"summary\":\"%s\",\"path\":\"%s\"}\n", \
    esc(kind), esc(id), esc(status), esc(cat), esc(area), esc(tags), esc(d), \
    refs, pin, esc(sev), rec, esc(recof), esc(files), esc(kw), esc(rc), esc(cby), \
    esc(summary), esc(path)
}

BEGIN { SQ = sprintf("%c", 39) }

function addpool(line) {
  if (line ~ /^related_tasks:/ || line ~ /^task:/ || line ~ /^related:/) tpool = tpool line "\n"
  if (line ~ /^related_errors:/ || line ~ /^related:/)                   epool = epool line "\n"
}

function poolfile(path,   line, ln, infm, key, t) {
  # Every reference key line anywhere in the file, body included, as the grep did.
  # Inside the frontmatter, the items continuing such a key are added as "key: item"
  # lines so they land in the right pool.
  ln = 0; infm = 0; key = ""
  while ((getline line < path) > 0) {
    if (++ln > 1 && !infm) {       # body: one test per line, as cheap as the grep was
      if (line ~ /^(related_tasks|related|task|related_errors):/) { gsub(/\r/, "", line); addpool(line) }
      continue
    }
    gsub(/\r/, "", line)
    if (ln == 1 && line ~ /^---/) { infm = 1; continue }
    if (infm && line ~ /^---/) { infm = 0; key = ""; continue }
    if (line ~ /^(related_tasks|related|task|related_errors):/) {
      addpool(line)
      key = ""
      if (infm) { key = line; sub(/:.*/, "", key) }
      continue
    }
    if (key == "" || line ~ /^[ \t]*#/ || line ~ /^[ \t]*$/) continue
    if (line ~ /^[ \t]/ || line ~ /^-([ \t]|$)/ || line ~ /^\[/ || line ~ /^\]/) {
      t = line; sub(/^[ \t]*-?[ \t]*/, "", t); addpool(key ": " t)
    } else key = ""
  }
  close(path)
}

!past_sep {
  if ($0 == sep) { past_sep = 1; next }
  poolfile($0)
  next
}
$0 != "" {
  k = $0; sub(/ .*/, "", k)          # first field is the kind
  p = $0; sub(/^[^ ]* /, "", p)      # rest is the path, spaces and all
  emit(p, k)
}
'

if [ "$1" = "--emit" ]; then
  { relpool; printf '%s\n' "$SEP"; printf '%s %s\n' "$3" "$2"; } | awk -v sep="$SEP" "$AWK_EMIT"
  exit 0
fi

root=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
cd "$root" || exit 2
[ -d "$AOS/prompts" ] || { echo "no $AOS/prompts here"; exit 0; }

# A caller can redirect the output. portability-test needs to see what this
# script PRODUCES under four locales, and the only way to do that used to be
# rewriting the tracked index four times -- which swept another session's
# uncommitted documents into it once, and leaves the file in an unknown state
# if the run is interrupted. A test that mutates what it inspects is not a test.
out="${AGENT_OS_INDEX_OUT:-$AOS/prompts/index.jsonl}"
# Sweep orphans from earlier interrupted runs. The glob test keeps this from forking
# rm on every run. ponytail: assumes no concurrent reindex; single-user repos only.
for orphan in "$out".tmp.*; do
  [ -e "$orphan" ] && rm -f "$out".tmp.*
  break
done
tmp="$out.tmp.$$"
trap 'rm -f "$tmp"' EXIT INT TERM

# Collect "KIND PATH" lines with shell builtins only (no forks), tasks before errors,
# then hand the whole list to the single awk pass.
set --
for f in "$AOS"/prompts/tasks/*.md "$AOS"/prompts/tasks/completed/*.md; do
  [ -e "$f" ] || continue
  case "$f" in */_TEMPLATE.md|*/manual-*.md|*/README.md) continue ;; esac
  set -- "$@" "task $f"
done
for f in "$AOS"/prompts/errors/*.md; do
  [ -e "$f" ] || continue
  case "$f" in */_TEMPLATE.md|*/manual-*.md|*/README.md) continue ;; esac
  set -- "$@" "error $f"
done

# Decision records live under docs/, not prompts/, but they have to be searchable:
# the point of writing down a rejected option is that the next person finds it before
# proposing it again. Their ids never collide with task ids, so they share the task
# reference pool.
for f in "$AOS"/docs/adr/*.md; do
  [ -e "$f" ] || continue
  case "$f" in */_TEMPLATE.md|*/manual-*.md|*/README.md) continue ;; esac
  set -- "$@" "adr $f"
done

if [ $# -gt 0 ]; then
  { relpool; printf '%s\n' "$SEP"; printf '%s\n' "$@"; } | awk -v sep="$SEP" "$AWK_EMIT" > "$tmp"
else
  : > "$tmp"
fi

mv "$tmp" "$out"
echo "reindexed: $(wc -l < "$out") entries -> $out"
