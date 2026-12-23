import CryptoKit
import Foundation
import IndexStoreDB

// MARK: - IndexStoreDB query helpers

/// Wraps IndexStoreDB to run semantic queries against Xcode's pre-built index,
/// and against the stores local packages keep of their own (a package's test
/// targets are indexed there and not in Xcode's store).
///
/// Only the units that match the sources as they stand answer. A store keeps
/// every unit it was ever given, one per platform variant and target, older
/// ones beside newer ones, and IndexStoreDB answers from every unit it has
/// loaded: an edited file answered twice, once at stale lines, and a deleted
/// file kept answering. So each database is opened with explicit output units,
/// and `refresh()` registers the units `UnitTable.selected(across:)` picks
/// over all the stores together.
///
/// `refresh()` also keeps the databases live. With `listenToUnitEvents: false`
/// IndexStoreDB reads a store once, at open, and this querier lives as long as
/// the server; units Xcode wrote afterwards were never seen. Refreshing
/// synchronously before each query, rather than listening, means a query never
/// races the listener and an idle server does no work.
final class IndexQuerier {
    /// Xcode's store first, then local packages' own stores.
    private(set) var stores: [IndexStoreSource]
    /// Xcode's store: the one the querier was opened for.
    let storePath: String
    /// Source file (canonical path) → newest write of a unit that answers for it.
    private var newestUnitWrite: [String: Date] = [:]
    /// Source files (canonical paths) with a unit in an Xcode store: Xcode
    /// re-indexes them. The rest are re-indexed by their package's build.
    private var xcodeIndexed: Set<String> = []
    /// Source files (canonical paths) with a dropped unit for a platform no
    /// answering unit is for, and the platforms of each
    /// (`UnitTable.otherPlatformGaps`).
    private var platformGaps: [String: (current: Set<String>, dropped: Set<String>)] = [:]

    /// The main files of all units, and when each was last changed, as of the
    /// last `refresh()`.
    private var mainFiles: Set<String> = []
    private var sourceDates: [String: Date] = [:]
    /// Paths and their canonical form, for one request.
    private var realPaths: [String: String] = [:]
    /// The project's files, listed anew for each request (`listFiles(under:)`).
    private var project: ProjectFiles?
    /// What a file's `#if` lines test, and the file's date then.
    private var conditions: [String: (modified: Date?, tested: Set<PlatformCondition>)] = [:]

    /// - Parameter storePath: Path to the `DataStore` directory inside DerivedData.
    init(storePath: String, reader: UnitReader) throws {
        self.stores = try [IndexStoreSource(path: storePath, reader: reader)]
        self.storePath = storePath
        try refresh()
    }

    // MARK: - Primitives over every store

    /// Returns raw IndexStoreDB occurrences from every store. Callers filter
    /// out system occurrences, deduplicate, and map to `OccurrenceResult`.
    func occurrences(ofUSR usr: String, roles: SymbolRole) -> [SymbolOccurrence] {
        stores.flatMap { $0.db.occurrences(ofUSR: usr, roles: roles) }
    }

    func occurrences(relatedToUSR usr: String, roles: SymbolRole) -> [SymbolOccurrence] {
        stores.flatMap { $0.db.occurrences(relatedToUSR: usr, roles: roles) }
    }

    /// Definitions and declarations of the symbols `name` asks for: those
    /// named exactly so, the SDK's included, and, for a bare name, also the
    /// project's own functions and enum cases whose name is `name` before its
    /// labels. The index stores a function labels included (`items(above:)`,
    /// `items()`), so an exact match alone misses it, or finds a property
    /// `items` and hides it. The SDK's functions of that name are left out and
    /// counted: on a real project a bare `init` matched 10,288 symbols, 599 of
    /// them the project's, and their 16,015 uses took 53 seconds to gather.
    private func canonicalOccurrences(asked name: String)
        -> (found: [SymbolOccurrence], sdkLeftOut: SDKFunctionsLeftOut?) {
        let exact = stores.flatMap { $0.db.canonicalOccurrences(ofName: name) }
        guard !name.contains("(") else { return (exact, nil) }
        let byLabels = stores.flatMap {
            $0.db.canonicalOccurrences(
                containing: name + "(", anchorStart: true, anchorEnd: false, subsequence: false, ignoreCase: false
            )
        }
        let sdk = byLabels.filter(\.location.isSystem)
        let sdkNames = Dictionary(sdk.map { ($0.symbol.usr, $0.symbol.name) }, uniquingKeysWith: { first, _ in first })
        let leftOut = sdkNames.values.min().map { SDKFunctionsLeftOut(count: sdkNames.count, example: $0) }
        return (exact + byLabels.filter { !$0.location.isSystem }, leftOut)
    }

    /// Symbols occurring in a file, each once, across stores.
    private func symbols(inFilePath path: String) -> [Symbol] {
        var seen = Set<String>()
        return stores.flatMap { $0.db.symbols(inFilePath: path) }.filter { seen.insert($0.usr).inserted }
    }

