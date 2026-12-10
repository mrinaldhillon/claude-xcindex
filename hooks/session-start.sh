#!/usr/bin/env bash
# xcindex: session-start hook
#
# 1. Truncate the session state file used to track edited Swift/ObjC files
#    (must match service/Sources/xcindex/Freshness.swift#stateFilePath and
#    hooks/post-edit.sh).
# 2. If a .xcodeproj / .xcworkspace lives in the current working directory,
#    check its index freshness and emit a short note so Claude knows whether
#    to trust the xcindex MCP tools' results.
#
# Exit 0 always — a missing index is informative, not fatal.

set -euo pipefail

# Backstop the "Exit 0 always" contract: even if a future edit introduces a
# `set -e` landmine, this hook must never return non-zero (a missing index is
# informative, not fatal). But don't vanish silently — on an abnormal abort
# (missing core util like shasum, an unwritable $TMPDIR, a future set -e trap)
# the freshness note never prints, and a silent success looks identical to "all
# clear." Emit one diagnostic line so the user knows the freshness signal is
# unreliable rather than absent-by-success, then still exit 0.
trap 'rc=$?; if [[ $rc -ne 0 ]]; then echo "[xcindex] session-start hook exited unexpectedly (code $rc); skipping freshness note — xcindex MCP tool results may be stale."; fi; exit 0' EXIT

CWD="${CLAUDE_PROJECT_DIR:-$(pwd)}"

# ── Truncate session state file ───────────────────────────────────────────────

TMP="${TMPDIR:-/tmp}"
TMP="${TMP%/}"
HASH=$(printf '%s' "$CWD" | shasum -a 1 | cut -c1-12)
STATE_FILE="${TMP}/xcindex-edited-${HASH}.txt"
: > "$STATE_FILE" 2>/dev/null || true

# ── Find the nearest .xcodeproj or .xcworkspace ──────────────────────────────

# physical <path>: resolve symlinks in the directory part. find does not descend
# into a symlinked starting point, and Xcode records real paths in info.plist.
physical() {
    local dir
    if dir=$(cd -P "$(dirname "$1")" 2>/dev/null && pwd -P); then
        printf '%s/%s' "${dir%/}" "$(basename "$1")"
    else
        printf '%s' "$1"
    fi
}

# The raw CWD keys the state file (must match Freshness.swift); discovery and
# the stale scan use the physical path.
SEARCH_DIR=$(cd -P "$CWD" 2>/dev/null && pwd -P) || SEARCH_DIR="$CWD"

find_project() {
    # Prefer .xcworkspace over .xcodeproj. CWD is searched two levels deep
    # (repo/App/App.xcodeproj); the parent only one level, so a project
    # bundle directly in it means CWD is inside that project, while a project
    # inside a sibling directory (~/dev/OtherApp/OtherApp.xcodeproj) is
    # someone else's and must not be adopted.
    local dir depth ws proj
    for dir in "$SEARCH_DIR" "$(dirname "$SEARCH_DIR")"; do
        if [[ "$dir" == "$SEARCH_DIR" ]]; then depth=2; else depth=1; fi
        # Exclude the auto-generated workspace nested inside a *.xcodeproj
        # bundle, otherwise PROJECT_NAME resolves to "project" on bare projects.
        ws=$(find "$dir" -maxdepth "$depth" -name "*.xcworkspace" ! -path "*/Pods/*" ! -path "*/.git/*" ! -path "*.xcodeproj/*" 2>/dev/null | head -1)
        if [[ -n "$ws" ]]; then echo "$ws"; return 0; fi
        proj=$(find "$dir" -maxdepth "$depth" -name "*.xcodeproj" ! -path "*/.git/*" 2>/dev/null | head -1)
        if [[ -n "$proj" ]]; then echo "$proj"; return 0; fi
    done
    return 1
}

PROJECT=$(find_project 2>/dev/null || true)

if [[ -z "$PROJECT" ]]; then
    # No Xcode project — nothing to check; state file already reset.
    exit 0
fi

PROJECT_NAME=$(basename "$PROJECT" | sed 's/\.[^.]*$//')

