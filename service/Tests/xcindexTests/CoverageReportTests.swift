import Foundation
import MCP
import Testing
@testable import xcindex

/// The index has no unit for a Swift file outside every built target (a local
/// package's tests, run only by `swift test`), so answers cannot include uses
/// there (#12). status lists such files, and an answer says so when the name
/// it was asked about appears in one of them.
@Suite("Coverage report", .serialized)
struct CoverageReportTests {
    /// A canary copy with two Swift files outside its only target: one uses
    /// UserService, one does not.
    static func canaryWithUntargetedFiles() throws -> (package: URL, built: BuiltIndex) {
        let package = try FixtureBuilder.copyCanaryPackage()
        let sources = package.appendingPathComponent("Sources/CanaryApp")
        let built = try FixtureBuilder.buildSPMIndex(packagePath: package, sourceDir: sources, reuseScratch: nil)
        let extra = package.appendingPathComponent("Tests/Extra")
        try FileManager.default.createDirectory(at: extra, withIntermediateDirectories: true)
        try "let service: UserService? = nil\n".write(
            to: extra.appendingPathComponent("UsesUserService.swift"), atomically: true, encoding: .utf8
        )
        try "let unrelated = 1\n".write(
            to: extra.appendingPathComponent("Unrelated.swift"), atomically: true, encoding: .utf8
        )
        return (package, built)
    }

    static func call(_ tool: String, _ arguments: [String: Value]) async -> String {
        await StalenessTests.text(Dispatcher.handle(name: tool, arguments: arguments, processor: RequestProcessor()))
    }

    @Test("an answer names files with no unit that mention the name")
    func answerNamesUncoveredFiles() async throws {
        let (package, built) = try Self.canaryWithUntargetedFiles()
        defer { try? FileManager.default.removeItem(at: package); built.cleanup() }
        let text = await Self.call("find_references", [
            "symbolName": .string("UserService"),
            "indexStorePath": .string(built.storePath),
            "projectPath": .string(package.path)
        ])
        #expect(text.contains("'UserService' also appears in 1 Swift file the index has no unit for"))
        #expect(text.contains("Tests/Extra/UsesUserService.swift"))
        #expect(!text.contains("Unrelated.swift"))
    }

    @Test("no line when the name appears in no file without a unit")
    func noLineWhenNameAbsent() async throws {
        let (package, built) = try Self.canaryWithUntargetedFiles()
        defer { try? FileManager.default.removeItem(at: package); built.cleanup() }
        let text = await Self.call("find_references", [
            "symbolName": .string("fetchUser(id:)"),
            "indexStorePath": .string(built.storePath),
            "projectPath": .string(package.path)
        ])
        #expect(!text.contains("the index has no unit for"))
    }

    @Test("status lists the Swift files with no unit, by directory")
    func statusListsUncoveredFiles() async throws {
        let (package, built) = try Self.canaryWithUntargetedFiles()
        defer { try? FileManager.default.removeItem(at: package); built.cleanup() }
        let text = await Self.call("status", [
            "indexStorePath": .string(built.storePath),
            "projectPath": .string(package.path)
        ])
        #expect(text.contains("Swift files with no index unit (2)"))
        #expect(text.contains("Tests/Extra (2)"))
    }

    @Test("plan_rename warns when the old name appears in files with no unit")
    func planRenameWarns() async throws {
        let (package, built) = try Self.canaryWithUntargetedFiles()
        defer { try? FileManager.default.removeItem(at: package); built.cleanup() }
        let processor = await PlanRenameHardeningTests.processorWithoutLSP()
        let symbols = await processor.handle(Request(
            op: "findSymbol", indexStorePath: built.storePath, symbolName: "UserService"
        ))
        let usr = try #require(symbols.symbols?.first?.usr)
        let text = await StalenessTests.text(Dispatcher.handle(
            name: "plan_rename",
            arguments: [
                "usr": .string(usr), "newName": .string("AccountService"),
                "indexStorePath": .string(built.storePath), "projectPath": .string(package.path)
            ],
            processor: processor
        ))
        #expect(text.contains("\"uses_outside_index\""))
        #expect(text.contains("Tests/Extra/UsesUserService.swift"))
    }

    @Test("blast_radius says dependents may be missing when files have no unit")
    func blastRadiusCaveat() async throws {
        let (package, built) = try Self.canaryWithUntargetedFiles()
        defer { try? FileManager.default.removeItem(at: package); built.cleanup() }
        let file = package.appendingPathComponent("Sources/CanaryApp/UserService.swift").path
        let text = await Self.call("blast_radius", [
            "filePath": .string(file),
            "indexStorePath": .string(built.storePath),
            "projectPath": .string(package.path)
        ])
        #expect(text.contains("Dependents and covering tests may be missing: 2 Swift files"))
    }
}
