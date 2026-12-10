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
        (IndexStoreSource.databaseDirectory(for: storePath) as NSString).appendingPathComponent("v13/saved")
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

    struct Built {
        let package: URL
        let store: String
        let scratch: URL
    }

    @Test("two stores whose paths end alike never share a saved database")
    func storesNeverShareDatabase() async throws {
        // Two clones (or worktrees) of one project: their package stores end
        // in the same 60 characters, `…/.build/index-build/arm64-apple-macosx/
        // debug/index/store`. Each must keep a database of its own.
        let tail = "same-tail-same-tail-same-tail-same-tail"
        func build() throws -> Built {
            let package = try FixtureBuilder.copyCanaryPackage()
            let scratch = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("xcindex-\(UUID().uuidString)/\(tail)")
            let built = try FixtureBuilder.buildSPMIndex(
                packagePath: package, sourceDir: package.appendingPathComponent("Sources/CanaryApp"),
                reuseScratch: scratch
            )
            return Built(package: package, store: built.storePath, scratch: scratch.deletingLastPathComponent())
        }
        let first = try build(), second = try build()
        defer {
            for built in [first, second] {
                try? FileManager.default.removeItem(at: built.package)
                try? FileManager.default.removeItem(at: built.scratch)
            }
        }
        #expect(first.store.suffix(60) == second.store.suffix(60), "guard: the paths end alike")

        let opened = RequestProcessor()
        _ = await opened.handle(Request(op: "findRefs", indexStorePath: first.store, symbolName: "fetchUser(id:)"))
        await opened.shutdownAll()
        let firstSaved = Self.savedDatabase(for: first.store)
        #expect(FileManager.default.fileExists(atPath: firstSaved))

        let other = RequestProcessor()
        _ = await other.handle(Request(op: "findRefs", indexStorePath: second.store, symbolName: "fetchUser(id:)"))
        #expect(FileManager.default.fileExists(atPath: firstSaved), "the other store's start left it alone")
        await other.shutdownAll()
        for store in [first.store, second.store] {
            try? FileManager.default.removeItem(atPath: ((Self.savedDatabase(for: store) as NSString)
                    .deletingLastPathComponent as NSString).deletingLastPathComponent)
        }
    }
}
