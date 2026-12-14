#!/bin/sh
# agent-os portability fixture. Asserts that the platform-sensitive parts of the
# toolchain behave the SAME on macOS/BSD and Linux/Windows(MSYS2).
#
# Why this exists (task 14): macOS awk (one-true-awk) counts length()/substr() in
# BYTES; GNU awk in a UTF-8 locale counts CHARACTERS. A guard written as
# "length(w) < 3" therefore never fires for Korean on macOS -- every syllable is
# 3 bytes -- and rank.sh silently over-stemmed 2-syllable query words there.
# That class of bug is invisible to any single-platform measurement, so it needs a
# fixture rather than an eval set.
#
# Usage:
#   sh .agent-os/scripts/portability-test.sh          # quiet on success
#   sh .agent-os/scripts/portability-test.sh -v       # print every case
#
# Exit 0 = all pass. Exit 1 = at least one failure (the failing lines are printed).
#
# The awk functions under test are EXTRACTED from rank.sh rather than copied here.
# A copy would be a third definition to keep in sync (see E0001) and would happily
# pass while the real script stayed broken.

AOS=".agent-os"
root=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
cd "$root" || exit 2

VERBOSE=0
for a in "$@"; do
  case "$a" in
    -v) VERBOSE=1 ;;
    *) echo "portability-test.sh: unknown option $a" >&2; exit 2 ;;
  esac
done

# Prefer the dogfooding copy; fall back to the distribution original so this runs
# from either side of the two-copy layout.
RANK="$AOS/scripts/rank.sh"
[ -f "$RANK" ] || RANK="scripts/rank.sh"
[ -f "$RANK" ] || { echo "portability-test: cannot find rank.sh"; exit 2; }

fail=0
pass=0

report() {
  # $1 = ok|FAIL, $2 = case name, $3 = expected, $4 = got
  if [ "$1" = ok ]; then
    pass=$((pass + 1))
    [ "$VERBOSE" = 1 ] && printf '  ok    %s\n' "$2"
  else
    fail=$((fail + 1))
    printf '  FAIL  %s -- expected [%s], got [%s]\n' "$2" "$3" "$4"
  fi
  return 0
}

# --- extract the functions under test -------------------------------------
# Every function in rank.sh starts at column 0 with "function NAME(" and ends at a
# column-0 "}". That is the whole grammar this needs.
extract_fn() {
  awk -v n="$1" '
    $0 ~ "^function " n "\\(" { p = 1 }
    p { print }
    p && /^}$/ { exit }
  ' "$2"
}

FN_UCHARS=$(extract_fn uchars "$RANK")
FN_DESTEM=$(extract_fn destem "$RANK")
FN_ISWORD=$(extract_fn isword "$RANK")
FN_TERMHIT=$(extract_fn termhit "$RANK")
FN_QHIT=$(extract_fn qhit "$RANK")

[ -n "$FN_DESTEM" ] || { echo "portability-test: destem() not found in $RANK"; exit 2; }
if [ -z "$FN_UCHARS" ]; then
  printf '  FAIL  uchars() is not defined in %s\n' "$RANK"
  printf '        (destem still uses byte-based length() -- the macOS bug is unfixed)\n'
  fail=$((fail + 1))
fi

# Run one awk expression against the extracted functions. Prints the result.
# The program goes through a file, not a shell string: the extracted bodies contain
# regex slashes and quotes, and `awk -f -` is not portable.
PROG=$(mktemp) || exit 2
trap 'rm -f "$PROG"' EXIT
# LC_ALL=C because that is how rank.sh invokes awk, and uchars() is only valid there
# (a UTF-8-locale BSD awk dies on a lone continuation byte).
call() {
  { printf '%s\n%s\n' "$FN_UCHARS" "$FN_DESTEM" "$FN_ISWORD" "$FN_TERMHIT" "$FN_QHIT"
    printf 'BEGIN { print %s }\n' "$1"; } > "$PROG"
  LC_ALL=C awk -f "$PROG" </dev/null 2>/dev/null
}

echo "portability-test: $(uname -s) / $(awk --version 2>&1 | head -1)"

# --- 0. the scripts actually parse and run ----------------------------------
# Everything below either extracts functions from rank.sh as TEXT or feeds it bad
# options and expects a non-zero exit. Both pass on a script that does not parse.
# Measured 2026-08-18: an apostrophe inside a comment closed the single-quoted awk
# program, rank.sh died with "must contain complete functions", and this suite said
# 51 passed. Third time in one day that a gate cleared a broken artifact.
#
# Two probes, because they catch different things. `sh -n` reads the shell syntax and
# nothing else -- it sees the unterminated quote. It does NOT see a malformed awk
# program, which is just a string as far as the shell is concerned, so each script also
# gets one benign real invocation and its stderr is read.
for s in rank.sh reindex.sh check-prompts.sh agent-os-health.sh tags-gap.sh; do
  [ -f "$AOS/scripts/$s" ] || continue
  if ! err=$(sh -n "$AOS/scripts/$s" 2>&1); then
    report FAIL "$s: shell syntax" "parses" "$(printf '%s' "$err" | head -1 | cut -c1-52)"
    continue
  fi
  report ok "$s: shell syntax"
done

# reindex writes, so it goes to a temp path; the others are read-only here.
run_err=$(AGENT_OS_INDEX_OUT="$PROG.smoke" sh "$AOS/scripts/reindex.sh" 2>&1 >/dev/null); rm -f "$PROG.smoke"
case "$run_err" in
  "") report ok "reindex.sh: runs clean" ;;
  *)  report FAIL "reindex.sh: runs clean" "no stderr" "$(printf '%s' "$run_err" | head -1 | cut -c1-52)" ;;
