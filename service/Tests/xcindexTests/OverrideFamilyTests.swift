import Foundation
import MCP
import Testing
@testable import xcindex

/// A method, its overrides at every level and the requirement it implements
/// are renamed together, and each has a USR of its own (mrinaldhillon/ios-kit#53).
/// And a range is green only when the old name was read at it: a row the
/// compiler generated can lie over `Self(...)`, a class header or a macro call.
@Suite("override families")
struct OverrideFamilyTests {
    private static let types = """
    public protocol Loading { func fetchUser(id: Int) -> String }
    open class Base: Loading {
        public init() {}
        open func fetchUser(id: Int) -> String { "base" }
    }
    open class Mid: Base {
        open override func fetchUser(id: Int) -> String { "mid" }
    }
    public final class Leaf: Mid {
        public override func fetchUser(id: Int) -> String { "leaf" }
    }
    public struct Other { func fetchUser(id: Int) -> String { "unrelated" } }
    open class Plain { public init() {}; public func reload() {} }
    public protocol Reloading { func reload() }
    public final class Adopter: Plain, Reloading {}
    public struct Thing: Hashable {
        public let value: Int
        public init(value: Int) { self.value = value }
        static func make() -> Thing { Self(value: 0) }
        public func hash(into hasher: inout Hasher) { hasher.combine(value) }
    }

    """

    private static let calls = """
    func viaBase(_ x: Base) -> String { x.fetchUser(id: 1) }
    func viaMid(_ x: Mid) -> String { x.fetchUser(id: 2) }
    func viaLeaf(_ x: Leaf) -> String { x.fetchUser(id: 3) }
    func viaProtocol(_ x: any Loading) -> String { x.fetchUser(id: 4) }
    func viaOther(_ x: Other) -> String { x.fetchUser(id: 5) }

    """

    private static let test = """
    import Testing
    @testable import Family
    @Test func value() { #expect(Thing(value: 1).value == 1) }

    """

    private static let manifest = """
    // swift-tools-version: 6.0
    import PackageDescription
    let package = Package(name: "Family", targets: [
        .target(name: "Family"), .testTarget(name: "FamilyTests", dependencies: ["Family"])
    ])

    """

