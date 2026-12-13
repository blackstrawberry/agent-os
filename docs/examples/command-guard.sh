#!/bin/sh
# agent-os example: a PreToolUse command guard for Claude Code.
#
# Blocks a Bash call that runs GUARD_CMD without GUARD_REQUIRE, e.g. `aws` without
# `--profile`. Copy this file to .claude/hooks/command-guard.sh, set the three values
# below, and wire it with command-guard.settings.json. Guide: docs/GUIDE.md
# "Command guards".
#
# It catches a model that forgets a flag. It is not a security boundary: `bash -c "..."`,
# backticks, an absolute path the hook's `if` pattern does not match, and a guard that
# times out all let the command run (measured in agent-os task 42). After editing this
# file, try the command once with and once without the flag: where `sh` is dash, a
# syntax error here makes `sh` exit 2 and blocks every matching call.
#
# POSIX sh + one awk. No jq, no node.

GUARD_CMD='aws'            # the command to watch (matched as a command, not as an argument)
GUARD_REQUIRE='--profile'  # the word it must carry (`--profile x` or `--profile=x`)
GUARD_WHY='the default AWS profile is production. See 07_known-risks.md "AWS profile".'
# (no single quote inside these values -- it ends the string and breaks the script)

# Verdict from awk: one word on stdout. Anything else -- awk failed, no command in the
# input -- lets the command run. A guard that blocks everything when it breaks gets
# switched off, and then it catches nothing.
verdict=$(GUARD_CMD=$GUARD_CMD GUARD_REQUIRE=$GUARD_REQUIRE LC_ALL=C awk '
BEGIN { RS = "\001" }   # read all of stdin as one record
{ json = json $0 }
END {
  cmd = extract(json)
  if (cmd == "") { print "none"; exit 0 }
  print (violates(cmd) ? "block" : "pass")
}

# tool_input.command from the hook JSON. Walks the text tracking strings, so a
# "command" inside another value (a description quoting JSON) is not a key.
function extract(s,   n, i, c, tok, instr, esc, stack, depth, key, want, prev) {
  n = length(s); depth = 0; instr = 0; key = ""; prev = ""
  for (i = 1; i <= n; i++) {
    c = substr(s, i, 1)
    if (instr) {
      if (esc) { tok = tok "\\" c; esc = 0; continue }
      if (c == "\\") { esc = 1; continue }
      if (c == "\"") { instr = 0; prev = tok; continue }
      tok = tok c; continue
    }
    if (c == "\"") {
      if (want) return unescape(readstr(s, i))
      instr = 1; tok = ""; continue
    }
    if (c == ":") { key = prev; want = (key == "command" && depth >= 2 && stack[depth] == "tool_input"); continue }
    if (c == "{") { depth++; stack[depth] = key; key = ""; want = 0; continue }
    if (c == "}") { depth--; want = 0; continue }
    if (c == "," || c == "[" || c == "]") { want = 0; prev = ""; continue }
  }
  return ""
}

# The raw string that opens at s[i] (a double quote), escapes kept.
function readstr(s, i,   n, c, out) {
  n = length(s); out = ""
  for (i = i + 1; i <= n; i++) {
    c = substr(s, i, 1)
    if (c == "\\") { out = out c substr(s, i + 1, 1); i++; continue }
    if (c == "\"") return out
    out = out c
  }
  return ""   # unterminated: broken JSON, let it run
}

function unescape(s,   n, i, c, d, out) {
  n = length(s); out = ""
  for (i = 1; i <= n; i++) {
    c = substr(s, i, 1)
    if (c != "\\") { out = out c; continue }
    d = substr(s, ++i, 1)
    if (d == "n") out = out "\n"
    else if (d == "r" || d == "t") out = out " "
    else out = out d             # \" \\ \/ ; \uXXXX keeps its digits, harmless here
  }
  return out
}

# Split into simple commands at ; & | ( ) and newlines outside quotes, then words.
# `>&` and `&>` are redirections, not separators; backslash-newline joins lines; a word
# starting with # comments out the rest of the line.
function violates(cmd,   n, i, c, q, w, nw, words, bad) {
  n = length(cmd); q = ""; w = ""; nw = 0; bad = 0
  for (i = 1; i <= n + 1; i++) {
    c = (i <= n) ? substr(cmd, i, 1) : "\n"
    if (q != "") {
      if (c == q) q = ""
      else if (c == "\\" && q == "\"") { w = w c substr(cmd, i + 1, 1); i++ }
      else w = w c
      continue
    }
    if (c == "\"" || c == "\047") { q = c; continue }
    if (c == "\\") { if (substr(cmd, i + 1, 1) != "\n") w = w substr(cmd, i + 1, 1); i++; continue }
    if (c == "&" && (substr(cmd, i - 1, 1) == ">" || substr(cmd, i + 1, 1) == ">")) { w = w c; continue }
    if (c == " " || c == "\t") { if (w != "") { words[++nw] = w; w = "" }; continue }
    if (index(";&|()\n", c)) {
      if (w != "") { words[++nw] = w; w = "" }
      if (nw && simple(words, nw)) bad = 1
      nw = 0
      continue
    }
    if (c == "#" && w == "") { while (i < n && substr(cmd, i + 1, 1) != "\n") i++; continue }
    w = w c
  }
  # A trailing backslash or an open quote swallowed the end marker: check what is left.
  if (w != "") words[++nw] = w
  if (nw && simple(words, nw)) bad = 1
  return bad
}

# One simple command: skip VAR=value words and common wrappers (sudo, env, xargs ...
# with their dash options and numbers), compare the command name (path and .exe
# stripped), then look for the required word among its arguments.
function simple(words, nw,   i, b, j, r) {
  r = ENVIRON["GUARD_REQUIRE"]
  i = 1
  while (i <= nw) {
    if (words[i] ~ /^[A-Za-z_][A-Za-z0-9_]*=/) { i++; continue }
    if (index(" sudo env time nohup exec command nice timeout xargs ! { ", " " words[i] " ")) {
      i++
      while (i <= nw && (words[i] ~ /^-/ || words[i] ~ /^[0-9]/)) i++
      continue
    }
    break
  }
  if (i > nw) return 0
  b = words[i]; sub(/.*\//, "", b); sub(/.*\\/, "", b); sub(/\.exe$/, "", b)
  if (b != ENVIRON["GUARD_CMD"]) return 0
  for (j = i + 1; j <= nw; j++)
    if (words[j] == r || index(words[j], r "=") == 1) return 0
  return 1
}
' 2>/dev/null)

if [ "$verdict" = block ]; then
  printf 'command-guard: `%s` without `%s` -- %s\n' "$GUARD_CMD" "$GUARD_REQUIRE" "$GUARD_WHY" >&2
  exit 2
fi
exit 0
