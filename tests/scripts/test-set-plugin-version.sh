#!/usr/bin/env bash
# Regression tests for scripts/set-plugin-version.sh
#
# semantic-release calls this script in its `prepare` step, and
# @semantic-release/git then commits the result to main. That makes the script
# the only thing keeping .claude-plugin/plugin.json -- the plugin's install
# cache key -- in lockstep with the tag being cut. The contracts guarded here:
#   1. The version field is rewritten to exactly the argument given.
#   2. Every other field, and the key order, survives untouched. The manifest is
#      hand-authored; a rewrite that reordered it would turn every release into
#      a whole-file diff and bury real edits.
#   3. Output stays 2-space indented with a trailing newline, so the release
#      commit is a one-line diff.
#   4. A malformed or missing version is rejected before anything is written.
#      A bad value here is baked into the manifest and only surfaces later, at
#      install time, far from its cause.
#   5. The version the server reports (service/Sources/xcindex/Version.swift)
#      moves with the manifest. It said 2.0.0 until 3.0.0 was out.
#
# Self-contained: each case builds a sandbox holding a copy of the script and a
# fixture manifest, so no assertion touches the real repo manifest. The script
# resolves its target relative to its own location, which is exactly what the
# sandbox reproduces.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${SCRIPT_DIR}/../../scripts/set-plugin-version.sh"

PASS=0
fail() { printf 'FAIL: %s\n' "$1" >&2; exit 1; }
ok()   { printf 'PASS: %s\n' "$1"; PASS=$((PASS + 1)); }

root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT

[[ -x "$SCRIPT" ]] || fail "set-plugin-version.sh is missing or not executable"

# Build a sandbox repo: <box>/scripts/set-plugin-version.sh reachable from
# <box>/.claude-plugin/plugin.json, mirroring the real layout.
new_box() {
    local box
    box=$(mktemp -d "${root}/box.XXXXXX")
    mkdir -p "${box}/scripts" "${box}/.claude-plugin"
    cp "$SCRIPT" "${box}/scripts/set-plugin-version.sh"
    cat >"${box}/.claude-plugin/plugin.json" <<'JSON'
{
  "name": "xcindex",
  "version": "1.2.3",
  "description": "Query Xcode's pre-built symbol index from Claude Code.",
  "license": "MIT",
  "keywords": [
    "swift",
    "xcode"
  ]
}
JSON
    mkdir -p "${box}/service/Sources/xcindex"
    printf '/// A comment.\nlet pluginVersion = "1.2.3"\n' >"${box}/service/Sources/xcindex/Version.swift"
    printf '%s' "$box"
}

version_of() {
    node -e 'process.stdout.write(require(process.argv[1]).version)' \
        "${1}/.claude-plugin/plugin.json"
}

# ── 1. Rewrites the version ──────────────────────────────────────────────────
box=$(new_box)
"${box}/scripts/set-plugin-version.sh" 3.0.3 >/dev/null 2>&1 \
    || fail "rejected a valid version"
[[ "$(version_of "$box")" == "3.0.3" ]] \
    || fail "version not rewritten (got '$(version_of "$box")')"
ok "rewrites the version field"

# ── 2. Leaves every other field, and the key order, alone ────────────────────
keys=$(node -e 'process.stdout.write(Object.keys(require(process.argv[1])).join(","))' \
    "${box}/.claude-plugin/plugin.json")
[[ "$keys" == "name,version,description,license,keywords" ]] \
    || fail "key order changed: ${keys}"
desc=$(node -e 'process.stdout.write(require(process.argv[1]).description)' \
    "${box}/.claude-plugin/plugin.json")
[[ "$desc" == "Query Xcode's pre-built symbol index from Claude Code." ]] \
    || fail "an unrelated field was altered"
ok "preserves key order and unrelated fields"

# ── 3. Formatting stays diff-clean ───────────────────────────────────────────
grep -q '^  "name": "xcindex",$' "${box}/.claude-plugin/plugin.json" \
    || fail "indentation is no longer 2 spaces"
[[ -z "$(tail -c 1 "${box}/.claude-plugin/plugin.json")" ]] \
    || fail "trailing newline was dropped"
ok "keeps 2-space indent and a trailing newline"

