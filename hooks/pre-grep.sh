#!/usr/bin/env bash
# xcindex: pre-grep hook (PreToolUse: Grep)
#
# When Claude is about to grep Swift/ObjC source, mention the xcindex MCP
# tools for symbol questions, and what the index does not hold: it has no
# entries for files outside the Xcode build (a local package's tests, for
# one), so a word search is still how to find every use of a name.
#
# Fires only when the Grep call has an explicit Swift/ObjC signal
# (glob ending in .swift/.m/.mm, type=swift, or a path ending in one of
# those extensions). Free-text searches (TODOs, log messages, literals)
# are unaffected. Non-blocking — the Grep always proceeds.
#
# Exit 0 always; on failure to inject context the tool still runs.

set -euo pipefail
# All external commands use || fallbacks so pipefail never fires an early exit.

# Claude Code sends a JSON envelope on stdin; Grep's arguments live under
# `tool_input`. plutil ships with macOS and parses JSON without a python3 start.
PAYLOAD=$(cat 2>/dev/null || true)
[[ -z "$PAYLOAD" ]] && exit 0

json_field() {
    printf '%s' "$PAYLOAD" | plutil -extract "$1" raw -o - - 2>/dev/null || true
}

GLOB=$(json_field tool_input.glob)
TYPE=$(json_field tool_input.type)
SEARCH_PATH=$(json_field tool_input.path)

shopt -s nocasematch
SWIFT_TARGETED=no
case "$GLOB" in *.swift|*.m|*.mm) SWIFT_TARGETED=yes ;; esac
case "$SEARCH_PATH" in *.swift|*.m|*.mm) SWIFT_TARGETED=yes ;; esac
[[ "$TYPE" == swift ]] && SWIFT_TARGETED=yes
shopt -u nocasematch

[[ "$SWIFT_TARGETED" != "yes" ]] && exit 0

# Emit a non-blocking context message via the PreToolUse JSON contract.
cat <<'JSON'
{
  "hookSpecificOutput": {
    "hookEventName": "PreToolUse",
    "additionalContext": "[xcindex] Grep on Swift/ObjC source. To learn what a name is (its definition, kind, overrides, conformances, a file's dependents), the xcindex MCP tools (find_symbol, find_references, find_definition, blast_radius) answer from Xcode's index; skills: swift-find-references, swift-blast-radius, swift-refactor-plan, swift-rename-symbol. The index has no entries for files outside the Xcode build (a local package's tests, for one) and may lag recent edits, so a word search is still how to find every use of a name."
  }
}
JSON
exit 0
