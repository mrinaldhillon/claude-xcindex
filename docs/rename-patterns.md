# The Swift patterns plan_rename is tested on

`service/Tests/Fixtures/RenamePatterns` is one package that writes a name in
every way listed here. `RenamePatternsTests` plans a rename of each symbol it
declares, applies all the plans at once to a copy, and builds the copy with its
tests. It also checks what is refused and what is not green, with the reasons.

The list comes from the Swift compiler's own tests of renaming
(`test/refactoring`) and of indexing (`test/Index`), its release notes, the
names it looks for (`include/swift/AST/KnownIdentifiers.def`), and faults found
in real projects. When a real project breaks a rename, its pattern goes into the
package first, and is fixed after.

## Renamed (green)

| Pattern | File |
| --- | --- |
| Nested, generic, constrained and composed types; type aliases, extensions, metatypes, casts, `some` and `any` | `Types.swift` |
| Typed throws, noncopyable types, global actors, `Self.Nested` | `Types.swift` |
| Module-qualified names (`Kit.Remote`), scoped imports | `Types.swift` |
| Module selectors (`Kit::Remote`, `x.Kit::member`) | `Text.swift` |
| Overloads, references with and without labels, curried and unbound methods, `async let`, `defer` | `Functions.swift` |
| Default arguments, variadics, several trailing closures, autoclosures, result builders | `Functions.swift`, `Wrappers.swift` |
| Names in backticks, non-ASCII names, string interpolation at any depth | `Functions.swift`, `Properties.swift` |
| Memberwise initializer labels, in calls, `.init(…)`, `Type.init(a:b:)`, trailing closures and attributes | `Properties.swift`, `Text.swift` |
| `if let name`, `guard let name`, `[name]` captures, shadowing, `inout`, tuples | `Properties.swift` |
| Key paths, `#keyPath`, `#selector`, `@dynamicMemberLookup` | `Properties.swift` |
| `$name` and `_name` of a property wrapper or macro (`@State`, `@Binding`, `@TaskLocal`, `@Observable`, a wrapper of the project's own) | `Wrappers.swift` |
| `@Entry`, `#Predicate`, `#Preview`, `SortDescriptor`, Swift Testing's macros | `Wrappers.swift`, `AppTests.swift` |
| Enum cases in every kind of pattern, with labels, `indirect`, as functions | `Enums.swift` |
| A coding key with its property or case, also through `typealias CodingKeys` | `Enums.swift`, `StoredNamesTests` |
| Overrides, requirements, witnesses, defaults, associated types, a class that satisfies a requirement by inheritance, optional Objective-C requirements | `Conformances.swift` |
| C functions, Objective-C classes, methods and properties, from both languages | `Bridged.swift`, `CBridge` |

## Shown, but not green

| Pattern | Reason in the plan |
| --- | --- |
| Codable properties and cases (also through a protocol of the project's own), cases of a `String` or other text raw type without a raw value, SwiftData models and properties, Core Data classes and `@NSManaged` properties | `name_is_stored` |
| Code under an `#if` that was not built or in a file of no target, a typed error in a function type | `not_in_index` |
| A use in a file the build or a build plugin writes | `generated_source` (red) |
| A name Swift gives differently from C or Objective-C; an Objective-C enum, whose name decides its cases' | `objc_bridge` |

`not_in_index` places are found by name, so one can be another symbol of the
same name: read each before editing it. A generic parameter, or a type declared
inside a function, of that name is told apart and left out.

## Refused

| Pattern | Reason |
| --- | --- |
| Operators, `init`, `subscript`, raw identifiers (`` `two words` ``) | `not_a_plain_identifier` |
| `wrappedValue`, `projectedValue`, `buildBlock` and the like, `appendInterpolation`, `dynamicallyCall`, `callAsFunction`, `main`, `CodingKeys`, and a case's `RoundCodingKeys` with their cases | `name_known_to_compiler` |
| Implementations of an SDK's or a dependency's requirement (`body`, `id`, `hash(into:)`) | `overrides_symbol_outside_project` |
| What a dependency declares, in its checkout | `sdk_symbol_rename` |
| What the build or a build plugin writes | `generated_source` |
| Parameters | `local_symbol` |

## Not covered

- Argument labels: `fetch(id:)` to `fetch(by:)`. Only the name before the
  parentheses is renamed.
- Local variables, and what is declared inside a function: the index leaves
  them out.
- Names in comments and strings: `@available(renamed:)`, `Selector("name")`,
  the type name in `#externalMacro`, asset and localization keys.
- Uses in Objective-C, C and C++ files that no indexed build compiled.
- The names of files.
- Names in storyboards, xibs, Core Data models and `Info.plist`.
- Whether the new name is free. A file of the plan that already has it is
  reported (`new_name_in_use`), not judged.
- A macro declared in the project, and C++: not tested.
