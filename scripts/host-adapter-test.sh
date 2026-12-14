#!/bin/sh
# Distribution-level fixture for Claude/Codex/ChatGPT host adapters.
# This tests plugin packaging and init migration; it is not copied into target projects.
set -e

root=$(git rev-parse --show-toplevel 2>/dev/null) || \
  root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$root"

[ $# -eq 0 ] || { echo "host-adapter-test.sh: takes no arguments (got $1)" >&2; exit 2; }

fail=0
pass=0
ok() { pass=$((pass + 1)); [ "$1" ] && printf '  ok    %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf '  FAIL  %s\n' "$1"; }

for f in templates/AGENT_PROTOCOL.section.md templates/CLAUDE.section.md templates/AGENTS.section.md; do
  [ -f "$f" ] || bad "missing $f"
done
if [ -f templates/AGENT_PROTOCOL.section.md ] && [ -f templates/CLAUDE.section.md ] && [ -f templates/AGENTS.section.md ]; then
  cmp -s templates/AGENT_PROTOCOL.section.md templates/CLAUDE.section.md \
    && cmp -s templates/AGENT_PROTOCOL.section.md templates/AGENTS.section.md \
    && ok "protocol templates are byte-identical" \
    || bad "protocol template drift (canonical/Claude/AGENTS differ)"
fi

if [ -f CLAUDE.md ] && [ -f AGENTS.md ]; then
  cmp -s CLAUDE.md AGENTS.md && ok "lab CLAUDE.md and AGENTS.md agree" \
                            || bad "lab host guidance drift"
fi

for f in .claude-plugin/plugin.json .codex-plugin/plugin.json .agents/plugins/marketplace.json; do
  [ -f "$f" ] && ok "present: $f" || bad "missing $f"
done

# Parse JSON when a parser is available. The release host should fail loudly on malformed
# manifests, but this fixture remains runnable on minimal POSIX environments too.
if command -v python3 >/dev/null 2>&1; then
  for f in .claude-plugin/plugin.json .codex-plugin/plugin.json .agents/plugins/marketplace.json; do
    if python3 -m json.tool "$f" >/dev/null 2>&1; then ok "valid JSON: $f"; else bad "invalid JSON: $f"; fi
  done
fi

json_value() { # file key; shallow top-level string extractor, sufficient for name/version gate
  sed -n "s/.*\"$2\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" "$1" | head -1
}
if [ -f .claude-plugin/plugin.json ] && [ -f .codex-plugin/plugin.json ]; then
  cn=$(json_value .claude-plugin/plugin.json name); cv=$(json_value .claude-plugin/plugin.json version)
  on=$(json_value .codex-plugin/plugin.json name); ov=$(json_value .codex-plugin/plugin.json version)
  [ -n "$cn" ] && [ "$cn" = "$on" ] && ok "plugin names match ($cn)" || bad "plugin name drift: Claude=$cn OpenAI=$on"
  [ -n "$cv" ] && [ "$cv" = "$ov" ] && ok "plugin versions match ($cv)" || bad "plugin version drift: Claude=$cv OpenAI=$ov"
fi

# Claude slash commands are adapters: frontmatter name + description. Claude auto-memory
# is read only by the harvest command, never by core files
# (ADR-0004, task 43); the pattern is split so this file does not match itself.
for f in commands/*.md; do
  sed -n '2,4p' "$f" | grep -q '^name: ' && sed -n '2,6p' "$f" | grep -q '^description: ' \
    && ok "command frontmatter: $f" || bad "command frontmatter (name/description): $f"
done
[ -f commands/harvest.md ] && grep -q 'Do not edit,' commands/harvest.md \
  && ok "harvest command present and keeps its read-only sentence (wording guard)" || bad "commands/harvest.md missing or lost its read-only rule"
hm='(HOME|~)/\.'"claude"
if grep -rlE "$hm" scripts templates skills hooks .agent-os/scripts 2>/dev/null | grep -q .; then
  bad "core file reads host memory: $(grep -rlE "$hm" scripts templates skills hooks .agent-os/scripts | tr '\n' ' ')"
else ok "no core file reads Claude host memory"; fi

# Both hosts auto-discover hooks/hooks.json by convention. Keep the native manifests thin.
if grep -Eq '"(\./)?hooks/hooks\.json"' .claude-plugin/plugin.json 2>/dev/null; then
  bad "Claude manifest re-declares convention hook"
else
  ok "Claude manifest leaves convention hook implicit"
fi
if grep -Eq '"(\./)?hooks/hooks\.json"' .codex-plugin/plugin.json 2>/dev/null; then
  bad "OpenAI manifest re-declares convention hook"
else
  ok "OpenAI manifest leaves convention hook implicit"
fi

# A SessionStart hook's stdout is parsed as JSON by the host whenever it looks like JSON.
# Printing the "[agent-os] ..." verdict raw reads as a JSON array, so the host rejects the
# hook and drops the nudge -- silently on one host, as a visible failure on the other.
# The contract is therefore: print nothing, or print one valid SessionStart object. E0012.
notify=scripts/agent-os-notify.sh
if [ ! -f "$notify" ]; then
  bad "missing $notify"
elif command -v python3 >/dev/null 2>&1; then
  nt=$(mktemp -d 2>/dev/null || mktemp -d -t aos-notify-test) || exit 2
  # Run as Claude Code does (CLAUDE_PROJECT_DIR = project root), or unset with a cwd.
  nfy() { (cd "$1" && CLAUDE_PROJECT_DIR="$2" sh "$root/$notify") 2>/dev/null || true; }
  says() { printf '%s' "$1" | python3 -c '
import json,sys
h = json.load(sys.stdin)["hookSpecificOutput"]
assert h["hookEventName"] == "SessionStart"
assert sys.argv[1] in h["additionalContext"]
' "$2" >/dev/null 2>&1; }
  # 1. A project that does not use agent-os must produce no output at all.
  [ -z "$(nfy "$nt" "$nt")" ] && ok "notify: silent outside agent-os projects" \
                             || bad "notify spoke in a non-agent-os project"
  # 2. Field survey 2026-12 (R2/R5): notify runs only binary checks, no health. Each
  #    case is one fixable condition, and a clean repo must stay silent.
  p="$nt/p"; mkdir -p "$p"
  if (cd "$p" && git init -q . && git config user.email t@t && git config user.name t \
      && git config commit.gpgsign false) >/dev/null 2>&1 \
     && sh scripts/init.sh --no-eval "$p" >"$nt/init.out" 2>&1 \
     && (cd "$p" && git add -A && git commit -qm init) >/dev/null 2>&1; then
    h=.agent-os/scripts/hooks/pre-commit; i=.agent-os/prompts/index.jsonl
    case "$(cd "$p" && git ls-files -s "$h")" in 100755*) ok "init: new install stages the hook as 100755" ;;
      *) bad "init: new install hook mode is $(cd "$p" && git ls-files -s "$h" | cut -c1-6)" ;; esac
    mkdir -p "$nt/g"
    if (cd "$nt/g" && git init -q . && echo .agent-os/ > .gitignore) >/dev/null 2>&1 \
       && sh scripts/init.sh --no-eval "$nt/g" >/dev/null 2>&1 && [ -f "$nt/g/CLAUDE.md" ] && [ -f "$nt/g/.agent-os/VERSION" ]; then
      ok "init: completes where .agent-os is gitignored"
    else bad "init: scaffold broke where .agent-os is gitignored"; fi
    out=$(nfy "$p" "$p")
    says "$out" "core.hooksPath" && ok "notify: gate off -> SessionStart object naming core.hooksPath" \
                                 || bad "notify: gate off not reported as a valid object: $(printf '%s' "$out" | head -1)"
    (cd "$p" && git config core.hooksPath .agent-os/scripts/hooks)
    out=$(nfy "$p" "$p")
    [ -z "$out" ] && ok "notify: healthy repo is silent" || bad "notify spoke in a healthy repo: $out"
    (cd "$p" && git config --unset core.hooksPath)
    out=$( (cd "$p/.agent-os" && unset CLAUDE_PROJECT_DIR && sh "$root/$notify") 2>/dev/null || true)
    says "$out" "core.hooksPath" && ok "notify: no CLAUDE_PROJECT_DIR, subdirectory -> still finds the root" \
                                 || bad "notify lost the root from a subdirectory: $out"
    (cd "$p" && git config core.hooksPath .agent-os/scripts/hooks)
    (cd "$p" && git update-index --chmod=-x "$h")
    out=$(nfy "$p" "$p")
    says "$out" "update-index --chmod=+x" && says "$out" "chmod +x" && ok "notify: hook stored 100644 -> chmod + update-index" \
                                          || bad "notify missed a 100644 hook: $out"
    (cd "$p" && git update-index --chmod=+x "$h")
    mv "$p/$i" "$nt/idx"
    out=$(nfy "$p" "$p")
    says "$out" "reindex.sh" && ok "notify: no index -> reindex" || bad "notify missed a missing index: $out"
    mv "$nt/idx" "$p/$i"
    sleep 1  # bash 3.2 (macOS sh) -nt compares whole seconds
    cp "$p/.agent-os/prompts/tasks/_TEMPLATE.md" "$p/.agent-os/prompts/tasks/01_new.md"
    touch "$p/.agent-os/prompts/tasks/01_new.md"
    out=$(nfy "$p" "$p")
    hl=$( (cd "$p" && sh .agent-os/scripts/agent-os-health.sh --oneline) 2>/dev/null || true)
    says "$out" "stale" && ok "notify: uncommitted doc newer than the index -> stale" || bad "notify missed a stale index: $out"
    case "$hl" in *"index stale"*) ok "health agrees: index stale" ;; *) bad "health disagrees with notify on staleness: $hl" ;; esac
    rm -f "$p/.agent-os/prompts/tasks/01_new.md"
    # A clone writes docs AFTER the committed index; that is not staleness.
    git clone -q "$p" "$nt/c" 2>/dev/null
    (cd "$nt/c" && git config core.hooksPath .agent-os/scripts/hooks)
    out=$(nfy "$nt/c" "$nt/c")
    hl=$( (cd "$nt/c" && sh .agent-os/scripts/agent-os-health.sh --oneline) 2>/dev/null || true)
    [ -z "$out" ] && ok "notify: fresh clone is silent (no checkout-order staleness)" || bad "notify spoke on a fresh clone: $out"
    case "$hl" in *"index stale"*) bad "health calls a fresh clone stale: $hl" ;; *) ok "health agrees: fresh clone not stale" ;; esac
    # Changes a doc's own mtime does not show (R15 re-measure): a move to completed/ keeps
    # the mtime, a delete leaves no file, a copied-in doc can carry an old mtime. Each is
    # checked with a committed index (clone c) and without git (n).
    c="$nt/c"; T=.agent-os/prompts/tasks
    sed 's/^id: .*/id: "02"/' "$c/$T/_TEMPLATE.md" > "$c/$T/02_a.md"
    sed 's/^id: .*/id: "03"/' "$c/$T/_TEMPLATE.md" > "$c/$T/03_b.md"
    (cd "$c" && sh .agent-os/scripts/reindex.sh && git add -A && git commit -qm docs) >/dev/null 2>&1 || true
    mkdir -p "$nt/n2" && cp -r "$c/.agent-os" "$nt/n2/"
    for w in move delete oldadd; do
      for r in "$c" "$nt/n2"; do
        (cd "$r" && sh .agent-os/scripts/reindex.sh) >/dev/null 2>&1 || true; sleep 1
        says "$(nfy "$r" "$r")" "stale" && bad "notify: stale right after reindex ($w, $r)"
        case $w in
          move) mkdir -p "$r/$T/completed"; mv "$r/$T/02_a.md" "$r/$T/completed/02_a.md" ;;
          delete) rm -f "$r/$T/03_b.md" ;;
          oldadd) sed 's/^id: .*/id: "04"/' "$r/$T/_TEMPLATE.md" > "$r/$T/04_c.md"; touch -t 202001010000 "$r/$T/04_c.md" ;;
        esac
        out=$(nfy "$r" "$r")
        hl=$( (cd "$r" && sh .agent-os/scripts/agent-os-health.sh --oneline) 2>/dev/null || true)
        k=$([ "$r" = "$c" ] && echo tracked || echo no-git)
        says "$out" "stale" && ok "notify: $w ($k) -> stale" || bad "notify missed a $w ($k): $out"
        case "$hl" in *"index stale"*) ok "health: $w ($k) -> stale" ;; *) bad "health missed a $w ($k): $hl" ;; esac
      done
    done
    # .agent-os without git: no gate to check, so no gate message (global config is not this repo's).
    mkdir -p "$nt/n"; cp -r "$p/.agent-os" "$nt/n/"
    out=$(nfy "$nt/n" "$nt/n")
    case "$out" in *hooksPath*|*executable*) bad "notify reported a gate outside a git repo: $out" ;;
                   *) ok "notify: no git -> no gate message" ;; esac
  else
    bad "notify fixture could not scaffold: $(head -1 "$nt/init.out")"
  fi
  rm -rf "$nt"
