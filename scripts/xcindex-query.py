#!/usr/bin/env python3
"""xcindex-query.py: call xcindex's MCP tools on a given binary, from the terminal.

Starts the binary as an MCP server over stdio, initializes it, calls each tool
given, prints each answer's text, and stops the server. Read only: the tools
never write to a project. Used to compare two builds (a release and a branch)
on a real index store, for a pull request's before/after table.

Usage:
  scripts/xcindex-query.py --binary BIN TOOL JSON_ARGS [TOOL JSON_ARGS ...]
  scripts/xcindex-query.py --binary BIN --summary TOOL JSON_ARGS ...

  --summary   print, per call, the number of result lines that name a file
              location; how many are in files that no longer exist; and, for
              a call with symbolName, how many lines do not contain that name
              (a stale line, or a true reference written as Self or implicit)

Example:
  scripts/xcindex-query.py --binary service/.build/release/xcindex \\
      find_references '{"symbolName": "Field", "indexStorePath": "/path/to/DataStore"}'

Exit: 0 when every call answered, 1 on a protocol or tool error, 2 on bad usage.
"""

import json
import os
import re
import subprocess
import sys
import tempfile

LOCATION = re.compile(r"^\s+(/[^:\s]+):(\d+)(?::(\d+))?")


def usage(message):
    print(f"xcindex-query: {message} (see --help)", file=sys.stderr)
    sys.exit(2)


def parse(argv):
    binary, summary, calls = None, False, []
    rest = list(argv)
    while rest:
        arg = rest.pop(0)
        if arg in ("-h", "--help"):
            print(__doc__.strip())
            sys.exit(0)
        elif arg == "--binary":
            if not rest:
                usage("--binary needs a path")
            binary = rest.pop(0)
        elif arg == "--summary":
            summary = True
        else:
            if not rest:
                usage(f"tool {arg} needs JSON arguments")
            try:
                calls.append((arg, json.loads(rest.pop(0))))
            except json.JSONDecodeError as error:
                usage(f"arguments for {arg} are not JSON: {error}")
    if not binary or not calls:
        usage("give --binary and at least one TOOL JSON_ARGS pair")
    binary = os.path.abspath(binary)  # the server runs from a temporary directory
    if not os.access(binary, os.X_OK):
        usage(f"{binary} is not an executable file")
    return binary, summary, calls


class Server:
    def __init__(self, binary):
        # Run from an empty directory so the launch-time warm-up opens nothing.
        self.cwd = tempfile.mkdtemp(prefix="xcindex-query-")
        env = dict(os.environ)
        env.pop("CLAUDE_PROJECT_DIR", None)
        self.proc = subprocess.Popen(
            [binary], cwd=self.cwd, env=env, text=True,
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
        )
        self.next_id = 1

    def send(self, message):
        self.proc.stdin.write(json.dumps(message) + "\n")
        self.proc.stdin.flush()

    def request(self, method, params):
        ident = self.next_id
        self.next_id += 1
        self.send({"jsonrpc": "2.0", "id": ident, "method": method, "params": params})
        for line in self.proc.stdout:
            line = line.strip()
            if not line:
                continue
            message = json.loads(line)
            if message.get("id") == ident:
                if "error" in message:
                    raise RuntimeError(f"{method}: {message['error']}")
                return message["result"]
        raise RuntimeError(f"{method}: the server closed its output")

    def initialize(self):
        self.request("initialize", {
            "protocolVersion": "2025-06-18",
            "capabilities": {},
            "clientInfo": {"name": "xcindex-query", "version": "1"},
        })
        self.send({"jsonrpc": "2.0", "method": "notifications/initialized"})

    def close(self):
        self.proc.stdin.close()
        try:
            self.proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            self.proc.kill()
        os.rmdir(self.cwd)


def summarize(text, name):
    """Location lines, how many are in missing files, how many lack the name."""
    lines = 0
    gone = 0
    absent = 0
    base = name.split("(")[0].encode() if name else b""
    cache = {}
    for raw in text.splitlines():
        match = LOCATION.match(raw)
        if not match:
            continue
        lines += 1
        path, line = match.group(1), int(match.group(2))
        if path not in cache:
            try:
                with open(path, "rb") as handle:
                    cache[path] = handle.read().split(b"\n")
            except OSError:
                cache[path] = None
        if cache[path] is None:
            gone += 1
        elif base and (line > len(cache[path]) or base not in cache[path][line - 1]):
            absent += 1
    return lines, gone, absent


def main():
    binary, summary, calls = parse(sys.argv[1:])
    server = Server(binary)
    failed = False
    try:
        server.initialize()
        for tool, arguments in calls:
            result = server.request("tools/call", {"name": tool, "arguments": arguments})
            text = "\n".join(c.get("text", "") for c in result.get("content", []))
            failed |= bool(result.get("isError"))
            if summary:
                name = arguments.get("symbolName", "")
                lines, gone, absent = summarize(text, name)
                label = name or arguments.get("usr") or arguments.get("filePath") or ""
                extra = f", {absent} without the name at that line" if name else ""
                print(f"{tool} {label}: {lines} location(s), {gone} in files that no longer exist{extra}")
            else:
                print(f"=== {tool} {json.dumps(arguments)}\n{text}\n")
    except (RuntimeError, json.JSONDecodeError, BrokenPipeError) as error:
        print(f"xcindex-query: {error}", file=sys.stderr)
        failed = True
    finally:
        server.close()
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
