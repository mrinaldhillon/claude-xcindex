import Foundation
import IndexStoreDB
import Testing
@testable import xcindex

/// Every way Swift writes a name, taken from the Swift compiler's own tests of
/// renaming (test/refactoring) and of indexing (test/Index), in one package:
/// Fixtures/RenamePatterns. Each symbol it declares is renamed, all at once,
/// and the result is built. docs/rename-patterns.md lists the patterns.
///
/// A real project that breaks a rename shows a pattern missing there: it goes
/// into the package first.
@Suite("plan_rename over every Swift pattern")
struct RenamePatternsTests {
    struct Outcome {
        /// `File.swift name` of each symbol, and its plan.
        var plans: [(symbol: String, plan: RenamePlan)] = []
        var buildErrors: [String] = []
        /// `File.swift:line:column` of the written rows find_references gives a type.
        var references: [String: [String]] = [:]
    }

    static let fixture = FixtureBuilder.canaryAppDir.deletingLastPathComponent().appendingPathComponent("RenamePatterns")

    private static func copy(_ source: URL, _ name: String) throws -> URL {
        let copy = FixtureBuilder.temporaryRoot.appendingPathComponent("xcindex-\(name)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        for entry in ["Package.swift", "Sources", "Tests"] {
            try FileManager.default.copyItem(at: source.appendingPathComponent(entry), to: copy.appendingPathComponent(entry))
        }
        return copy
    }

    private static func sources(under root: URL) throws -> [URL] {
        try FileManager.default.subpathsOfDirectory(atPath: root.path)
            .filter { ["swift", "h", "m"].contains(($0 as NSString).pathExtension) && $0 != "Package.swift" && !$0.hasPrefix(".build") }
            .sorted().map { root.appendingPathComponent($0) }
    }

    /// Plans a rename of every symbol the package declares, applies the plans
    /// to a copy and builds it.
    private static let outcome = Task { () throws -> Outcome in
        let root = try copy(fixture, "patterns")
        let built = try FixtureBuilder.buildSPMIndex(packagePath: root, sourceDir: root, reuseScratch: nil, buildTests: true)
        let querier = try await IndexQuerier.open(storePath: built.storePath)
        let planner = RenamePlanner(querier: querier)
        var outcome = Outcome()
        var seen = Set<String>()
        for file in try sources(under: root) {
            let declared = querier.occurrences(inFile: file.path).filter {
                $0.roles.contains(.definition) && !$0.roles.contains(.implicit) && $0.symbol.kind != .extension
                    && $0.symbol.kind != .module && !$0.roles.contains(.accessorOf)
            }.sorted { ($0.location.line, $0.location.utf8Column) < ($1.location.line, $1.location.utf8Column) }
            for symbol in declared where seen.insert(symbol.symbol.usr).inserted {
                let plan = planner.plan(usr: symbol.symbol.usr, newName: "renamed")
                outcome.plans.append((
                    "\(file.lastPathComponent) \(symbol.symbol.name)",
                    plan.refusal == nil ? UnindexedUses.adding(to: plan, querier: querier, root: root.path) : plan
                ))
            }
        }
        for name in ["Remote", "Signal"] {
            let usrs = Set(querier.findSymbol(symbolName: name).map(\.usr))
            outcome.references[name] = querier.findRefs(usrs: usrs).filter { !$0.roles.contains("implicit") }
                .map { "\(($0.path as NSString).lastPathComponent):\($0.line):\($0.column)" }
        }
        let renamed = try copy(fixture, "renamed")
        try apply(outcome.plans.map(\.plan), from: root.path, to: renamed.path)
        do {
            _ = try FixtureBuilder.buildSPMIndex(packagePath: renamed, sourceDir: renamed, reuseScratch: nil, buildTests: true)
        } catch {
            outcome.buildErrors = errorLines("\(error)")
        }
        return outcome
    }