fi

for s in agent-os agent-os-init agent-os-archive task-scan error-check error-log; do
  f="skills/$s/SKILL.md"
  if [ ! -f "$f" ]; then bad "missing $f"; continue; fi
  grep -q '^name:' "$f" && grep -q '^description:' "$f" \
    && ok "skill metadata: $s" || bad "skill metadata missing: $s"
done

# Fresh scaffold + update/migration fixture using the real distribution files.
t=$(mktemp -d 2>/dev/null || mktemp -d -t aos-host-test) || exit 2
trap 'rm -rf "$t"' EXIT INT TERM
mkdir -p "$t/project"
if sh scripts/init.sh --no-eval "$t/project" >"$t/fresh.out" 2>&1; then
  [ -f "$t/project/CLAUDE.md" ] && [ -f "$t/project/AGENTS.md" ] \
    && ok "fresh init creates both host guidance files" \
    || bad "fresh init missed CLAUDE.md or AGENTS.md"
  cmp -s "$t/project/CLAUDE.md" "$t/project/AGENTS.md" \
    && ok "fresh host guidance is identical" || bad "fresh host guidance differs"
else
  bad "fresh init failed: $(head -1 "$t/fresh.out")"
fi

if [ -f "$t/project/CLAUDE.md" ] && [ -f "$t/project/AGENTS.md" ]; then
  { printf 'CLAUDE-BEFORE\n'; cat "$t/project/CLAUDE.md"; printf 'CLAUDE-AFTER\n'; } > "$t/c" && mv "$t/c" "$t/project/CLAUDE.md"
  { printf 'AGENTS-BEFORE\n'; cat "$t/project/AGENTS.md"; printf 'AGENTS-AFTER\n'; } > "$t/a" && mv "$t/a" "$t/project/AGENTS.md"
  # Make the existing blocks stale without touching text outside them.
  sed 's/## Agent Operating Protocol (agent-os)/## Old Agent Protocol/' "$t/project/CLAUDE.md" > "$t/c" && mv "$t/c" "$t/project/CLAUDE.md"
  sed 's/## Agent Operating Protocol (agent-os)/## Old Agent Protocol/' "$t/project/AGENTS.md" > "$t/a" && mv "$t/a" "$t/project/AGENTS.md"
  if sh scripts/init.sh --update "$t/project" >"$t/update.out" 2>&1; then
    grep -q '^CLAUDE-BEFORE$' "$t/project/CLAUDE.md" && grep -q '^CLAUDE-AFTER$' "$t/project/CLAUDE.md" \
      && grep -q '^## Agent Operating Protocol (agent-os)$' "$t/project/CLAUDE.md" \
      && ok "update preserves CLAUDE outside text" || bad "CLAUDE outside text changed"
    grep -q '^AGENTS-BEFORE$' "$t/project/AGENTS.md" && grep -q '^AGENTS-AFTER$' "$t/project/AGENTS.md" \
      && grep -q '^## Agent Operating Protocol (agent-os)$' "$t/project/AGENTS.md" \
      && ok "update preserves AGENTS outside text" || bad "AGENTS outside text changed"
  else
    bad "update fixture failed: $(head -1 "$t/update.out")"
  fi

  rm -f "$t/project/AGENTS.md"
  sh scripts/init.sh --update "$t/project" >"$t/migrate.out" 2>&1 \
    && [ -f "$t/project/AGENTS.md" ] \
    && ok "update migrates Claude-only install with AGENTS.md" \
    || bad "Claude-only migration did not create AGENTS.md"

  cp "$t/project/CLAUDE.md" "$t/claude.before"
  printf '%s\n' '<!-- agent-os:begin -->' 'broken' > "$t/project/AGENTS.md"
  if sh scripts/init.sh --update "$t/project" >"$t/bad.out" 2>&1; then
    bad "malformed AGENTS markers were accepted"
  else
    cmp -s "$t/project/CLAUDE.md" "$t/claude.before" \
      && ok "malformed host file aborts before partial write" \
      || bad "malformed AGENTS caused partial CLAUDE update"
  fi
