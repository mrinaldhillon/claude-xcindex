import Foundation
import IndexStoreDB
import Testing
@testable import xcindex

/// plan_rename on names that are written, or used, in an unusual way: each
/// was a wrong, partial or useless plan (mrinaldhillon/ios-kit#53).
@Suite("plan_rename and how names are written")
struct RenameNamesTests {
    private static let swift = """
    import CThing
    import Foundation
    struct Box { var `repeat`: Int; static func one() -> Box { Box(repeat: 1) }; func two() -> Box { Self.one() } }
    func ticks(_ b: Box) -> Int { b.`repeat` + b.repeat }
    func labels(param value: Int) -> Int { value + 1 }
    struct Op { static func + (a: Op, b: Op) -> Op { a }; subscript(i: Int) -> Int { i } }
    func load() { CThing().loadItem(1); CThing().fetch(withID: 2) }

    """

    /// Every way to write the label `footer` of a memberwise initializer, and
    /// words that look like it and are not.
    private static let calls = """
    struct Pane { var title = "x"; var top: () -> Int = { 0 }; var footer: () -> Int = { 0 }; var tail = 0 }
    func plain() -> Pane { .init(title: "a, footer: \\([1].map { ["footer": $0] }) (", footer: { 1 }) }
    func nested() -> Pane { .init(title: other(footer: 1) /* , footer: */, footer: { 2 }, tail: 3) }
    func trailing() -> Pane { Pane { 1 } footer: { 2 } }
    func split() -> Pane {
        .init(title: #"("#, // , footer: 1
              footer: { 3 })
    }
    func reference() -> (String, @escaping () -> Int, @escaping () -> Int, Int) -> Pane { Pane.init(title:top:footer:tail:) }
    func omitted() -> Pane { .init(title: "footer") }
    func other(footer: Int) -> String { "" }

    """

    /// `@State` makes `$count` and `_count`; `Backed` writes its own `_size`.
    private static let state = """
    import SwiftUI
    struct Counter: View {
        @State private var count = 0
        init(from start: Int) { _count = State(initialValue: start) }
        var body: some View { Stepper("\\(count)", value: $count) }
    }
    struct Backed { private var _size = 1; var size: Int { _size } }
    enum Trace { @TaskLocal static var asker = 0; static func ask() -> Int { Trace.$asker.get() } }
    @TaskLocal var globalAsker = 0
    func askAll() -> Int { $globalAsker.get() }
    struct PanelView: View {
        @State
        private var panelView = 0
        struct Inner: View { @State var panelView = 1; var body: some View { Stepper("", value: $panelView) } }
        var body: some View { Stepper("", value: $panelView) }
    }

    """

    private static let files = [
        "Package.swift": """
        // swift-tools-version: 6.0
        import PackageDescription
        let package = Package(name: "Names", platforms: [.macOS(.v15)], targets: [.target(name: "CThing"), .target(name: "Names", dependencies: ["CThing"])])

        """,
        "Sources/CThing/include/CThing.h": """
        #import <Foundation/Foundation.h>
        @interface CThing : NSObject
        - (void)loadItem:(int)item;
        - (void)fetchWithID:(int)ident;
        @end

        """,
        "Sources/CThing/CThing.m": """
        #import "CThing.h"
        @implementation CThing
        - (void)loadItem:(int)item {}
        - (void)fetchWithID:(int)ident {}
        @end

        """,
        "Sources/Names/Names.swift": swift,
        "Sources/Names/Calls.swift": calls,
        "Sources/Names/State.swift": state
    ]