    // MARK: - findRefs

    /// All occurrences of the symbols `symbolName` asks for (see
    /// `canonicalOccurrences(asked:)`), deduplicated and sorted by file+line.
    func findRefs(symbolName: String) -> [OccurrenceResult] {
        let asked = usrs(asked: symbolName)
        return findRefs(usrs: asked.all, first: asked.exact)
    }

    /// The USRs `symbolName` asks for, those of them named exactly so, and the
    /// SDK's functions it left out.
    func usrs(asked symbolName: String) -> AskedUSRs {
        let asked = canonicalOccurrences(asked: symbolName)
        let exact = asked.found.filter { $0.symbol.name == symbolName }.map(\.symbol.usr)
        return AskedUSRs(all: Set(asked.found.map(\.symbol.usr)), exact: Set(exact), sdkLeftOut: asked.sdkLeftOut)
    }

    /// All occurrences of the symbols `usrs`, one row per position. The symbols
    /// `first` (those named exactly as asked) claim their positions before the
    /// rest, so a function matched by its labels never takes a row of theirs,
    /// as when a macro's expansion records both at the macro's position.
    func findRefs(usrs: Set<String>, first: Set<String> = []) -> [OccurrenceResult] {
        var seen = Set<String>()
        var results: [OccurrenceResult] = []
        let sources = SourceLines()

        for usr in first.intersection(usrs).sorted() + usrs.subtracting(first).sorted() {
            let occurrences = occurrences(
                ofUSR: usr,
                roles: [.definition, .declaration, .reference, .call, .read, .write, .overrideOf]
            )
            for occ in occurrences {
                guard !occ.location.isSystem, let column = writtenColumn(of: occ, sources: sources) else { continue }
                let key = "\(occ.location.path):\(occ.location.line):\(column)"
                guard seen.insert(key).inserted else { continue }
                results.append(OccurrenceResult(
                    usr: usr,
                    symbolName: occ.symbol.name,
                    path: occ.location.path,
                    line: occ.location.line,
                    column: column,
                    roles: occ.roles.humanReadable
                ))
            }
        }

        return results.sorted {
            if $0.path != $1.path {
                return $0.path < $1.path
            }
            if $0.line != $1.line {
                return $0.line < $1.line
            }
            return $0.column < $1.column
        }
    }

    /// Kind, language and definition site of the symbol `usr`, for naming it
    /// in an answer that holds several symbols.
    func symbolSummary(usr: String) -> SymbolResult? {
        let roles: SymbolRole = [.definition, .declaration, .reference, .call, .read, .write]
        guard let occ = occurrences(ofUSR: usr, roles: roles).first(where: { !$0.location.isSystem }) else {
            return nil
        }
        let definition = findDefinition(usr: usr)
        return SymbolResult(
            usr: usr,
            name: occ.symbol.name,
            kind: occ.symbol.kind.kindDescription,
            language: occ.symbol.language.languageDescription,
            definitionPath: definition?.path,
            definitionLine: definition?.line
        )
    }

    // MARK: - findSymbol

    /// The symbols `symbolName` asks for (see `canonicalOccurrences(asked:)`)
    /// with kind, language, and definition location — the disambiguation step
    /// before findRefs/findDefinition. Those named exactly so come first.
    func findSymbol(symbolName: String) -> [SymbolResult] {
        findSymbolAnswer(symbolName: symbolName).symbols
    }

    /// `findSymbol`, with the SDK's functions the bare name left out.
    func findSymbolAnswer(symbolName: String) -> (symbols: [SymbolResult], sdkLeftOut: SDKFunctionsLeftOut?) {
        var seen = Set<String>()
        var results: [SymbolResult] = []

        let asked = canonicalOccurrences(asked: symbolName)
        for occ in asked.found {
            guard seen.insert(occ.symbol.usr).inserted, !occ.location.isSystem else { continue }
            results.append(SymbolResult(
                usr: occ.symbol.usr,
                name: occ.symbol.name,
                kind: occ.symbol.kind.kindDescription,
                language: occ.symbol.language.languageDescription,
                definitionPath: occ.location.path,
                definitionLine: occ.location.line
            ))
        }

        let sorted = results.sorted {
            ($0.name == symbolName ? 0 : 1, $0.usr) < ($1.name == symbolName ? 0 : 1, $1.usr)
        }
        return (sorted, asked.sdkLeftOut)
    }

    // MARK: - findDefinition

    /// Return the canonical (definition) occurrence for a given USR.
    func findDefinition(usr: String) -> OccurrenceResult? {
        let defOccurrences = occurrences(ofUSR: usr, roles: [.definition])
        guard let occ = defOccurrences.first(where: { !$0.location.isSystem }) else {
            // Fall back to declaration if no definition in user code
            let declOccurrences = occurrences(ofUSR: usr, roles: [.declaration])
            guard let decl = declOccurrences.first(where: { !$0.location.isSystem }) else {
                return nil
            }
            return OccurrenceResult(
                usr: usr,
                symbolName: decl.symbol.name,
                path: decl.location.path,
                line: decl.location.line,
                column: decl.location.utf8Column,
                roles: decl.roles.humanReadable
            )
        }
        return OccurrenceResult(
            usr: usr,
            symbolName: occ.symbol.name,
            path: occ.location.path,
            line: occ.location.line,
            column: occ.location.utf8Column,
            roles: occ.roles.humanReadable
        )
    }

