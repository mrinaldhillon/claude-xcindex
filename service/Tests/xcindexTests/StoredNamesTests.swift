import Foundation
import MCP
import Testing
@testable import xcindex

/// A name can also be data: a Codable key, a String raw value, a saved model's
/// property. Renamed without a word, the code builds and older data no longer
/// reads. plan_rename does not call the declaration green then, and renames a
/// property and its coding key together (mrinaldhillon/ios-kit#53).
@Suite("plan_rename and stored names")
struct StoredNamesTests {
    private static let source = """
    import SwiftData; import CoreData
    struct Plain: Codable { var first: Int; var label: String { "x" }; var seen = 0 { didSet {} } }
    struct Keyed: Codable { var word: Int; var other: Int; var skipped = 0
        private enum CodingKeys: String, CodingKey { case word
            case other = "o" } }
    enum Raw: String { case slow; case fast = "f" }
    struct Later { var late: Int; var free: Int }
    extension Later: Encodable {}
    struct Free { var loose: Int }
    enum Count: Int { case one }
    enum Shape: Codable { case round }
    @Model final class Saved { var title: String; init(title: String) { self.title = title } }
    func uses(_ p: Plain, _ k: Keyed, _ s: Saved) -> Int { _ = (Raw.slow, Raw.fast, Count.one, Shape.round, s.title); return p.first + k.word + k.other }
    struct Apart { var far: Int }
    extension Apart: Codable { enum CodingKeys: String, CodingKey { case far } }
    protocol Persisted: Codable {}
    protocol Deeper: Persisted {}
    struct Kept: Persisted { var kept: Int }
    struct Deep: Deeper { var deep: Int }
    typealias Wire = Codable & Sendable
    struct Wired: Wire { var wired: Int }
    enum Spread: String {
        case spread
            = "s"
        case noted /* why */ = "n"
    }
    enum Own { protocol Codable {}; struct Fake: Own.Codable { var fake: Int } }
    enum Ring: Codable { case ring(radius: Int); enum RingCodingKeys: String, CodingKey { case radius = "rad" } }
    final class Note: NSManagedObject { @NSManaged var body: String }
    protocol Limited where Self: Codable {}
    struct Bounded: Limited { var bounded: Int }
    enum Piece: Substring { case piece }
    enum Step: Int, Codable { case step }
    enum Figure: Codable { case square(Int), disc; enum CodingKeys: String, CodingKey { case square = "s", disc } }
    struct Aliased: Codable { var aliased: Int; typealias CodingKeys = Keys; enum Keys: String, CodingKey { case aliased } }
    struct Nested { enum InnerCodingKeys: String, CodingKey { case inner = "i" } }

    """

