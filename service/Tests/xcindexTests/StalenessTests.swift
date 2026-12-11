import Foundation
import MCP
import Testing
@testable import xcindex

/// Staleness is decided per file from the index's own unit dates (#10): a
/// file whose source changed after its newest unit was written is named in
/// answers and listed by `status`, whoever changed it, and stops being named
/// once the index catches up. No session edit list is involved.
@Suite("Staleness per file", .serialized)
struct StalenessTests {
    static func text(_ result: CallTool.Result) -> String {
        result.content.compactMap { item -> String? in
            if case .text(let text, _, _) = item { return text }
            return nil
        }.joined(separator: "\n")
    }

    /// Touch a source after its unit was written, without moving any line.
    static func touch(_ file: URL) throws {
        let source = try String(contentsOf: file, encoding: .utf8)
        try (source + "// touched\n").write(to: file, atomically: true, encoding: .utf8)
    }

    static func findRefs(_ store: String, _ processor: RequestProcessor) async -> String {
        await text(Dispatcher.handle(
            name: "find_references",
            arguments: ["symbolName": .string("fetchUser(id:)"), "indexStorePath": .string(store)],
            processor: processor
        ))
    }

    @Test("an answer names a file changed after the index last read it")
    func answerNamesStaleFile() async throws {
        let package = try FixtureBuilder.copyCanaryPackage()
        defer { try? FileManager.default.removeItem(at: package) }
        let sources = package.appendingPathComponent("Sources/CanaryApp")
        let built = try FixtureBuilder.buildSPMIndex(packagePath: package, sourceDir: sources, reuseScratch: nil)
        defer { built.cleanup() }

        let processor = RequestProcessor()
        let fresh = await Self.findRefs(built.storePath, processor)
        #expect(!fresh.contains("Changed since the index last read them"), "guard: a fresh build has no note")

        try Self.touch(sources.appendingPathComponent("UserService.swift"))
        let stale = await Self.findRefs(built.storePath, processor)
        // A `swift build` store: the package's own index, so the note names
        // the package's build as what re-indexes it (2.2.6).
        #expect(stale.contains("Changed since the index last read them, in a package's own index: UserService.swift"))

        let status = await Self.text(Dispatcher.handle(
            name: "status", arguments: ["indexStorePath": .string(built.storePath)], processor: processor
        ))
        #expect(status.contains("Changed since the index last read them (1):"))
        #expect(status.contains("/CanaryApp/UserService.swift"))
    }

    @Test("once the index catches up the file is no longer named")
    func rebuildClearsNote() async throws {
        let package = try FixtureBuilder.copyCanaryPackage()
        defer { try? FileManager.default.removeItem(at: package) }
        let sources = package.appendingPathComponent("Sources/CanaryApp")
        let scratch = FixtureBuilder.temporaryRoot
            .appendingPathComponent("xcindex-stale-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let built = try FixtureBuilder.buildSPMIndex(packagePath: package, sourceDir: sources, reuseScratch: scratch)

        try Self.touch(sources.appendingPathComponent("UserService.swift"))
        _ = try FixtureBuilder.buildSPMIndex(packagePath: package, sourceDir: sources, reuseScratch: scratch)

        let answer = await Self.findRefs(built.storePath, RequestProcessor())
        #expect(!answer.contains("Changed since the index last read them"))
    }
}
