#!/usr/bin/env bash
# swift-test.sh: run the Swift tests with their scratch and index databases in
# one throwaway folder, removed when the run ends.
#
# The tests build fixture index stores, and every index store gets a lookup
# database that IndexStoreDB saves when it closes. Left in the per-user
# temporary folder they piled up: 940 folders and 7.4 GB by 2026-12-10. This
# points XCINDEX_TEST_TMP (fixture scratch) and XCINDEX_DB_DIR (databases) at
# a folder of its own, then removes it, whatever the tests' result. External
# fixtures' build caches (xcindex-<name>-build) stay in the temporary folder,
# to be reused across runs.
#
# Usage: scripts/swift-test.sh [swift test arguments...]
#   e.g. scripts/swift-test.sh --parallel
#        scripts/swift-test.sh --filter CurrentUnitsTests
# Environment passed through (e.g. XCINDEX_ALLOW_FIXTURE_SKIP=1,
# <FIXTURE>_FIXTURE_DIR).
# Exit: swift test's exit code.

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="${TMPDIR:-/tmp}"
RUN="$(mktemp -d "${TMP%/}/xcindex-tests-XXXXXX")" || { echo "swift-test.sh: cannot create a scratch folder" >&2; exit 1; }
trap 'rm -rf "$RUN"' EXIT
mkdir -p "$RUN/tmp" "$RUN/db"

cd "$ROOT/service" && XCINDEX_TEST_TMP="$RUN/tmp" XCINDEX_DB_DIR="$RUN/db" swift test "$@"