    private static let fixture = Result { () throws -> BuiltIndex in
        let root = FixtureBuilder.temporaryRoot.appendingPathComponent("xcindex-stored-\(UUID().uuidString)")
        let sources = root.appendingPathComponent("Sources/Stored")
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        try source.write(to: sources.appendingPathComponent("Stored.swift"), atomically: true, encoding: .utf8)
        try """
        // swift-tools-version: 6.0
        import PackageDescription
        let package = Package(name: "Stored", platforms: [.macOS(.v15)], targets: [.target(name: "Stored")])

        """.write(to: root.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        return try FixtureBuilder.buildSPMIndex(packagePath: root, sourceDir: sources, reuseScratch: nil)
    }

    private static func usr(_ querier: IndexQuerier, _ name: String, kind: String) throws -> String {
        try #require(querier.findSymbol(symbolName: name).first { $0.kind == kind }?.usr)
    }

    private static func plan(_ name: String, kind: String) async throws -> RenamePlan {
        let querier = try await IndexQuerier.open(storePath: fixture.get().storePath)
        return try RenamePlanner(querier: querier).plan(usr: usr(querier, name, kind: kind), newName: "renamed")
    }

    /// Lines of the ranges marked as stored names; all others must be green.
    private static func storedLines(_ plan: RenamePlan) -> [Int] {
        #expect(plan.refusal == nil)
        for range in plan.ranges {
            let marked = range.reasons.contains(.nameIsStored)
            #expect(range.tier == (marked ? .yellowDisagreement : .greenIndexstore), "\(range)")
        }
        return plan.ranges.filter { $0.reasons.contains(.nameIsStored) }.map(\.line)
    }

    @Test("a name that is stored is marked at its declaration", arguments: [
        ("first", "instanceProperty", 2), ("seen", "instanceProperty", 2), ("slow", "enumCase", 6),
        ("late", "instanceProperty", 7), ("round", "enumCase", 11), ("title", "instanceProperty", 12), ("Saved", "class", 12),
        ("kept", "instanceProperty", 18), ("deep", "instanceProperty", 19), ("wired", "instanceProperty", 21),
        ("body", "instanceProperty", 29), ("Note", "class", 29), ("bounded", "instanceProperty", 31), ("piece", "enumCase", 32)
    ])
    func stored(name: String, kind: String, line: Int) async throws {
        #expect(try await Self.storedLines(Self.plan(name, kind: kind)) == [line])
    }

    @Test("a name that is not stored is not marked", arguments: [
        ("label", "instanceProperty"), ("skipped", "instanceProperty"), ("fast", "enumCase"),
        ("loose", "instanceProperty"), ("one", "enumCase"), ("Plain", "struct"),
        ("spread", "enumCase"), ("noted", "enumCase"), ("fake", "instanceProperty"),
        ("step", "enumCase"), ("InnerCodingKeys", "enum"), ("inner", "enumCase")
    ])
    func notStored(name: String, kind: String) async throws {
        #expect(try await Self.storedLines(Self.plan(name, kind: kind)).isEmpty)
    }

    @Test("a property and its coding key are renamed together, from either", arguments: ["instanceProperty", "enumCase"])
    func codingKey(kind: String) async throws {
        let word = try await Self.plan("word", kind: kind)
        #expect(word.ranges.map(\.line) == [3, 4, 13])
        #expect(Self.storedLines(word) == [4])
        let other = try await Self.plan("other", kind: kind)
        #expect(other.ranges.map(\.line) == [3, 5, 13])
        #expect(Self.storedLines(other).isEmpty)
    }

    @Test("coding keys written in an extension are the type's", arguments: ["instanceProperty", "enumCase"])
    func codingKeyInExtension(kind: String) async throws {
        let far = try await Self.plan("far", kind: kind)
        #expect(far.ranges.map(\.line) == [14, 15])
        #expect(Self.storedLines(far) == [15])
    }

    @Test("the coding keys of a case's values are named by the compiler's rule, and refused", arguments: [
        ("RingCodingKeys", "enum"), ("radius", "enumCase")
    ])
    func codingKeysOfCase(name: String, kind: String) async throws {
        #expect(try await Self.plan(name, kind: kind).refusal?.reason == "name_known_to_compiler")
    }

    @Test("an enum's case and its coding key are renamed together, from either", arguments: [("square", 0), ("disc", 1)])
    func codingKeyOfEnum(name: String, stored: Int) async throws {
        let querier = try await IndexQuerier.open(storePath: Self.fixture.get().storePath)
        let usrs = querier.findSymbol(symbolName: name).map(\.usr)
        try #require(usrs.count == 2)
        for usr in usrs {
            let plan = RenamePlanner(querier: querier).plan(usr: usr, newName: "renamed")
            #expect(plan.ranges.count == 2)
            #expect(Self.storedLines(plan).count == stored)
        }
    }

    @Test("coding keys given by a type alias are the type's", arguments: ["instanceProperty", "enumCase"])
    func aliasedCodingKeys(kind: String) async throws {
        let plan = try await Self.plan("aliased", kind: kind)
        #expect(plan.ranges.count == 2)
        #expect(Self.storedLines(plan).count == 1)
    }

    @Test("the plan's text says what a stored name needs")
    func note() async throws {
        let querier = try await IndexQuerier.open(storePath: Self.fixture.get().storePath)
        let store = try Self.fixture.get().storePath
        func text(_ name: String, _ kind: String) async throws -> String {
            try await StalenessTests.text(Dispatcher.handle(
                name: "plan_rename",
                arguments: ["usr": .string(Self.usr(querier, name, kind: kind)), "newName": .string("renamed"), "indexStorePath": .string(store)],
                processor: PlanRenameHardeningTests.processorWithoutLSP()
            ))
        }
        #expect(try await text("first", "instanceProperty").contains("The name is also stored data"))
        #expect(try await !text("loose", "instanceProperty").contains("stored data"))
    }
}