esac
if [ -f "$AOS/prompts/index.jsonl" ]; then
  rank_err=$(sh "$RANK" -q "zzqqxx" -n 1 2>&1 >/dev/null)
  case "$rank_err" in
    "") report ok "rank.sh: runs clean" ;;
    *)  report FAIL "rank.sh: runs clean" "no stderr" "$(printf '%s' "$rank_err" | head -1 | cut -c1-52)" ;;
  esac
fi

# --- 1. character counting is not byte counting ---------------------------
for case in '한글ABC:5' ':0' 'abc:3' '테스트:3' 'あア漢:3'; do
  in=${case%:*}; want=${case##*:}
  got=$(call "uchars(\"$in\")")
  [ "$got" = "$want" ] && report ok "uchars(\"$in\")" || report FAIL "uchars(\"$in\")" "$want" "$got"
done

# --- 1b. short ASCII terms need a word boundary; longer ones and CJK do not ---
# Measured on a 267-document corpus: "expected 403 to be 202" put the wrong document
# first at 50.0
# because `to` sat inside `tool` and `be` inside `before`, and the right document fell
# out of the top two. CJK queries never showed it, which is the tell -- Korean and
# Japanese have no word separators, so a boundary rule there breaks them outright.
# Hence the scope: ASCII tokens of 3 characters or fewer. Hyphens are not word
# characters on purpose, so `s3` still reaches `s3-bucket` and still misses `s3fs`.
if [ -n "$FN_TERMHIT" ]; then
  for case in 'to|tool broke|0' 'to|expected to be|1' 'be|before deploy|0' \
              'be|to be 202|1' 's3|s3fs mount|0' 's3|s3 bucket|1' \
              's3|s3-bucket sync|1' 'deploy|deployment failed|1' 'ec2|on ec2 today|1'; do
    t=${case%%|*}; rest=${case#*|}; hay=${rest%|*}; want=${rest##*|}
    got=$(call "termhit(\"$hay\", \"$t\")")
    [ "$got" = "$want" ] && report ok "termhit($t in '$hay')" \
                         || report FAIL "termhit($t in '$hay')" "$want" "$got"
  done
else
  report FAIL "termhit() is defined in rank.sh" "present" "missing"
fi

# --- 1c. query-side alias triggers need a full word boundary ------------------
# The field side lets `deploy` reach `deployment` inside a document. The query side
# must not: `initManualQueue` contains `queue` and `manual`, and treating those as
# alias triggers turned one typed word into three scoring groups. On a five-document
# fixture the document actually about initManualQueue came third, tied, behind two
# manual documents. With the boundary it is first and alone.
#
# The trap this pins is not only the rule. termhit() already existed under that name
# when a second one was almost added, the assertion caught it, the refusal was misread,
# and nine fixtures went green against a function nobody had changed (E0007). So this
# checks the CALLER too: loadvocab has to call qhit, not termhit.
if [ -n "$FN_QHIT" ]; then
  for case in 'queue|initmanualqueue|0' 'queue|queue retry|1' 'manual|initmanualqueue|0' \
              'manual|manual run|1' 'queue|the-queue-drain|1' 'deploy|redeployment|0'; do
    t=${case%%|*}; rest=${case#*|}; hay=${rest%|*}; want=${rest##*|}
    got=$(call "qhit(\"$hay\", \"$t\")")
    [ "$got" = "$want" ] && report ok "qhit($t in '$hay')" \
                         || report FAIL "qhit($t in '$hay')" "$want" "$got"
  done
  if grep -q 'qhit(q, a\[i\])' "$RANK"; then
    report ok "loadvocab calls qhit, not termhit"
  else
    report FAIL "loadvocab calls qhit, not termhit" "qhit(q, a[i])" "not found in $RANK"
  fi
else
  report FAIL "qhit() is defined in rank.sh" "present" "missing"
fi

# --- 2. destem: the short-word guard must fire for short KOREAN words -----
# These are the cases that regress on macOS. 결과/문의 end in a particle-shaped
# syllable (과/의) but are only 2 characters, so the guard must protect them.
for case in '결과:결과' '문의:문의' '나:나' '정도:정도' '제로:제로'; do
  in=${case%:*}; want=${case##*:}
  got=$(call "destem(\"$in\")")
  [ "$got" = "$want" ] && report ok "destem(\"$in\") kept" || report FAIL "destem(\"$in\") kept" "$want" "$got"
done

# --- 3. destem: the guard must NOT over-correct ---------------------------
# Genuine particle removal still has to happen, or the fix trades one bug for another.
for case in '테스트를:테스트' '인덱스를:인덱스' '브라우저에서:브라우저' '커밋이:커밋' '스크립트의:스크립트'; do
  in=${case%:*}; want=${case##*:}
  got=$(call "destem(\"$in\")")
  [ "$got" = "$want" ] && report ok "destem(\"$in\") stemmed" || report FAIL "destem(\"$in\") stemmed" "$want" "$got"
done

# --- 4. the date ladder resolves on this platform -------------------------
# GNU date, BSD date, perl, python3 -- in that order. rank.sh and
# agent-os-compact.sh both depend on this producing a real YYYY-MM-DD.
d=$(date -d "30 days ago" +%Y-%m-%d 2>/dev/null \
    || date -v-30d +%Y-%m-%d 2>/dev/null \
    || perl -e 'use POSIX; print strftime("%Y-%m-%d", localtime(time-86400*30))' 2>/dev/null \
    || python3 -c 'import datetime; print((datetime.date.today()-datetime.timedelta(days=30)).isoformat())' 2>/dev/null)
case "$d" in
  [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) report ok "date ladder -> $d" ;;
  *) report FAIL "date ladder" "YYYY-MM-DD" "$d" ;;
esac

# --- 5. the two script copies have not drifted (E0001) --------------------
# SHIPPED = the .sh files init.sh installs under .agent-os/scripts. Section 8 checks it
# against init.sh, so a script added there cannot be left out of either section.
SHIPPED="reindex.sh check-prompts.sh rank.sh tags-gap.sh agent-os-compact.sh agent-os-health.sh portability-test.sh next-id.sh"
if [ -d scripts ] && [ -d "$AOS/scripts" ]; then
  for n in $SHIPPED; do
    [ -f "scripts/$n" ] || continue
    if cmp -s "scripts/$n" "$AOS/scripts/$n"; then
      report ok "2-copy sync: $n"
    else
      report FAIL "2-copy sync: $n" "identical" "differs"
    fi
  done
  if [ -f scripts/pre-commit ]; then
    cmp -s scripts/pre-commit "$AOS/scripts/hooks/pre-commit" \
      && report ok "2-copy sync: pre-commit" \
      || report FAIL "2-copy sync: pre-commit" "identical" "differs"
  fi
fi

# --- 5b. the pre-commit hook is actually executable -----------------------
# git REFUSES to run a hook without the exec bit, and says so only as a hint that
# scrolls past. Windows/MSYS ignores the mode and runs it anyway, so a hook stored
# as 100644 works there and is silently dead on macOS and Linux -- the gate reports
# nothing and blocks nothing. Same failure class as E0003. See E0004.
hook="$AOS/scripts/hooks/pre-commit"
if [ -f "$hook" ]; then
  [ -x "$hook" ] && report ok "pre-commit is executable" \
                 || report FAIL "pre-commit is executable" "executable" "chmod +x $hook"
  # The mode git STORES is what every fresh clone gets; the working-tree bit is not
  # enough, because a clone reads the index.
  if git rev-parse --git-dir >/dev/null 2>&1; then
    mode=$(git ls-files -s "$hook" 2>/dev/null | awk '{print $1}')
    case "$mode" in
      100755|"") report ok "pre-commit mode in git (${mode:-untracked})" ;;
      *) report FAIL "pre-commit mode in git" "100755" "$mode -- run: git update-index --chmod=+x $hook" ;;
    esac
  fi
fi

# --- 5c. core.hooksPath is set -------------------------------------------
# Not a repo defect -- it is per-clone config that no checkout carries. A new machine
# has the hook file and no gate until this is run once.
if git rev-parse --git-dir >/dev/null 2>&1 && [ -f "$hook" ]; then
  [ -n "$(git config core.hooksPath)" ] \
    && report ok "core.hooksPath is set" \
    || report FAIL "core.hooksPath is set" "$AOS/scripts/hooks" "unset -- run: git config core.hooksPath $AOS/scripts/hooks"
fi

# --- 5d. the pre-commit hook lints a RENAMED prompt doc --------------------
# Closing a task IS a rename (tasks/ -> tasks/completed/ with status: completed), so a
# hook that selects files with --diff-filter=ACM never lints the one document the close
# is about, and reports OK on the rest. Two commits in a throwaway repo, real hook,
# real git: a valid moved doc must commit, a moved doc with a broken enum must be
# refused. Checking only the refusal would also pass for a hook that refuses
# everything (E0004 class), hence both. See E0009.
if [ -f "$hook" ] && [ -f "$AOS/scripts/check-prompts.sh" ] && command -v git >/dev/null 2>&1; then
  t=$(mktemp -d) || exit 2
  doc='---
type: task
id: "01"
title: t
status: planned
created: 2026-01-01
updated: 2026-01-01
tags: [a]
area: [meta]
summary: s
---
# t
'
  got=$(
    cd "$t" || exit 9
    git init -q . 2>/dev/null || exit 9
    git config user.email t@t; git config user.name t; git config commit.gpgsign false
    mkdir -p "$AOS/scripts/hooks" "$AOS/prompts/tasks/completed"
    cp "$root/$hook" "$AOS/scripts/hooks/pre-commit"; chmod +x "$AOS/scripts/hooks/pre-commit"
    cp "$root/$AOS/scripts/check-prompts.sh" "$AOS/scripts/check-prompts.sh"
    printf '%s' "$doc" > "$AOS/prompts/tasks/01_t.md"
    printf '%s' "$doc" | sed 's/^id: "01"/id: "02"/' > "$AOS/prompts/tasks/02_t.md"
    git add -A . && git commit -qm init 2>/dev/null || exit 9
    git config core.hooksPath "$AOS/scripts/hooks"        # gate on from here
    # 1) valid doc, moved and closed -> must commit
    git mv "$AOS/prompts/tasks/01_t.md" "$AOS/prompts/tasks/completed/01_t.md"
    sed 's/^status: planned/status: completed/' "$AOS/prompts/tasks/completed/01_t.md" > x && mv x "$AOS/prompts/tasks/completed/01_t.md"
    git add -A "$AOS/prompts"
    if git commit -qm close >/dev/null 2>&1; then r1=ok; else r1=refused; fi
    # 2) moved with a value the linter rejects -> must be refused
    git mv "$AOS/prompts/tasks/02_t.md" "$AOS/prompts/tasks/completed/02_t.md"
    sed 's/^status: planned/status: done/' "$AOS/prompts/tasks/completed/02_t.md" > x && mv x "$AOS/prompts/tasks/completed/02_t.md"
    git add -A "$AOS/prompts"
    if git commit -qm close2 >/dev/null 2>&1; then r2=ok; else r2=refused; fi
    printf '%s/%s' "$r1" "$r2"
  )
  rm -rf "$t"
  [ "$got" = "ok/refused" ] && report ok "pre-commit lints a renamed prompt doc" \
                            || report FAIL "pre-commit lints a renamed prompt doc" "ok/refused (valid move commits, broken move refused)" "${got:-setup failed}"
fi

# --- 5e. attachments under tasks/ are not linted; a code-only commit is quiet --
# Field survey 2026-12 (R3): `case tasks/*` matched tasks/assets/<dir>/notes.md too, so the
# hook blocked attachment commits the full scan never looks at (4 times in a month).
# R4: the "code changed without docs" warning fired on 27% of commits and changed
# nothing (8% follow-up with it, 7% without), so it is gone. The blocking half stays
# checked so a hook that passes everything cannot pass this.
if [ -f "$hook" ] && [ -f "$AOS/scripts/check-prompts.sh" ] && command -v git >/dev/null 2>&1; then
  t=$(mktemp -d) || exit 2
  got=$(
    cd "$t" || exit 9
    git init -q . 2>/dev/null || exit 9
    git config user.email t@t; git config user.name t; git config commit.gpgsign false
    mkdir -p "$AOS/scripts/hooks" "$AOS/prompts/tasks/completed/assets" "$AOS/prompts/tasks/assets/x" "$AOS/prompts/errors/sub"
    cp "$root/$hook" "$AOS/scripts/hooks/pre-commit"; chmod +x "$AOS/scripts/hooks/pre-commit"
    cp "$root/$AOS/scripts/check-prompts.sh" "$AOS/scripts/check-prompts.sh"
    git add -A . && git commit -qm init 2>/dev/null || exit 9
    git config core.hooksPath "$AOS/scripts/hooks"
    # code-only commit first, on a clean index, so a refusal below cannot mask it
    echo x > code.txt; git add code.txt
    out=$(git commit -m code 2>&1)
    if printf '%s' "$out" | grep -qF '[pre-commit][warn]'; then r4=warned; else r4=quiet; fi
    for p in tasks/assets/x/notes.md tasks/assets/notes.md tasks/completed/assets/x.md errors/sub/x.md; do
      echo "no frontmatter" > "$AOS/prompts/$p"
    done
    git add -A "$AOS/prompts"
    if git commit -qm assets >/dev/null 2>&1; then r1=ok; else r1=refused; fi
    echo "no frontmatter" > "$AOS/prompts/tasks/99_x.md"; git add -A "$AOS/prompts"
    if git commit -qm bad >/dev/null 2>&1; then r2=ok; else r2=refused; fi
    git rm -q --cached "$AOS/prompts/tasks/99_x.md"; rm -f "$AOS/prompts/tasks/99_x.md"
    echo "no frontmatter" > "$AOS/prompts/tasks/completed/98_x.md"; git add -A "$AOS/prompts"
    if git commit -qm bad2 >/dev/null 2>&1; then r3=ok; else r3=refused; fi
    git rm -q --cached "$AOS/prompts/tasks/completed/98_x.md"; rm -f "$AOS/prompts/tasks/completed/98_x.md"
    printf '%s/%s/%s/%s' "$r1" "$r2" "$r3" "$r4"
  )
  rm -rf "$t"
  [ "$got" = "ok/refused/refused/quiet" ] && report ok "pre-commit skips tasks/ attachments, still blocks docs, no docs warning" \
    || report FAIL "pre-commit skips tasks/ attachments, still blocks docs, no docs warning" "ok/refused/refused/quiet" "${got:-setup failed}"
fi

# --- 5f. next-id.sh numbers right; the hook refuses a duplicate id ------------
# Field survey 2026-12 (R11): parallel sessions on one tree took the same task number
# (9 docs in 5 installs). The allocator cannot be atomic, so the commit-time check is
# what stops it. "08" and 8 are one id ($((08)) is an octal error, hence awk +0);
# a _ko/.ja translation pair is intended; an old duplicate must not block other work.
NEXTID="$AOS/scripts/next-id.sh"; [ -f "$NEXTID" ] || NEXTID="scripts/next-id.sh"
if [ -f "$NEXTID" ] && [ -f "$hook" ] && [ -f "$AOS/scripts/check-prompts.sh" ] && command -v git >/dev/null 2>&1; then
  t=$(mktemp -d) || exit 2
  got=$(
    cd "$t" || exit 9
    git init -q . 2>/dev/null || exit 9
    git config user.email t@t; git config user.name t; git config commit.gpgsign false
    T="$AOS/prompts/tasks"; E="$AOS/prompts/errors"
    mkdir -p "$AOS/scripts/hooks" "$T/completed" "$E"
    cp "$root/$hook" "$AOS/scripts/hooks/pre-commit"; chmod +x "$AOS/scripts/hooks/pre-commit"
    cp "$root/$AOS/scripts/check-prompts.sh" "$AOS/scripts/check-prompts.sh"
    mk() { printf -- '---\ntype: task\nid: %s\ntitle: t\nstatus: %s\ncreated: 2026-01-01\nupdated: 2026-01-01\ntags: [a]\narea: [meta]\nsummary: s\n---\n# t\n' "$2" "${3:-planned}" > "$T/$1"; }
    nid() { sh "$root/$NEXTID" "$1" 2>/dev/null; echo "$?"; }
    a1=$(nid task | tr '\n' ,); a2=$(nid error | tr '\n' ,)
    mk 08_a.md '"08"'; mk completed/09_b.md '"09"' completed
    a3=$(nid task | tr '\n' ,)
    mk 99_c.md '"99"'; a4=$(nid task | tr '\n' ,)
    printf -- '---\nid: E0013\n---\n' > "$E/E0013_x.md"; a5=$(nid error | tr '\n' ,)
    rm "$E/E0013_x.md"; printf -- '---\nid: ERR-2026-x\n---\n' > "$E/ERR-2026-x.md"; a6=$(nid error | tr '\n' ,)
    rm "$E/ERR-2026-x.md" "$T/99_c.md"
    mk 07_x.md '"07"'; mk completed/07_y.md '"07"' completed    # old duplicate, pre-gate
    git add -A . 2>/dev/null && git commit -qm init 2>/dev/null || exit 9
    git config core.hooksPath "$AOS/scripts/hooks"
    mk 10_d.md 8; git add -A "$AOS" 2>/dev/null                                 # 8 = "08"
    out=$(git commit -m dup 2>&1) && d1=ok || d1=refused
    printf '%s' "$out" | grep -qF "$T/08_a.md" && d2=named || d2=unnamed
    git rm -q --cached "$T/10_d.md"; rm -f "$T/10_d.md"
    mk 11_e.md '"11"'; mk completed/11_e_ko.md '"11"' completed; git add -A "$AOS" 2>/dev/null
    git commit -qm pair >/dev/null 2>&1 && d3=ok || d3=refused
    mk 12_f.md '"12"'; git add -A "$AOS" 2>/dev/null
    git commit -qm other >/dev/null 2>&1 && d4=ok || d4=refused
    printf '%s|%s|%s|%s|%s|%s|%s/%s/%s/%s' "$a1" "$a2" "$a3" "$a4" "$a5" "$a6" "$d1" "$d2" "$d3" "$d4"
  )
  rm -rf "$t"
  want='01,0,|E0001,0,|10,0,|100,0,|E0014,0,|2,|refused/named/ok/ok'
  [ "$got" = "$want" ] && report ok "next-id.sh numbers; hook refuses a duplicate id, allows pairs and old ones" \
    || report FAIL "next-id.sh numbers; hook refuses a duplicate id, allows pairs and old ones" "$want" "${got:-setup failed}"
fi

# --- 5g. lint --report lists closed tasks whose ## Lessons went nowhere -------
# Field survey 2026-12 (R8 B): lessons written in a task body stay outside the index,
# the recurrence count and promotion. Only the fixed heading is read. A comment-only or
# "none" section is empty; a task named in known-risks or an error doc (task: 45,
# "태스크 44", "タスク46") counts as promoted.
if [ -f "$AOS/scripts/check-prompts.sh" ]; then
  t=$(mktemp -d) || exit 2
  got=$(
    cd "$t" || exit 9
    mkdir -p "$AOS/prompts/tasks/completed" "$AOS/prompts/errors" "$AOS/docs"
    mk() { printf -- '---\ntype: task\nid: "%s"\ntitle: t\nstatus: completed\ncreated: 2026-01-01\nupdated: 2026-01-01\ntags: [a, b, c]\narea: [meta]\nsummary: s\n---\n# t\n\n## Lessons\n%s\n\n## Verification\nok\n' "$1" "$2" > "$AOS/prompts/tasks/completed/$1_x.md"; }
    mk 41 '<!-- only the template comment -->'; mk 42 'none'; mk 43 '- trap: foo broke bar'
    mk 44 '- trap'; mk 45 '- trap'; mk 46 '- trap'
    printf '### x\n- 출처: 태스크 44\n' > "$AOS/docs/07_known-risks.md"
    printf -- '---\ntype: error\nid: E0001\ntask: "45"\n---\nsee タスク46\n' > "$AOS/prompts/errors/E0001_x.md"
    sh "$root/$AOS/scripts/check-prompts.sh" --report 2>/dev/null | grep 'Lessons is not promoted' | sed 's|.*/||; s|_x\.md.*||' | tr '\n' ' '
  )
  rm -rf "$t"
  [ "$got" = "43 " ] && report ok "lint --report lists unpromoted ## Lessons only" \
    || report FAIL "lint --report lists unpromoted ## Lessons only" "43" "${got:-none}"
fi

# --- 6. the caller's locale does not change the answer --------------------
# End-to-end, not on the extracted functions: what has to hold is that rank.sh and
# agent-os-health.sh give the same answer no matter what locale the user's shell is
# in. Testing the extracted functions here would pass by construction, because this
# harness pins LC_ALL=C itself.
if [ -f "$AOS/prompts/index.jsonl" ]; then
  q='결과 통과 문의 나 테스트를'
  a=$(LC_ALL=C sh "$RANK" -q "$q" -n 5 2>/dev/null)
  b=$(LC_ALL=ja_JP.UTF-8 sh "$RANK" -q "$q" -n 5 2>/dev/null)
  c=$(LC_ALL=ko_KR.UTF-8 sh "$RANK" -q "$q" -n 5 2>/dev/null)
  if [ "$a" = "$b" ] && [ "$a" = "$c" ]; then
    report ok "rank.sh locale invariance (C / ja_JP.UTF-8 / ko_KR.UTF-8)"
  else
    report FAIL "rank.sh locale invariance" "identical output" "differs by locale"
  fi

  # Every script, byte-for-byte, across locales. reindex.sh is the one that mattered:
  # glob expansion sorts by LC_COLLATE, so two machines produced the same entries in a
  # different ORDER -- and index.jsonl is tracked in most installs, so that is a diff
  # each contributor flips back forever. Ordering bugs do not announce themselves.
  # reindex.sh is compared on the FILE it writes, not on its stdout. Measured
  # 2026-08-18: with reindex's own `export LC_ALL=C` removed -- exactly the regression
  # task 17 fixed -- all four locales printed a byte-identical "reindexed: N entries"
  # line while the index itself split into two orderings (C 1378658922, the rest
  # 2068994880). The check that existed to catch collation drift could not see
  # collation drift, because the only thing it looked at was a message with no
  # ordering in it.
  #
  # It also writes to a temp path now. The old form rewrote the tracked index four
  # times per run, which pulled another session's uncommitted documents into it once
  # and leaves an unknown state if the run is killed midway. A test that mutates what
  # it inspects is not a test.
  if [ -f "$AOS/scripts/reindex.sh" ]; then
    # A tree that changes mid-run makes the four runs incomparable, and the old check
    # called that a locale failure. The slow shell implementation left a window of
    # minutes; the awk rewrite shrank it and did not close it. Notice it, do not guess.
    before=$(find "$AOS/prompts" "$AOS/docs/adr" -name '*.md' 2>/dev/null | sort | cksum)
    ref=""; same=1
    for L in C ja_JP.UTF-8 ko_KR.UTF-8 en_US.UTF-8; do
      o="$PROG.idx"
      AGENT_OS_INDEX_OUT="$o" LC_ALL=$L sh "$AOS/scripts/reindex.sh" >/dev/null 2>&1
      m=$(cksum < "$o" 2>/dev/null)
      rm -f "$o"
      if [ -z "$ref" ]; then ref=$m; elif [ "$m" != "$ref" ]; then same=0; fi
    done
    after=$(find "$AOS/prompts" "$AOS/docs/adr" -name '*.md' 2>/dev/null | sort | cksum)
    if [ "$before" != "$after" ]; then
      report ok "locale-stable index: reindex.sh (skipped -- documents changed mid-run)"
    elif [ "$same" = 1 ]; then
      report ok "locale-stable index: reindex.sh"
    else
      report FAIL "locale-stable index: reindex.sh" "identical index bytes" "order varies by locale"
    fi
  fi

  # The rest only report; stdout is the whole of what they produce.
  for s in check-prompts.sh tags-gap.sh agent-os-compact.sh agent-os-health.sh; do
    [ -f "$AOS/scripts/$s" ] || continue
    ref=""; same=1
    for L in C ja_JP.UTF-8 ko_KR.UTF-8 en_US.UTF-8; do
      m=$(LC_ALL=$L sh "$AOS/scripts/$s" 2>&1 | cksum)
      if [ -z "$ref" ]; then ref=$m; elif [ "$m" != "$ref" ]; then same=0; fi
    done
    [ "$same" = 1 ] && report ok "locale-stable output: $s" \
                    || report FAIL "locale-stable output: $s" "identical" "varies by locale"
  done
else
  [ "$VERBOSE" = 1 ] && printf '  skip  locale invariance (no index; run reindex.sh)\n'
fi

# --- 6b. reindex.sh actually emits the documents that exist -----------------
# The locale check above compares one run against another, so a reindex that emits
# ZERO entries passes it -- identically broken in four locales is still identical.
# Measured 2026-08-18: a printf whose argument list had one fewer value than its
# format string made awk abort per file; reindex reported "0 entries" and this suite
# still said 40 passed. Same shape as E0003/E0004 -- a check that cannot tell a pass
# from a run that did nothing. Count the inputs independently of the parser.
if [ -d "$AOS/prompts" ]; then
  # Decision records live under docs/adr/, not prompts/ -- reindex walks both, so the
  # independent count has to as well. Getting that wrong once made this report 27
  # against 30 and look like a reindex bug rather than a counting bug.
  #
  # `type:` only counts inside the FRONTMATTER. A grep over the whole file also matches
  # the format example in a document that explains what frontmatter looks like, and any
  # install that keeps such a page counted one document more than existed. Reported
  # from an install that has one; this repo does not, which is placement rather than
  # design. The reindex loops skip manual-*.md, so this must too, or the two disagree
  # about what a document is and the comparison stops meaning anything.
  #
  # Still a recursive find rather than reindex's own globs: the whole point of this
  # check is to count the inputs WITHOUT using the indexer, so that "reindex skipped a
  # directory" is a failure it can see. Reusing the globs would make it agree by
  # construction.
  want=$(find "$AOS/prompts" "$AOS/docs/adr" -name '*.md'               -not -name '_TEMPLATE.md' -not -name 'manual-*.md' -not -name 'README.md'               -exec awk '
                FNR == 1        { fm = ($0 == "---"); hit = 0 }
                fm && FNR > 1 && /^---[ 	]*$/ { fm = 0 }
                fm && !hit && /^type:[ 	]*[a-z]/ { print FILENAME; hit = 1 }
              ' {} + 2>/dev/null | wc -l | tr -d ' ')
  sh "$AOS/scripts/reindex.sh" >/dev/null 2>&1
  got=$(wc -l < "$AOS/prompts/index.jsonl" 2>/dev/null | tr -d ' ')
  got=${got:-0}
  if [ "$want" -gt 0 ] && [ "$got" = "$want" ]; then
    report ok "reindex emits one entry per frontmatter doc ($got)"
  else
    report FAIL "reindex emits one entry per frontmatter doc" "$want" "$got"
  fi
  # Every line has to be one object with a path, or downstream reads garbage quietly.
  bad=$(awk 'NF && ($0 !~ /^\{.*"path":"[^"]+".*\}$/) { n++ } END { print n+0 }' "$AOS/prompts/index.jsonl" 2>/dev/null)
  [ "${bad:-1}" = 0 ] && report ok "every index line is one object with a path"                       || report FAIL "every index line is one object with a path" "0 malformed" "$bad malformed"
fi

# --- 6c. values written over several lines reach the index --------------------
# Field survey 2026-12 (R1): get() read one line per key, so a block list became "",
# `summary: >` became ">", a wrapped [a, b, became "a, b," -- 142 docs had an empty
# `files` and `rank.sh -f` never found them. refs came from a grep of key lines only,
# so a block-list related_tasks counted nothing. The referencing doc is 02, AFTER 01 in
# glob order: a pool built while emitting would miss it.
RX="$root/$AOS/scripts/reindex.sh"; [ -f "$RX" ] || RX="$root/scripts/reindex.sh"
HX="$root/$AOS/scripts/agent-os-health.sh"; [ -f "$HX" ] || HX="$root/scripts/agent-os-health.sh"
t=$(mktemp -d) || exit 2
got=$(
  cd "$t" || exit 9
  mkdir -p "$AOS/prompts/tasks" "$AOS/prompts/errors"
  cat > "$AOS/prompts/tasks/01_a.md" <<'EOF'
---
type: task
id: "01"
status: planned
summary: >
  folded one
  two
files:
  - "src/a.sh"
  - src/b.sh  # note
keywords: [alpha, beta,
  [^/]+ gamma]
tags:
  [x, y]
area: [meta] # comment
root_cause: |
  literal one
  literal two
title: plain start
  continues
---
EOF
  # tags below is a one-item single-quoted list on purpose: the quotes come off as
  # double ones do. Task 46 removed the exception that kept them.
  cat > "$AOS/prompts/tasks/02_b.md" <<'EOF'
---
type: task
id: '02'
status: planned
summary: one line, issue #12 stays
files:   # comma separated
keywords:
related_tasks:
  - "01"
tags: ['t']
---
EOF
  i="$AOS/prompts/index.jsonl"
  # health: a hand-written old-style line (block-list files indexed as "") counts as lost
  printf '{"k":"task","id":"01","files":"","kw":"","summary":">","path":"%s"}\n' "$AOS/prompts/tasks/01_a.md" > "$i"
  l1=$(sh "$HX" 2>/dev/null | grep -c 'lost the value')
  sh "$RX" >/dev/null 2>&1
  l2=$(sh "$HX" 2>/dev/null | grep -c 'lost the value')
  a=$(grep '"id":"01"' "$i"); b=$(grep '"id":"02"' "$i")
  r=""
  for want in '"files":"src/a.sh, src/b.sh"' '"summary":"folded one two"' '"kw":"alpha, beta, [^/]+ gamma"' \
              '"tags":"x, y"' '"area":"meta"' '"rc":"literal one literal two"' '"refs":1'; do
    case "$a" in (*"$want"*) ;; (*) r="$r 01:$want" ;; esac
  done
  for want in '"files":""' '"kw":""' '"summary":"one line, issue #12 stays"' '"tags":"t"'; do
    case "$b" in (*"$want"*) ;; (*) r="$r 02:$want" ;; esac
  done
  hit=$(sh "$root/$RANK" -f src/b.sh -n 3 2>/dev/null | grep -c '01_a\.md')
  TG="$root/$AOS/scripts/tags-gap.sh"; [ -f "$TG" ] || TG="$root/scripts/tags-gap.sh"
  case "$(sh "$TG" 2>/dev/null | head -1)" in (*"EMPTY 0 "*) ;; (*) r="$r tags-gap" ;; esac
  printf '%s|%s|%s|%s' "${r:-ok}" "$l1" "$l2" "$hit"
)
rm -rf "$t"
[ "$got" = "ok|1|0|1" ] && report ok "multi-line frontmatter reaches the index, refs, health, rank -f, tags-gap" \
  || report FAIL "multi-line frontmatter reaches the index, refs, health, rank -f, tags-gap" "ok|1|0|1 (fields|lost before|lost after|rank hit)" "${got:-setup failed}"

# --- 6d. recurrence is a count; a list is not ---------------------------------
# The list form (earlier error ids, `recurrence: ["12"]`) was retired in task 47. It had
# been misread both ways: get() peels [ ] and quotes, so ["12"] reached the count as 12
# -- twelve occurrences for one earlier error -- and the template line with its comment
# still on it was a three-item list, rec 3 for an error that happened once (task 46).
# The count is now read from the raw line: a bare number, quotes and a trailing comment
# allowed. Anything else is 1, and check-prompts flags it so it does not pass unseen.
# `"rec":N,"files"` also proves that the retired recof field left the line.
t=$(mktemp -d) || exit 2
mkdir -p "$t/$AOS/prompts/errors"
r=""; n=0; want_flag=""
while IFS='|' read -r val want lint; do
  n=$((n + 1)); f="$AOS/prompts/errors/E$((1000 + n))_r.md"
  printf -- '---\ntype: error\nid: E%s\nrecurrence: %b\nsummary: s\n---\n' "$((1000 + n))" "$val" > "$t/$f"
  case "$(cd "$t" && sh "$RX" --emit "$f" error)" in (*"$want"*) ;; (*) r="$r <$val>" ;; esac
  [ "$lint" = flag ] && want_flag="$want_flag E$((1000 + n))"
done <<'EOF'
["12"]|"rec":1,"files"|flag
[12]|"rec":1,"files"|flag
['12']|"rec":1,"files"|flag
['12', '14']|"rec":1,"files"|flag
["12",]|"rec":1,"files"|flag
["12"]   # the earlier one|"rec":1,"files"|flag
\n  - "12"|"rec":1,"files"|flag
\n  [12]|"rec":1,"files"|flag
12|"rec":12,"files"|ok
1   # times this has bitten, counting the first|"rec":1,"files"|ok
3 \t|"rec":3,"files"|ok
"3"  # quoted, then a comment|"rec":3,"files"|ok
'3'   |"rec":3,"files"|ok
0|"rec":1,"files"|ok
   # none yet|"rec":1,"files"|ok
|"rec":1,"files"|ok
\n- "12"|"rec":1,"files"|flag
\n  # the earlier one\n  - 12|"rec":1,"files"|flag
\n\n  - 12|"rec":1,"files"|flag
EOF
CPX="$root/$AOS/scripts/check-prompts.sh"; [ -f "$CPX" ] || CPX="$root/scripts/check-prompts.sh"
got_flag=$(cd "$t" && sh "$CPX" 2>/dev/null | sed -n 's|.*/E\([0-9]*\)_r\.md : recurrence is not a count.*| E\1|p' | tr -d '\n')
rm -rf "$t"
[ -z "$r" ] && [ "$got_flag" = "$want_flag" ] && report ok "recurrence is a count; a list is not one (index and linter)" \
  || report FAIL "recurrence is a count; a list is not one (index and linter)" "every form; linter flags:$want_flag" "wrong:${r:- none} | flagged:$got_flag"

# --- 7. rank.sh rejects bad option values ---------------------------------
# The option loop shifted 2 for every flag without checking that a value was there.
# `-n` at the end of the line made `shift 2` fail, $# never shrank, and the loop spun
# forever -- a search command that hangs the caller. `-n 0` was worse in the quiet
# way: head -n 0 prints nothing and exits 0, which is byte-identical to "no related
# prior work", and the protocol tells the agent to move on when it sees that. Same
# class as E0003 -- a gate that cannot tell "passed" from "never ran".
#
# macOS has no timeout(1), so the cap is hand-rolled. Whole seconds only: POSIX sleep
# is not required to accept fractions, and the wait only happens when the bug is back.
run_capped() { # $1 = seconds, rest = command; returns 124 if it outlived the cap
  _secs=$1; shift
  "$@" >/dev/null 2>&1 &
  _cp=$!
  _i=0
  while [ "$_i" -lt "$_secs" ]; do
    kill -0 "$_cp" 2>/dev/null || { wait "$_cp"; return $?; }
    sleep 1
    _i=$((_i + 1))
  done
  kill -9 "$_cp" 2>/dev/null
  wait "$_cp" 2>/dev/null
  return 124
}

for bad in "-n:0" "-n:abc" "-n:-3"; do
  flag=${bad%%:*}; val=${bad#*:}
  run_capped 5 sh "$RANK" -q test "$flag" "$val"
  rc=$?
  [ "$rc" = 2 ] && report ok "rank.sh rejects $flag $val" \
                || report FAIL "rank.sh rejects $flag $val" "exit 2" "exit $rc"
done

# Value missing entirely -- this is the one that used to hang.
for flag in -n -q -f -k; do
  run_capped 5 sh "$RANK" -q test "$flag"
  rc=$?
  [ "$rc" = 2 ] && report ok "rank.sh rejects trailing $flag" \
                || report FAIL "rank.sh rejects trailing $flag" "exit 2" \
                       "exit $rc$([ "$rc" = 124 ] && echo ' -- HUNG')"
done

# --- 8. every script rejects an option it does not know ---------------------
# E0003, third occurrence (2026-12-10): `reindex.sh --help` ran a full reindex in
# someone else's working tree. The rule "reject unknown options" was already written
# down; only two scripts obeyed it and this suite only looked at rank.sh. So this is a
# glob, not a list -- a script added later is covered without anyone remembering to.
#
# A script that FAILS this case runs for real, and reindex.sh writes by default, so
# each one is started from an empty directory.
#
# For the same reason only agent-os's own scripts are started. A project keeps scripts
# of its own in both directories, and until 0.11.0 this loop ran them with --bogus (an
# install-owned .agent-os/scripts/*.sh was reported as a FAIL; a top-level scripts/*.sh
# would simply have been executed). Both globs still run in full in the plugin source
# -- the tree that holds this file under scripts/ -- where every script is the plugin's
# own. Anywhere else the top-level scripts/ is not touched and only SHIPPED names are
# started under .agent-os/scripts.
src=0; [ -f "$root/scripts/portability-test.sh" ] && [ -f "$root/scripts/init.sh" ] && src=1
if [ "$src" = 1 ]; then
  miss=""
  for n in $(awk '/^update_scripts\(\)/ { p = 1 } p && /for f in/ { q = 1 }
      q { s = $0; sub(/.*for f in/, "", s); sub(/; *do.*/, "", s); gsub(/\\/, "", s); printf "%s ", s }
      q && /; *do/ { exit }' "$root/scripts/init.sh"); do
    case "$n" in (*.sh) case " $SHIPPED " in (*" $n "*) ;; (*) miss="$miss $n" ;; esac ;; esac
  done
  [ -z "$miss" ] && report ok "SHIPPED names every script init.sh installs" \
                 || report FAIL "SHIPPED names every script init.sh installs" "all of update_scripts" "missing:$miss"
fi
bt=$(mktemp -d) || exit 2
for d in "$AOS/scripts" scripts; do
  [ "$d" = scripts ] && [ "$src" = 0 ] && continue
  for s in "$root/$d"/*.sh; do
    [ -f "$s" ] || continue
    if [ "$src" = 0 ]; then
      case " $SHIPPED " in (*" ${s##*/} "*) ;; (*)
        [ "$VERBOSE" = 1 ] && printf '  skip  %s (not shipped by agent-os; not started)\n' "$d/${s##*/}"
        continue ;;
      esac
    fi
    case "${s##*/}" in
      portability-test.sh) continue ;;  # ponytail: would recurse into itself; its guard is the first thing it runs
      agent-os-notify.sh) continue ;;   # hook entry point: the host owns its argv and a non-zero exit blocks the session
    esac
    (cd "$bt" && run_capped 5 sh "$s" --bogus)
    rc=$?
    [ "$rc" = 2 ] && report ok "$d/${s##*/} rejects --bogus" \
                  || report FAIL "$d/${s##*/} rejects --bogus" "exit 2" "exit $rc"
  done
done
rm -rf "$bt"

# --- verdict --------------------------------------------------------------
if [ "$fail" -gt 0 ]; then
  printf 'portability-test: %d passed, %d FAILED\n' "$pass" "$fail"
  exit 1
fi
printf 'portability-test: %d passed.\n' "$pass"
exit 0
