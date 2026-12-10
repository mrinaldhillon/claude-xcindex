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
}

/// Where a source file stands against the index.
enum FileState: Equatable {
    /// Its newest answering unit was written after the file last changed.
    case current
    /// The file changed after its newest answering unit was written: answers
    /// may show its old lines until Xcode re-indexes it.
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
                modified: unit.modificationDate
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
        var groups: [String: [(store: Int, unit: UnitInfo)]] = [:]
        for (store, table) in tables.enumerated() {
            for unit in table.units {
                if unit.mainFile.isEmpty {
                    selected[store].append(unit.outputFile)
                } else {
                    let main = (unit.mainFile as NSString).resolvingSymlinksInPath
                    groups["\(main)\u{0}\(unit.moduleName)", default: []].append((store, unit))
                }
            }
        }
        for group in groups.values {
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

    /// The source file's modification date, or nil when it does not exist.
    static func fileModified(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }
}
