import Foundation
import IndexStore

/// One unit file of an index store: a single compilation of one main file
/// (or of a module / precompiled header, which has no main file).
struct UnitInfo: Equatable {
    let name: String
    /// The path IndexStoreDB keys explicit-output-unit registration on.
    let outputFile: String
    /// Absolute path of the compiled source file; empty when the unit has none.
    let mainFile: String
    let moduleName: String
    let isSystem: Bool
    /// When the unit file was written.
    let modified: Date
    /// The target it was compiled for, without OS versions
    /// (`arm64-apple-ios-simulator`); empty when the unit records none.
    var platform = ""

    /// `target` without the OS version: `arm64-apple-ios27.3-simulator` is
    /// `arm64-apple-ios-simulator`, so a raised deployment target is the same
    /// platform.
    static func platform(ofTarget target: String) -> String {
        var parts = target.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 3 else { return target }
        while let last = parts[2].last, last.isNumber || last == "." {
            parts[2].removeLast()
        }
        return parts.joined(separator: "-")
    }
}

/// What a platform condition in a source file tests.
enum PlatformCondition: Hashable {
    /// `os(…)`, and `canImport(…)`, whose modules differ by system.
    case system
    /// `targetEnvironment(…)`: simulator, Mac Catalyst or a device.
    case environment
    /// `arch(…)`.
    case architecture
}

/// A unit's target as the parts a platform condition can test.
struct TargetPlatform: Hashable {
    let architecture: String
    let system: String
    let environment: String

    /// From a platform as `UnitInfo.platform` holds it
    /// (`arm64-apple-ios-simulator`). The `arm64e` variants are `arm64`, as
    /// `#if arch(arm64)` is true on them; `macosx` is `macos`.
    init(_ platform: String) {
        let parts = platform.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        let arch = parts.first ?? ""
        architecture = arch.hasPrefix("arm64") && !arch.hasPrefix("arm64_32") ? "arm64" : arch
        let system = parts.count > 2 ? parts[2] : ""
        self.system = system == "macosx" ? "macos" : system
        environment = parts.count > 3 ? parts[3] : ""
    }

    /// Whether code a file compiles under `conditions` can differ between
    /// this platform and `other`.
    func differs(from other: TargetPlatform, on conditions: Set<PlatformCondition>) -> Bool {
        (conditions.contains(.system) && system != other.system)
            || (conditions.contains(.environment) && (system != other.system || environment != other.environment))
            || (conditions.contains(.architecture) && architecture != other.architecture)
    }

    /// Whether some platform in `dropped` compiles code, under `conditions`,
    /// that no platform in `current` does.
    static func missing(dropped: Set<String>, current: Set<String>, conditions: Set<PlatformCondition>) -> Bool {
        let answering = current.map(TargetPlatform.init)
        return dropped.filter { !$0.isEmpty }.map(TargetPlatform.init).contains { gone in
            answering.allSatisfy { gone.differs(from: $0, on: conditions) }
        }
    }
}

/// Where a source file stands against the index.
enum FileState: Equatable {
    /// Its newest answering unit was written after the file last changed.
    case current
    /// The file changed after its newest answering unit was written: answers
    /// may show its old lines until it is re-indexed (by Xcode, or for a file
    /// only in a package's own store, by the package's build or language
    /// server).
    case stale
    /// No unit answers for it: the index holds nothing from this file.
    case noUnit
    /// The file does not exist.
    case missing
}

/// Every unit in an index store at one moment.
struct UnitTable {
    let units: [UnitInfo]
}

/// Reads an index store's units with indexstore-db's `IndexStore` library.
/// IndexStoreDB's own API exposes neither a unit's output file nor its write
/// time, and both are needed to choose which units answer queries.
///
/// Opening loads the library (asynchronously, through its registry); reading
/// is synchronous and sees the store as it is at that moment.
final class UnitReader: Sendable {
    private let store: IndexStore

    private init(store: IndexStore) {
        self.store = store
    }

    static func open(storePath: String, libraryPath: String) async throws -> UnitReader {
        let library = try await IndexStoreLibrary.at(dylibPath: URL(fileURLWithPath: libraryPath))
        return try UnitReader(store: library.indexStore(at: URL(fileURLWithPath: storePath)))
    }

    /// A unit that cannot be read (a crash mid-write, or a unit removed
    /// between listing and reading) is skipped and named on stderr: the
    /// other units still answer. Only failing to list the units throws.
    func read() throws -> UnitTable {
        var units: [UnitInfo] = []
        var unreadable: [String] = []
        try store.unitNames(sorted: false).forEach { nameRef in
            let name = nameRef.string
            guard let unit = try? store.unit(named: name) else {
                unreadable.append(name)
                return .continue
            }
            let main = unit.hasMainFile ? unit.mainFile.string : ""
            units.append(UnitInfo(
                name: name,
                outputFile: unit.outputFile.string,
                mainFile: Self.absolute(main, relativeTo: unit.workingDirectory.string),
                moduleName: unit.moduleName.string,
                isSystem: unit.isSystemUnit,
                modified: unit.modificationDate,
                platform: UnitInfo.platform(ofTarget: unit.target.string)
            ))
            return .continue
        }
        if !unreadable.isEmpty {
            let shown = unreadable.prefix(3).joined(separator: ", ") + (unreadable.count > 3 ? ", …" : "")
            FileHandle.standardError.write(Data(
                "xcindex: skipped \(unreadable.count) unit(s) that could not be read: \(shown)\n".utf8
            ))
        }
        return UnitTable(units: units)
    }

