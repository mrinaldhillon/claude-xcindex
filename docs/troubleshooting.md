# Troubleshooting

If something's not working, **run the diagnostic first**:

```sh
./bin/xcindex-doctor
```

It checks Xcode, `libIndexStore.dylib`, `swiftc`, the cached binary, your
project's DerivedData, and index freshness — each line prints `OK` or
`FAIL` with a remediation hint. You can also pass `--project /path/to/Foo.xcodeproj`
to point at a specific project instead of auto-detecting from the current
directory.

If the doctor is green but Claude still isn't using the tools, check
`/plugin` and `/xcindex:status` in a Claude Code session to confirm the
MCP server is registered.

---

## "No Xcode index found for `<project>`."

Xcode writes the symbol index during builds. If you haven't built the
project in Xcode, there's nothing for `xcindex` to read.

**Fix:** open the project in Xcode and build it (Cmd+B). Or, if you
prefer command-line, run `/xcindex:setup` in Claude Code and it will
build each scheme with `xcodebuild` after confirming with you.

Once a build completes, `~/Library/Developer/Xcode/DerivedData/<Project>-*/Index.noindex/DataStore`
will exist and `xcindex` can read it.

## "N Swift file(s) newer than the index."

Expected if you've been editing. Xcode re-indexes changed files on its own
while the project is open, or on a build in Xcode or with `xcodebuild`. A
file only a local package's own index holds (its tests, when the app's
scheme does not build them) is re-indexed by `swift build --build-tests` in
the package, or by a language server started after the change. Until then,
answers name the files that changed after the index last read them, and
`status` lists them, marking the package's own.

**Fix:** keep the project open in Xcode, or build; for a package's files,
run `swift build --build-tests` in it. The rest of the index stays
authoritative meanwhile.

## Tools don't appear in Claude Code

1. Run `/plugin` — `xcindex` should be listed. If it isn't,
   install it: `/plugin marketplace add mrinaldhillon/claude-xcindex`, then
   `/plugin install xcindex@mrinal-xcindex`.
2. If it's listed but neither the `mcp__xcindex__*` (project install) nor
   `mcp__plugin_xcindex_xcindex__*` (plugin install) tools are present, the
   launcher couldn't resolve the Swift binary. Check:
   - `bin/xcindex` exists and is executable, **or**
   - `service/.build/release/xcindex` exists (from-source build), **or**
   - A matching asset exists at
     <https://github.com/mrinaldhillon/claude-xcindex/releases>.
3. As a fallback, run `/xcindex:setup` — it will rebuild from source if
   the binary is missing.

## Custom DerivedData location

Xcode stores a custom path in `IDECustomDerivedDataLocation`. The plugin
reads this preference automatically, so no configuration is needed.

If it's still not found, run `/xcindex:status` and it will report the
exact path it looked in.

## A function in the source is not found

The compiler leaves out of the index what is declared inside a function: a
nested function, a local variable. No name finds those; a word search does.

The index stores a function with its argument labels (`fetchUser(id:)`). Its
bare name (`fetchUser`) finds it whatever the labels, but the beginning of a
name (`fetch`) finds nothing. An Objective-C method is named by its selector
(`save:completion:`); the first part of a selector (`save`) does not find it.

## `find_conformances` shows no results for a Swift protocol

This was a bug prior to the post-v1.0 fix — Swift protocol conformance
isn't recorded as a direct class→protocol relation in the index; it's
stored as per-method `.overrideOf` relations on the witness functions.
The current build traverses that correctly.

If you're on an older version, `/plugin update` and retry.

## Install from source on a fresh machine

```sh
git clone https://github.com/mrinaldhillon/claude-xcindex.git
cd claude-xcindex
make build                       # ~30s on an M-series Mac
./bin/xcindex-doctor             # confirm environment is ready
# Then in Claude Code:
/plugin install /absolute/path/to/claude-xcindex
```

## Still stuck

Open an [issue](https://github.com/mrinaldhillon/claude-xcindex/issues/new/choose).
The bug-report template asks for the fields that diagnose most
problems — please include the full `xcindex-doctor` output.