    // MARK: - findConformances

    /// Types conforming to the protocol `usr`, one result per type at its
    /// definition site.
    ///
    /// IndexStoreDB records no direct class→protocol relation; conformance
    /// shows up only as a per-method `.overrideOf` from each witness to its
    /// protocol requirement. So: gather the protocol's requirements (its
    /// `.childOf` children), find each requirement's `.overrideOf` witnesses,
    /// then walk each witness's `.childOf` relation up to its enclosing type.
    func findConformances(usr: String) -> [OccurrenceResult] {
        let requirements = occurrences(relatedToUSR: usr, roles: [.childOf])
        let requirementUSRs = Set(requirements.map(\.symbol.usr))

        var seenTypeUSRs = Set<String>()
        var results: [OccurrenceResult] = []

        for reqUSR in requirementUSRs {
            let witnesses = occurrences(relatedToUSR: reqUSR, roles: [.overrideOf])
            for witness in witnesses {
                for relation in witness.relations where relation.roles.contains(.childOf) {
                    let typeUSR = relation.symbol.usr
                    guard seenTypeUSRs.insert(typeUSR).inserted else { continue }

                    let defs = occurrences(ofUSR: typeUSR, roles: [.definition])
                    guard let def = defs.first(where: { !$0.location.isSystem }) else {
                        continue
                    }
                    results.append(OccurrenceResult(
                        usr: typeUSR,
                        symbolName: def.symbol.name,
                        path: def.location.path,
                        line: def.location.line,
                        column: def.location.utf8Column,
                        roles: def.roles.humanReadable
                    ))
                }
            }
        }

        return results.sorted {
            if $0.path != $1.path {
                return $0.path < $1.path
            }
            return $0.line < $1.line
        }
    }

    // MARK: - blastRadius

    /// Given a source file path, return the minimal set of files that depend on it:
    ///   - direct dependents (files that import/include this file, or call its symbols)
    ///   - transitive callers (files of callers' callers, one hop)
    ///   - covering tests (test files in the affected set)
    ///
    /// This is the token-saving query: Claude reads only these files, not the whole repo.
    func blastRadius(filePath: String) -> BlastRadiusResult {
        let definedSymbols = symbols(inFilePath: filePath)

        // Direct dependents: reference sites of those symbols outside `filePath`.
        let directCallerFiles = files(referringTo: Set(definedSymbols.map(\.usr)), roles: [.reference, .call, .read, .write])
            .subtracting([filePath])

        // Exactly one hop of transitive callers: callers of the direct
        // dependents' symbols. Deliberately not closed transitively.
        let callerSymbols = Set(directCallerFiles.flatMap { symbols(inFilePath: $0) }.map(\.usr))
        let transitiveFiles = files(referringTo: callerSymbols, roles: [.reference, .call])
            .subtracting([filePath]).subtracting(directCallerFiles)

        let allAffected = Array(directCallerFiles.union(transitiveFiles)).sorted()
        let directDeps = directCallerFiles.sorted()

        return BlastRadiusResult(
            affectedFiles: allAffected,
            coveringTests: testFiles(among: allAffected),
            directDependents: directDeps
        )
    }

    /// The project's files with an occurrence of one of the symbols `usrs`.
    ///
    /// Asked for a symbol, the index opens the record of each file that has it,
    /// so many symbols open the same records again and again. Past a few per
    /// file it is quicker to go through each file's record once. That covers
    /// the units' main files; a symbol Objective-C knows can also stand in a
    /// header, and is asked for itself.
    private func files(referringTo usrs: Set<String>, roles: SymbolRole) -> Set<String> {
        var found: Set<String> = []
        func add(_ usr: String) {
            for place in occurrences(ofUSR: usr, roles: roles) where !place.location.isSystem { found.insert(place.location.path) }
        }
        let swift = usrs.filter { $0.hasPrefix("s:") }
        guard swift.count > mainFiles.count * 4 else {
            usrs.forEach(add)
            return found
        }
        usrs.subtracting(swift).forEach(add)
        for file in mainFiles where file.hasSuffix(".swift") {
            for store in stores {
                let use = store.db.symbolOccurrences(inFilePath: file).first {
                    !$0.location.isSystem && !$0.roles.isDisjoint(with: roles) && swift.contains($0.symbol.usr)
                }
                if let use {
                    found.insert(use.location.path)
                    break
                }
            }
        }
        return found
    }