fi

# --update keeps a locally edited script (field survey 2026-12, R10): it overwrites
# only versions listed in scripts/known-hashes.txt, and VERSION is the manifest version.
hs() { tr -d '\r' < "$1" | cksum | awk '{ print $1, $2 }'; }
nf=0
for f in check-prompts.sh reindex.sh rank.sh tags-gap.sh bare-test.md agent-os-compact.sh \
         agent-os-health.sh portability-test.sh next-id.sh pre-commit; do
  grep -qxF "$f $(hs "scripts/$f")" scripts/known-hashes.txt 2>/dev/null || { nf=$((nf + 1)); bad "known-hashes.txt lacks the shipped $f -- run: sh scripts/gen-known-hashes.sh"; }
done
[ "$nf" -eq 0 ] && ok "known-hashes.txt lists every shipped script"
if [ -f "$t/project/.agent-os/scripts/rank.sh" ]; then
  cp "$t/project/CLAUDE.md" "$t/project/AGENTS.md"   # the case above left it malformed
  r="$t/project/.agent-os/scripts/rank.sh"
  upd() { sh scripts/init.sh --update "$@" "$t/project" 2>&1 | grep 'scripts/rank\.sh' | cut -c1-6 | tr -d ' '; }
  old=$(git log --format=%H -n 2 -- scripts/rank.sh 2>/dev/null | sed -n 2p)
  if [ -n "$old" ] && git show "$old:scripts/rank.sh" > "$r" 2>/dev/null && ! cmp -s "$r" scripts/rank.sh; then
    [ "$(upd)" = UPDATE ] && ok "update replaces an older released script" || bad "update did not replace an older released script"
  fi
  sed 's/$/\r/' scripts/rank.sh > "$r"
  [ "$(upd)" = UPDATE ] && ok "update replaces a CRLF copy of a released script" || bad "update kept a CRLF copy of a released script"
  { cat scripts/rank.sh; echo "# local edit"; } > "$r"
  [ "$(upd)" = KEPT ] && tail -1 "$r" | grep -q '^# local edit$' \
    && ok "update keeps a locally edited script (KEPT)" || bad "update overwrote a locally edited script"
  [ "$(upd --force)" = UPDATE ] && cmp -s "$r" scripts/rank.sh \
    && ok "update --force overwrites a local edit" || bad "update --force did not overwrite"
  # R8: the closing rule points at ## Lessons, and --update adds that section to an
  # installed task template, once, right before ## Verification.
  tt="$t/project/.agent-os/prompts/tasks/_TEMPLATE.md"
  grep -v '^## Lessons' "$tt" | grep -v 'trap you hit here' | grep -v 'or bump the error doc with the same root cause' > "$t/tt" && mv "$t/tt" "$tt"
  sh scripts/init.sh --update "$t/project" >/dev/null 2>&1 || true
  sh scripts/init.sh --update "$t/project" >/dev/null 2>&1 || true
  [ "$(grep -c '^## Lessons' "$tt")" = 1 ] && [ "$(grep '^## ' "$tt" | grep -A1 '^## Lessons' | tail -1)" = "## Verification" ] \
    && ok "update adds ## Lessons once, before ## Verification" || bad "update ## Lessons: $(grep -n '^## ' "$tt" | tr '\n' ' ')"
  awk '/^### Closing/,/^### Keeping/' templates/AGENT_PROTOCOL.section.md | grep -q 'Lessons.*07_known-risks' \
    && ok "protocol Closing names ## Lessons and known-risks" || bad "protocol Closing lost the lessons rule"
  # A CLAUDE.md that only imports AGENTS.md has no block of its own: --update must
  # update AGENTS.md and leave the stub alone, not abort on 0 markers (2 installs).
  cp "$t/project/CLAUDE.md" "$t/claude.bak"; printf '@AGENTS.md\n' > "$t/project/CLAUDE.md"
  out=$(sh scripts/init.sh --update "$t/project" 2>&1) && [ "$(cat "$t/project/CLAUDE.md")" = "@AGENTS.md" ] \
    && case "$out" in *"UPDATE AGENTS.md"*|*"AGENTS.md"*) true ;; *) false ;; esac \
    && ok "update: @AGENTS.md stub CLAUDE.md is skipped, not an abort" || bad "update on @-import stub: $(printf '%s' "$out" | grep -m1 -E 'ABORT|CLAUDE')"
  cp "$t/claude.bak" "$t/project/CLAUDE.md"
  # Task 47. The block backup (.aos-prevblock, written when git cannot give the old block
  # back) was overwritten by the next such update and deleted by one that found the block
  # current. Every earlier backup must survive -- also across an update that finds the block
  # current -- and a block already saved adds no file.
  pb="$t/project/CLAUDE.md.aos-prevblock"; rm -f "$t/project/"*.aos-prevblock*
  staleblk() { sed "s/## Agent Operating Protocol (agent-os)/## $1/" "$t/claude.bak" > "$t/project/CLAUDE.md"
               sh scripts/init.sh --update "$t/project" >/dev/null 2>&1 || true; }
  staleblk "Edit A"; staleblk "Edit B"; sh scripts/init.sh --update "$t/project" >/dev/null 2>&1 || true
  staleblk "Edit C"; staleblk "Edit A"
  grep -q '^## Edit A$' "$pb" && grep -q '^## Edit B$' "$pb.2" && grep -q '^## Edit C$' "$pb.3" && [ ! -e "$pb.4" ] \
    && ok "update keeps every earlier .aos-prevblock (.2, .3 ...; a repeat adds none)" \
    || bad "update .aos-prevblock: $(ls "$t/project" | grep aos-prevblock | tr '\n' ' ')"
  rm -f "$t/project/"*.aos-prevblock*; cp "$t/claude.bak" "$t/project/CLAUDE.md"
  # Task 47: --update removes the retired recurrence list form from an installed error
  # template (CRLF too) and leaves the rest of it as shipped.
  et="$t/project/.agent-os/prompts/errors/_TEMPLATE.md"
  awk '{ printf "%s\r\n", $0 } /Bump it on every recurrence\.$/ {
         printf "%s\r\n", "                        # Alternative form, where the value carries more than a count: list the"
         printf "%s\r\n", "                        # earlier error ids this one repeats, e.g. [\"12\", \"14\"]." }' \
    templates/prompts/errors/_TEMPLATE.md > "$et"
  sh scripts/init.sh --update "$t/project" >/dev/null 2>&1 || true
  [ "$(tr -d '\r' < "$et" | cksum)" = "$(cksum < templates/prompts/errors/_TEMPLATE.md)" ] \
    && ok "update removes the retired recurrence list form from an installed error template" \
    || bad "update left the error template as: $(grep -c 'Alternative form' "$et") list-form line(s), $(tr -d '\r' < "$et" | diff - templates/prompts/errors/_TEMPLATE.md | grep -c '^[<>]') line(s) off"
  # Task 47: --update rebuilds an existing index, so a change in what it holds (recof left
  # it) is part of the update rather than of the project's next commit.
  ix="$t/project/.agent-os/prompts/index.jsonl"; printf '{"k":"stale"}\n' > "$ix"
  sh scripts/init.sh --update "$t/project" >/dev/null 2>&1 || true
  [ -f "$ix" ] && ! grep -q '"stale"' "$ix" && ok "update rebuilds the index" || bad "update left the index as it was"
  # VERSION: the manifest version; +hash only where the plugin dir is a checkout root.
  want=$(sed -n 's/^[[:space:]]*"version":[[:space:]]*"\([^"]*\)".*/\1/p' .claude-plugin/plugin.json | head -1)
  mkdir -p "$t/plug" "$t/vp"
  cp -r scripts templates .claude-plugin .codex-plugin "$t/plug/" 2>/dev/null || true
  sh "$t/plug/scripts/init.sh" --no-eval "$t/vp" >/dev/null 2>&1 || true
  [ "$(cat "$t/vp/.agent-os/VERSION" 2>/dev/null)" = "$want" ] && ok "VERSION outside git = manifest version ($want)" \
    || bad "VERSION outside git: $(cat "$t/vp/.agent-os/VERSION" 2>/dev/null) (want $want)"
  sh scripts/init.sh --update "$t/project" >/dev/null 2>&1 || true
  if pre=$(git rev-parse --show-prefix 2>/dev/null) && [ -z "$pre" ] && sha=$(git rev-parse --short HEAD 2>/dev/null); then want="$want+$sha"; fi
  [ "$(cat "$t/project/.agent-os/VERSION")" = "$want" ] && ok "VERSION here = $want" \
    || bad "VERSION here: $(cat "$t/project/.agent-os/VERSION") (want $want)"
