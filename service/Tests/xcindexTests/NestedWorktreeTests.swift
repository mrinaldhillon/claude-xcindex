import Foundation
import MCP
import Testing
@testable import xcindex

/// A git worktree nested under the clone (`.claude/worktrees/<name>`) lies
/// under the project's path but is another checkout: its files are not the
/// indexed project's. blast_radius on one of them says so.
@Suite("Nested worktree", .serialized)
struct NestedWorktreeTests {
    static func git(_ arguments: [String], in directory: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", directory.path, "-c", "user.name=xcindex-tests",
                             "-c", "user.email=tests@example.invalid"] + arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw CocoaError(.executableLoad, userInfo: [NSLocalizedDescriptionKey: "git \(arguments) failed"])
        }
    }

    @Test("blast_radius on a file in a worktree nested under the clone says it is another checkout")
    func nestedWorktreeFile() async throws {
        let package = try FixtureBuilder.copyCanaryPackage()
        defer { try? FileManager.default.removeItem(at: package) }
        try Self.git(["init", "-q"], in: package)
        try Self.git(["add", "-A"], in: package)
        try Self.git(["commit", "-q", "-m", "canary"], in: package)
        let worktree = package.appendingPathComponent(".claude/worktrees/side")
        try Self.git(["worktree", "add", "-q", worktree.path], in: package)
        let built = try FixtureBuilder.buildSPMIndex(
            packagePath: package, sourceDir: package.appendingPathComponent("Sources/CanaryApp"), reuseScratch: nil
        )
        defer { built.cleanup() }

        let file = worktree.appendingPathComponent("Sources/CanaryApp/UserService.swift")
        let text = await StalenessTests.text(Dispatcher.handle(
            name: "blast_radius",
            arguments: [
                "filePath": .string(file.path), "indexStorePath": .string(built.storePath),
                "projectPath": .string(package.path)
            ],
            processor: RequestProcessor()
        ))
        #expect(text.contains("is not in the project this index belongs to"))
        #expect(text.contains(".claude/worktrees/side"))
    }
}
