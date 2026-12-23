---
name: swift-rename-symbol
description: Execute a rename the user has committed to, of a Swift or Objective-C symbol across the codebase from Xcode's index, through the swift-refactor-specialist subagent.
---

# When to use

Use this skill only once the user has committed to the rename. If they're still
scoping it, use swift-refactor-plan first — it produces the plan, this skill
executes it. Skip when the rename is local to a single file (just use Edit
directly).

No range of a `plan_rename` answer is applied unread. A red one's file changed
after the index last read it, or the old name is not at that spot. A green one can
be wrong too: the tool does not check rows the compiler generated, so `Self(...)`
or the start of a macro call can come back green.

# What this skill does

Performs an index-backed rename: every reference site for the symbol's USR is
edited, then a word search for the old name finds the real uses the index missed
(a branch of `#if` not compiled, a file in no target), and those are edited too.
Comments, string literals and other symbols of the same name are left alone and
listed in the summary.

The work is delegated to the **swift-refactor-specialist** subagent. The main
session doesn't read 50 files — it gets a short summary back.

# How to use

1. Confirm with the user that this is an execution step, not a scoping step.
   If you're not sure, run `swift-refactor-plan` first and ask.
2. Announce: "I'll dispatch the rename to the swift-refactor-specialist."
3. Hand the subagent: old name, new name, project path (or index store path).
4. Review the returned summary; spot-check 2–3 representative sites if the
   rename touched many files. If it says the word search was not done, do it
   yourself: search the Swift/ObjC sources for the old name as a whole word.

# What the subagent does

The subagent has `find_symbol`, `find_references`, `find_definition`,
`find_overrides`, `find_conformances`, `blast_radius`, `plan_rename`, `status`,
`Read`, `Edit`, and `Grep`. It will:

1. `find_symbol(symbolName: "OldName")` → resolve to a USR + definition site.
2. Confirm the USR is the right kind/module. If multiple match, return to the
   main session and ask.
3. `find_references(usr: "<USR from step 1>")` → that symbol's occurrences. Skip rows
   marked `implicit`: the compiler generated them; they are not written in the source.
   Then the same for each override and implementation, which have USRs of their own.
4. Where the project allows it, `plan_rename(usr: "<USR from step 1>", newName: "NewName")`
   → a list of ranges to check against step 3. Some projects deny this tool; the rename
   does not need it.
5. Read each site, then `Edit` it precisely where the old name stands. The definition
   site is handled last and may need a different replacement (e.g. class header vs.
   body usage).
6. `Grep` for the old name as a whole word: edit the real uses the index missed.
7. Return: number of files touched, list of edited paths, anything skipped, and
   every place the old name still stands.

# Edge cases the subagent flags

- **Overloads** — multiple USRs for the same name. Surface the choice; don't
  guess.
- **`@objc` bridging** — `find_references` flags `.dynamic` roles. Objective-C
  call sites *outside* the index are invisible; warn the user.
- **Extensions in other files** — included by the index; check `containedBy`
  roles in the result so extension headers update with the type.
- **Protocol conformances and overrides** — use `find_overrides` and
  `find_conformances` to avoid leaving a dangling subclass.
- **Test doubles / mocks** — `coveringTests` from `blast_radius` should also
  update; the subagent reports any mock site it edits.

# Token budget

A rename touching ~8 files: ~2,000 tokens in the subagent context vs ~15,000 if
done inline in the main session. The subagent isolation is the point.

# Related skills

- **swift-refactor-plan** — produce a written plan first; recommended whenever
  the rename is non-trivial or the user hasn't seen the surface.
- **swift-find-references** — if you only want references, not edits.
- **swift-blast-radius** — for file-level (not symbol-level) impact.
