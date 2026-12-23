import Foundation

// MARK: - Wire types for stdio JSON-RPC

struct Request: Codable {
    /// Operations: findRefs, findSymbol, findDefinition, findOverrides,
    ///              findConformances, blastRadius, status, planRename
    let op: String

    /// Path to .xcodeproj or .xcworkspace — used for DerivedData discovery
    let projectPath: String?

    /// Direct path to the IndexStore DataStore directory (overrides projectPath discovery)
    let indexStorePath: String?

    /// Symbol name to search for (human-readable, e.g. "MyViewController")
    let symbolName: String?

    /// Unified Symbol Resolution identifier — for direct USR lookups
    let usr: String?

    /// Source file path — for blastRadius
    let filePath: String?

    /// Proposed new identifier — for planRename
    let newName: String?

    init(
        op: String,
        projectPath: String? = nil,
        indexStorePath: String? = nil,
        symbolName: String? = nil,
        usr: String? = nil,
        filePath: String? = nil,
        newName: String? = nil
    ) {
        self.op = op
        self.projectPath = projectPath
        self.indexStorePath = indexStorePath
        self.symbolName = symbolName
        self.usr = usr
        self.filePath = filePath
        self.newName = newName
    }
}

/// The SDK's functions and enum cases a bare name matches by their labels
/// (`append` matching Array's `append(_:)`), which an answer leaves out: they
/// are not the project's code, and a common name has thousands of uses.
struct SDKFunctionsLeftOut: Codable, Equatable {
    /// How many there are (distinct USRs).
    let count: Int
    /// The smallest of their names, for asking about one by its labels.
    let example: String
}

struct SymbolResult: Codable {
    let usr: String
    let name: String
    let kind: String
    let language: String
    let definitionPath: String?
    let definitionLine: Int?
}

struct OccurrenceResult: Codable {
    let usr: String
    let symbolName: String
    let path: String
    let line: Int
    let column: Int
    let roles: [String]
}

struct StatusResult: Codable {
    let indexStorePath: String
    let indexMtime: String?
    let staleFileCount: Int
    let staleFiles: [String]
    let summary: String
    /// The project root the coverage scan used; nil when none was known.
    var projectRoot: String?
    /// Swift files under the project root with no index unit, relative to it.
    var uncoveredFiles: [String] = []
    /// Local packages' own stores read beside `indexStorePath`.
    var additionalStores: [String] = []
    /// The stale files that only a package's own build re-indexes.
    var staleRebuiltByPackage: [String] = []
    /// Files whose code for another platform the index has not read since
    /// they changed (relative to the project root when one is known).
    var otherPlatformFiles: [String] = []
}

struct BlastRadiusResult: Codable {
    /// Files that directly or transitively depend on the queried file.
    let affectedFiles: [String]
    /// Test files in the affected set (subset of affectedFiles).
    let coveringTests: [String]
    /// Files that include the queried file (direct dependents).
    let directDependents: [String]
}

struct Response: Codable {
    var error: String?
    var symbols: [SymbolResult]?
    var occurrences: [OccurrenceResult]?
    /// For find_overrides: what the asked symbol itself overrides or implements.
    var overridden: [SymbolResult]?
    var status: StatusResult?
    var blastRadius: BlastRadiusResult?
    var renamePlan: RenamePlan?
    /// The SDK's functions a bare name matched by their labels and left out.
    var sdkFunctionsLeftOut: SDKFunctionsLeftOut?
    /// Files named in this answer that changed after the index last read them.
    var staleFiles: [String]?
    /// The `staleFiles` that only a package's own build re-indexes; the rest
    /// Xcode re-indexes.
    var staleRebuiltByPackage: [String]?
    /// Files whose code for another platform the index has not read since
    /// they changed, that mention the name asked about.
    var otherPlatformFiles: [String]?
    /// For find_references of one symbol: `file:line:column` of the places in
    /// files the index has read where the source has the name and the index no
    /// symbol of it (`UnindexedUses`).
    var unindexedUses: [String]?
    /// Swift files the index has no unit for that mention the name asked
    /// about (relative to the project root); for blast_radius, all of them.
    var uncoveredFiles: [String]?
    /// The name searched for in `uncoveredFiles` and `otherPlatformFiles`;
    /// nil for blast_radius.
    var uncoveredName: String?
    /// For blast_radius: where the asked file stands against the index
    /// (`current`, `stale`, `noUnit`, `missing`).
    var askedFileState: String?
    /// For blast_radius: the asked file is not in the project the index
    /// belongs to; the checkout or folder it is in instead.
    var askedFileElsewhere: String?

    init(error: String) {
        self.error = error
    }

    init(occurrences: [OccurrenceResult]) {
        self.occurrences = occurrences
    }

    init(symbols: [SymbolResult]) {
        self.symbols = symbols
    }

    init(status: StatusResult) {
        self.status = status
    }

    init(blastRadius: BlastRadiusResult) {
        self.blastRadius = blastRadius
    }

    init(renamePlan: RenamePlan) {
        self.renamePlan = renamePlan
    }
}
