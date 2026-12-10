import Foundation
import Testing
@testable import xcindex

/// A store keeps every unit it was given, and IndexStoreDB answers from all of
/// them. These tests hold the server to the units that match the sources as
/// they stand (#11): an edited file answers at its current lines only, a
/// rebuild is seen without restarting the server, and a file that is gone
/// does not answer.
@Suite("Only current units answer", .serialized)
struct CurrentUnitsTests {
    /// `UserService.fetchUser(id:)` is declared on line 17 of the fixture.
    static let fetchUserLine = 17
    static let shift = 20

    private static func prepend(lines count: Int, to file: URL) throws {
        let source = try String(contentsOf: file, encoding: .utf8)
        let padding = String(repeating: "// shifted\n", count: count)
        try (padding + source).write(to: file, atomically: true, encoding: .utf8)
    }

    private static func refLines(_ response: Response, in file: String) -> [Int] {
        (response.occurrences ?? []).filter { $0.path.hasSuffix("/" + file) }.map(\.line).sorted()
    }

    @Test("an edited file answers at its current lines only, not also from its older unit")
    func olderUnitDoesNotAnswer() async throws {
        let package = try FixtureBuilder.copyCanaryPackage()
        defer { try? FileManager.default.removeItem(at: package) }
        let sources = package.appendingPathComponent("Sources/CanaryApp")
        let before = try FixtureBuilder.buildSPMIndex(packagePath: package, sourceDir: sources, reuseScratch: nil)
        defer { before.cleanup() }
        try Self.prepend(lines: Self.shift, to: sources.appendingPathComponent("UserService.swift"))
        // An iOS simulator build gives the edited file a second unit, as the
        // simulator and device variants do in an Xcode store; its older macOS
        // unit stays beside it.
        let after = try FixtureBuilder.buildSPMIndex(
            packagePath: package, sourceDir: sources, reuseScratch: nil,
            triple: "arm64-apple-ios27.3-simulator", sdk: "iphonesimulator"
        )
        defer { after.cleanup() }
        try FixtureBuilder.mergeStore(after.storePath, into: before.storePath)

        let processor = RequestProcessor()
        let refs = await processor.handle(Request(
            op: "findRefs", indexStorePath: before.storePath, symbolName: "fetchUser(id:)"
        ))
        #expect(Self.refLines(refs, in: "UserService.swift") == [Self.fetchUserLine + Self.shift])

        let symbols = await processor.handle(Request(
            op: "findSymbol", indexStorePath: before.storePath, symbolName: "fetchUser(id:)"
        ))
        let usr = try #require(symbols.symbols?.first?.usr)
        #expect(symbols.symbols?.map(\.definitionLine) == [Self.fetchUserLine + Self.shift])

        let definition = await processor.handle(Request(
            op: "findDefinition", indexStorePath: before.storePath, usr: usr
        ))
        #expect(definition.occurrences?.map(\.line) == [Self.fetchUserLine + Self.shift])
    }

    @Test("a rebuild while the server runs is seen by the next query")
    func rebuildIsSeenWithoutRestart() async throws {
        let package = try FixtureBuilder.copyCanaryPackage()
        defer { try? FileManager.default.removeItem(at: package) }
        let sources = package.appendingPathComponent("Sources/CanaryApp")
        let scratch = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("xcindex-live-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let built = try FixtureBuilder.buildSPMIndex(packagePath: package, sourceDir: sources, reuseScratch: scratch)

        let processor = RequestProcessor()
        let first = await processor.handle(Request(
            op: "findRefs", indexStorePath: built.storePath, symbolName: "fetchUser(id:)"
        ))
        #expect(Self.refLines(first, in: "UserService.swift") == [Self.fetchUserLine])

        try Self.prepend(lines: Self.shift, to: sources.appendingPathComponent("UserService.swift"))
        _ = try FixtureBuilder.buildSPMIndex(packagePath: package, sourceDir: sources, reuseScratch: scratch)

        let second = await processor.handle(Request(
            op: "findRefs", indexStorePath: built.storePath, symbolName: "fetchUser(id:)"
        ))
        #expect(Self.refLines(second, in: "UserService.swift") == [Self.fetchUserLine + Self.shift])
    }

    @Test("a file that no longer exists does not answer")
    func deletedFileDoesNotAnswer() async throws {
        // The issue's case: a reference in a file that was moved away. Delete a
        // file that only references UserService; its rows must go, and the
        // rows in files still on disk must stay.
        let package = try FixtureBuilder.copyCanaryPackage()
        defer { try? FileManager.default.removeItem(at: package) }
        let sources = package.appendingPathComponent("Sources/CanaryApp")
        let built = try FixtureBuilder.buildSPMIndex(packagePath: package, sourceDir: sources, reuseScratch: nil)
        defer { built.cleanup() }
        try FileManager.default.removeItem(at: sources.appendingPathComponent("AppDelegate.swift"))

        let refs = await RequestProcessor().handle(Request(
            op: "findRefs", indexStorePath: built.storePath, symbolName: "UserService"
        ))
        #expect(Self.refLines(refs, in: "AppDelegate.swift").isEmpty)
        #expect(!Self.refLines(refs, in: "UserService.swift").isEmpty)
    }

    @Test("a unit file that cannot be read does not stop the index from answering")
    func unreadableUnitIsSkipped() async throws {
        // A crash mid-write, or a unit Xcode removes between listing and
        // reading, leaves a unit the reader cannot parse. The other units
        // must still answer, at open and later.
        let package = try FixtureBuilder.copyCanaryPackage()
        defer { try? FileManager.default.removeItem(at: package) }
        let sources = package.appendingPathComponent("Sources/CanaryApp")
        let built = try FixtureBuilder.buildSPMIndex(packagePath: package, sourceDir: sources, reuseScratch: nil)
        defer { built.cleanup() }
        let units = URL(fileURLWithPath: built.storePath).appendingPathComponent("v5/units")
        try Data("not a unit".utf8).write(to: units.appendingPathComponent("Truncated.o-0000000000000"))

        let refs = await RequestProcessor().handle(Request(
            op: "findRefs", indexStorePath: built.storePath, symbolName: "fetchUser(id:)"
        ))
        #expect(refs.error == nil)
        #expect(Self.refLines(refs, in: "UserService.swift") == [Self.fetchUserLine])
    }
}
