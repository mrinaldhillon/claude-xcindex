#!/usr/bin/env bash
# xcindex: pre-grep hook (PreToolUse: Grep)
#
# When Claude is about to grep Swift/ObjC source, mention the xcindex MCP
# tools, and ios-kit's rule (0.64.0) for when a word search is also needed:
# a rename, a deletion as unused, every caller before a signature change.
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
    "additionalContext": "[xcindex] Grep on Swift/ObjC source. To learn what a name is or who uses it, the xcindex MCP tools (find_symbol, then find_references / find_definition / find_overrides / find_conformances with its usr, and blast_radius for a file) answer from Xcode's index and the local packages' own; skills: swift-find-references, swift-blast-radius, swift-refactor-plan, swift-rename-symbol. For reading who uses a symbol, the answer is enough, and it names any file it has no unit for; before a rename, a deletion or a signature change, also word-search the name."
  }
}
JSON
exit 0
