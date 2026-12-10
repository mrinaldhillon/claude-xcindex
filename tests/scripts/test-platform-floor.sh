#!/usr/bin/env bash
# Regression tests for the platform floor in bin/xcindex-doctor and bin/run.
#
# xcindex supports Apple silicon on macOS 27.3+ with Xcode 27.3+. The doctor
# must fail each unmet requirement by name, and the launcher must refuse an
# Intel Mac with a plain message instead of a "bad CPU type" from exec.
# PATH shims stand in for uname, sw_vers and xcodebuild.
#
# Usage: tests/scripts/test-platform-floor.sh [doctor] [run]
#   (defaults to this checkout's bin/xcindex-doctor and bin/run)

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DOCTOR="${1:-$ROOT/bin/xcindex-doctor}"
RUN="${2:-$ROOT/bin/run}"

PASS=0
fail() { printf 'FAIL: %s\n' "$1" >&2; exit 1; }
ok()   { printf 'PASS: %s\n' "$1"; PASS=$((PASS + 1)); }

root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT

# shims <arch> <macos> <xcode>: a directory of fakes for the three probes.
shims() {
    local dir="$root/shim-$1-$2-$3"
    mkdir -p "$dir"
    printf '#!/usr/bin/env bash\n[[ "${1:-}" == -m ]] && echo %s || /usr/bin/uname "$@"\n' "$1" > "$dir/uname"
    printf '#!/usr/bin/env bash\necho %s\n' "$2" > "$dir/sw_vers"
    printf '#!/usr/bin/env bash\nprintf "Xcode %s\\nBuild version 1A1\\n"\n' "$3" > "$dir/xcodebuild"
    chmod +x "$dir"/*
    printf '%s' "$dir"
}

doctor() {
    PATH="$(shims "$1" "$2" "$3"):$PATH" bash "$DOCTOR" 2>&1 | sed -E 's/\x1b\[[0-9;]*m//g'
}

out=$(doctor arm64 27.3 27.3)
case "$out" in *"FAIL] This Mac"*|*"FAIL] macOS"*|*"needs Xcode"*) fail "supported platform reported a floor failure: $out" ;; esac
case "$out" in *"OK ] Apple silicon"*) ;; *) fail "expected the Apple silicon check to pass, got: $out" ;; esac
ok 'Apple silicon, macOS 27.3, Xcode 27.3 pass the floor'

out=$(doctor arm64 27.3 26.6)
case "$out" in *"needs Xcode 27.3 or later"*) ;; *) fail "Xcode 26.6 should fail the floor, got: $out" ;; esac
ok 'Xcode 26.6 fails with the floor named'

out=$(doctor arm64 26.4 27.3)
case "$out" in *"needs macOS 27.3 or later"*) ;; *) fail "macOS 26.4 should fail the floor, got: $out" ;; esac
ok 'macOS 26.4 fails with the floor named'

out=$(doctor x86_64 27.3 27.3)
case "$out" in *"supports Apple silicon only"*) ;; *) fail "an Intel Mac should fail, got: $out" ;; esac
ok 'an Intel Mac fails the doctor'

plugin="$root/plugin"
mkdir -p "$plugin/bin"
cp "$RUN" "$plugin/bin/run"
out=$(PATH="$(shims x86_64 27.3 27.3):$PATH" CLAUDE_PLUGIN_ROOT="$plugin" bash "$plugin/bin/run" </dev/null 2>&1)
status=$?
[[ "$status" -ne 0 ]] || fail "bin/run on an Intel Mac should exit non-zero"
case "$out" in *"supports Apple silicon only"*) ;; *) fail "bin/run on an Intel Mac should say so, got: $out" ;; esac
[[ ! -e "$plugin/bin/xcindex" ]] || fail "bin/run on an Intel Mac must not download the arm64 binary"
ok 'bin/run refuses an Intel Mac before downloading'

printf '\nAll %d platform-floor checks passed.\n' "$PASS"
