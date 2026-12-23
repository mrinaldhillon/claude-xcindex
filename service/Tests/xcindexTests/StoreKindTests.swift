import Foundation
import MCP
import Testing
@testable import xcindex

/// 2.2.6: a stale file's note names what re-indexes it (Xcode, or the
/// package's own build), and an answer names a file whose code for another
/// platform (under `#if`) the index has not read since the file changed.
/// From the feedback on mrinaldhillon/ios-kit#53 and ios-kit 0.64.2, whose
/// language server indexes local packages for the iPhone beside the older
/// Mac store.
@Suite("Stores and platforms", .serialized)
struct StoreKindTests {
    static func call(_ tool: String, _ arguments: [String: Value], processor: RequestProcessor = RequestProcessor())
        async -> String {
        await StalenessTests.text(Dispatcher.handle(name: tool, arguments: arguments, processor: processor))
    }

    /// Mark `file` changed after every unit written so far.
    static func touch(_ file: URL) throws {
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: file.path)
    }

    static func prepend(_ lines: Int, to file: URL) throws {
        let text = try String(contentsOf: file, encoding: .utf8)
        try (String(repeating: "\n", count: lines) + text).write(to: file, atomically: true, encoding: .utf8)
    }

    // MARK: - The stale note names what re-indexes the file

    @Test("a stale file only in a package's own store is rebuilt by the package, not by Xcode")
    func packageStoreStaleNote() async throws {
        let package = try FixtureBuilder.copyCanaryPackage()
        defer { try? FileManager.default.removeItem(at: package) }
        let sources = package.appendingPathComponent("Sources/CanaryApp")
        let built = try FixtureBuilder.buildSPMIndex(packagePath: package, sourceDir: sources, reuseScratch: nil)
        defer { built.cleanup() }
        try Self.touch(sources.appendingPathComponent("UserService.swift"))

        let refs = await Self.call("find_references", [
            "symbolName": .string("fetchUser(id:)"), "indexStorePath": .string(built.storePath)
        ])
        #expect(refs.contains("swift build --build-tests"))
        #expect(!refs.contains("until Xcode re-indexes"))

        let status = await Self.call("status", ["indexStorePath": .string(built.storePath)])
        #expect(status.contains("UserService.swift"))
        #expect(status.contains("swift build --build-tests"))
        #expect(!status.contains("until Xcode re-indexes"))
    }

    @Test("a stale file in Xcode's store is re-indexed by Xcode, in the app or with xcodebuild")
    func xcodeStoreStaleNote() async throws {
        let package = try FixtureBuilder.copyCanaryPackage()
        defer { try? FileManager.default.removeItem(at: package) }
        let derivedData = package.appendingPathComponent("DerivedData")
        try Self.xcodebuild(package: package, derivedData: derivedData)
        try Self.touch(package.appendingPathComponent("Sources/CanaryApp/UserService.swift"))

        let store = derivedData.appendingPathComponent("Index.noindex/DataStore").path
        let refs = await Self.call("find_references", [
            "symbolName": .string("fetchUser(id:)"), "indexStorePath": .string(store)
        ])
        #expect(refs.contains("until Xcode re-indexes"))
        #expect(refs.contains("xcodebuild"))
        #expect(!refs.contains("swift build --build-tests"))
    }

    /// `xcodebuild build` of the package into `derivedData`: it writes the
    /// index store Xcode would, under `Index.noindex/DataStore`.
    static func xcodebuild(package: URL, derivedData: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["xcodebuild", "-scheme", "CanaryApp", "-destination", "platform=macOS",
                             "-derivedDataPath", derivedData.path, "build"]
        process.currentDirectoryURL = package
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0, "xcodebuild failed")
    }

    // MARK: - Two package stores built for different platforms

    /// A package indexed for the Mac, then a file edited, then indexed for
    /// the iPhone simulator: the language server's switch in ios-kit 0.64.2.
    /// Both stores sit under the package's `.build`, the older one no longer
    /// written.
    static func switchedPackage() throws -> (package: URL, phoneStore: String) {
        let package = try FixtureBuilder.copyCanaryPackage()
        let sources = package.appendingPathComponent("Sources/CanaryApp")
        try "func platformProbe() -> Int { 1 }\n"
            .write(to: sources.appendingPathComponent("PlatformProbe.swift"), atomically: true, encoding: .utf8)
        try """
        #if os(macOS)
        func onMac() -> Int { platformProbe() }
        #endif

        func everywhere() -> Int { platformProbe() }

        """.write(to: sources.appendingPathComponent("Platforms.swift"), atomically: true, encoding: .utf8)
        _ = try FixtureBuilder.buildSPMIndex(
            packagePath: package, sourceDir: sources, reuseScratch: package.appendingPathComponent(".build/mac")
        )
        try Self.prepend(2, to: sources.appendingPathComponent("Platforms.swift"))
        try Self.prepend(2, to: sources.appendingPathComponent("UserService.swift"))
        let phone = try FixtureBuilder.buildSPMIndex(
            packagePath: package, sourceDir: sources, reuseScratch: package.appendingPathComponent(".build/phone"),
            triple: "arm64-apple-ios27.3-simulator", sdk: "iphonesimulator"
        )
        return (package, phone.storePath)
    }

    @Test("a file edited after the switch answers from its current unit once, and its Mac-only code is named")
    func otherPlatformCodeNamed() async throws {
        let (package, phoneStore) = try Self.switchedPackage()
        defer { try? FileManager.default.removeItem(at: package) }
        let location: [String: Value] = ["indexStorePath": .string(phoneStore), "projectPath": .string(package.path)]
        let processor = RequestProcessor()

        let refs = await Self.call(
            "find_references", location.merging(["symbolName": .string("platformProbe()")]) { $1 }, processor: processor
        )
        // The new behaviour: the Mac-only call in Platforms.swift is in no
        // current unit, and the answer says where uses may be missing.
        let note = refs.split(separator: "\n").first { $0.contains("code for another platform") }
        #expect(note?.contains("Sources/CanaryApp/Platforms.swift") == true)
        // Guards (the selection rule of 2.0.1, across stores since 2.2.0):
        // the edited file answers once, at its current line, from the phone
        // store; the unedited file answers once though both stores hold it;
        // nothing is called stale.
        // The Mac-only call is named apart from the rows, where it stands.
        let parts = refs.components(separatedBy: "has no symbol at")
        #expect(parts[0].components(separatedBy: "/Platforms.swift:").count - 1 == 1)
        #expect(parts.last?.contains("1 more place: Sources/CanaryApp/Platforms.swift:") == true)
        #expect(refs.contains("/Platforms.swift:7:"))
        #expect(refs.components(separatedBy: "/PlatformProbe.swift:").count - 1 == 1)
        #expect(!refs.contains(Dispatcher.staleHeader))

        // Guard: an edited file without a platform condition is not named.
        let plain = await Self.call(
            "find_references", location.merging(["symbolName": .string("fetchUser(id:)")]) { $1 }, processor: processor
        )
        #expect(!plain.contains("code for another platform"))

        let status = await Self.call("status", location, processor: processor)
        let section = status.components(separatedBy: "code for another platform").dropFirst().first
        #expect(section?.contains("Sources/CanaryApp/Platforms.swift") == true)
        #expect(status.contains("No indexed source file has changed since the index last read it."))
    }

    /// Pins the comparison measured on kardiya's store (2026-12-11): a new
    /// function in this release, so it has no run on 2.2.5.
    @Test("a dropped platform counts only where the file's conditions tell it from the current ones")
    func platformComparison() {
        let simulator: Set<String> = ["arm64-apple-ios-simulator"]
        let device: Set<String> = ["arm64-apple-ios", "arm64-apple-macos"]
        // Cases.swift: #if os(macOS) … #else: the simulator and the device
        // compile the same code.
        #expect(!TargetPlatform.missing(dropped: simulator, current: device, conditions: [.system]))
        // Bench.swift, Probes.swift: #if targetEnvironment(simulator).
        #expect(TargetPlatform.missing(dropped: simulator, current: device, conditions: [.environment]))
        // ios-kit 0.64.2's switch: the Mac store dropped beside the phone's.
        #expect(TargetPlatform.missing(
            dropped: ["arm64-apple-macosx"], current: ["arm64-apple-ios"], conditions: [.system]
        ))
        // arm64e and its variants are arm64 to #if arch(arm64).
        #expect(!TargetPlatform.missing(
            dropped: ["arm64e-apple-ios"], current: ["arm64e.x1-apple-ios"], conditions: [.architecture, .system]
        ))
        #expect(UnitInfo.platform(ofTarget: "arm64-apple-ios27.3-simulator") == "arm64-apple-ios-simulator")
    }

    // MARK: - A call without a project names the session's

    @Test("a call without projectPath names the session's project, and does not use it")
    func refusalNamesProject() async throws {
        let dir = FixtureBuilder.temporaryRoot.appendingPathComponent("xcindex-session-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let name = "XcindexProbe\(UUID().uuidString.prefix(8))"
        let project = dir.appendingPathComponent("\(name).xcodeproj")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let processor = RequestProcessor()
        _ = await processor.warmUp(projectPath: dir.path)

        let one = await Self.call("find_symbol", ["symbolName": .string("UserService")], processor: processor)
        #expect(one.contains("Either 'projectPath' or 'indexStorePath' must be provided"))
        #expect(one.contains("pass projectPath: \(project.path)"))

        let second = dir.appendingPathComponent("\(name)Mac.xcodeproj")
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        let two = await Self.call("find_symbol", ["symbolName": .string("UserService")], processor: processor)
        #expect(two.contains(project.path))
        #expect(two.contains(second.path))
        #expect(!two.contains("pass projectPath: \(project.path)"))
    }
}