    /// Those of `paths` that hold tests: XCTest's methods, which the index
    /// marks; Swift Testing's `@Test` and `@Suite`, read in the source, which it
    /// does not; and any file named `Test` or `Spec`.
    func testFiles(among paths: [String]) -> [String] {
        let marked = Set(stores.flatMap { $0.db.unitTests() }.map(\.location.path))
        return paths.filter { path in
            let name = (path as NSString).lastPathComponent
            return name.contains("Test") || name.contains("Spec") || marked.contains(path)
                || (path.hasSuffix(".swift") && FileManager.default.contents(atPath: path).map { source in
                    source.range(of: Data("Test".utf8)) != nil && SwiftText(Array(source)).declaresTests
                } == true)
        }
    }

    // MARK: - status

    /// Return freshness info about the index store.
    func status(storePath: String) -> StatusResult {
        var indexMtime: String?

        if let mtime = Self.newestDirectoryWrite(inTreeAt: storePath) {
            let formatter = ISO8601DateFormatter()
            indexMtime = formatter.string(from: mtime)
        }

        let stale = staleSourceFiles()
        return StatusResult(
            indexStorePath: storePath,
            indexMtime: indexMtime,
            staleFileCount: stale.count,
            staleFiles: stale,
            summary: indexMtime == nil
                ? "Index store not found at \(storePath)."
                : "Index store found at \(storePath) (last modified \(indexMtime!))."
        )
    }
}

/// The symbols a name asks for, by USR (`IndexQuerier.usrs(asked:)`).
struct AskedUSRs {
    let all: Set<String>
    /// Those named exactly as asked: their rows come first in an answer.
    let exact: Set<String>
    let sdkLeftOut: SDKFunctionsLeftOut?
}

// MARK: - Opening and refreshing

extension IndexQuerier {
    /// Open the store's unit reader, then the querier.
    static func open(storePath: String) async throws -> IndexQuerier {
        let reader = try await UnitReader.open(storePath: storePath, libraryPath: indexStoreLibraryPath())
        return try IndexQuerier(storePath: storePath, reader: reader)
    }

    /// Also read the store at `path` (a local package's own). Takes effect at
    /// the next `refresh()`.
    func addStore(path: String, reader: UnitReader) throws {
        guard !stores.contains(where: { Self.canonical($0.path) == Self.canonical(path) }) else { return }
        try stores.append(IndexStoreSource(path: path, reader: reader))
    }

    /// Bring the registered units in line with the stores and the sources:
    /// re-read a store's units when its unit directory changed, choose the
    /// units that answer across all stores, and register, drop, or re-import
    /// the difference in each.
    ///
    /// Every request begins here, so when neither a unit nor a source has
    /// changed since the last one, that is all it finds out.
    func refresh() throws {
        realPaths = [:]
        var isChanged = false
        for (index, store) in stores.enumerated() where try store.reload(required: index == 0) {
            isChanged = true
        }
        if isChanged {
            mainFiles = Set(stores.flatMap(\.table.units).map(\.mainFile)).subtracting([""])
        }
        var modified: [String: Date] = [:]
        for file in mainFiles { modified[file] = UnitTable.fileModified(file) }
        guard isChanged || modified != sourceDates else { return }
        sourceDates = modified
        let selections = UnitTable.selected(across: stores.map(\.table)) { modified[$0] }
        for (store, outputs) in zip(stores, selections) {
            store.register(outputs)
        }

        var newest: [String: Date] = [:]
        for store in stores {
            for unit in store.table.units where !unit.mainFile.isEmpty && store.registered[unit.outputFile] != nil {
                let key = Self.canonical(unit.mainFile)
                if newest[key].map({ unit.modified > $0 }) ?? true {
                    newest[key] = unit.modified
                }
            }
        }
        newestUnitWrite = newest
        xcodeIndexed = Set(stores.filter(\.isXcodeStore).flatMap { store in
            store.table.units.filter { !$0.mainFile.isEmpty }.map { Self.canonical($0.mainFile) }
        })
        platformGaps = Dictionary(
            UnitTable.otherPlatformGaps(across: stores.map(\.table)) { modified[$0] }
                .map { (Self.canonical($0.key), $0.value) },
            uniquingKeysWith: { lhs, rhs in (lhs.current.union(rhs.current), lhs.dropped.union(rhs.dropped)) }
        )
    }

    /// Whether only a package's own build or language server re-indexes
    /// `path`: no Xcode store holds a unit for it.
    func rebuiltByPackageOnly(_ path: String) -> Bool {
        !xcodeIndexed.contains(Self.canonical(path))
    }