    /// `File.swift:line:column: error: …` of each distinct compile error.
    private static func errorLines(_ log: String) -> [String] {
        let lines = log.components(separatedBy: "\n").filter { $0.contains("error:") }.compactMap { line in
            line.range(of: #"[A-Za-z]+\.(swift|m|h):\d+:\d+: .*"#, options: .regularExpression).map { String(line[$0]) }
        }
        return lines.isEmpty ? [String(log.suffix(2000))] : Set(lines).sorted()
    }

    /// Whether a rename is applied: not where it needs a person (a name the
    /// other language gives, a file the build writes).
    private static func isApplied(_ plan: RenamePlan) -> Bool {
        plan.refusal == nil && !plan.ranges.contains { $0.reasons.contains(.objcBridge) || $0.tier == .redStale }
    }

    /// Writes each plan's new name, one of its own, at its ranges under `to`.
    private static func apply(_ plans: [RenamePlan], from: String, to: String) throws {
        var edits: [String: [String: (range: RenameRange, name: String)]] = [:]
        for (number, plan) in plans.enumerated() where isApplied(plan) {
            let places = plan.ranges.map { (file: IndexQuerier.canonical($0.path), place: "\($0.line):\($0.column)", range: $0) }
            // A member of a family already renamed.
            guard !places.contains(where: { edits[$0.file]?[$0.place] != nil }) else { continue }
            let base = RenamePlanner.baseName(of: plan.oldName)
            let name = (base.first?.isUppercase == true ? "Zz" : "zz") + base.filter { $0.isLetter || $0.isNumber } + "\(number)"
            for place in places { edits[place.file, default: [:]][place.place] = (place.range, name) }
        }
        let root = IndexQuerier.canonical(from)
        for (file, places) in edits {
            guard file.hasPrefix(root + "/") else { continue }
            var lines = try Data(contentsOf: URL(fileURLWithPath: file)).split(separator: 0x0A, omittingEmptySubsequences: false).map { Array($0) }
            for (range, name) in places.values.sorted(by: { ($0.range.line, $0.range.column) > ($1.range.line, $1.range.column) }) {
                lines[range.line - 1].replaceSubrange((range.column - 1) ..< (range.endColumn - 1), with: Array(name.utf8))
            }
            try Data(lines.joined(separator: [0x0A])).write(to: URL(fileURLWithPath: to + file.dropFirst(root.count)))
        }
    }

    @Test("every symbol renamed at once still builds")
    func everythingBuilds() async throws {
        let outcome = try await Self.outcome.value
        #expect(outcome.plans.count > 200)
        for error in outcome.buildErrors {
            Issue.record("\(error)")
        }
    }

    @Test("find_references gives each use once, where the name is written")
    func references() async throws {
        let references = try await Self.outcome.value.references
        // `Kit::Remote`, twice: at `Remote`, not at `Kit`.
        #expect(references["Remote"]?.filter { $0.hasPrefix("Text.swift:15:") } == ["Text.swift:15:22", "Text.swift:15:36"])
        // `case Signal.nested`: the index has a second row at `nested`.
        #expect(references["Signal"]?.filter { $0.hasPrefix("Enums.swift:16:") } == ["Enums.swift:16:10"])
    }

    @Test("what is refused, and why: parameters apart, only names that cannot be another")
    func refusals() async throws {
        var refused: [String: Set<String>] = [:]
        for (symbol, plan) in try await Self.outcome.value.plans {
            if let reason = plan.refusal?.reason { refused[reason, default: []].insert(symbol) }
        }
        #expect(refused.removeValue(forKey: "local_symbol")?.isEmpty == false)
        #expect(refused == [
            "name_known_to_compiler": [
                "Enums.swift CodingKeys", "Functions.swift callAsFunction(_:)", "Functions.swift main()", "Wrappers.swift wrappedValue",
                "Wrappers.swift projectedValue", "Wrappers.swift buildBlock(_:)", "Wrappers.swift buildOptional(_:)",
                "Wrappers.swift buildEither(first:)", "Wrappers.swift buildEither(second:)",
                "Wrappers.swift appendInterpolation(padded:)", "Wrappers.swift dynamicallyCall(withArguments:)",
                "Text.swift wrappedValue", "Text.swift projectedValue"
            ],
            "not_a_plain_identifier": [
                "AppTests.swift raw identifier()", "Conformances.swift ==(_:_:)", "Enums.swift init(from:)",
                "Functions.swift +(_:_:)", "Functions.swift subscript(_:)", "Functions.swift √(_:)",
                "Kit.swift init()", "Kit.swift init(level:)", "Properties.swift init(twice:)",
                "Properties.swift subscript(_:)", "Properties.swift subscript(dynamicMember:)", "Types.swift init(_:)",
                "Types.swift init(size:)", "Wrappers.swift init()", "Wrappers.swift init(choice:model:)",
                "Wrappers.swift init(heading:)", "Wrappers.swift init(wrappedValue:limit:)"
            ],
            "overrides_symbol_outside_project": [
                "Conformances.swift description", "Conformances.swift hash(into:)", "Conformances.swift id",
                "Conformances.swift next()", "Types.swift shared", "Wrappers.swift body"
            ]
        ])
    }

    @Test("what is not green, and why: stored names, the other language's names, code not in the index")
    func notGreen() async throws {
        var marked: [String: Set<String>] = [:]
        for (symbol, plan) in try await Self.outcome.value.plans {
            for range in plan.ranges where range.tier != .greenIndexstore {
                let why = ([range.tier.rawValue] + range.reasons.dropFirst(range.reasons.count - 1).map(\.rawValue)).joined(separator: " ")
                marked[why, default: []].insert("\(symbol) at \((range.path as NSString).lastPathComponent):\(range.line)")
            }
        }
        #expect(marked == [
            "yellow-disagreement name_is_stored": [
                "Enums.swift hello at Enums.swift:21", "Enums.swift identifier at Enums.swift:25",
                "Enums.swift nickname at Enums.swift:25", "Enums.swift first at Enums.swift:28",
                "Enums.swift part at Enums.swift:32", "Enums.swift yes at Enums.swift:35",
                "Enums.swift no(reason:) at Enums.swift:35", "Wrappers.swift Record at Wrappers.swift:62",
                "Wrappers.swift heading at Wrappers.swift:63", "Wrappers.swift children at Wrappers.swift:64",
                "Wrappers.swift Leaflet at Wrappers.swift:67", "Wrappers.swift size at Wrappers.swift:67",
                "Enums.swift kept at Enums.swift:37"
            ],
            "yellow-disagreement objc_bridge": [
                "CBridge.h BridgeShade at CBridge.h:8", "CBridge.m bridge_named at Bridged.swift:15", "CBridge.m sumOf:with: at Bridged.swift:17",
                "CBridge.h BridgeShadeLight at Bridged.swift:17", "CBridge.h BridgeShadeDark at Bridged.swift:16"
            ],
            "yellow-disagreement not_in_index": [
                "Functions.swift over() at Properties.swift:64", "Functions.swift over(_:) at Properties.swift:64",
                "Functions.swift over(value:) at Properties.swift:64", "Properties.swift Store at Properties.swift:64",
                "Properties.swift amount at Properties.swift:64", "Types.swift Outer at Properties.swift:65",
                "Types.swift Inner at Properties.swift:65", "Types.swift Failure at Types.swift:38",
                "Types.swift Failure at Types.swift:41", "Types.swift Failure at Types.swift:43",
                "Text.swift Sheet at Text.swift:19", "Text.swift width at Text.swift:19"
            ]
        ])
    }
}
