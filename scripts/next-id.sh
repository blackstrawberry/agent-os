#!/bin/sh
# Print the next free task or error number. Run it instead of eyeballing `ls`.
#
#   sh .agent-os/scripts/next-id.sh task     # -> 37
#   sh .agent-os/scripts/next-id.sh error    # -> E0014
#
# A number is taken if a file name OR a frontmatter `id:` holds it -- a file renamed
# without its id still reserves the old number (an install learned this the hard way).
# tasks/, tasks/completed/ and tasks/superseded/ all count.
#
# THIS DOES NOT MAKE THE NUMBER YOURS. Parallel sessions share one working tree, and
# nothing a shell script does between reading the max and writing the file is atomic.
# What catches a collision is the commit-time duplicate check in check-prompts.sh,
# which sees the other session's file once it is on disk. Field survey 2026-12, R11.
#
# Error ids other than E#### (e.g. ERR-<date>-<slug>) are not numbered; this says so
# and exits 2 rather than inventing a scheme.
export LC_ALL=C

AOS=".agent-os"
case "${1-}" in
  task|error) KIND=$1 ;;
  *) echo "usage: next-id.sh task|error" >&2; exit 2 ;;
esac
[ $# -eq 1 ] || { echo "next-id.sh: takes exactly one argument" >&2; exit 2; }

root=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
cd "$root" || exit 2

if [ "$KIND" = task ]; then
  set -- "$AOS"/prompts/tasks/*.md "$AOS"/prompts/tasks/completed/*.md "$AOS"/prompts/tasks/superseded/*.md
else
  set -- "$AOS"/prompts/errors/*.md
fi

# One awk: number from the file name and from the frontmatter id, keep the max and
# the widest zero-padded width seen. Arithmetic in awk, not $(( )): "08" is octal there.
printf '%s\n' "$@" | awk -v kind="$KIND" '
function take(s) {
  if (s !~ /^[0-9]+$/) return
  if (s + 0 > max) max = s + 0
  if (length(s) > width) width = length(s)
}
{
  f = $0
  if (f ~ /\*/) next                                  # unmatched glob
  b = f; sub(/.*\//, "", b)
  if (b == "_TEMPLATE.md" || b ~ /^manual-/ || b == "README.md") next
  if (kind == "task") {
    if (match(b, /^[0-9]+/)) take(substr(b, 1, RLENGTH))
  } else {
    if (match(b, /^E[0-9]+/)) take(substr(b, 2, RLENGTH - 1)); else other++
  }
  while ((getline line < f) > 0) {
    gsub(/\r/, "", line)
    if (++ln == 1 && line != "---") break
    if (ln > 1 && line ~ /^---/) break
    if (line ~ /^id:/) {
      v = line; sub(/^id:[ \t]*/, "", v); sub(/[ \t]*(#.*)?$/, "", v); gsub(/"/, "", v)
      if (kind == "task") take(v)
      else if (v ~ /^E[0-9]+$/) take(substr(v, 2))
    }
  }
  close(f); ln = 0
}
END {   # BSD awk has no %*d, so the width goes into the format string
  if (kind == "error" && other > 0 && max == 0) {
    print "next-id.sh: error ids here are not E#### -- not numbered" > "/dev/stderr"; exit 2
  }
  if (kind == "task") { if (width < 2) width = 2; printf("%0" width "d\n", max + 1) }
  else                { if (width < 4) width = 4; printf("E%0" width "d\n", max + 1) }
}'