# Scan from CWD when the project lives under it; when it was found in the
# parent, CWD is a subdirectory and the whole project root is in scope.
case "$PROJECT" in
    "$SEARCH_DIR"/*) SCAN_ROOT="$SEARCH_DIR" ;;
    *)        SCAN_ROOT=$(dirname "$PROJECT") ;;
esac

# ── Locate the DerivedData folder ────────────────────────────────────────────

DEFAULT_BASE="$HOME/Library/Developer/Xcode/DerivedData"

# Honor a custom DerivedData location set in Xcode preferences. It may be
# relative — Xcode resolves it against the project/workspace's directory.
CUSTOM_PATH=$(defaults read com.apple.dt.Xcode IDECustomDerivedDataLocation 2>/dev/null || true)
CUSTOM_BASE=""
if [[ -n "$CUSTOM_PATH" ]]; then
    if [[ "$CUSTOM_PATH" = /* ]]; then
        CUSTOM_BASE="$CUSTOM_PATH"
    else
        # Relative custom locations resolve against the project's directory.
        CUSTOM_BASE="$(dirname "$PROJECT")/$CUSTOM_PATH"
    fi
fi

# Candidates: unhashed "<name>" (relative custom locations) and hashed
# "<name>-*" (default/absolute custom locations), across the custom base (if
# any) and the default base, newest first.
CANDIDATES=$(
    ls -dt \
        ${CUSTOM_BASE:+"${CUSTOM_BASE}/${PROJECT_NAME}" "${CUSTOM_BASE}/${PROJECT_NAME}-"*} \
        "${DEFAULT_BASE}/${PROJECT_NAME}" "${DEFAULT_BASE}/${PROJECT_NAME}-"* \
        2>/dev/null
) || true   # no match → ls exits non-zero; without this, set -e/pipefail
            # aborts before the "no index" guard below can print + exit 0

DATA_STORE=""
FALLBACK_STORE=""

while IFS= read -r c; do
    [[ -z "$c" ]] && continue
    [[ -d "$c/Index.noindex/DataStore" ]] || continue

    ws=$(plutil -extract WorkspacePath raw -o - "$c/info.plist" 2>/dev/null || true)

    if [[ -z "$ws" ]]; then
        if [[ -z "$FALLBACK_STORE" ]]; then
            FALLBACK_STORE="$c"
        fi
        continue
    fi

    # Bare-.xcodeproj builds record the bundle-internal workspace; strip it
    # before comparing against the project bundle path. PROJECT was found
    # under the physical SEARCH_DIR, so compare against the physical owner.
    ws_stripped=$(physical "${ws%/project.xcworkspace}")

    if [[ "$ws_stripped" == "$PROJECT" || "$(physical "$ws")" == "$PROJECT" ]]; then
        DATA_STORE="$c"
        break
    fi
    # Mismatched provenance — skip entirely, never fall back to it.
done <<< "$CANDIDATES"

if [[ -z "$DATA_STORE" ]]; then
    DATA_STORE="$FALLBACK_STORE"
fi

if [[ -z "$DATA_STORE" || ! -d "$DATA_STORE/Index.noindex/DataStore" ]]; then
    echo "[xcindex] No Xcode index found for ${PROJECT_NAME}." \
         "The xcindex MCP tools need one: open the project in Xcode and let it index, or build it."
    exit 0
fi

INDEX_STORE="${DATA_STORE}/Index.noindex/DataStore"

# ── Check staleness: count Swift files newer than the index's newest write ───
#
# `-newer` makes find do the mtime comparison itself. The comparison used to run
# in bash, forking a `stat` per candidate file — on a monorepo whose SPM
# checkouts hold ~35k vendored .swift files that meant ~35k forks and ~80s of
# blocking on every session start.
#
# Vendored trees are pruned rather than filtered: building in Xcode is the action
# this note asks for, and that would not refresh a dependency checkout, so those
# files are noise in the count as well as the dominant cost of producing it.
#
# The reference is NOT the DataStore root. The root's mtime is set when the store
# is created and never again — the indexer writes into v5/units and v5/records,
# bumping those directories only. Comparing against the root therefore counts
# every source file touched since the store was first created, which on an active
# repo is a permanent false "stale" alarm (measured: 111 files reported newer than
# an index that had in fact been rebuilt minutes earlier). Walk for the newest
# directory instead and use that as the reference.
#
# `-nt` is a bash mtime comparison, so this needs no `stat` and stays neutral
# between the GNU and BSD flavours the two agent surfaces resolve.

FRESH_REF="$INDEX_STORE"
while IFS= read -r d; do
    [[ -n "$d" ]] || continue
    [[ "$d" -nt "$FRESH_REF" ]] && FRESH_REF="$d"
done < <(find "$INDEX_STORE" -type d 2>/dev/null)

STALE_LIST=$(
    find "$SCAN_ROOT" \
        \( -name .git -o -name .build -o -name Pods -o -name node_modules \
           -o -name DerivedData \) -prune -o \
        -type f -name "*.swift" -newer "$FRESH_REF" -print 2>/dev/null
) || true

STALE_COUNT=0
STALE_FILES=()

while IFS= read -r f; do
    if [[ -n "$f" ]]; then
        STALE_COUNT=$((STALE_COUNT + 1))
        if (( ${#STALE_FILES[@]} < 5 )); then
            STALE_FILES+=("${f##*/}")
        fi
    fi
done <<< "$STALE_LIST"

# ── Emit context ─────────────────────────────────────────────────────────────

# Report the same reference the staleness comparison used, not the DataStore
# root — the root's mtime is frozen at creation, so displaying it next to
# "Index is current" printed a contradiction: a store rebuilt minutes ago
# announcing itself as days old.
#
# /usr/bin/stat explicitly: a GNU coreutils `stat` earlier on PATH reads
# `-f` as --file-system and prints filesystem stats instead of the date.
INDEX_DATE=$(/usr/bin/stat -f "%Sm" -t "%Y-%m-%d %H:%M" "$FRESH_REF" 2>/dev/null || echo "unknown")

# Say only what the comparison shows. "Current" overclaimed: the index can still
# answer from older units beside the fresh ones, and it has no entries for files
# outside the Xcode build. Xcode re-indexes edited files on its own while the
# project is open, so no build is prescribed.
if (( STALE_COUNT == 0 )); then
    echo "[xcindex] Index for ${PROJECT_NAME}: no Swift file is newer than its last write (${INDEX_DATE})." \
         "The xcindex MCP tools (find_symbol, find_references, ...) answer from it;" \
         "it has no entries for files outside the Xcode build, such as a local package's tests."
else
    NAMES_JOINED=$(printf "%s, " "${STALE_FILES[@]}" | sed 's/, $//')
    ELLIPSIS=""
    if (( STALE_COUNT > ${#STALE_FILES[@]} )); then
        ELLIPSIS=", ..."
    fi
    echo "[xcindex] ${STALE_COUNT} Swift file(s) newer than the index for ${PROJECT_NAME}" \
         "(last written ${INDEX_DATE}): ${NAMES_JOINED}${ELLIPSIS}." \
         "Answers from the xcindex MCP tools may show those files' old lines until Xcode" \
         "re-indexes them (it does so on its own while the project is open, or on a build)."
fi

exit 0
