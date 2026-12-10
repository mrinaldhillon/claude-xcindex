#!/usr/bin/env bash
# release.sh: cut an xcindex release from origin's main, on this Mac.
#
# GitHub Actions is turned off for this repository (see scripts/ci.sh), so the
# release runs here. It works in a fresh clone of origin, for two reasons:
#   - the binary is built from exactly the commit that gets released;
#   - semantic-release ranks the next version against the tags it can see, and
#     a working clone can also hold upstream's tags (drewalth/claude-xcindex's
#     v2.x and v3.x). A release ranked against those once rewrote plugin.json's
#     version backwards. A fresh clone of origin holds only this fork's tags.
#
# Steps:
#   1. preconditions: gh signed in, npx on PATH, Apple silicon, Xcode 27.3+
#   2. clone origin's main into a temporary directory
#   3. scripts/ci.sh in the clone, external fixtures included
#   4. build the arm64 release binary and sign it ad hoc
#   5. semantic-release (pinned versions): picks the version from the
#      Conventional Commits since the last tag, rewrites plugin.json
#      (scripts/set-plugin-version.sh), commits, tags, pushes, and creates the
#      GitHub release
#   6. when a version was published: upload the binary as the release's
#      `xcindex` asset (the file bin/run downloads) and check that GitHub's
#      digest of it matches the local one
#
# Usage:
#   scripts/release.sh             release, if the commits call for one
#   scripts/release.sh --dry-run   steps 1-4, then semantic-release --dry-run
#   scripts/release.sh --keep      keep the temporary clone (its path is printed)
#
# Output: one line per step. A failing step prints its full output. The last
# line names the complete log.
# Exit: 0 on success (released, or nothing to release), 1 on a failure,
# 2 on bad usage.

set -euo pipefail

REPO="mrinaldhillon/claude-xcindex"
MIN_VERSION="27.3"
TMP="${TMPDIR:-/tmp}"
DRY_RUN=no
KEEP=no

while [[ $# -gt 0 ]]; do
    case "$1" in
        --dry-run) DRY_RUN=yes; shift ;;
        --keep) KEEP=yes; shift ;;
        -h|--help) sed -n '2,/^$/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "release.sh: unknown argument: $1 (see --help)" >&2; exit 2 ;;
    esac
done

WORK="$(mktemp -d "${TMP%/}/xcindex-release-XXXXXX")"
LOG="$WORK/release.log"
: > "$LOG"
if [[ "$KEEP" == no ]]; then
    # The log outlives the clone: move it next to the work directory first.
    trap 'mv "$LOG" "${WORK}.log" 2>/dev/null; rm -rf "$WORK"' EXIT
    FINAL_LOG="${WORK}.log"
else
    FINAL_LOG="$LOG"
fi

fail() {
    printf 'FAIL  %s\n' "$1"
    [[ -n "${2:-}" ]] && printf '\n%s\n' "$2"
    printf '\nrelease: FAILED. Complete log: %s\n' "$FINAL_LOG"
    exit 1
}

# step <name> <command...>: as in scripts/ci.sh.
step() {
    local name="$1" rc out
    shift
    out="$(mktemp)"
    printf '\n===== %s: %s\n' "$name" "$*" >> "$LOG"
    set +e
    "$@" > "$out" 2>&1
    rc=$?
    set -e
    cat "$out" >> "$LOG"
    if (( rc != 0 )); then
        fail "$name (exit $rc)" "$(cat "$out")"
    fi
    printf 'ok    %s\n' "$name"
    rm -f "$out"
}

at_least() {
    [[ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -1)" == "$2" ]]
}

preconditions() {
    command -v gh >/dev/null || { echo "gh is not installed."; return 1; }
    command -v npx >/dev/null || { echo "npx is not installed (Node.js)."; return 1; }
    gh auth status >/dev/null 2>&1 || { echo "gh is not signed in: run gh auth login."; return 1; }
    [[ "$(uname -m)" == arm64 ]] || { echo "Apple silicon is required."; return 1; }
    local xcode
    xcode=$(xcodebuild -version 2>/dev/null | awk 'NR==1 {print $2}')
    [[ -n "$xcode" ]] && at_least "$xcode" "$MIN_VERSION" \
        || { echo "Xcode $MIN_VERSION or later is required."; return 1; }
    echo "gh signed in; npx $(npx --version); Xcode $xcode"
}

clone() {
    git clone --quiet --branch main "https://github.com/${REPO}.git" "$WORK/repo"
    git -C "$WORK/repo" log --oneline -1
    echo "tags: $(git -C "$WORK/repo" tag --sort=-v:refname | head -3 | tr '\n' ' ')"
}

build_binary() {
    local bin_dir binary archs
    (cd "$WORK/repo/service" && swift build -c release)
    bin_dir=$(cd "$WORK/repo/service" && swift build -c release --show-bin-path)
    binary="$bin_dir/xcindex"
    archs=$(lipo -archs "$binary")
    [[ "$archs" == arm64 ]] || { echo "expected an arm64-only binary, got: $archs"; return 1; }
    codesign -s - --force --options runtime "$binary"
    codesign -dvv "$binary" 2>&1
    cp "$binary" "$WORK/xcindex"
    echo "sha256 $(shasum -a 256 "$WORK/xcindex" | cut -d' ' -f1)"
}

semantic_release() {
    local flags=(--no-ci)
    [[ "$DRY_RUN" == yes ]] && flags+=(--dry-run)
    (
        cd "$WORK/repo"
        GITHUB_TOKEN="$(gh auth token)" npx --yes \
            --package semantic-release@25.0.9 \
            --package @semantic-release/exec@7.1.0 \
            --package @semantic-release/git@11.0.1 \
            --package conventional-changelog-conventionalcommits@9.3.1 \
            -- semantic-release "${flags[@]}"
    )
}

upload() {
    local tag="$1" local_digest remote_digest
    gh release upload "$tag" "$WORK/xcindex" -R "$REPO" --clobber
    local_digest="sha256:$(shasum -a 256 "$WORK/xcindex" | cut -d' ' -f1)"
    remote_digest=$(gh api "repos/${REPO}/releases/tags/${tag}" \
        --jq '.assets[] | select(.name == "xcindex") | .digest')
    echo "local $local_digest"
    echo "github $remote_digest"
    [[ "$remote_digest" == "$local_digest" ]] || { echo "uploaded digest differs"; return 1; }
}

step preconditions preconditions
step clone clone
step ci "$WORK/repo/scripts/ci.sh" --log "$WORK/ci.log"
step build build_binary
step semantic-release semantic_release

if [[ "$DRY_RUN" == yes ]]; then
    printf '\nrelease: dry run done; nothing published. Complete log: %s\n' "$FINAL_LOG"
    exit 0
fi
if [[ ! -f "$WORK/repo/.release-version" ]]; then
    printf '\nrelease: no release-worthy commits since the last tag. Complete log: %s\n' "$FINAL_LOG"
    exit 0
fi

VERSION="$(tr -d '[:space:]' < "$WORK/repo/.release-version")"
step "upload v$VERSION" upload "v$VERSION"
printf '\nrelease: published v%s with its arm64 binary. Complete log: %s\n' "$VERSION" "$FINAL_LOG"
[[ "$KEEP" == yes ]] && echo "clone kept at $WORK/repo"
exit 0