fi

# --- command guard example (task 42): docs/examples/command-guard.* ----------------
# The guard gets the hook's stdin JSON. block = exit 2, the rule line on stderr, nothing
# on stdout; pass = exit 0 and silent. Without the example every case here fails.
G=docs/examples/command-guard.sh
gl=""
gcase() { # label want(block|pass) json
  if [ ! -f "$G" ]; then bad "command guard $1: $G missing"; return 0; fi
  printf '%s' "$3" > "$t/g.json"
  if [ -n "$gl" ]; then grc=0; LC_ALL=$gl sh "$G" < "$t/g.json" > "$t/g.out" 2> "$t/g.err" || grc=$?
  else grc=0; sh "$G" < "$t/g.json" > "$t/g.out" 2> "$t/g.err" || grc=$?; fi
  case "$2:$grc" in
    block:2) if grep -q 'without `--profile`' "$t/g.err" && [ ! -s "$t/g.out" ]; then ok "command guard $1"
             else bad "command guard $1: blocked without the rule line"; fi ;;
    pass:0)  if [ ! -s "$t/g.out" ] && [ ! -s "$t/g.err" ]; then ok "command guard $1"
             else bad "command guard $1: passed but printed"; fi ;;
    *) bad "command guard $1: want $2, exit $grc" ;;
  esac
}
gj() { printf '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"%s","description":"%s"}}' "$1" "$2"; }
gcase "01 no flag blocks"                block "$(gj 'aws s3 ls' 'list buckets')"
gcase "02 flag passes"                   pass  "$(gj 'aws s3 ls --profile dev' 'list buckets')"
gcase "03 flag only in description"      block "$(gj 'aws s3 ls' 'list with --profile dev')"
gcase "04 escaped quote, flag after it"  pass  "$(gj 'aws s3 ls --query \"a\" --profile dev' 'q')"
gcase "05a other command"                pass  "$(gj 'ls -la' 'list')"
gcase "05b target name as an argument"    pass  "$(gj 'echo aws' 'say it')"
gcase "07 after cd &&"                   block "$(gj 'cd . && aws s3 ls' 'x')"
gcase "08 after VAR=value"               block "$(gj 'FOO=1 aws s3 ls' 'x')"
gcase "09 second line"                   block "$(gj 'echo hi\naws s3 ls' 'x')"
gcase "10 command ends in a backslash"   block "$(gj 'aws s3 ls \\' 'aws s3 ls --profile dev')"
gl=C.UTF-8
gcase "11a Korean/Japanese, UTF-8 locale" block "$(gj 'aws s3 ls s3://버킷/日本語' 'x')"
gcase "11b same with the flag"           pass  "$(gj 'aws s3 ls s3://버킷/日本語 --profile dev' 'x')"
gl=""
gcase "12 | inside quotes"               pass  "$(gj 'aws s3 ls --query \"a | b\" --profile dev' 'x')"
gcase "13 command key quoted in description" block \
  '{"tool_name":"Bash","tool_input":{"description":"run {\"command\": \"aws s3 ls --profile dev\"}","command":"aws s3 ls"}}'
