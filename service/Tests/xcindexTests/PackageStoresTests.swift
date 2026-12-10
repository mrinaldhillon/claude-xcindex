import Foundation
import MCP
import Testing
@testable import xcindex

/// A local package's tests are not in Xcode's store, but the package's own
/// store under its `.build` holds them (#13). The server reads that store too,
/// so uses in the package's tests appear in answers.
@Suite("Package stores", .serialized)
struct PackageStoresTests {
    /// A canary copy with a test target that uses UserService. The first
    /// store (standing in for Xcode's) is built without tests; the package's
    /// own store under `.build` is built with them.
    static func canaryWithTestTarget() throws -> (package: URL, xcodeStore: BuiltIndex) {
        let package = try FixtureBuilder.copyCanaryPackage()
        let manifest = package.appendingPathComponent("Package.swift")
        let source = try String(contentsOf: manifest, encoding: .utf8)
        try source.replacingOccurrences(
            of: "            path: \"Sources/CanaryApp\"\n        ),\n",
            with: "            path: \"Sources/CanaryApp\"\n        ),\n"
                + "        .testTarget(\n            name: \"CanaryAppTests\",\n"
                + "            dependencies: [\"CanaryApp\"],\n            path: \"Tests/CanaryAppTests\"\n        ),\n"
        ).write(to: manifest, atomically: true, encoding: .utf8)
        let tests = package.appendingPathComponent("Tests/CanaryAppTests")
        try FileManager.default.createDirectory(at: tests, withIntermediateDirectories: true)
        try "@testable import CanaryApp\n\nfunc keep(_ service: UserService) -> UserService { service }\n"
            .write(to: tests.appendingPathComponent("UsesUserServiceTests.swift"), atomically: true, encoding: .utf8)

        let sources = package.appendingPathComponent("Sources/CanaryApp")
        let xcodeStore = try FixtureBuilder.buildSPMIndex(packagePath: package, sourceDir: sources, reuseScratch: nil)
        _ = try FixtureBuilder.buildSPMIndex(
            packagePath: package, sourceDir: sources,
            reuseScratch: package.appendingPathComponent(".build"), buildTests: true
        )
        return (package, xcodeStore)
    }

    @Test("a use in the package's tests, indexed only in the package's own store, is answered")
    func packageTestUseAnswered() async throws {
        let (package, xcodeStore) = try Self.canaryWithTestTarget()
        defer { try? FileManager.default.removeItem(at: package); xcodeStore.cleanup() }
        let text = await StalenessTests.text(Dispatcher.handle(
            name: "find_references",
            arguments: [
                "symbolName": .string("UserService"),
                "indexStorePath": .string(xcodeStore.storePath),
                "projectPath": .string(package.path)
            ],
            processor: RequestProcessor()
        ))
        #expect(text.contains("/Tests/CanaryAppTests/UsesUserServiceTests.swift:3"))
        #expect(!text.contains("the index has no unit for"))
    }

    @Test("status names the package store it read, and the test file is covered")
    func statusNamesPackageStore() async throws {
        let (package, xcodeStore) = try Self.canaryWithTestTarget()
        defer { try? FileManager.default.removeItem(at: package); xcodeStore.cleanup() }
        let text = await StalenessTests.text(Dispatcher.handle(
            name: "status",
            arguments: ["indexStorePath": .string(xcodeStore.storePath), "projectPath": .string(package.path)],
            processor: RequestProcessor()
        ))
        #expect(text.contains("Also read: "))
        #expect(text.contains("/.build/"))
        #expect(text.contains("Every Swift file under the project has an index unit."))
    }
}