# ── 4. Rejects bad input without writing ─────────────────────────────────────
for bad in "v3.0.3" "3.0" "" "not-a-version" "3.0.3; rm -rf /"; do
    box=$(new_box)
    "${box}/scripts/set-plugin-version.sh" "$bad" >/dev/null 2>&1
    rc=$?
    [[ $rc -eq 2 ]] || fail "accepted invalid version '${bad}' (exit ${rc})"
    [[ "$(version_of "$box")" == "1.2.3" ]] \
        || fail "manifest was modified despite rejecting '${bad}'"
done
ok "rejects malformed and empty versions, leaving the manifest untouched"

# ── 5. Missing manifest is an error, not a silent no-op ──────────────────────
box=$(new_box)
rm "${box}/.claude-plugin/plugin.json"
"${box}/scripts/set-plugin-version.sh" 3.0.3 >/dev/null 2>&1
[[ $? -eq 1 ]] || fail "missing manifest did not exit 1"
ok "fails loudly when the manifest is absent"

# ── 6. Refuses to move the version backwards ─────────────────────────────────
# The regression this pins: release v1.2.2 rewrote a manifest reading 1.2.3,
# because semantic-release baselines on the tags visible to the release runner
# and the higher tags existed only in a contributor's local clone. A lower
# version is not cosmetic -- it is a dead update path for every install already
# on the higher one, and it fails silently. The release must break instead.
box=$(new_box) # fixture starts at 1.2.3
"${box}/scripts/set-plugin-version.sh" 1.2.2 >/dev/null 2>&1
[[ $? -eq 1 ]] || fail "accepted a backwards version"
[[ "$(version_of "$box")" == "1.2.3" ]] \
    || fail "manifest was rewritten despite the backwards version"
ok "refuses a backwards version and leaves the manifest untouched"

# ── 7. Compares numerically, not lexicographically ───────────────────────────
# "1.10.0" sorts BELOW "1.9.0" as a string; a string comparison here would
# reject a legitimate release.
box=$(new_box)
"${box}/scripts/set-plugin-version.sh" 1.9.0 >/dev/null 2>&1 \
    || fail "rejected a forward version (1.2.3 -> 1.9.0)"
"${box}/scripts/set-plugin-version.sh" 1.10.0 >/dev/null 2>&1 \
    || fail "rejected 1.10.0 after 1.9.0 -- comparison is lexicographic"
[[ "$(version_of "$box")" == "1.10.0" ]] || fail "1.10.0 was not written"
"${box}/scripts/set-plugin-version.sh" 1.9.0 >/dev/null 2>&1
[[ $? -eq 1 ]] || fail "accepted 1.9.0 after 1.10.0"
ok "orders versions numerically across all three components"

# ── 8. An unchanged version is allowed ───────────────────────────────────────
# Equal is a no-op rewrite, not a regression; only strictly-lower is refused.
box=$(new_box)
"${box}/scripts/set-plugin-version.sh" 1.2.3 >/dev/null 2>&1 \
    || fail "rejected an unchanged version"
[[ "$(version_of "$box")" == "1.2.3" ]] || fail "manifest changed unexpectedly"
ok "allows rewriting the same version"

# ── 9. The server's own version moves with the manifest ──────────────────────
box=$(new_box)
"${box}/scripts/set-plugin-version.sh" 3.0.3 >/dev/null 2>&1 \
    || fail "rejected a valid version"
[[ "$(cat "${box}/service/Sources/xcindex/Version.swift")" == $'/// A comment.\nlet pluginVersion = "3.0.3"' ]] \
    || fail "Version.swift does not hold the new version, or changed elsewhere"
ok "writes the version the server reports"

# ── 10. A Version.swift it cannot rewrite stops the release ──────────────────
box=$(new_box)
printf 'let somethingElse = 1\n' >"${box}/service/Sources/xcindex/Version.swift"
"${box}/scripts/set-plugin-version.sh" 3.0.3 >/dev/null 2>&1
[[ $? -eq 1 ]] || fail "a Version.swift without pluginVersion did not exit 1"
[[ "$(version_of "$box")" == "1.2.3" ]] \
    || fail "manifest was rewritten although Version.swift could not be"
ok "fails before writing when Version.swift has no version line"

printf '\n%d/%d passed\n' "$PASS" "$PASS"
