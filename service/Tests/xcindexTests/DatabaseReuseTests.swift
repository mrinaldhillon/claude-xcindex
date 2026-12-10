import Foundation
import Testing
@testable import xcindex

/// IndexStoreDB keeps its lookup database under `$TMPDIR/xcindex-db-<key>`, in
/// a folder per process (`v13/p<pid>-…`), and moves it to `v13/saved` only when
/// the database is closed. The next process takes `saved` over instead of
/// building it again from the store. The server never closed it, so every
/// start rebuilt it (2.7 s on the audited store).
@Suite("Index database reuse", .serialized)
struct DatabaseReuseTests {
    /// Where IndexStoreDB saves the database for `storePath`, by the same key
    /// the server opens it with.
    static func savedDatabase(for storePath: String) -> String {
        let key = storePath.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: " ", with: "_")
        return (NSTemporaryDirectory() as NSString)
            .appendingPathComponent("xcindex-db-\(String(key.suffix(60)))/v13/saved")
    }

    @Test("closing the server saves the index database, and the next start takes it over")
    func shutdownSavesDatabase() async throws {
        let package = try FixtureBuilder.copyCanaryPackage()
        defer { try? FileManager.default.removeItem(at: package) }
        let sources = package.appendingPathComponent("Sources/CanaryApp")
        let built = try FixtureBuilder.buildSPMIndex(packagePath: package, sourceDir: sources, reuseScratch: nil)
        defer { built.cleanup() }
        let saved = Self.savedDatabase(for: built.storePath)
        defer { try? FileManager.default.removeItem(atPath: (saved as NSString).deletingLastPathComponent) }

        let first = RequestProcessor()
        _ = await first.handle(Request(op: "findRefs", indexStorePath: built.storePath, symbolName: "fetchUser(id:)"))
        await first.shutdownAll()
        #expect(FileManager.default.fileExists(atPath: saved + "/data.mdb"))

        let next = RequestProcessor()
        let refs = await next.handle(Request(
            op: "findRefs", indexStorePath: built.storePath, symbolName: "fetchUser(id:)"
        ))
        #expect(!FileManager.default.fileExists(atPath: saved), "the next start took the saved database over")
        #expect(refs.occurrences?.contains { $0.path.hasSuffix("/UserService.swift") && $0.line == 17 } == true)
        await next.shutdownAll()
    }
}