    /// The files whose code for another platform, under a platform condition
    /// (`#if os(…)` and the like), the index has not read since they changed.
    /// With a project root, only the project's own sources: files Xcode
    /// generates into DerivedData are not the project's code.
    ///
    /// A file is named only when a dropped platform differs from every
    /// answering one in what its conditions test: a file branching on
    /// `os(macOS)` loses nothing when its older simulator unit is dropped
    /// beside a current device one, and one testing
    /// `targetEnvironment(simulator)` does.
    func otherPlatformFiles(under root: String?, mentioning name: String? = nil) -> [String] {
        guard !platformGaps.isEmpty else { return [] }
        let candidates = if let root {
            sources(under: root).filter { platformGaps[real($0)] != nil }
        } else {
            Array(platformGaps.keys)
        }
        return (name.map { Coverage.files(candidates, mentioning: $0) } ?? candidates).filter { path in
            guard let gap = platformGaps[real(path)] else { return false }
            return TargetPlatform.missing(dropped: gap.dropped, current: gap.current, conditions: platformConditions(path))
        }.sorted()
    }

    private func platformConditions(_ path: String) -> Set<PlatformCondition> {
        let modified = UnitTable.fileModified(path)
        if let known = conditions[path], known.modified == modified { return known.tested }
        let tested = Coverage.platformConditions(path)
        conditions[path] = (modified, tested)
        return tested
    }

    // MARK: - The project's files

    /// List the files of the project at `root` for the request that begins.
    func listFiles(under root: String) -> ProjectFiles {
        let files = ProjectFiles(under: root)
        project = files
        return files
    }

    /// The Swift sources under `root`, as listed for this request.
    func sources(under root: String) -> [String] {
        (project?.root == root ? project : nil)?.sources ?? listFiles(under: root).sources
    }

    private func real(_ path: String) -> String {
        if let known = realPaths[path] { return known }
        let real = Self.canonical(path)
        realPaths[path] = real
        return real
    }

    // MARK: - Staleness per file

    /// Where `path` stands against the index: stale when the file changed
    /// after its newest answering unit was written. Decided from the index's
    /// own dates, so it holds whoever changed the file, and clears as soon as
    /// Xcode re-indexes it.
    func fileState(_ path: String) -> FileState {
        guard let modified = UnitTable.fileModified(path) else { return .missing }
        guard let written = newestUnitWrite[real(path)] ?? newestIncludingUnitWrite(path) else { return .noUnit }
        return modified > written ? .stale : .current
    }

    /// The newest write of a unit that includes the header `path`, which has
    /// no unit of its own.
    private func newestIncludingUnitWrite(_ path: String) -> Date? {
        guard !path.hasSuffix(".swift") else { return nil }
        return stores.compactMap { $0.db.dateOfLatestUnitFor(filePath: path) }.max()
    }

    /// The stale files among `paths`, each once, sorted.
    func staleFiles(among paths: [String]) -> [String] {
        Set(paths).filter { fileState($0) == .stale }.sorted()
    }

    /// Every source file the index answers for that changed after its newest unit.
    func staleSourceFiles() -> [String] {
        newestUnitWrite.keys.filter { fileState($0) == .stale }.sorted()
    }

    /// The Swift sources under `root` that no answering unit covers.
    func uncoveredSources(under root: String) -> [String] {
        sources(under: root).filter { fileState($0) == .noUnit }
    }

    /// Index paths may be real (`/private/var/...`) where callers pass links.
    static func canonical(_ path: String) -> String {
        (path as NSString).resolvingSymlinksInPath
    }
}

// MARK: - One store

/// One index store the querier reads, with its own IndexStoreDB database
/// (opened with explicit output units) and the units registered in it.
final class IndexStoreSource {
    let path: String
    let db: IndexStoreDB
    private let reader: UnitReader
    private let unitsDirectory: String
    private(set) var table = UnitTable(units: [])
    private var unitsDirectoryWrite: Date?
    /// Output file → unit write time, for the units now registered.
    private(set) var registered: [String: Date] = [:]

    /// Xcode's store (`…/Index.noindex/DataStore`, written by the Xcode app
    /// and by xcodebuild), as against a package's own (`swift build`'s, or
    /// sourcekit-lsp's under `.build/index-build`).
    var isXcodeStore: Bool {
        (path as NSString).standardizingPath.hasSuffix("/Index.noindex/DataStore")
    }

    init(path: String, reader: UnitReader) throws {
        self.db = try IndexStoreDB(
            storePath: path,
            databasePath: Self.databaseDirectory(for: path),
            library: loadIndexStoreLibrary(),
            useExplicitOutputUnits: true,
            waitUntilDoneInitializing: true,
            listenToUnitEvents: false
        )
        self.path = path
        self.reader = reader
        self.unitsDirectory = (path as NSString).appendingPathComponent("v5/units")
    }

    /// Where IndexStoreDB keeps this store's lookup database. Under it,
    /// each process works in `v13/p<pid>-…`, and a closed database is moved to
    /// `v13/saved` for the next start to take over. Keyed by a hash of the
    /// store's full real path: stores whose paths end alike (one project's
    /// clones and worktrees, whose package stores all end in
    /// `.build/index-build/<triple>/debug/index/store`) must never share a
    /// saved database. The readable tail is only for people looking in $TMPDIR.
    /// Where the database folders go: `XCINDEX_DB_DIR` when set (the test
    /// runner points it at a folder it removes after the run), else the per-user
    /// temporary folder. On macOS `NSTemporaryDirectory()` does not follow a
    /// changed `TMPDIR`.
    static var databaseRoot: String {
        ProcessInfo.processInfo.environment["XCINDEX_DB_DIR"].flatMap { $0.isEmpty ? nil : $0 }
            ?? NSTemporaryDirectory()
    }

