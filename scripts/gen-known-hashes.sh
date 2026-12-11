#!/bin/sh
# Regenerate scripts/known-hashes.txt: every version of every script that
# `init.sh --update` replaces, as ever committed in this repository, plus the
# working-tree copy. init.sh overwrites an installed script only when its hash is
# in this list; anything else is a local edit and is KEPT (field survey 2026-12, R10).
#
#   sh scripts/gen-known-hashes.sh            # rewrite scripts/known-hashes.txt
#   sh scripts/gen-known-hashes.sh <file>     # write elsewhere (release check)
#
# Hash = `tr -d '\r' | cksum` (CRC and length): POSIX, so init.sh can check it where
# git is absent, and CRLF checkouts hash the same as LF. Both historical paths count:
# scripts/<f> and .agent-os/scripts/<f> (hooks/pre-commit for the hook).
# Runs only in the lab (needs its history); slow is fine, it runs per release.
export LC_ALL=C
root=$(git rev-parse --show-toplevel) || exit 2
cd "$root" || exit 2
out=${1:-scripts/known-hashes.txt}
[ $# -le 1 ] || { echo "gen-known-hashes.sh: at most one argument" >&2; exit 2; }
case "$out" in -*) echo "gen-known-hashes.sh: unknown option $out" >&2; exit 2 ;; esac

# The file list is init.sh's own, so a script added there is covered automatically.
names=$(awk '/^update_scripts\(\)/ { p = 1 } p && /for f in/ { q = 1 }
  q { s = $0; sub(/.*for f in/, "", s); sub(/; *do.*/, "", s); gsub(/\\/, "", s); printf "%s ", s }
  q && /; *do/ { exit }' scripts/init.sh)
[ -n "$names" ] || { echo "gen-known-hashes.sh: no file list in init.sh update_scripts" >&2; exit 2; }

h() { tr -d '\r' | cksum | awk '{ print $1, $2 }'; }
tmp=$(mktemp) || exit 2
for n in $names pre-commit; do
  if [ "$n" = pre-commit ]; then set -- scripts/pre-commit .agent-os/scripts/hooks/pre-commit
  else set -- "scripts/$n" ".agent-os/scripts/$n"; fi
  for p in "$@"; do
    for c in $(git log --all --format=%H -- "$p"); do
      git cat-file -e "$c:$p" 2>/dev/null || continue     # the commit that deleted it
      echo "$n $(git show "$c:$p" | h)"
    done
    [ -f "$p" ] && echo "$n $(h < "$p")"
  done
done | sort -u > "$tmp"
mv "$tmp" "$out"
echo "wrote $out ($(wc -l < "$out" | tr -d ' ') hashes)"
