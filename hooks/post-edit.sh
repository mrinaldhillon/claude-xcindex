#!/usr/bin/env bash
# xcindex: post-edit hook (PostToolUse: Edit|Write|MultiEdit)
#
# When Claude edits a Swift/ObjC source file, append its absolute path to
# the session state file. The MCP server (xcindex) reads this file on each
# query and annotates results that name those files as possibly stale.
#
# Silent on success: the stale note travels with the answers that name the
# file, so a note per edit only repeated it (393 notes in one audited session).
# The one note left is the failure to record, which nothing else would surface.
#
# State file location is derived from CLAUDE_PROJECT_DIR (or pwd) and must
# match the path computed by service/Sources/xcindex/Freshness.swift#stateFilePath.
#
# Exit 0 always — this is informational only; a failure here must not block
# the tool.

set -euo pipefail

# Backstop the "Exit 0 always" contract: a failure here must never block the
# tool that triggered this hook. Surface an abnormal abort instead of vanishing
# silently — otherwise a broken freshness signal looks like success.
trap 'rc=$?; if [[ $rc -ne 0 ]]; then echo "[xcindex] post-edit hook exited unexpectedly (code $rc); this edit may not be recorded for stale-tracking."; fi; exit 0' EXIT

# Claude Code sends a JSON envelope on stdin; the tool's arguments live under
# `tool_input`. plutil ships with macOS and parses JSON without a python3 start.
PAYLOAD=$(cat 2>/dev/null || true)
[[ -z "$PAYLOAD" ]] && exit 0

json_field() {
    printf '%s' "$PAYLOAD" | plutil -extract "$1" raw -o - - 2>/dev/null || true
}

FILE_PATH=$(json_field tool_input.file_path)
[[ -z "$FILE_PATH" ]] && FILE_PATH=$(json_field tool_input.path)

[[ -z "$FILE_PATH" ]] && exit 0

# Only track Swift/ObjC source files
case "$FILE_PATH" in
    *.swift|*.m|*.mm|*.h) ;;
    *) exit 0 ;;
esac

# Absolutize: the MCP server compares against absolute paths from the index.
if [[ "$FILE_PATH" != /* ]]; then
    FILE_PATH="$(cd "$(dirname "$FILE_PATH")" 2>/dev/null && pwd)/$(basename "$FILE_PATH")"
fi

# Derive state file path — must match Freshness.swift#stateFilePath
CWD="${CLAUDE_PROJECT_DIR:-$(pwd)}"
TMP="${TMPDIR:-/tmp}"
TMP="${TMP%/}"
HASH=$(printf '%s' "$CWD" | shasum -a 1 | cut -c1-12)
STATE_FILE="${TMP}/xcindex-edited-${HASH}.txt"

BASENAME=$(basename "$FILE_PATH")

# PostToolUse stdout is transcript-only; additionalContext is what reaches Claude.
emit_context() {
    local msg="$1"
    msg=${msg//\\/\\\\}
    msg=${msg//\"/\\\"}
    printf '{"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":"%s"}}\n' "$msg"
}

# Append unless already recorded this session. A failed write (unwritable
# $TMPDIR, full disk, read-only state file) would otherwise be masked by the
# trap, silently dropping this file from stale-tracking — so detect it and warn
# rather than let Claude later report a just-edited file's symbols as fresh.
if [[ ! -f "$STATE_FILE" ]] || ! grep -qxF "$FILE_PATH" "$STATE_FILE" 2>/dev/null; then
    if ! { echo "$FILE_PATH" >> "$STATE_FILE"; } 2>/dev/null; then
        emit_context "[xcindex] could not record edit to '${BASENAME}' (state file unwritable); stale-tracking may miss this file."
        exit 0
    fi
fi

exit 0
