import Foundation
import MCP
import Testing
@testable import xcindex

/// The compiler's index leaves uses out (a typed error in a function type, code
/// under an `#if` that was not compiled, a file in no target). plan_rename
/// reads the project's sources for the old name too, and gives a place the
/// index does not account for as yellow (mrinaldhillon/ios-kit#53).
@Suite("plan_rename and what the index leaves out")
struct UnindexedUsesTests {
    private static let source = """
    import Foundation
    enum Failure: Error { case one }
    typealias Fetch = (Int) async throws(Failure) -> Int
    func run() { do throws(Failure) { throw .one } catch {}; /* Failure */ _ = "Failure \\(Failure.one)" } // Failure
    #if NEVER
    let never = Failure.one, other = thing.member
    #endif
    struct Thing { var member = 1; var size = 2 }
    func local(member: Int) -> Int { let member = member; return member + Thing().member }
    enum Outer { struct Failure {}; static let inner = Failure() }
    extension URL { func appendingPathComponent(_ part: String) -> URL { self } }
    func path(_ url: URL) -> URL { url.appendingPathComponent("a") }
    func pair() -> Int { let named = (member: 1, other: 2); return named.member }
    func generic<Failure>(_ value: Failure) -> [Failure] { [value] }
    func inside() { struct Failure { let two = 2 }; _ = Failure().two }
    struct Box<Failure: Error> { typealias Get = () throws(Failure) -> Int }
    typealias Again = () throws(Failure) -> Int
    func helper() -> Int { 1 }
    let level = 3
    struct Runner { var speed = 1
    #if NEVER
    func split() -> Int { helper() + level + speed + Runner(speed: 3).speed }
    func shadows(level: Int) -> Int { let helper = 2; return helper + level + other(level: 4) }
    #else
    func split() -> Int { helper() + level + speed }
    #endif
    func both() -> Int { split() }
    }
    struct Held<Failure> { typealias Get = () throws(Left.Failure) -> Int }

    """