    static func databaseDirectory(for storePath: String) -> String {
        let real = (storePath as NSString).resolvingSymlinksInPath
        let hash = SHA256.hash(data: Data(real.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        let tail = String(real.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: " ", with: "_").suffix(40))
        return (databaseRoot as NSString).appendingPathComponent("xcindex-db-\(hash)\(tail)")
    }

    /// Re-read the units when the unit directory changed. The first read must
    /// succeed when `required`; later reads can meet a unit Xcode is still
    /// writing, so a failure keeps the previous units and retries next time.
    /// Says whether the units were read again.
    func reload(required: Bool) throws -> Bool {
        let directoryWrite = UnitTable.fileModified(unitsDirectory)
        guard table.units.isEmpty || directoryWrite != unitsDirectoryWrite else { return false }
        do {
            table = try reader.read()
            unitsDirectoryWrite = directoryWrite
            return true
        } catch where !(required && table.units.isEmpty) {
            FileHandle.standardError.write(Data(
                "xcindex: re-reading the units of \(path) failed (\(error)); answering from the previous units\n".utf8
            ))
            return false
        }
    }

    /// Register `outputs` as the units that answer: add the new ones, drop the
    /// ones no longer chosen, re-import the ones rewritten since.
    func register(_ outputs: [String]) {
        let written = Dictionary(table.units.map { ($0.outputFile, $0.modified) }, uniquingKeysWith: { max($0, $1) })
        var selected: [String: Date] = [:]
        for output in outputs {
            selected[output] = written[output]
        }
        let dropped = registered.keys.filter { selected[$0] == nil }
        let added = selected.keys.filter { registered[$0] == nil }
        let rewritten = selected.keys.filter { output in
            guard let before = registered[output] else { return false }
            return selected[output] != before
        }
        if !dropped.isEmpty {
            db.removeUnitOutFilePaths(dropped, waitForProcessing: true)
        }
        if !added.isEmpty {
            db.addUnitOutFilePaths(added, waitForProcessing: true)
        }
        if !rewritten.isEmpty {
            db.processUnitsForOutputPathsAndWait(rewritten)
        }
        registered = selected
    }
}

// MARK: - Index freshness

extension IndexQuerier {
    /// Newest modification time in a directory tree, considering directories only.
    ///
    /// The DataStore root's own mtime does NOT track index writes. The indexer
    /// writes unit and record files into `v5/units` and `v5/records`, which bumps
    /// *those* directories; the root is touched only when the store is created.
    /// Reading the root alone therefore under-reports freshness indefinitely —
    /// measured on a live store, the root read three days behind `v5` on an index
    /// that had been rebuilt minutes earlier. The error is unbounded: it grows for
    /// the whole life of the store.
    ///
    /// The residual exposure runs the other way. Any non-indexer directory touch
    /// inside the store — a stray `.DS_Store`, backup tooling — makes the index
    /// look fresher than it is. Low probability, and this is a hint surface, but
    /// it is the direction that vouches for bad data rather than over-warning.
    ///
    /// Directories are sufficient and are what keeps this cheap: creating or
    /// removing a file bumps its containing directory, so the newest directory
    /// mtime tracks the newest write without stat-ing every unit file (measured
    /// on that same store: 1,194 directories against 3,872 files, and zero files
    /// newer than the newest directory).
    ///
    /// A unit file rewritten in place, without a create or a rename, would not
    /// bump its parent. That direction fails safe — the store reads *older* than
    /// it is, so callers warn "stale" on a fresh index rather than vouching for a
    /// stale one.
    static func newestDirectoryWrite(inTreeAt root: String) -> Date? {
        let fm = FileManager.default
        let rootURL = URL(fileURLWithPath: root)
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .contentModificationDateKey]

        // A missing root is the "index store not found" case, not a zero date.
        guard let rootDate = (try? rootURL.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate
        else { return nil }

        var newest = rootDate
        var pending = [rootURL]

        while let directory = pending.popLast() {
            guard let entries = try? fm.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: Array(keys),
                options: []
            ) else { continue }

            for entry in entries {
                guard let values = try? entry.resourceValues(forKeys: keys),
                      values.isDirectory == true
                else { continue }

                if let modified = values.contentModificationDate, modified > newest {
                    newest = modified
                }
                pending.append(entry)
            }
        }

        return newest
    }
}

// MARK: - IndexStoreLibrary loading

/// Loads `libIndexStore.dylib` from the active Xcode installation.
func loadIndexStoreLibrary() throws -> IndexStoreLibrary {
    try IndexStoreLibrary(dylibPath: indexStoreLibraryPath())
}

