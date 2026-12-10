---
name: swift-find-references
description: Find every semantic reference to a Swift or Objective-C symbol from Xcode's index (who calls X, what uses X) before grep or reading files to trace a call chain.
---

# When to use

Trigger on phrasing like "where is X called", "what uses X", "find all references
to X", "callers of fetchUser", "who calls this", "what depends on Y", "trace the
callers of Z", "estimate the impact of changing the signature of X". Reach for
this skill BEFORE reading multiple files to trace a call chain and BEFORE
editing any public API. When every use matters (a rename, a deletion as unused,
a signature change), follow it with a word search for the name: the index has
no entries for files outside the Xcode build, such as a local package's tests. For broader scoping
(sites + risks + recommended execution path) use swift-refactor-plan instead.
Skip only when the symbol is obviously local to a single file or the user is
searching string literals/comments (use Grep for those).

# What this skill does

Maps a symbol name to its semantic reference set using the Xcode IndexStoreDB.
The index distinguishes a `UserService` class from a `userService` variable, from
a `UserService` token in a comment, and from `UserService` defined in another
module. Grep cannot.

# How to use

1. **Disambiguate first.** Call `find_symbol` with the name to get candidate USRs.
   - Multiple results: pick the one matching the right module/kind, or ask the
     user which they meant.
   - One result: proceed.

2. **Find references.** Call `find_references` with the `symbolName`.
   - `maxResults: 100` is the default and covers most symbols.
   - Framework entry points or common types: bump to `200–500`.

3. **Read surgically.** Open only the files in the result, and only ±10 lines
   around each reported occurrence. Do not read whole files — the index already
   told you the lines that matter.

4. **Cross-check when completeness matters.** A word search for the name finds
   uses in files the index has no entries for; anything it finds that the index
   did not is a use to add, or a comment or string to ignore.

# Token-saving pattern

```
BAD:  rg "UserService" --include="*.swift"
      → 40 noisy matches, 8 full file reads, unrelated comment hits
GOOD: find_references("UserService")
      → 6 exact locations, 6 focused ±10-line reads
```

# Example

User: "What calls `fetchUser`?"

1. `find_symbol(symbolName: "fetchUser")` → USR `s:9MyApp...fetchUseryySiF`
2. `find_references(symbolName: "fetchUser")` → 4 call sites
3. Read those 4 windows. Done.

# When it won't help

- Local symbol used only in its defining file — just read the file.
- The user is asking about a string literal, log message, or comment — that's a
  text search, not a symbol search.
- The index is stale and the user hasn't built recently — `find_references` will
  silently miss new sites. The MCP server appends a freshness warning when it
  detects stale results; honor it.
- The project has never been built in Xcode (no DerivedData) — there is no index
  yet.

# Related skills

- **swift-refactor-plan** — when the user wants a full plan (sites + risks +
  recommended next step), not just the reference list.
- **swift-blast-radius** — when the unit of analysis is a *file*, not a symbol.
- **swift-rename-symbol** — when the user has committed to renaming and wants the
  edits applied.
