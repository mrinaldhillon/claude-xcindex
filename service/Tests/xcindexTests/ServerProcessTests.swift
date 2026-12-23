import Foundation
import Testing
@testable import xcindex

/// The server as Claude Code runs it: a process that is started, answers, and
/// is told to stop. The other suites call the code in the test's own process,
/// where nothing exits.
@Suite("Server process")
struct ServerProcessTests {
    /// SIGTERM once ended in a crash (SIGTRAP): the `atexit` hook belonged to
    /// the main actor, and the signal's task calls `exit` from another thread.
    @Test("a stop signal ends the server normally", arguments: [SIGTERM, SIGINT])
    func stopsOnSignal(_ signal: Int32) throws {
        let server = try RunningServer()
        _ = try server.initialize()
        kill(server.process.processIdentifier, signal)
        server.process.waitUntilExit()
        #expect(server.process.terminationReason == .exit)
        #expect(server.process.terminationStatus == 0)
    }

    @Test("closing the input ends the server normally")
    func stopsOnEndOfInput() throws {
        let server = try RunningServer()
        _ = try server.initialize()
        try server.input.fileHandleForWriting.close()
        server.process.waitUntilExit()
        #expect(server.process.terminationReason == .exit)
        #expect(server.process.terminationStatus == 0)
    }

    @Test("the server reports the plugin's version")
    func reportsPluginVersion() throws {
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let manifest = try Data(contentsOf: repository.appending(path: ".claude-plugin/plugin.json"))
        let plugin = try #require(try JSONSerialization.jsonObject(with: manifest) as? [String: Any])

        let server = try RunningServer()
        defer { server.process.terminate() }
        let answer = try server.initialize()
        let result = try #require(answer["result"] as? [String: Any])
        let info = try #require(result["serverInfo"] as? [String: Any])
        #expect(info["version"] as? String == plugin["version"] as? String)
    }
}

/// The built `xcindex`, running in an empty folder: no project, no index.
private final class RunningServer {
    let process = Process()
    let input = Pipe()
    private let output = Pipe()
    private let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "xcindex-server-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // The build puts the executable next to the test bundle.
        process.executableURL = Bundle(for: RunningServer.self).bundleURL
            .deletingLastPathComponent().appending(path: "xcindex")
        process.currentDirectoryURL = folder
        var environment = ProcessInfo.processInfo.environment
        environment["CLAUDE_PROJECT_DIR"] = folder.path
        process.environment = environment
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    deinit {
        if process.isRunning { process.terminate() }
        try? FileManager.default.removeItem(at: folder)
    }

    /// Sends `initialize` and returns the server's one-line answer.
    func initialize() throws -> [String: Any] {
        let request = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":"#
            + #"{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}"#
        try input.fileHandleForWriting.write(contentsOf: Data((request + "\n").utf8))
        var line = Data()
        while !line.contains(UInt8(ascii: "\n")) {
            let part = output.fileHandleForReading.availableData
            if part.isEmpty { break }
            line.append(part)
        }
        return try #require(try JSONSerialization.jsonObject(with: line) as? [String: Any])
    }
}