/// Path of `libIndexStore.dylib` in the active Xcode installation. Shared by
/// IndexStoreDB and the raw `IndexStore` reader (`UnitTable`).
func indexStoreLibraryPath() throws -> String {
    let candidates: [String?] = [
        xcrunDerivedToolchainPath(),
        xcrunContentsPath().map { $0 + "/Developer/Toolchains/XcodeDefault.xctoolchain/usr/lib/libIndexStore.dylib" },
        xcrunContentsPath().map { $0 + "/SharedFrameworks/IndexStore.framework/Versions/A/IndexStore" },
        "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/lib/libIndexStore.dylib",
        "/Applications/Xcode.app/Contents/SharedFrameworks/IndexStore.framework/Versions/A/IndexStore",
        "/Applications/Xcode-beta.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/lib/libIndexStore.dylib"
    ]

    for path in candidates.compactMap({ $0 }) where FileManager.default.fileExists(atPath: path) {
        return path
    }
    throw IndexQuerierError.noIndexStoreLibrary
}

/// Locate `libIndexStore.dylib` via the active toolchain: guard on an SDK
/// being present (`xcrun --show-sdk-path`), then find `clang` with `xcrun`
/// and derive the sibling `usr/lib/` path.
private func xcrunDerivedToolchainPath() -> String? {
    return runCommand("/usr/bin/xcrun", args: ["-f", "--show-sdk-path"])
        .flatMap { _ in
            runCommand("/usr/bin/xcrun", args: ["--find", "clang"])
                .map { clang -> String in
                    // clang is at .../usr/bin/clang; libIndexStore is at .../usr/lib/libIndexStore.dylib
                    let url = URL(fileURLWithPath: clang.trimmingCharacters(in: .whitespacesAndNewlines))
                    return url
                        .deletingLastPathComponent() // bin
                        .deletingLastPathComponent() // usr
                        .appendingPathComponent("lib/libIndexStore.dylib")
                        .path
                }
        }
}

/// Walk up from the SDK path to find `Xcode.app/Contents/`.
private func xcrunContentsPath() -> String? {
    guard let sdkPath = runCommand("/usr/bin/xcrun", args: ["--show-sdk-path"]) else {
        return nil
    }
    var url = URL(fileURLWithPath: sdkPath.trimmingCharacters(in: .whitespacesAndNewlines))
    while url.pathComponents.count > 1 {
        url = url.deletingLastPathComponent()
        if url.lastPathComponent == "Contents" {
            return url.path
        }
    }
    return nil
}

// MARK: - SymbolRole → [String]

extension SymbolRole {
    var humanReadable: [String] {
        var names: [String] = []
        if contains(.definition) {
            names.append("definition")
        }
        if contains(.declaration) {
            names.append("declaration")
        }
        if contains(.reference) {
            names.append("reference")
        }
        if contains(.call) {
            names.append("call")
        }
        if contains(.read) {
            names.append("read")
        }
        if contains(.write) {
            names.append("write")
        }
        if contains(.dynamic) {
            names.append("dynamic")
        }
        if contains(.addressOf) {
            names.append("addressOf")
        }
        if contains(.implicit) {
            names.append("implicit")
        }
        if contains(.overrideOf) {
            names.append("overrideOf")
        }
        if contains(.accessorOf) {
            names.append("accessorOf")
        }
        if contains(.childOf) {
            names.append("childOf")
        }
        if contains(.baseOf) {
            names.append("baseOf")
        }
        if contains(.extendedBy) {
            names.append("extendedBy")
        }
        if contains(.receivedBy) {
            names.append("receivedBy")
        }
        if contains(.calledBy) {
            names.append("calledBy")
        }
        if contains(.containedBy) {
            names.append("containedBy")
        }
        if contains(.specializationOf) {
            names.append("specializationOf")
        }
        return names.isEmpty ? ["unknown"] : names
    }
}

// MARK: - Errors

enum IndexQuerierError: LocalizedError {
    case noIndexStoreLibrary

    var errorDescription: String? {
        switch self {
        case .noIndexStoreLibrary:
            return "Could not locate IndexStore.framework. " +
                "Ensure Xcode is installed at /Applications/Xcode.app."
        }
    }
}

// MARK: - Overrides

extension IndexQuerier {
    // MARK: - findOverrides