    private static func absolute(_ path: String, relativeTo directory: String) -> String {
        guard !path.isEmpty, !path.hasPrefix("/"), !directory.isEmpty else { return path }
        return URL(fileURLWithPath: directory).appendingPathComponent(path).standardized.path
    }
}

// MARK: - Choosing the units that answer

extension UnitTable {
    /// Output files of the units that should answer queries.
    ///
    /// A store keeps every unit it was ever given: one per platform variant
    /// and target a file was compiled for, and older ones beside newer ones.
    /// IndexStoreDB answers from all of them, so a file edited since its oldest
    /// unit answers twice, once at stale lines. Per (main file, module):
    /// every unit at least as new as the source answers (current variants and
    /// targets all agree with the file); when none is, the newest answers; a
    /// main file that no longer exists answers nothing. Units without a main
    /// file (modules, precompiled headers) always answer.
    ///
    /// - Parameter sourceModified: the source file's modification date, or
    ///   nil when the file does not exist.
    func selectedOutputFiles(sourceModified: (String) -> Date?) -> [String] {
        Self.selected(across: [self], sourceModified: sourceModified)[0]
    }

    /// The same rule over several stores' units together (Xcode's and a local
    /// package's own): per (main file, module), every unit at least as new as
    /// the source answers, whichever store holds it; when none is, the newest
    /// across the stores. So one store's older unit cannot answer beside
    /// another store's current one. Returns each store's selected output
    /// files, in the order of `tables`.
    static func selected(across tables: [UnitTable], sourceModified: (String) -> Date?) -> [[String]] {
        var selected = Array(repeating: [String](), count: tables.count)
        for (store, table) in tables.enumerated() {
            for unit in table.units where unit.mainFile.isEmpty {
                selected[store].append(unit.outputFile)
            }
        }
        for group in grouped(tables).values {
            guard let modified = sourceModified(group[0].unit.mainFile) else { continue }
            let current = group.filter { $0.unit.modified >= modified }
            if current.isEmpty, let newest = group.max(by: { $0.unit.modified < $1.unit.modified }) {
                selected[newest.store].append(newest.unit.outputFile)
            } else {
                for entry in current {
                    selected[entry.store].append(entry.unit.outputFile)
                }
            }
        }
        return selected.map { $0.sorted() }
    }

    /// Main files whose code for some platform no answering unit holds: the
    /// file has a unit at least as new as itself, and an older one, dropped,
    /// built for a platform none of the current ones was. Code under `#if`
    /// for that platform (`#if os(macOS)` in a package indexed first for the
    /// Mac, then for the iPhone) is missing from answers until that
    /// platform's index is rebuilt. A file with no current unit is stale,
    /// and named so, instead.
    ///
    /// Returns, per such main file, the platforms of its answering units and
    /// of its dropped ones; whether code differs between them depends on the
    /// file's conditions (`TargetPlatform.missing`).
    static func otherPlatformGaps(
        across tables: [UnitTable], sourceModified: (String) -> Date?
    ) -> [String: (current: Set<String>, dropped: Set<String>)] {
        var gaps: [String: (current: Set<String>, dropped: Set<String>)] = [:]
        for group in grouped(tables).values {
            guard let modified = sourceModified(group[0].unit.mainFile) else { continue }
            let current = group.filter { $0.unit.modified >= modified }
            guard !current.isEmpty else { continue }
            let answering = Set(current.map(\.unit.platform))
            let dropped = Set(group.filter { $0.unit.modified < modified }.map(\.unit.platform))
                .subtracting(answering).subtracting([""])
            guard !dropped.isEmpty else { continue }
            let main = group[0].unit.mainFile
            let previous = gaps[main] ?? (current: [], dropped: [])
            gaps[main] = (previous.current.union(answering), previous.dropped.union(dropped))
        }
        return gaps
    }

    /// The units with a main file, per (real main file, module), across stores.
    private static func grouped(_ tables: [UnitTable]) -> [String: [(store: Int, unit: UnitInfo)]] {
        var groups: [String: [(store: Int, unit: UnitInfo)]] = [:]
        for (store, table) in tables.enumerated() {
            for unit in table.units where !unit.mainFile.isEmpty {
                let main = (unit.mainFile as NSString).resolvingSymlinksInPath
                groups["\(main)\u{0}\(unit.moduleName)", default: []].append((store, unit))
            }
        }
        return groups
    }

    /// The file's modification date, or nil when it does not exist. Asked for
    /// every source at every request, so by `stat` alone.
    static func fileModified(_ path: String) -> Date? {
        var status = stat()
        guard stat(path, &status) == 0 else { return nil }
        let time = status.st_mtimespec
        return Date(timeIntervalSince1970: TimeInterval(time.tv_sec) + TimeInterval(time.tv_nsec) / 1_000_000_000)
    }
}
