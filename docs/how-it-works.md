# How it works

This page explains the mental model behind `xcindex`: what the
index is, how freshness works, and why the tools prefer USRs over
symbol names.

## The index is not the plugin

Every time you build a project in Xcode, SourceKit (Apple's compiler
infrastructure) writes a full semantic index of your project to disk
under:

```
~/Library/Developer/Xcode/DerivedData/<Project>-<hash>/Index.noindex/DataStore/
```

That index already knows the difference between a class, a variable, and
a string literal. It understands Swift-specific semantics that textual
tools can't — protocol witnesses, extensions, `@objc` bridging,
overrides, conformances.

`xcindex` does not build anything and does not maintain its own
index. It **reads** Xcode's index using Apple's official
[`indexstore-db`](https://github.com/swiftlang/indexstore-db) library —
the same library SourceKit-LSP uses.

The upside: queries are sub-millisecond after the first one in a session
and match exactly what Xcode knows. The downside: if you haven't built
the project recently, the index is stale.

## Which units answer

The index is made of *units*: one per compilation of a source file. A store
keeps every unit it was given — one per platform variant and target a file
was compiled for (simulator, device, macOS), and older ones beside newer
ones — and IndexStoreDB answers from every unit it has loaded. Left alone,
an edited file answers twice, once at its stale lines, and a file that was
moved away keeps answering at a path that no longer exists.

So `xcindex` chooses the units that answer. It reads each unit's main file,
module, output file and write time (indexstore-db's `IndexStore` library),
and per main file and module registers every unit at least as new as the
source; when none is, the newest; for a source that no longer exists, none.
Units without a main file (modules, precompiled headers) always answer. The
database is opened with only those units registered.

Before each query it checks the store's unit directory and the sources, and
registers, drops or re-imports the units that changed, so units Xcode writes
while a session runs are seen at the next query. One loss is accepted: code
under `#if` that only one variant compiles is missing when that variant's
unit predates the file's last edit.

## Freshness

The index only refreshes when you build in Xcode. If Claude is editing
Swift files, the index immediately falls behind those files. The plugin
handles this with two hooks and one rule:

**Hooks.**
- A `SessionStart` hook scans the project at session start and prints a
  note if source files are newer than the index.
- A `PostToolUse` hook on `Edit|Write|MultiEdit` records the paths of
  edited Swift/ObjC files to a session state file in `$TMPDIR`.

**Rule.** Every MCP tool response calls `Freshness.staleNote(involvedPaths:)`
and appends a warning when returned paths overlap the session-edited set.
So if `find_references` returns 10 results and 3 of them are in files
Claude edited this session, Claude sees:

> Note: AppDelegate.swift, UserService.swift were edited this session
> after the index was built; results may be stale.

**Hooks warn, never act.** The plugin does not trigger builds on your
behalf. Auto-rebuilds fight the user — you decide when to rebuild.

The session state file's path is derived identically in three places
that *must* stay in sync byte-for-byte (see `CLAUDE.md` for the full
contract): the Swift code, `hooks/session-start.sh`, and
`hooks/post-edit.sh`. The `FreshnessTests` suite protects that contract.

## DerivedData resolution

Finding the right `Index.noindex/DataStore` from a project path:

1. If the caller passed `indexStorePath` explicitly, use it.
2. A directory `projectPath` resolves to the `.xcworkspace` (preferred)
   or `.xcodeproj` inside it.
3. Scan Xcode's `IDECustomDerivedDataLocation`, if set, and the default
   `~/Library/Developer/Xcode/DerivedData/`. A relative custom location
   resolves against the project's directory, as Xcode does, and holds
   an unhashed `<ProjectName>` folder; other locations hold hashed
   `<ProjectName>-*` folders. Both forms are matched.
4. Check each candidate's `info.plist` `WorkspacePath`, with symlinks
   resolved. A folder recorded for this project wins over a newer one
   recorded for another checkout (worktrees and clones share a project
   name). A folder with no record is used only if no folder matches.
   If every folder belongs to another checkout, nothing is returned
   rather than another checkout's index.
5. Among the remaining folders, pick the most recently modified.

## USR-first lookups

A USR (Unified Symbol Resolution identifier) is a string that uniquely
identifies a symbol across the whole index. Think of it like an email
address for a Swift symbol: `s:9CanaryApp11UserServiceC9fetchUser2idSSSgSS_tF`
is the USR of `UserService.fetchUser(id:)`.

Most tools in this plugin take a USR:

```
find_symbol("UserService")
    ↓ returns candidate USRs + kinds
find_references(usr: "s:...")
find_definition(usr: "s:...")
find_overrides(usr: "s:...")
find_conformances(usr: "s:...")
```

Skills train Claude to do this two-step: `find_symbol` first for
disambiguation (if more than one `UserService` exists), then the
USR-based tool. This matters because name-based lookups can be
ambiguous — two unrelated modules might both define `User`. USR-based
lookups can't.

## Why `grep` loses

The pitch in the README shows numbers ("up to 70% fewer files to
read"). The mechanism behind those numbers:

- **`grep` returns textual matches.** "User" matches `UserService`,
  `CurrentUser`, `userID`, `"user"` in a string literal, `// user`
  in a comment, and `User` in a completely unrelated module. You
  then have to read each file to figure out which hits are real.
- **`xcindex` returns symbol occurrences.** Each result is a
  `(file, line, column, role, USR)` tuple, where `role` tells you
  whether this is a definition, call, read, write, or override.
  Claude reads ±10 lines around each occurrence, not the whole file.

The plugin's hot path is sub-millisecond because `indexstore-db` keeps
the index memory-mapped after the first read. The first query in a
session pays a ~1–5 s warm-up to open the store; every subsequent query
is essentially free.

## What the index does NOT have

- **Live edits** — SourceKit writes the index during build. Edits you
  haven't built yet are invisible. (That's why the freshness hooks
  exist.)
- **SwiftPM packages you haven't built from their own root** — if your
  project is a workspace that references a package, make sure you've
  built *the workspace scheme* so the package's sources get indexed
  into the same DataStore.
- **Platforms you haven't built for** — if your project builds for iOS
  but you ran `swift build` from the command line (which targets
  macOS), the symbols for iOS-only code paths won't be in the index.
- **Generated code that `xcodebuild` doesn't see** — tools like SwiftGen
  and Sourcery must run before the build so their output is on disk
  when SourceKit indexes.

## Further reading

- [`apple/indexstore-db`](https://github.com/swiftlang/indexstore-db) —
  the query library this plugin wraps.
- Apple's blog post on
  [the Swift symbol graph](https://www.swift.org/documentation/articles/symbol-graph.html)
  — the conceptual foundation for how SourceKit models symbols.
- [Tools reference](tools-reference.md) — what each MCP tool does,
  signature, and example responses.
