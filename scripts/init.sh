#!/bin/sh
# agent-os scaffolder. Installs the host-independent memory structure under .agent-os/
# and thin host guidance at the repository root (CLAUDE.md + AGENTS.md).
# Never overwrites project-owned memory.
# Usage: bash init.sh [--update [--force]] [--no-eval] [target_dir]
# --update replaces an installed script only if it is a released version (its hash
# is in scripts/known-hashes.txt); a locally edited one is KEPT and reported.
# --force overwrites those too.
set -e

AOS=".agent-os"
WANT_EVAL=1
UPDATE=0
FORCE=0
TARGET=""
while [ $# -gt 0 ]; do
  case "$1" in
    --eval) WANT_EVAL=1; shift ;;
    --no-eval) WANT_EVAL=0; shift ;;
    --update) UPDATE=1; shift ;;
    --force) FORCE=1; shift ;;
    -*) echo "init.sh: unknown option $1" >&2; exit 2 ;;
    *) TARGET="$1"; shift ;;
  esac
done

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PLUGIN_DIR=$(dirname "$SCRIPT_DIR")
TPL="$PLUGIN_DIR/templates"
PROTO="$TPL/AGENT_PROTOCOL.section.md"
[ -f "$PROTO" ] || PROTO="$TPL/CLAUDE.section.md"
# The released version from the manifest, plus the commit when PLUGIN_DIR is itself a
# checkout root (a parent repo's hash would be wrong). A marketplace cache is not git,
# and the old "hash or date" gave 19 installs a date and nothing to compare against.
AOS_VERSION=$(sed -n 's/^[[:space:]]*"version":[[:space:]]*"\([^"]*\)".*/\1/p' \
  "$PLUGIN_DIR/.claude-plugin/plugin.json" "$PLUGIN_DIR/.codex-plugin/plugin.json" 2>/dev/null | head -1)
if pre=$(git -C "$PLUGIN_DIR" rev-parse --show-prefix 2>/dev/null) && [ -z "$pre" ] \
   && sha=$(git -C "$PLUGIN_DIR" rev-parse --short HEAD 2>/dev/null); then
  AOS_VERSION="${AOS_VERSION:-unknown}+$sha"
fi
[ -n "$AOS_VERSION" ] || AOS_VERSION=$(date +%Y-%m-%d)
[ -d "$TPL" ] || { echo "templates not found: $TPL"; exit 2; }
[ -f "$PROTO" ] || { echo "protocol template not found: $PROTO"; exit 2; }

TARGET="${TARGET:-$(pwd)}"
cd "$TARGET"

# put NAME SRC DST. Field survey 2026-12 (R10): 7 installs had edited 13 core scripts,
# and a plain cmp-then-cp erased those edits (an indexer fix, a duplicate-id gate) on
# the next --update without a copy. Overwrite only what a release shipped.
KNOWN="$SCRIPT_DIR/known-hashes.txt"
KEPT=0
put() {
  if [ ! -f "$3" ]; then
    mkdir -p "$(dirname "$3")"; cp "$2" "$3"; echo "CREATE $3"; return 0
  fi
  if cmp -s "$2" "$3"; then echo "SAME   $3"; return 0; fi
  if [ "$FORCE" -eq 0 ]; then
    if [ ! -f "$KNOWN" ]; then
      KEPT=$((KEPT + 1)); echo "KEPT   $3 (this plugin has no known-hashes.txt, so a local edit cannot be ruled out; --force to overwrite)"; return 0
    fi
    hv=$(tr -d '\r' < "$3" | cksum | awk '{ print $1, $2 }')
    if ! grep -qxF "$1 $hv" "$KNOWN"; then
      KEPT=$((KEPT + 1)); echo "KEPT   $3 (modified locally; compare with $2; --force to overwrite)"; return 0
    fi
  fi
  cp "$2" "$3"; echo "UPDATE $3"
}

