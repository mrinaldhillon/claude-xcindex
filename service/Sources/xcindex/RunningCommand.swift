import Foundation

/// Run a command synchronously and return its stdout, or nil when it cannot run.
func runCommand(_ path: String, args: [String]) -> String? {
    RunningCommand(path, args: args)?.output(orFailure: true)
}

/// A command that has started, so that two can run side by side.
struct RunningCommand {
    private let process = Process()
    private let pipe = Pipe()

    init?(_ path: String, args: [String]) {
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
    }

    /// Its stdout once it has ended; nil when it failed, unless asked for.
    func output(orFailure: Bool = false) -> String? {
        // Drain before waiting: a child that fills the pipe buffer blocks on
        // write and never exits.
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return orFailure || process.terminationStatus == 0 ? String(data: data, encoding: .utf8) : nil
    }
}