    private static let fixture = Result { () throws -> (root: String, store: String) in
        let root = FixtureBuilder.temporaryRoot.appendingPathComponent("xcindex-unindexed-\(UUID().uuidString)")
        let files = [
            "Package.swift": """
            // swift-tools-version: 6.0
            import PackageDescription
            let package = Package(name: "Left", targets: [.target(name: "Left", resources: [.copy("data.txt")])])

            """,
            "Sources/Left/Left.swift": source,
            "Sources/Left/data.txt": "data\n",
            "Sources/Left/Many.swift": "struct Many {\n    static let v0 = 0\n"
                + (0 ..< 1000).map { "    func u\($0)() -> Int { Self.v0 }\n" }.joined() + "}\n",
            "Scripts/Loose.swift": "let loose: Failure? = nil\nlet member = 1, use = thing.member\n",
            // Does not parse to its end.
            "Scripts/Broken.swift": "func broken() {\n    let broken: Failure? = nil\n"
        ]
        for (path, text) in files {
            let file = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        let built = try FixtureBuilder.buildSPMIndex(
            packagePath: root, sourceDir: root.appendingPathComponent("Sources/Left"), reuseScratch: nil
        )
        return (root.path, built.storePath)
    }

    private static func plan(_ name: String, newName: String = "Renamed", where matches: (SymbolResult) -> Bool) async throws -> RenamePlan {
        let (root, store) = try fixture.get()
        let processor = await PlanRenameHardeningTests.processorWithoutLSP()
        let symbols = await processor.handle(Request(op: "findSymbol", projectPath: root, indexStorePath: store, symbolName: name))
        let usr = try #require(symbols.symbols?.first(where: matches)?.usr)
        let response = await processor.handle(
            Request(op: "planRename", projectPath: root, indexStorePath: store, usr: usr, newName: newName)
        )
        return try #require(response.renamePlan)
    }

    /// `file:line` of the ranges, those the index does not account for apart.
    private static func places(_ plan: RenamePlan) -> (indexed: [String], unindexed: [String]) {
        func place(_ range: RenameRange) -> String {
            "\((range.path as NSString).lastPathComponent):\(range.line)"
        }
        let unindexed = plan.ranges.filter { $0.reasons.contains(.notInIndex) }
        #expect(unindexed.allSatisfy { $0.tier == .yellowDisagreement && $0.source == .text })
        return (plan.ranges.filter { !$0.reasons.contains(.notInIndex) }.map(place), unindexed.map(place).sorted())
    }

    @Test("a type's uses the index leaves out are in the plan, yellow; comments, strings and its namesake's are not")
    func typeUses() async throws {
        let plan = try await Self.plan("Failure") { $0.kind == "enum" }
        let (indexed, unindexed) = Self.places(plan)
        #expect(indexed == ["Left.swift:2", "Left.swift:4"])
        // Not at 14 to 16: a generic parameter and a local type of that name.
        #expect(unindexed == [
            "Broken.swift:2", "Left.swift:17", "Left.swift:29", "Left.swift:3", "Left.swift:4", "Left.swift:6",
            "Loose.swift:1"
        ])
        for range in plan.ranges {
            let lines = try String(contentsOfFile: range.path, encoding: .utf8).components(separatedBy: "\n")
            #expect(Array(lines[range.line - 1].utf8)[(range.column - 1) ..< (range.endColumn - 1)].elementsEqual("Failure".utf8))
        }
    }

    /// In a file the index has read, a name after a dot that it has no symbol
    /// for is a tuple's label (`named.member`): 650 of them on one real app,
    /// and not one missed use.
    @Test("a member's uses the index leaves out are those after a dot where it has not read the code")
    func memberUses() async throws {
        let (indexed, unindexed) = try await Self.places(Self.plan("member") { $0.kind == "instanceProperty" })
        #expect(indexed == ["Left.swift:8", "Left.swift:9"])
        #expect(unindexed == ["Left.swift:6", "Loose.swift:2"])
    }

    /// Built for another platform, that branch would not compile: a use there is
    /// shown however it is written, a parameter, a local or a label apart.
    @Test("in a branch that was not built, uses are shown without a dot too", arguments: [
        ("helper()", "function", 1), ("level", "variable", 1), ("speed", "instanceProperty", 3), ("split()", "instanceMethod", 1)
    ])
    func unbuiltBranch(name: String, kind: String, count: Int) async throws {
        let (_, unindexed) = try await Self.places(Self.plan(name) { $0.kind == kind })
        #expect(unindexed == Array(repeating: "Left.swift:22", count: count))
    }

    @Test("a new name that already stands in a file of the plan is a warning")
    func nameInUse() async throws {
        #expect(try await Self.plan("speed", newName: "helper") { $0.kind == "instanceProperty" }.warnings.contains(.newNameInUse))
        #expect(try await !Self.plan("speed") { $0.kind == "instanceProperty" }.warnings.contains(.newNameInUse))
    }

    /// Every such row once read all the file's rows again: 14 seconds here.
    @Test("a type written Self a thousand times is answered at once", .timeLimit(.minutes(1)))
    func manySelf() async throws {
        _ = try Self.fixture.get() // built before the clock starts
        let start = ContinuousClock.now
        let plan = try await Self.plan("Many") { $0.kind == "struct" }
        #expect(plan.ranges.count == 1)
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    @Test("a name the index accounts for everywhere gets nothing more")
    func complete() async throws {
        let (indexed, unindexed) = try await Self.places(Self.plan("size") { $0.kind == "instanceProperty" })
        #expect(indexed == ["Left.swift:8"])
        #expect(unindexed.isEmpty)
    }

    private static func references(_ arguments: [String: Value]) async throws -> String {
        let (root, store) = try fixture.get()
        return await StalenessTests.text(Dispatcher.handle(
            name: "find_references",
            arguments: arguments.merging(["projectPath": .string(root), "indexStorePath": .string(store)]) { first, _ in first },
            processor: RequestProcessor()
        ))
    }

    @Test("find_references names the places the index leaves out in files it has read, apart from its rows")
    func referencesNote() async throws {
        let querier = try await IndexQuerier.open(storePath: Self.fixture.get().store)
        let usr = try #require(querier.findSymbol(symbolName: "Failure").first { $0.kind == "enum" }?.usr)
        let text = try await Self.references(["usr": .string(usr)])
        let parts = text.components(separatedBy: "has no symbol at")
        try #require(parts.count == 2)
        #expect(parts[0].contains("Found 2 reference(s)"))
        for line in [3, 4, 6, 17] {
            #expect(parts[1].contains("Left.swift:\(line):"))
        }
        for line in 14 ... 16 {
            #expect(!parts[1].contains("Left.swift:\(line):"))
        }
        // The file it has not read is named by the note there was already.
        #expect(!parts[1].contains("Loose.swift:1:"))
        #expect(text.contains("Loose.swift"))
    }

    @Test("find_references adds no such note where nothing is left out, or for several symbols of a name")
    func referencesWithoutNote() async throws {
        #expect(try await !Self.references(["symbolName": "size"]).contains("has no symbol at"))
        #expect(try await !Self.references(["symbolName": "Failure"]).contains("has no symbol at"))
    }

    @Test("a use in a file the build generates is red: it is written again")
    func generatedUse() async throws {
        let plan = try await Self.plan("appendingPathComponent(_:)") { $0.usr.contains("4Left") }
        let generated = plan.ranges.filter { $0.path.contains("/DerivedSources/") }
        try #require(!generated.isEmpty)
        #expect(generated.allSatisfy { $0.tier == .redStale && $0.reasons.contains(.generatedSource) })
        #expect(plan.ranges.filter { $0.tier == .greenIndexstore }.map(\.line) == [11, 12])
    }
}