    /// Every symbol that overrides the method or property `usr`, or implements
    /// the requirement `usr`, at every level: the index relates an override to
    /// what it overrides directly, so an override of an override is reached
    /// through the first. One row per place such a symbol is written.
    ///
    /// A type that conforms with an implementation it inherits has an implicit
    /// row at the type's own name. Nothing is written there: the answer has the
    /// inherited implementation where it is written, whichever type that is in.
    func findOverrides(usr: String) -> [OccurrenceResult] {
        var visited: Set<String> = [usr]
        var pending = [usr]
        var seen = Set<String>()
        var results: [OccurrenceResult] = []

        while let current = pending.popLast() {
            for occ in occurrences(relatedToUSR: current, roles: [.overrideOf]) {
                if visited.insert(occ.symbol.usr).inserted {
                    pending.append(occ.symbol.usr)
                }
                let written = occ.roles.contains(.implicit)
                    ? findDefinition(usr: occ.symbol.usr)
                    : occ.location.isSystem ? nil : OccurrenceResult(
                        usr: occ.symbol.usr,
                        symbolName: occ.symbol.name,
                        path: occ.location.path,
                        line: occ.location.line,
                        column: occ.location.utf8Column,
                        roles: occ.roles.humanReadable
                    )
                guard let written, seen.insert("\(written.path):\(written.line)").inserted else { continue }
                results.append(written)
            }
        }

        return results.sorted {
            if $0.path != $1.path {
                return $0.path < $1.path
            }
            return $0.line < $1.line
        }
    }

    // MARK: - memberwiseCalls

    /// The calls of the initializers the compiler gives the struct that
    /// stores the property `usr`, where the property's name is a label. The
    /// index has such an initializer as an implicit constructor of the struct.
    func memberwiseCalls(ofProperty usr: String) -> [SymbolOccurrence] {
        guard let property = occurrences(ofUSR: usr, roles: [.definition]).first,
              property.symbol.kind == .instanceProperty else { return [] }
        let structs = property.relations.filter { $0.roles.contains(.childOf) && $0.symbol.kind == .struct }
        var initializers = Set<String>()
        for parent in structs {
            for member in occurrences(relatedToUSR: parent.symbol.usr, roles: [.childOf])
                where member.symbol.kind == .constructor && member.roles.contains(.implicit) {
                let labels = member.symbol.name.split(separator: "(").last?.split(separator: ":") ?? []
                if labels.contains(Substring(property.symbol.name)) {
                    initializers.insert(member.symbol.usr)
                }
            }
        }
        return initializers.sorted().flatMap { occurrences(ofUSR: $0, roles: [.reference, .call]) }
            .filter { !$0.location.isSystem && !$0.roles.contains(.implicit) }
    }

    // MARK: - macroCompanions

    /// The variables a macro makes of the variable `usr` under its name with a
    /// mark before it: `$count` and `_count` for SwiftUI's `@State var count`,
    /// `$asker` for a `@TaskLocal`. One the source declares is no companion.
    ///
    /// Found by name and place, since the index does not relate them: the
    /// compiler's row for one is at the attribute, between the variable and
    /// whatever of the same name is declared before it.
    func macroCompanions(ofProperty usr: String) -> [String] {
        let variables: Set<IndexSymbolKind> = [.instanceProperty, .staticProperty, .classProperty, .variable]
        guard let variable = definition(of: usr), variables.contains(variable.symbol.kind) else { return [] }
        let (name, place) = (variable.symbol.name, variable.location)
        func position(_ location: SymbolLocation) -> (Int, Int) { (location.line, location.utf8Column) }
        func named(_ name: String) -> [SymbolOccurrence] {
            stores.flatMap { $0.db.canonicalOccurrences(ofName: name) }.filter { $0.location.path == place.path }
        }
        let made = ["$", "_"].map { Set(named($0 + name).map(\.symbol.usr)) }
        guard made.contains(where: { !$0.isEmpty }) else { return [] }
        let before = named(name).filter { $0.symbol.usr != usr && position($0.location) < position(place) }
            .map { position($0.location) }.max { $0 < $1 } ?? (0, 0)
        return made.flatMap { candidates in
            candidates.filter { candidate in
                let rows = occurrences(ofUSR: candidate, roles: .all)
                return rows.allSatisfy { !$0.roles.contains(.definition) || $0.roles.contains(.implicit) }
                    && rows.contains { row in
                        row.roles.contains(.implicit) && row.location.path == place.path
                            && position(row.location) > before && position(row.location) <= position(place)
                    }
            }.sorted()
        }
    }

    // MARK: - findOverridden

    /// Every symbol the method or property `usr` overrides or implements, at
    /// every level, including what it implements for a type that inherits it.
    /// `definitionPath` is nil for one the project's index does not declare:
    /// the SDK's, or a binary dependency's.
    func findOverridden(usr: String) -> [SymbolResult] {
        var visited: Set<String> = [usr]
        var pending = [usr]
        var results: [SymbolResult] = []

        while let current = pending.popLast() {
            let related = occurrences(ofUSR: current, roles: [.overrideOf]).flatMap(\.relations)
            for relation in related where relation.roles.contains(.overrideOf) {
                let symbol = relation.symbol
                guard visited.insert(symbol.usr).inserted else { continue }
                pending.append(symbol.usr)
                let definition = findDefinition(usr: symbol.usr)
                results.append(SymbolResult(
                    usr: symbol.usr,
                    name: symbol.name,
                    kind: symbol.kind.kindDescription,
                    language: symbol.language.languageDescription,
                    definitionPath: definition?.path,
                    definitionLine: definition?.line
                ))
            }
        }

        return results.sorted { $0.usr < $1.usr }
    }
}
