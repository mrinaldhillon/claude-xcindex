#!/usr/bin/env bash
# ci.sh: this project's CI, run on the developer's Mac.
#
# GitHub Actions is turned off for this repository: macOS runners are costly,
# and the hosted images lack Xcode 27.3, the toolchain floor. This script runs
# what the workflow used to, and scripts/release.sh runs it before releasing.
# A pull request's description reports its result.
#
# Steps, in order; the first failure stops the run:
#   toolchain   Apple silicon, macOS 27.3+, Xcode 27.3+
#   lint        SwiftLint + SwiftFormat check            (make lint)
#   hooks       bash hook regression tests               (make test-hooks)
#   scripts     release-script regression tests          (make test-scripts)
#   build       release build of the server              (make build)
#   tests       Swift tests, external fixtures skipped   (make test_ci)
#   canary      canary coverage summary: recall and precision 1.0
#   fixture:tca, fixture:swift-log
#               each external fixture at its pinned SHA: at least one verified
#               symbol, and recall 1.0 on every verified symbol
#
# Usage:
#   scripts/ci.sh                    run every step
#   scripts/ci.sh --skip-fixtures    leave out the external fixtures (they
#                                    clone and build TCA and swift-log)
#   scripts/ci.sh --log <file>       write the complete log there
#
# Output: one line per step. A failing step prints its full output. The last
# line names the complete log (default: $TMPDIR/xcindex-ci-<time>.log).
# Exit: 0 when every step passes, 1 on a failure, 2 on bad usage.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="${TMPDIR:-/tmp}"
LOG="${TMP%/}/xcindex-ci-$(date +%Y%m%d-%H%M%S).log"
FIXTURES=yes
MIN_VERSION="27.3"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --skip-fixtures) FIXTURES=no; shift ;;
        --log) LOG="${2:?--log needs a file}"; shift 2 ;;
        -h|--help) sed -n '2,/^$/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "ci.sh: unknown argument: $1 (see --help)" >&2; exit 2 ;;
    esac
done

: > "$LOG"
cd "$ROOT"

# at_least <version> <floor>: true when version >= floor (dotted numbers).
at_least() {
    [[ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -1)" == "$2" ]]
}

# step <name> <command...>: run one step, its output appended to the log.
step() {
    local name="$1" start rc out
    shift
    start=$(date +%s)
    out="$(mktemp)"
    printf '\n===== %s: %s\n' "$name" "$*" >> "$LOG"
    set +e
    "$@" > "$out" 2>&1
    rc=$?
    set -e
    cat "$out" >> "$LOG"
    if (( rc == 0 )); then
        printf 'ok    %-18s %4ss\n' "$name" "$(( $(date +%s) - start ))"
        rm -f "$out"
        return 0
    fi
    printf 'FAIL  %-18s exit %s\n\n' "$name" "$rc"
    cat "$out"
    rm -f "$out"
    printf '\nci: FAILED at %s. Complete log: %s\n' "$name" "$LOG"
    exit 1
}

check_toolchain() {
    local arch macos xcode
    arch=$(uname -m)
    macos=$(sw_vers -productVersion)
    xcode=$(xcodebuild -version 2>/dev/null | awk 'NR==1 {print $2}')
    echo "arch $arch, macOS $macos, Xcode ${xcode:-none}"
    [[ "$arch" == arm64 ]] || { echo "Apple silicon (arm64) is required; this Mac is $arch."; return 1; }
    at_least "$macos" "$MIN_VERSION" || { echo "macOS $MIN_VERSION or later is required."; return 1; }
    [[ -n "$xcode" ]] && at_least "$xcode" "$MIN_VERSION" \
        || { echo "Xcode $MIN_VERSION or later is required (xcode-select -p: $(xcode-select -p 2>&1))."; return 1; }
}

# The canary suite writes this summary during `make test_ci`. A regression in
# plan_rename's range collection shows here as recall or precision below 1.0.
check_canary() {
    python3 -I - "$ROOT/tests/coverage/coverage-summary.json" <<'PY'
import json, sys
path = sys.argv[1]
try:
    aggregate = json.load(open(path))["aggregate"]
except FileNotFoundError:
    sys.exit(f"{path} was not produced by the test run.")
print(f"canary recall {aggregate['recall']}, precision {aggregate['precision']}")
if aggregate["recall"] < 1.0 or aggregate["precision"] < 1.0:
    sys.exit("canary recall or precision fell below 1.0")
PY
}

# run_fixture <name> <suite>: fetch the fixture at its pinned SHA, run its
# coverage harness, then hold its summary to the verified-symbol floor.
run_fixture() {
    local name="$1" suite="$2" fetched env_line summary
    fetched=$(scripts/fetch-fixture.sh "$name")
    echo "$fetched"
    env_line=$(printf '%s\n' "$fetched" | tail -1)
    [[ "$env_line" == *_FIXTURE_DIR=* ]] || { echo "fetch-fixture.sh did not report a checkout."; return 1; }
    export "${env_line?}"
    (cd service && swift test --filter "$suite")
    summary="$ROOT/tests/coverage/${name}-coverage-summary.json"
    python3 -I - "$summary" "$name" <<'PY'
import json, sys
path, name = sys.argv[1], sys.argv[2]
try:
    data = json.load(open(path))
except FileNotFoundError:
    sys.exit(f"{path} was not produced by the {name} run.")
verified = [s for s in data.get("per_symbol", []) if not s["needs_verification"]]
if not verified:
    sys.exit(f"{name} has no verified symbol; curate one in tests/fixtures/{name}/{name}.json.")
failures = [s for s in verified if s["recall"] < 1.0]
for s in failures:
    print(f"{name} verified symbol {s['symbol_query']!r}: recall {s['recall']}, missing {s['false_negatives']}")
print(f"{name}: {len(verified)} verified symbol(s), {len(failures)} below recall 1.0")
sys.exit(1 if failures else 0)
PY
}

step toolchain check_toolchain
step lint make lint
step hooks make test-hooks
step scripts make test-scripts
step build make build
step tests make test_ci
step canary check_canary
if [[ "$FIXTURES" == yes ]]; then
    step fixture:tca run_fixture tca TCACoverageHarness
    step fixture:swift-log run_fixture swift-log SwiftLogCoverageHarness
else
    echo "skip  fixtures           (--skip-fixtures)"
fi

printf '\nci: passed. Complete log: %s\n' "$LOG"