    /// The package above, built once for the suite.
    private static let fixture = Result { () throws -> BuiltIndex in
        let root = FixtureBuilder.temporaryRoot.appendingPathComponent("xcindex-family-\(UUID().uuidString)")
        for (path, text) in [
            "Package.swift": manifest, "Sources/Family/Types.swift": types,
            "Sources/Family/Calls.swift": calls, "Tests/FamilyTests/ThingTests.swift": test
        ] {
            let file = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        return try FixtureBuilder.buildSPMIndex(
            packagePath: root, sourceDir: root.appendingPathComponent("Sources/Family"), reuseScratch: nil, buildTests: true
        )
    }

    private static func querier() async throws -> IndexQuerier {
        try await IndexQuerier.open(storePath: fixture.get().storePath)
    }

    /// The USR of the symbol `name` declared in the type `type`.
    private static func usr(_ querier: IndexQuerier, _ name: String, in type: String) throws -> String {
        try #require(querier.findSymbol(symbolName: name).first { $0.usr.contains("\(type.count)\(type)") }?.usr)
    }

    /// `file:line` of each path and line.
    private static func sites(_ rows: [(path: String, line: Int)]) -> Set<String> {
        Set(rows.map { "\(($0.path as NSString).lastPathComponent):\($0.line)" })
    }

    private static func sites(_ plan: RenamePlan) -> Set<String> {
        sites(plan.ranges.map { ($0.path, $0.line) })
    }

    /// The text a range covers in the file as it is.
    private static func text(at range: RenameRange) throws -> String {
        let lines = try String(contentsOfFile: range.path, encoding: .utf8).components(separatedBy: "\n")
        let bytes = Array(lines[range.line - 1].utf8)[(range.column - 1) ..< (range.endColumn - 1)]
        return try #require(String(bytes: bytes, encoding: .utf8))
    }

    private static let family: Set<String> = [
        "Types.swift:1", "Types.swift:4", "Types.swift:7", "Types.swift:10",
        "Calls.swift:1", "Calls.swift:2", "Calls.swift:3", "Calls.swift:4"
    ]

    @Test("findOverrides follows an override of an override")
    func overridesAtEveryLevel() async throws {
        let querier = try await Self.querier()
        let found = try querier.findOverrides(usr: Self.usr(querier, "fetchUser", in: "Base"))
        #expect(Self.sites(found.map { ($0.path, $0.line) }) == ["Types.swift:7", "Types.swift:10"])
    }

    @Test("findOverrides gives a requirement's implementations where they are written, not the classes inheriting them")
    func implementationsWhereWritten() async throws {
        let querier = try await Self.querier()
        let found = try querier.findOverrides(usr: Self.usr(querier, "fetchUser", in: "Loading"))
        #expect(Self.sites(found.map { ($0.path, $0.line) }) == ["Types.swift:4", "Types.swift:7", "Types.swift:10"])
    }

    @Test("an implementation inherited from a class that does not conform is found where it is written")
    func inheritedImplementation() async throws {
        let querier = try await Self.querier()
        let found = try querier.findOverrides(usr: Self.usr(querier, "reload", in: "Reloading"))
        #expect(Self.sites(found.map { ($0.path, $0.line) }) == ["Types.swift:13"])
    }

    @Test("find_overrides prints each USR, and what the symbol itself overrides or implements")
    func overridesText() async throws {
        let querier = try await Self.querier()
        let (loading, mid, leaf) = try (
            Self.usr(querier, "fetchUser", in: "Loading"), Self.usr(querier, "fetchUser", in: "Mid"),
            Self.usr(querier, "fetchUser", in: "Leaf")
        )
        let store = try Self.fixture.get().storePath
        let text = await StalenessTests.text(Dispatcher.handle(
            name: "find_overrides", arguments: ["usr": .string(mid), "indexStorePath": .string(store)],
            processor: RequestProcessor()
        ))
        let parts = text.components(separatedBy: "itself overrides or implements")
        try #require(parts.count == 2)
        #expect(parts[0].contains(leaf))
        #expect(parts[1].contains(loading))
        #expect(!parts[1].contains(leaf))
    }

    @Test("a plan covers the whole family, whichever member it starts from", arguments: ["Loading", "Base", "Mid", "Leaf"])
    func planCoversFamily(start: String) async throws {
        let querier = try await Self.querier()
        let usr = try Self.usr(querier, "fetchUser", in: start)
        let plan = RenamePlanner(querier: querier).plan(usr: usr, newName: "loadUser")
        #expect(plan.refusal == nil)
        #expect(Self.sites(plan) == Self.family)
    }

    @Test("a method that implements an SDK requirement is refused")
    func sdkRequirement() async throws {
        let querier = try await Self.querier()
        let usr = try Self.usr(querier, "hash(into:)", in: "Thing")
        let plan = RenamePlanner(querier: querier).plan(usr: usr, newName: "digest")
        #expect(plan.refusal?.reason == "overrides_symbol_outside_project")
        #expect(plan.ranges.isEmpty)
    }

    @Test("every range of a type's plan covers its name: not Self, not a macro call")
    func rangesCoverTheName() async throws {
        let querier = try await Self.querier()
        let usr = try #require(querier.findSymbol(symbolName: "Thing").first?.usr)
        let plan = RenamePlanner(querier: querier).plan(usr: usr, newName: "Widget")
        #expect(plan.ranges.contains { $0.path.hasSuffix("ThingTests.swift") })
        for range in plan.ranges {
            #expect(try Self.text(at: range) == "Thing", "\(range)")
        }
    }

    @Test("a name that cannot be read in the source is never green, even when sourcekit-lsp agrees")
    func initIsNeverGreen() async throws {
        let querier = try await Self.querier()
        let usr = try Self.usr(querier, "init(value:)", in: "Thing")
        let plan = RenamePlanner(querier: querier).plan(usr: usr, newName: "make")
        let agreeing = plan.ranges.map {
            LSPRefLocation(path: $0.path, line: $0.line - 1, character: $0.column - 1, endLine: $0.line - 1, endCharacter: $0.endColumn - 1)
        }
        try #require(!plan.ranges.isEmpty)
        for range in plan.ranges + RenamePlanner.reconcile(plan, with: agreeing).ranges {
            #expect(range.tier == .yellowDisagreement, "\(range)")
            #expect(range.reasons.map(\.rawValue).contains("name_not_checked"))
        }
    }

    @Test("a longer name that begins with the old one is not the old name")
    func longerName() throws {
        let file = FixtureBuilder.temporaryRoot.appendingPathComponent("xcindex-lines-\(UUID().uuidString).swift")
        defer { try? FileManager.default.removeItem(at: file) }
        try "let a: ThingBase\nlet b: Thing?\n".write(to: file, atomically: true, encoding: .utf8)
        #expect(SourceLines().holds(name: "Thing", path: file.path, line: 1, column: 8) == false)
        #expect(SourceLines().holds(name: "Thing", path: file.path, line: 2, column: 8) == true)
    }
}