gcase "14 second call lacks the flag"    block "$(gj 'aws s3 ls --profile dev && aws s3 ls' 'x')"
gcase "15 --profile=value"               pass  "$(gj 'aws s3 ls --profile=dev' 'x')"
gcase "16a broken JSON opens"            pass  '{"tool_input":{"command":"aws s3 ls'
gcase "16b no command key opens"         pass  '{"tool_name":"Edit","tool_input":{"file_path":"a.txt"}}'
gcase "17 2>&1 is not a separator"       pass  "$(gj 'aws s3 ls 2>&1 --profile dev' 'x')"
# Each separator and rule below is one a plausible edit could drop (review of task 42).
gcase "18 after a pipe"                  block "$(gj 'echo x | aws s3 ls' 'x')"
gcase "19 after ;"                       block "$(gj 'echo x; aws s3 ls' 'x')"
gcase "20 in a subshell"                 block "$(gj '(aws s3 ls)' 'x')"
gcase "21 with a path"                   block "$(gj '/usr/local/bin/aws s3 ls' 'x')"
gcase "22 top-level command key ignored" block \
  '{"command":"aws s3 ls --profile dev","tool_input":{"command":"aws s3 ls"}}'
gcase "23 | inside single quotes"        pass  "$(gj "aws s3 ls --query 'a | b' --profile dev" 'x')"
gcase "24 backslash-newline joins lines" block "$(gj 'cd x && \\\n  aws s3 ls' 'x')"
gcase "25 flag on a continued line"      pass  "$(gj 'aws s3 ls \\\n--profile dev' 'x')"
gcase "26 flag only in a comment"        block "$(gj 'aws s3 ls # --profile dev' 'x')"
gcase "27 quote inside a comment"        block "$(gj "# what's there\\naws s3 ls" 'x')"
gcase "28 behind sudo"                   block "$(gj 'sudo aws s3 ls' 'x')"
gcase "29 behind xargs"                  block "$(gj 'echo b | xargs -n 1 aws s3 rm' 'x')"
gcase "30 behind timeout, with the flag" pass  "$(gj 'timeout 30 aws s3 ls --profile dev' 'x')"
gcase "31 odd escaped quote before command" block \
  '{"tool_input":{"description":"say \"hi","command":"aws s3 ls"}}'