    private static func build() throws -> (root: URL, built: BuiltIndex) {
        let root = FixtureBuilder.temporaryRoot.appendingPathComponent("xcindex-names-\(UUID().uuidString)")
        for (path, text) in files {
            let file = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        return try (root, FixtureBuilder.buildSPMIndex(
            packagePath: root, sourceDir: root.appendingPathComponent("Sources/Names"), reuseScratch: nil
        ))
    }

    private static let fixture = Result { try build() }

    private static func plan(_ name: String, kind: String? = nil) async throws -> RenamePlan {
        let querier = try await IndexQuerier.open(storePath: fixture.get().built.storePath)
        let found = querier.findSymbol(symbolName: name).filter { kind == nil || $0.kind == kind }
        return try RenamePlanner(querier: querier).plan(usr: #require(found.first?.usr), newName: "renamed")
    }

    private static func text(at range: RenameRange) throws -> String {
        let lines = try String(contentsOfFile: range.path, encoding: .utf8).components(separatedBy: "\n")
        let bytes = Array(lines[range.line - 1].utf8)[(range.column - 1) ..< (range.endColumn - 1)]
        return try #require(String(bytes: bytes, encoding: .utf8))
    }

    @Test("a range over a name in backticks covers both backticks")
    func backticks() async throws {
        let texts = try await Self.plan("repeat").ranges.map(Self.text)
        #expect(Set(texts) == ["`repeat`", "repeat"])
    }

    @Test("a use written Self is left out: there is nothing to rename")
    func selfIsLeftOut() async throws {
        let plan = try await Self.plan("Box")
        #expect(!plan.ranges.isEmpty)
        #expect(plan.summary.redStale == 0)
        #expect(try plan.ranges.allSatisfy { try Self.text(at: $0) == "Box" })
    }

    @Test("a symbol declared in a file the build generates is refused")
    func generatedSource() {
        let backend = DefinitionOnlyBackend(path: "/p/.build/out/Intermediates.noindex/A.build/DerivedSources/resource_bundle_accessor.swift")
        let plan = RenamePlanner(querier: backend).plan(usr: "s:x", newName: "renamed")
        #expect(plan.refusal?.reason == "generated_source")
    }

    @Test("a property's plan covers the $ and _ names a macro makes of it, and leaves those marks")
    func macroCompanions() async throws {
        let plan = try await Self.plan("count", kind: "instanceProperty")
        #expect(plan.ranges.map(\.line) == [3, 4, 5, 5])
        #expect(try plan.ranges.allSatisfy { try Self.text(at: $0) == "count" })
        #expect(plan.summary.greenIndexstore == 4)
    }

    @Test("the $ name is found for a static and a global, and when the USR shortens it", arguments: [
        ("asker", 8, [8, 8]), ("globalAsker", 9, [9, 10]), ("panelView", 13, [13, 15]), ("panelView", 14, [14, 14])
    ])
    func companionsByPlace(name: String, line: Int, lines: [Int]) async throws {
        let querier = try await IndexQuerier.open(storePath: Self.fixture.get().built.storePath)
        let usr = try #require(querier.findSymbol(symbolName: name).first { $0.definitionLine == line }?.usr)
        let plan = RenamePlanner(querier: querier).plan(usr: usr, newName: "renamed")
        #expect(plan.ranges.map(\.line) == lines)
        #expect(try plan.ranges.allSatisfy { try Self.text(at: $0) == name })
    }

    @Test("a property the source itself names with _ is another property")
    func writtenUnderscore() async throws {
        let plan = try await Self.plan("size", kind: "instanceProperty")
        #expect(plan.ranges.map(\.column) == [44])
    }

    @Test("a parameter is refused: the index does not hold all its uses")
    func parameter() async throws {
        let plan = try await Self.plan("value", kind: "parameter")
        #expect(plan.refusal?.reason == "local_symbol")
        #expect(plan.ranges.isEmpty)
    }

    @Test("a name that is no plain identifier is refused", arguments: ["+", "subscript(_:)"])
    func notAnIdentifier(name: String) async throws {
        let plan = try await Self.plan(name)
        #expect(plan.refusal?.reason == "not_a_plain_identifier")
    }

    @Test("a selector's first part is the name, in Objective-C and in Swift")
    func selector() async throws {
        let plan = try await Self.plan("loadItem:")
        #expect(Set(plan.ranges.map { ($0.path as NSString).lastPathComponent }) == ["CThing.h", "CThing.m", "Names.swift"])
        #expect(try plan.ranges.allSatisfy { try Self.text(at: $0) == "loadItem" })
        #expect(plan.summary.greenIndexstore == plan.ranges.count)
    }

    @Test("a use under the name Swift imports is not green: it does not take the same new name")
    func importedName() async throws {
        let plan = try await Self.plan("fetchWithID:")
        let imported = try #require(plan.ranges.first { $0.path.hasSuffix("Names.swift") })
        #expect(imported.tier == .yellowDisagreement)
        #expect(imported.reasons.contains(.objcBridge))
        #expect(try Self.text(at: imported) == "fetch")
    }

    @Test("a stored property's plan covers its label at every call of the memberwise initializer")
    func memberwiseLabels() async throws {
        let querier = try await IndexQuerier.open(storePath: Self.fixture.get().built.storePath)
        let usr = try #require(querier.findSymbol(symbolName: "footer").first { $0.usr.contains("4PaneV") }?.usr)
        let plan = RenamePlanner(querier: querier).plan(usr: usr, newName: "renamed")
        #expect(plan.ranges.map(\.line) == [1, 2, 3, 4, 7, 9])
        #expect(try plan.ranges.allSatisfy { try Self.text(at: $0) == "footer" })
        #expect(plan.summary.greenIndexstore == 6)
        #expect(plan.warnings.isEmpty)
        // The label, not the words that look like it before it on the line.
        let lines = Self.calls.components(separatedBy: "\n")
        for range in plan.ranges where [2, 3].contains(range.line) {
            #expect(lines[range.line - 1].dropFirst(range.column - 1).hasPrefix("footer: { "))
        }
    }

    @Test("a header edited after the build is stale")
    func editedHeader() async throws {
        let (root, built) = try Self.build()
        defer { try? FileManager.default.removeItem(at: root); built.cleanup() }
        let querier = try await IndexQuerier.open(storePath: built.storePath)
        let header = root.appendingPathComponent("Sources/CThing/include/CThing.h").path
        #expect(querier.fileState(header) == .current)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: header)
        #expect(querier.fileState(header) == .stale)
    }

    @Test("a submodule's Swift files and packages are the project's")
    func submodule() throws {
        let root = FixtureBuilder.temporaryRoot.appendingPathComponent("xcindex-submodule-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let (app, library) = (root.appendingPathComponent("App"), root.appendingPathComponent("Library"))
        for (repository, file) in [(library, "Extra.swift"), (library, "Package.swift"), (app, "Main.swift")] {
            try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
            try "let one = 1\n".write(to: repository.appendingPathComponent(file), atomically: true, encoding: .utf8)
        }
        for repository in [library, app] {
            try NestedWorktreeTests.git(["init", "-q"], in: repository)
            try NestedWorktreeTests.git(["add", "-A"], in: repository)
            try NestedWorktreeTests.git(["commit", "-q", "-m", "files"], in: repository)
        }
        try NestedWorktreeTests.git(
            ["-c", "protocol.file.allow=always", "submodule", "add", "-q", library.path, "Vendored"], in: app
        )
        try "let two = 2\n".write(to: app.appendingPathComponent("New.swift"), atomically: true, encoding: .utf8)
        let sources = Coverage.swiftSources(under: app.path).map { Coverage.relative($0, to: app.path) }
        #expect(sources == ["Main.swift", "New.swift", "Vendored/Extra.swift"])
        #expect(Coverage.packageDirectories(under: app.path).map { Coverage.relative($0, to: app.path) } == ["Vendored"])
    }

    // MARK: sourcekit-lsp's locations

    private static func planOver(_ source: String, name: String, ranges: [RenameRange], path: String) throws -> RenamePlan {
        try source.write(toFile: path, atomically: true, encoding: .utf8)
        return RenamePlan(
            usr: "s:x", oldName: name, newName: "renamed", generatedAt: "", indexFreshness: IndexFreshness(staleFiles: 0),
            ranges: ranges, summary: .counting(ranges), refusal: nil, warnings: []
        )
    }

    @Test("sourcekit-lsp's column is matched after a non-ASCII character")
    func nonASCIIColumns() throws {
        let path = FixtureBuilder.temporaryRoot.appendingPathComponent("xcindex-utf-\(UUID().uuidString).swift").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        // `count` is at UTF-8 column 15 and at UTF-16 offset 13.
        let range = RenameRange(path: path, line: 1, column: 15, endColumn: 20, tier: .greenIndexstore,
                                reasons: [.directReference], module: nil, source: .indexstore)
        let plan = try Self.planOver("_ = [\"é\"]; _=count\n", name: "count", ranges: [range], path: path)
        let merged = RenamePlanner.reconcile(plan, with: [
            LSPRefLocation(path: path, line: 0, character: 13, endLine: 0, endCharacter: 18)
        ])
        #expect(merged.ranges.map(\.tier) == [.greenVerified])
        #expect(merged.ranges.map(\.column) == [15])
    }

    @Test("a sourcekit-lsp location that does not hold the name is left out; one that does has byte columns")
    func lspOnly() throws {
        let path = FixtureBuilder.temporaryRoot.appendingPathComponent("xcindex-lsp-\(UUID().uuidString).swift").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        let plan = try Self.planOver("}\nlet é = Thing()\n", name: "Thing", ranges: [], path: path)
        let merged = RenamePlanner.reconcile(plan, with: [
            LSPRefLocation(path: path, line: 0, character: 0, endLine: 0, endCharacter: 0),
            LSPRefLocation(path: path, line: 1, character: 8, endLine: 1, endCharacter: 13)
        ])
        #expect(merged.ranges.map(\.line) == [2])
        #expect(merged.ranges.map(\.tier) == [.yellowLspOnly])
        #expect(try merged.ranges.map(Self.text) == ["Thing"])
    }
}

/// Answers with one definition and nothing else.
private struct DefinitionOnlyBackend: RenamePlannerQueryBackend {
    let path: String

    func findDefinition(usr: String) -> OccurrenceResult? {
        OccurrenceResult(usr: usr, symbolName: "module", path: path, line: 3, column: 5, roles: ["definition"])
    }

    func findOverrides(usr _: String) -> [OccurrenceResult] {
        []
    }

    func findOverridden(usr _: String) -> [SymbolResult] {
        []
    }

    func memberwiseCalls(ofProperty _: String) -> [SymbolOccurrence] {
        []
    }

    func macroCompanions(ofProperty _: String) -> [String] {
        []
    }

    func codingCounterparts(of _: String) -> [String] {
        []
    }

    func nameIsStored(usr _: String) -> Bool {
        false
    }

    func occurrences(ofUSR _: String, roles _: SymbolRole) -> [SymbolOccurrence] {
        []
    }

    func isCodingKeyOfCase(usr _: String) -> Bool {
        false
    }

    func writtenColumn(of occurrence: SymbolOccurrence, sources _: SourceLines) -> Int? {
        occurrence.location.utf8Column
    }
}
