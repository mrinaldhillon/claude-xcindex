#!/usr/bin/env bash
# build-release-binary.sh: build the two files a release publishes.
#
#   xcindex            the server: Apple silicon only, stripped, signed ad hoc
#   xcindex.dSYM.zip   the names and line numbers stripped from it, to read a
#                      crash report with (atos, or lldb); nobody else needs it
#
# Stripping leaves the code as it is and removes the names of internal
# functions: 40 MB becomes 14 MB. It comes before signing, which it would undo.
#
# It then checks what it made: arm64 only, the dSYM belongs to the binary, and
# the binary starts, reports plugin.json's version, lists its tools and stops
# normally on SIGTERM.
#
# scripts/release.sh runs this in its clone: once as a check, then again from
# semantic-release (.releaserc.json) with the new version written, before
# anything is tagged. Run it by hand to see what a release would publish.
#
# Usage:  scripts/build-release-binary.sh
# Output: the files, in service/.build/release-assets/, and one line for each.
# Exit:   0 on success, 1 on a failure, 2 on bad usage.

set -euo pipefail

if [[ $# -gt 0 ]]; then
    case "$1" in
        -h|--help) sed -n '2,/^$/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "build-release-binary.sh: unknown argument: $1 (see --help)" >&2; exit 2 ;;
    esac
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$ROOT/service/.build/release-assets"

fail() { echo "build-release-binary.sh: $1" >&2; exit 1; }
uuid_of() { dwarfdump --uuid "$1" | awk '{print $2}'; }

cd "$ROOT/service"
swift build -c release
built="$(swift build -c release --show-bin-path)"
[[ -d "$built/xcindex.dSYM" ]] || fail "the build left no $built/xcindex.dSYM"

rm -rf "$OUT"
mkdir -p "$OUT"
binary="$OUT/xcindex"
cp "$built/xcindex" "$binary"

archs="$(lipo -archs "$binary")"
[[ "$archs" == arm64 ]] || fail "expected an arm64-only binary, got: $archs"

# -S debug entries, -T Swift names, -x local names; -r keeps what the dynamic
# linker needs. strip warns that it breaks the signature; codesign renews it.
strip -rSTx "$binary"
codesign -s - --force --options runtime "$binary"
codesign --verify --strict "$binary"

[[ "$(uuid_of "$binary")" == "$(uuid_of "$built/xcindex.dSYM")" ]] \
    || fail "the dSYM does not belong to this binary"
ditto -c -k --keepParent "$built/xcindex.dSYM" "$OUT/xcindex.dSYM.zip"

python3 -I - "$binary" "$ROOT/.claude-plugin/plugin.json" <<'PY' || fail "the stripped binary does not work"
import json, signal, subprocess, sys, tempfile

binary, manifest = sys.argv[1:]
version = json.load(open(manifest))["version"]
with tempfile.TemporaryDirectory() as folder:
    server = subprocess.Popen([binary], cwd=folder, env={"CLAUDE_PROJECT_DIR": folder, "HOME": folder},
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)

    def ask(number, method, params):
        request = {"jsonrpc": "2.0", "id": number, "method": method, "params": params}
        server.stdin.write(json.dumps(request) + "\n")
        server.stdin.flush()
        return json.loads(server.stdout.readline())["result"]

    info = ask(1, "initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                                 "clientInfo": {"name": "release", "version": "1"}})["serverInfo"]
    server.stdin.write('{"jsonrpc":"2.0","method":"notifications/initialized"}\n')
    tools = ask(2, "tools/list", {})["tools"]
    server.send_signal(signal.SIGTERM)
    status = server.wait(timeout=20)

if info["version"] != version:
    sys.exit(f"it reports version {info['version']}, plugin.json says {version}")
if not tools:
    sys.exit("it lists no tools")
if status != 0:
    sys.exit(f"SIGTERM ended it with status {status}")
print(f"runs: version {version}, {len(tools)} tools, stops normally")
PY

for file in "$binary" "$OUT/xcindex.dSYM.zip"; do
    printf '%s  %s bytes  sha256 %s\n' "$file" "$(wc -c < "$file" | tr -d ' ')" \
        "$(shasum -a 256 "$file" | cut -d' ' -f1)"
done