# 06: the settings fragment is JSON and filters with `if`.
GS=docs/examples/command-guard.settings.json
if [ ! -f "$GS" ]; then bad "command guard 06: $GS missing"
elif python3 -c 1 >/dev/null 2>&1; then
  python3 -c 'import json,sys; h=json.load(open(sys.argv[1]))["hooks"]["PreToolUse"][0]["hooks"][0]; sys.exit(0 if h.get("if") and "command-guard.sh" in h["command"] else 1)' "$GS" \
    && ok "command guard 06 settings fragment" || bad "command guard 06: settings fragment is not valid JSON with an if"
else
  grep -q '"if"' "$GS" && grep -q 'command-guard.sh' "$GS" && ok "command guard 06 settings fragment (grep)" \
    || bad "command guard 06: settings fragment lacks if or command"
fi

# portability-test at an install judges -- and RUNS -- only what agent-os ships. A script
# that fails its unknown-option case runs for real, so a project's own scripts under
# .agent-os/scripts or a top-level scripts/ must never be started by the suite.
ow="$t/own"
if mkdir -p "$ow" && (cd "$ow" && git init -q) && sh scripts/init.sh --no-eval "$ow" >/dev/null 2>&1; then
  mkdir -p "$ow/scripts"
  for f in "$ow/.agent-os/scripts/own.sh" "$ow/scripts/deploy.sh"; do
    printf '#!/bin/sh\necho ran >> "%s/ran"\n' "$ow" > "$f"
  done
  out=$(cd "$ow" && sh .agent-os/scripts/portability-test.sh 2>&1) || true
  if [ -f "$ow/ran" ]; then
    bad "portability-test ran $(wc -l < "$ow/ran" | tr -d ' ') project-owned script(s) at an install"
  elif printf '%s' "$out" | grep -q 'FAIL.*\(own\|deploy\)\.sh'; then
    bad "portability-test judged a project-owned script: $(printf '%s' "$out" | grep 'FAIL.*\(own\|deploy\)\.sh' | head -1)"
  else
    ok "portability-test leaves project-owned scripts alone"
  fi
else
  bad "own-script fixture: could not build an install"
fi

# BSD sed (macOS) has no bare -i: GNU reads the next word as the script, BSD as a backup
# suffix. The suites ran green on Windows and Linux while this one died on a Mac.
si=$(grep -n 'sed [-]i' scripts/*.sh scripts/pre-commit docs/examples/*.sh 2>/dev/null | head -3)
[ -z "$si" ] && ok "no in-place sed in shipped or test scripts" || bad "sed in-place is not portable to BSD sed: $si"

rm -rf "$t"; trap - EXIT INT TERM

if [ "$fail" -gt 0 ]; then
  printf 'host-adapter-test: %s passed, %s failed\n' "$pass" "$fail"
  exit 1
fi
printf 'host-adapter-test: %s passed\n' "$pass"