update_scripts() {
  for f in check-prompts.sh reindex.sh rank.sh tags-gap.sh bare-test.md \
           agent-os-compact.sh agent-os-health.sh portability-test.sh next-id.sh; do
    [ -f "$SCRIPT_DIR/$f" ] || continue
    put "$f" "$SCRIPT_DIR/$f" "$AOS/scripts/$f"
  done
  [ -f "$SCRIPT_DIR/pre-commit" ] && put pre-commit "$SCRIPT_DIR/pre-commit" "$AOS/scripts/hooks/pre-commit"
  if [ "$KEPT" -gt 0 ]; then
    echo "NOTE   $KEPT locally edited script(s) KEPT. They also miss this release's fixes:"
    echo "       merge by hand (diff each against the plugin copy), or rerun with --force."
  fi
  chmod +x "$AOS"/scripts/*.sh "$AOS"/scripts/hooks/pre-commit 2>/dev/null || true
  if [ -d .git ] || git rev-parse --git-dir >/dev/null 2>&1; then
    if [ "$(git ls-files -s "$AOS/scripts/hooks/pre-commit" 2>/dev/null | awk '{print $1}')" = "100644" ]; then
      git update-index --chmod=+x "$AOS/scripts/hooks/pre-commit" 2>/dev/null \
        && echo "UPDATE $AOS/scripts/hooks/pre-commit (git mode -> 100755)"
    fi
  fi
}

insert_keys() {
  t="$1"; shift
  [ -f "$t" ] || { echo "SKIP   $t (absent)"; return 0; }
  grep -q '^summary:' "$t" || { echo "SKIP   $t (no summary: anchor)"; return 0; }
  added=""
  for spec in "$@"; do
    k=${spec%%:*}
    grep -qE "^$k:" "$t" && continue
    awk -v line="$spec" '/^summary:/ && !done { print line; done = 1 } { print }' "$t" > "$t.aos-new" \
      && mv "$t.aos-new" "$t"
    added="$added $k"
  done
  [ -n "$added" ] && echo "UPDATE $t (added:$added)" || echo "SAME   $t"
}

update_templates() {
  insert_keys "$AOS/prompts/errors/_TEMPLATE.md" \
    'keywords: []            # extra search keys, weight 3 like tags: symptom words, error strings' \
    'recurrence: 1           # times this has bitten, counting the first. Bump instead of a second doc.' \
    'last_seen: ""           # YYYY-MM-DD of the most recent occurrence' \
    'root_cause: ""          # one line. Indexed as a search key and for recurrence matching.' \
    'caught_by: ""           # self | review | user | runtime -- who FIRST surfaced it. Empty if unrecorded.' \
    'files: []               # related paths -- what rank.sh -f matches on'
  insert_keys "$AOS/prompts/tasks/_TEMPLATE.md" \
    'keywords: []            # extra search keys, weight 3 like tags' \
    'files:                  # source paths this task touched -- what rank.sh -f matches on'
  insert_lessons "$AOS/prompts/tasks/_TEMPLATE.md"
  # The list form of `recurrence` was retired (task 47). Drop the two lines that offered
  # it from an installed error template -- only where both are there word for word.
  t="$AOS/prompts/errors/_TEMPLATE.md"
  if [ -f "$t" ] && grep -q 'Alternative form, where the value carries more than a count' "$t"; then
    awk -v a='                        # Alternative form, where the value carries more than a count: list the' \
        -v b='                        # earlier error ids this one repeats, e.g. ["12", "14"].' '
      { x = $0; sub(/\r$/, "", x) }
      held != "" { if (x == b) { held = ""; next } print held; held = "" }
      x == a { held = $0; next }
      { print }
      END { if (held != "") print held }
    ' "$t" > "$t.aos-new"
    if cmp -s "$t" "$t.aos-new"; then rm -f "$t.aos-new"
    else mv "$t.aos-new" "$t"; echo "UPDATE $t (retired recurrence list form removed)"; fi
  fi
}

# The closing rule points at `## Lessons` (field survey 2026-12, R8): add the section to
# an installed task template, before `## Verification` (else at the end). Insert only.
insert_lessons() {
  t="$1"
  [ -f "$t" ] || return 0
  grep -q '^## Lessons' "$t" && { echo "SAME   $t (## Lessons)"; return 0; }
  awk -v done=0 '
    !done && /^## Verification/ { print "## Lessons"; print "<!-- a trap you hit here, one line each. Before closing, promote it to docs/07_known-risks.md"; print "     or bump the error doc with the same root cause. \"none\" if none. -->"; print ""; done = 1 }
    { print }
    END { if (!done) { print ""; print "## Lessons"; print "<!-- a trap you hit here, one line each. Before closing, promote it to docs/07_known-risks.md"; print "     or bump the error doc with the same root cause. \"none\" if none. -->" } }
  ' "$t" > "$t.tmp" && mv "$t.tmp" "$t"
  echo "UPDATE $t (## Lessons added)"
}

report_theirs() {
  for f in vocab.txt docs/07_known-risks.md; do
    [ -f "$AOS/$f" ] || echo "MISSING $AOS/$f (this project owns it -- agent-os will not write it)"
  done
  if [ "$(pwd -P)" != "$(cd "$PLUGIN_DIR" && pwd -P)" ] \
     && [ -f "$AOS/vocab.txt" ] && [ -f "$TPL/vocab.txt" ] && cmp -s "$AOS/vocab.txt" "$TPL/vocab.txt"; then
    echo "NOTE   $AOS/vocab.txt is still the shipped file -- seed it with this project's own"
    echo "       terms. An unseeded alias map can turn related work into a false zero-result."
  fi
}

MARK_BEGIN='<!-- agent-os:begin -->'
MARK_END='<!-- agent-os:end -->'

# A guidance file that only imports another (`@AGENTS.md`, Claude Code's import syntax)
# carries no block of its own; the block lives in the imported file. Two installs keep
# CLAUDE.md as exactly that line, and --update aborted on them (0 markers).
is_stub() {
  [ -f "$1" ] && ! grep -q "$MARK_BEGIN" "$1" && grep -q '^@' "$1" \
    && [ -z "$(grep -v '^@' "$1" | tr -d ' \t\r\n')" ]
}

validate_guidance() {
  f="$1"
  [ -f "$f" ] || return 0
  is_stub "$f" && return 0
  b=$(grep -c "$MARK_BEGIN" "$f" || true)
  e=$(grep -c "$MARK_END" "$f" || true)
  if [ "$b" -ne 1 ] || [ "$e" -ne 1 ]; then
    echo "ABORT: $f needs exactly one agent-os:begin and one agent-os:end marker (found $b / $e)."
    echo "       Refusing to guess where the protocol block is. No guidance files changed."
    return 2
  fi
}

strip_guidance() {
  awk '/<!-- agent-os:begin -->/{skip=1;next} /<!-- agent-os:end -->/{skip=0;next} !skip{print}' "$1"
}

update_guidance() {
  f="$1"
  if is_stub "$f"; then
    echo "SKIP   $f (only imports $(grep '^@' "$f" | tr '\n' ' ')-- the block lives there)"
    return 0
  fi
  if [ ! -f "$f" ]; then
    cat "$PROTO" > "$f"
    echo "CREATE $f (agent-os protocol)"
    return 0
  fi

  prev="$f.aos-prevblock"
  cur="$f.aos-block.$$"
  incoming="$f.aos-incoming.$$"
  before="$f.aos-outside-before.$$"
  after="$f.aos-outside-after.$$"
  new="$f.aos-new"

  awk '/<!-- agent-os:begin -->/{p=1;next} /<!-- agent-os:end -->/{p=0} p{print}' "$f" > "$cur"
  awk '/<!-- agent-os:begin -->/{p=1;next} /<!-- agent-os:end -->/{p=0} p{print}' "$PROTO" > "$incoming"
  strip_guidance "$f" > "$before"

  if cmp -s "$cur" "$incoming"; then
    :
  elif git ls-files --error-unmatch "$f" >/dev/null 2>&1 && git diff --quiet -- "$f" 2>/dev/null; then
    echo "NOTE   the replaced $f block differed; the old text is recoverable from git."
  else
    # Never over an earlier backup: the block was written straight to $prev, so the next
    # update replaced it and one that found the block current deleted it. An install lost
    # an edited block that way (task 47). Take the first name that is free or already
    # holds this block.
    pn=1
    while [ -e "$prev" ] && ! cmp -s "$cur" "$prev"; do pn=$((pn + 1)); prev="$f.aos-prevblock.$pn"; done
    echo "NOTE   the replaced $f block differed and is not committed clean."
    if [ -e "$prev" ]; then echo "       The old block is already saved as $prev."
    else cp "$cur" "$prev"; echo "       Saved the old block as $prev."; fi
  fi
  rm -f "$cur" "$incoming"

  awk -v tpl="$PROTO" '
    /<!-- agent-os:begin -->/ { while ((getline l < tpl) > 0) print l; close(tpl); skip = 1; next }
    /<!-- agent-os:end -->/   { skip = 0; next }
    !skip { print }
  ' "$f" > "$new"

  if ! grep -q "$MARK_BEGIN" "$new" || ! grep -q "$MARK_END" "$new"; then
    rm -f "$new" "$before" "$after"
    echo "ABORT: rewritten $f lost protocol markers. No change made."
    return 2
  fi
  strip_guidance "$new" > "$after"
  if ! cmp -s "$before" "$after"; then
    rm -f "$new" "$before" "$after"
    echo "ABORT: content outside the protocol block changed in $f. No change made."
    return 2
  fi
  rm -f "$before" "$after"
  mv "$new" "$f"
  echo "UPDATE $f (agent-os block replaced; outside text preserved)"
}

scaffold_guidance() {
  f="$1"
  if is_stub "$f"; then
    echo "SKIP   $f (only imports $(grep '^@' "$f" | tr '\n' ' ')-- the block lives there)"
  elif [ -f "$f" ]; then
    if grep -q "$MARK_BEGIN" "$f" 2>/dev/null; then
      echo "SKIP   $f (agent-os section already present)"
    else
      printf '\n' >> "$f"
      cat "$PROTO" >> "$f"
      echo "APPEND $f (agent-os section added)"
    fi
  else
    cat "$PROTO" > "$f"
    echo "CREATE $f"
  fi
}

if [ "$UPDATE" -eq 1 ]; then
  validate_guidance CLAUDE.md || exit 2
  validate_guidance AGENTS.md || exit 2
  update_guidance CLAUDE.md
  update_guidance AGENTS.md
  update_scripts
  update_templates
  report_theirs
  if [ -x "$AOS/scripts/check-prompts.sh" ] || [ -f "$AOS/scripts/check-prompts.sh" ]; then
    lf=$(sh "$AOS/scripts/check-prompts.sh" 2>&1 | grep -c '^FAIL' || true)
    if [ "${lf:-0}" -gt 0 ]; then
      echo "WARN   the refreshed linter reports $lf failing doc(s) in this project."
      echo "       Fix the frontmatter, or restore the old linter from git and upgrade later."
    fi
  fi
  # A release can change what the index holds (task 47 dropped recof). Rebuild it here, so
  # the change is part of the update and not of the project's next commit. Only at the git
  # top level: reindex.sh works there, and an install in a subdirectory would rebuild the
  # parent's index instead of its own.
  ix="$AOS/prompts/index.jsonl"
  top=$(cd "$(git rev-parse --show-toplevel 2>/dev/null || pwd)" && pwd -P)
  if [ -f "$ix" ] && [ -f "$AOS/scripts/reindex.sh" ] && [ "$top" = "$(pwd -P)" ] && cp "$ix" "$ix.aos-old"; then
    if ! sh "$AOS/scripts/reindex.sh" >/dev/null 2>&1; then
      mv -f "$ix.aos-old" "$ix"; echo "WARN   $AOS/scripts/reindex.sh failed; $ix left as it was"
    elif cmp -s "$ix" "$ix.aos-old"; then echo "SAME   $ix"
    else echo "UPDATE $ix (rebuilt)"; fi
    rm -f "$ix.aos-old"
  fi
  if [ -n "$AOS_VERSION" ]; then
    printf '%s\n' "$AOS_VERSION" > "$AOS/VERSION"
    echo "UPDATE $AOS/VERSION ($AOS_VERSION)"
  fi
  exit 0
fi

echo "scaffold target: $TARGET/$AOS  (eval=$WANT_EVAL)"
mkdir -p "$AOS/prompts/tasks/completed" "$AOS/prompts/errors" "$AOS/prompts/reference" "$AOS/docs" "$AOS/scripts/hooks"

copy() {
  if [ -e "$2" ]; then echo "SKIP   $2 (exists)"; else mkdir -p "$(dirname "$2")"; cp "$1" "$2"; echo "CREATE $2"; fi
}

copy "$TPL/prompts/README.md"            "$AOS/prompts/README.md"
copy "$TPL/prompts/tasks/_TEMPLATE.md"   "$AOS/prompts/tasks/_TEMPLATE.md"
copy "$TPL/prompts/errors/_TEMPLATE.md"  "$AOS/prompts/errors/_TEMPLATE.md"
copy "$TPL/docs/README.md"               "$AOS/docs/README.md"
copy "$TPL/docs/07_known-risks.md"       "$AOS/docs/07_known-risks.md"
mkdir -p "$AOS/docs/adr"
copy "$TPL/docs/adr/_TEMPLATE.md"        "$AOS/docs/adr/_TEMPLATE.md"
copy "$TPL/vocab.txt"                    "$AOS/vocab.txt"
copy "$SCRIPT_DIR/check-prompts.sh"      "$AOS/scripts/check-prompts.sh"
copy "$SCRIPT_DIR/reindex.sh"            "$AOS/scripts/reindex.sh"
copy "$SCRIPT_DIR/rank.sh"               "$AOS/scripts/rank.sh"
copy "$SCRIPT_DIR/tags-gap.sh"           "$AOS/scripts/tags-gap.sh"
copy "$SCRIPT_DIR/bare-test.md"          "$AOS/scripts/bare-test.md"
copy "$SCRIPT_DIR/agent-os-compact.sh"   "$AOS/scripts/agent-os-compact.sh"
copy "$SCRIPT_DIR/agent-os-health.sh"    "$AOS/scripts/agent-os-health.sh"
copy "$SCRIPT_DIR/portability-test.sh"   "$AOS/scripts/portability-test.sh"
copy "$SCRIPT_DIR/next-id.sh"            "$AOS/scripts/next-id.sh"
copy "$SCRIPT_DIR/pre-commit"            "$AOS/scripts/hooks/pre-commit"
chmod +x "$AOS"/scripts/*.sh "$AOS"/scripts/hooks/pre-commit 2>/dev/null || true
# Windows records a new file as 100644 whatever chmod said, and Linux/macOS git then
# skips the hook in every clone (22 Windows installs, field survey 2026-12 R5). Stage
# it as executable now; skipped where .agent-os is gitignored.
if git rev-parse --git-dir >/dev/null 2>&1 && ! git check-ignore -q "$AOS/scripts/hooks/pre-commit" 2>/dev/null; then
  git add --chmod=+x "$AOS/scripts/hooks/pre-commit" 2>/dev/null \
    && echo "STAGE  $AOS/scripts/hooks/pre-commit (git mode 100755 -- commit it)" || true
fi

if [ "$WANT_EVAL" -eq 1 ]; then
  copy "$TPL/prompts/eval/README.md"      "$AOS/prompts/eval/README.md"
  copy "$TPL/prompts/eval/eval-set.md"    "$AOS/prompts/eval/eval-set.md"
fi

scaffold_guidance CLAUDE.md
scaffold_guidance AGENTS.md

sh "$AOS/scripts/reindex.sh" >/dev/null 2>&1 && echo "CREATE $AOS/prompts/index.jsonl"
[ -n "$AOS_VERSION" ] && printf '%s\n' "$AOS_VERSION" > "$AOS/VERSION"

echo ""
echo "Done. Next:"
echo "  1) enable the forced-sync hook: git config core.hooksPath $AOS/scripts/hooks"
echo "     then confirm it can run: sh $AOS/scripts/portability-test.sh"
echo "  2) fill $AOS/docs/ with this project's source of truth from a real repository scan"
echo "  3) seed $AOS/prompts/eval/eval-set.md with failures that actually happened"
echo "  4) promote durable lessons to $AOS/docs/07_known-risks.md before archiving incidents"
echo "  5) lint: sh $AOS/scripts/check-prompts.sh   |  health: sh $AOS/scripts/agent-os-health.sh"
