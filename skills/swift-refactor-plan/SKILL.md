---
name: swift-refactor-plan
description: Write a plan for a Swift or Objective-C refactor, with no edits, from Xcode's index (every site, the risks, the recommended path) whenever the user wants to scope or preview a change first.
---

# When to use

Any request to understand a Swift change before making it qualifies, even without
the word "plan". Use it before swift-rename-symbol when the user wants to inspect
the surface first. Skip it and go straight to swift-rename-symbol /
swift-find-references when the user has clearly committed.

# What this skill does

Builds a written plan for a Swift refactor. It does **not** edit code. The plan
is what you hand to the user (or to swift-rename-symbol) so the actual edits can
happen with full context.

A good plan answers four questions:

1. **What's the target?** A specific symbol, or a file as a unit.
2. **What sites will change?** Every reference, grouped by file and line.
3. **What can go wrong?** Overrides, conformances, `@objc` bridging, public API
   crossing module boundaries, missing test coverage.
4. **How should it be executed?** A specific recommended path —
   `swift-rename-symbol`, manual edits in N files, or "this needs more design
   work first."

The xcindex MCP tools provide the raw data; this skill orchestrates the queries
and turns the result into a plan.

# How to use

## Step 1 — Decide the target shape

The user's phrasing tells you whether the unit is a **symbol** or a **file**.

- "Rename `fetchUser` to `loadUser`" → symbol.
- "What if I split `NetworkClient.swift` into two files" → file.
- "Migrate from `OldAuthAPI` to `NewAuthAPI`" → multiple symbols (treat each
  separately, then aggregate).

If the user named only a file but the change is really about a symbol inside it
(e.g. "what if I change the signature of the function in `Auth.swift`"),
disambiguate before querying.

## Step 2 — Gather data

Run only the queries that match the target shape. Skip anything irrelevant.

**Symbol target:**

1. `find_symbol(symbolName: <name>)` → resolve to a USR. If multiple results,
   pick the one matching the user's stated module/kind, or ask.
2. `find_definition(usr: <usr from step 1>)` → confirm the definition site.
3. `find_references(usr: <usr from step 1>, maxResults: 200)` → every reference to
   that one symbol. Its overrides and implementations are symbols of their own: step 4.
4. If the symbol is a method or property, a protocol's requirement included:
   `find_overrides(usr: <usr from step 1>)` → its direct overrides, or the
   requirement's implementations. They break silently if missed, and so do their callers:
   - The answer gives locations, not USRs. Match each to a `Defined at` line in step 1's
     answer, then run steps 3 and 4 on that USR, until no new one turns up (an override
     of an override is not in the first answer).
   - A location that matches none is a subclass that inherits the implementation:
     nothing is written there.
   - If the symbol's own definition row in step 3 is marked `overrideOf`, it overrides or
     implements another symbol, which must change too. Run `find_overrides` on the other
     symbols of step 1 to find the one that lists it. If none does, it may be the SDK's,
     which cannot change: say so in the plan.
5. If the symbol is a protocol: `find_conformances(usr: <usr from step 1>)` — every
   conformer must update.

**File target:**

1. `blast_radius(filePath: <abs path>)` → `directDependents`, `affectedFiles`,
   `coveringTests`.
2. Optionally narrow per-symbol with `find_references` for the specific symbols
   inside the file the user is changing.

## Step 3 — Surface risks

Walk the results and flag each of these that applies:

| Risk | Signal |
| --- | --- |
| **Overrides** | `find_overrides` returns ≥1 site — subclasses must change in lockstep. |
| **Protocol conformances** | `find_conformances` returns ≥1 site — every conformer must update. |
| **`@objc` bridging** | `find_references` returns sites with `.dynamic` role — Objective-C call sites outside the index may exist. |
| **Cross-module public API** | Reference sites span multiple modules — downstream packages may break. |
| **No covering tests** | `blast_radius.coveringTests` is empty for the affected files — regression risk; recommend adding one before the change. |
| **Stale index** | MCP returned a freshness warning — note that the plan may be incomplete until the user rebuilds. |

A risk-free plan is fine — write "No notable risks" rather than inventing
filler.

## Step 4 — Write the plan

Size the plan to the change. For a few sites, the target, the sites, and a line each
on risks, tests and the recommended path are enough, with no headings. For a larger
change use these sections, and leave out one that has nothing to say, except risks and
missing tests, which are always stated:

```markdown
## Refactor plan: <one-line description>

**Target:** <symbol or file, with USR if applicable>
**Type:** <rename | signature change | extraction | migration | other>
**Total impact:** <N files, M reference sites>

### Sites by file

- `path/to/A.swift` (<count>)
  - L<line> — <role: call | override | conformance | definition | test>
  - L<line> — ...
- `path/to/B.swift` (<count>)
  - ...

### Covering tests

- `path/to/ATests.swift`
- ...

(or "None — recommend adding test coverage before proceeding")

### Risks

- ⚠ <risk> — <one-sentence explanation>
- ✓ <thing-that-could-have-been-a-risk-but-isn't>

### Recommended execution

<one of:>
- Use `swift-rename-symbol` — dispatches the rename via the
  swift-refactor-specialist subagent. Estimated subagent context: ~Xk tokens
  (roughly: site count × 80 tokens/site + 200 tokens/file read).
- Manual edits in <list of files> — recommended when sites need
  case-by-case judgment (e.g. some calls need migration shims).
- Pause and decide on <X> first — recommended when the plan surfaces a design
  question the rename can't resolve (e.g. an `@objc` requirement, a behavior
  change disguised as a rename).
```

## Step 5 — Hand off

End your message by telling the user what's available next:

- "Want me to dispatch this to swift-rename-symbol?" (if the recommendation is
  the automated path)
- "Want me to start with `<file>` so you can review the first edit?" (if manual)
- "Want me to look at <X> before we decide?" (if paused)

Don't start editing on your own — this skill's job ends with the plan.

# Example

**User:** "I'm thinking about renaming `fetchUser` to `loadUser`. What would
that touch?"

**You:**

1. `find_symbol(symbolName: "fetchUser")` → one USR, in `MyApp.UserService`.
2. `find_references(usr: "s:9MyApp11UserServiceC9fetchUserSiyF", maxResults: 200)` → 4 sites in 3 files.
3. `find_overrides(usr: "s:9MyApp11UserServiceC9fetchUserSiyF")` → 0 (no subclass overrides it).
4. Review the role of each site (calls vs definition).

> Renaming `UserService.fetchUser` to `loadUser` touches 4 sites in 3 files:
> `UserService.swift` L42 (definition), `AuthFlow.swift` L18 and L24 (calls),
> `UserServiceTests.swift` L12 (call). No notable risks: no overrides, no protocol
> requirement, not `@objc`. `UserServiceTests` covers it. I recommend
> `swift-rename-symbol`.

"Want me to dispatch this to `swift-rename-symbol`?"

# When this skill won't help

- The user has already committed and just wants action — go to
  `swift-rename-symbol` directly.
- The change is a pure behavior change inside a single function with no API
  surface — there's nothing to plan; just edit.
- The user is asking a textual question ("how many places say `TODO`?") — that's
  Grep, not the index.

# Related skills

- **swift-rename-symbol** — the execution path this plan often recommends.
- **swift-find-references** — the underlying query for symbol-level sites; use
  it directly when the user only wants the reference list.
- **swift-blast-radius** — the underlying query for file-level impact; use it
  directly when the user only wants the affected-files set.
