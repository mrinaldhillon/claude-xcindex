#!/usr/bin/env python3
"""latency.py: how long each xcindex tool takes to answer, on a real project.

Run it before a release, and whenever a change touches what every call does
(listing files, reading sources, choosing units), to compare the released
binary with the new one. Read only: the tools never write to a project.

It picks the project's most written names, asks each binary about the same
symbols in turn, and prints the median and the slowest answer per tool, in
milliseconds. The first call to each server opens the index and is timed
apart ("start"). sourcekit-lsp is switched off: its time is not xcindex's.

Usage:
  scripts/latency.py --project DIR BINARY [BINARY ...]
  scripts/latency.py --project DIR --symbols 20 --rounds 5 OLD NEW

  --project DIR   the project's folder (with its index built)
  --symbols N     how many names to ask about (default 12)
  --rounds N      times each is asked; the fastest counts (default 3)
  --each TOOL     also print one line per name (or file) for TOOL
  --load          print this Mac's load, free memory and swap first: a busy or
                  swapping machine makes every figure too high

Output: one table. The first binary is the one the others are compared with.
Exit: 0 when measured, 1 when a server or the project gives no answer, 2 on
bad usage.
"""

import argparse
import collections
import importlib.util
import os
import re
import shutil
import statistics
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
SPEC = importlib.util.spec_from_file_location("query", os.path.join(HERE, "xcindex-query.py"))
QUERY = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(QUERY)

USR = re.compile(r"\bUSR:?\s*`?(\S+?)`?$|\b((?:s|c):\S+)", re.M)
TOOLS = ("find_symbol", "find_references", "blast_radius", "plan_rename")


def swift_files(project):
    out = subprocess.run(
        ["git", "-C", project, "ls-files", "-z", "*.swift"], capture_output=True, text=True, check=True
    ).stdout
    return [os.path.join(project, p) for p in out.split("\0") if p and not p.endswith("Package.swift")]


def names(files):
    counts = collections.Counter()
    for path in files:
        with open(path, encoding="utf-8", errors="replace") as source:
            counts.update(re.findall(r"\b[A-Za-z_]\w{2,}\b", source.read()))
    return [name for name, _ in counts.most_common(400)]


class Asked:
    """One server, and how long it takes to answer."""

    def __init__(self, binary, project):
        self.project = project
        self.label = binary
        self.times = collections.defaultdict(dict)
        self.server = QUERY.Server(binary)
        self.server.initialize()
        self.start = self.call("status", {})[1]

    def call(self, tool, arguments):
        began = time.perf_counter()
        result = self.server.request("tools/call", {
            "name": tool, "arguments": dict(arguments, projectPath=self.project)
        })
        spent = (time.perf_counter() - began) * 1000
        return "\n".join(item.get("text", "") for item in result["content"]), spent

    def time(self, tool, key, arguments):
        spent = self.call(tool, arguments)[1]
        self.times[tool][key] = min(spent, self.times[tool].get(key, spent))


def load():
    def out(*command):
        return subprocess.run(command, capture_output=True, text=True).stdout.strip()
    print("load", out("sysctl", "-n", "vm.loadavg"), "| free memory",
          out("sysctl", "-n", "kern.memorystatus_level") + "%", "| swap", out("sysctl", "-n", "vm.swapusage"))


def main():
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("-h", "--help", action="store_true")
    parser.add_argument("--project")
    parser.add_argument("--symbols", type=int, default=12)
    parser.add_argument("--rounds", type=int, default=3)
    parser.add_argument("--each", choices=TOOLS)
    parser.add_argument("--load", action="store_true")
    parser.add_argument("binaries", nargs="*")
    options = parser.parse_args()
    if options.help:
        print(__doc__.strip())
        return 0
    if not options.project or not options.binaries:
        print("latency: --project and a binary are needed (see --help)", file=sys.stderr)
        return 2
    project = os.path.realpath(os.path.expanduser(options.project))
    scratch = tempfile.mkdtemp(prefix="xcindex-latency-")
    os.environ.update(XCINDEX_DB_DIR=scratch, SOURCEKIT_LSP_PATH="/nonexistent")
    if options.load:
        load()
    asked = []
    try:
        files = swift_files(project)
        asked = [Asked(os.path.realpath(binary), project) for binary in options.binaries]
        chosen = []
        for name in names(files):
            if len(chosen) == options.symbols:
                break
            found = USR.search(asked[0].call("find_symbol", {"symbolName": name})[0])
            if found:
                chosen.append((name, found[1] or found[2]))
        if not chosen:
            print("latency: the index knows none of the project's names; is it built?", file=sys.stderr)
            return 1
        busy = sorted(files, key=os.path.getsize)[-options.symbols:]
        for _ in range(options.rounds):
            for one in asked:
                for name, usr in chosen:
                    one.time("find_symbol", name, {"symbolName": name})
                    one.time("find_references", name, {"usr": usr})
                    one.time("plan_rename", name, {"usr": usr, "newName": "renamedByLatency"})
                for path in busy:
                    one.time("blast_radius", path, {"filePath": path})
    except (RuntimeError, OSError, subprocess.CalledProcessError) as error:
        print(f"latency: {error}", file=sys.stderr)
        return 1
    finally:
        for one in asked:
            one.server.close()
        shutil.rmtree(scratch, ignore_errors=True)

    print(f"{len(files)} Swift files, {len(chosen)} names: {', '.join(name for name, _ in chosen)}")
    print(f"{'ms, median / slowest':24}" + "".join(f"{os.path.basename(one.label)[:20]:>22}" for one in asked))
    print(f"{'start':24}" + "".join(f"{one.start:>22.0f}" for one in asked))
    for tool in TOOLS:
        cells = []
        for one in asked:
            values = one.times[tool].values()
            cells.append(f"{statistics.median(values):.0f} / {max(values):.0f}")
        print(f"{tool:24}" + "".join(f"{cell:>22}" for cell in cells))
    if options.each:
        for key in asked[0].times[options.each]:
            print(f"  {os.path.basename(key)[:22]:22}" + "".join(f"{one.times[options.each][key]:>22.0f}" for one in asked))
    return 0


if __name__ == "__main__":
    sys.exit(main())
