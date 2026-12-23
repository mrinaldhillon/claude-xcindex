import Foundation
import IndexStoreDB

/// Uses of a symbol that its plan misses because the index does: the compiler
/// leaves some out (a typed error in a function type), and holds none under an
/// `#if` that was not compiled or in a file of no target. Found by reading the
/// project's Swift sources for the name, without the places where the index has
/// a symbol of that name.
///
/// In code the index has read it holds every use of a function, a variable or a
/// member, and any other such word is a label or a local name. In a file of no
/// target, and in an `#if` branch the index has no symbol in, each word that can
/// be a use counts, told from labels, parameters and local names by the syntax.
enum UnindexedUses {
    private static let types: Set<IndexSymbolKind> = [.class, .struct, .enum, .protocol, .typealias]
    private static let values: Set<IndexSymbolKind> = [
        .instanceProperty, .staticProperty, .classProperty, .instanceMethod, .staticMethod, .classMethod, .enumConstant,
        .function, .variable
    ]

    struct Place: Equatable {
        let path: String
        let line: Int
        let column: Int
        let endColumn: Int
    }

    /// Such uses of the symbol `usr`, named `fullName`, under `root`.
    static func places(
        of usr: String, named fullName: String, querier: IndexQuerier, root: String, sources: SourceLines = SourceLines()
    ) -> [Place] {
        guard let symbol = querier.definition(of: usr) else { return [] }
        let isType = types.contains(symbol.symbol.kind)
        guard isType || values.contains(symbol.symbol.kind) else { return [] }
        let owner = querier.parent(of: symbol)?.name
        let name = RenamePlanner.baseName(of: fullName)
        // Reading all the index has of a file is the slow part: most files are
        // told apart before it.
        var own: [String: Set<String>] = [:]
        for (path, rows) in Dictionary(grouping: querier.occurrences(ofUSR: usr, roles: .all), by: \.location.path) {
            own[IndexQuerier.canonical(path), default: []]
                .formUnion(rows.map { "\($0.location.line):\($0.location.utf8Column)" })
        }
        return Coverage.files(querier.sources(under: root), mentioning: name).flatMap { path -> [Place] in
            let isUnread = querier.fileState(path) == .noUnit
            guard isType || isUnread || sources.hasConditions(path: path) else { return [] }
            let mentions = sources.mentions(name, path: path)
            let ownHere = own[IndexQuerier.canonical(path)] ?? []
            guard mentions.contains(where: { !ownHere.contains($0) }) else { return [] }
            let rows = querier.occurrences(inFile: path)
            let known = querier.places(of: name, among: rows, sources: sources)
            guard mentions.contains(where: { !known.contains($0) }) else { return [] }
            let readLines = isType || isUnread ? [] : Set(rows.map(\.location.line))
            return sources.words(name, path: path).filter { word in
                guard !known.contains("\(word.line):\(word.column)") else { return false }
                if isType { return !word.isLocalType }
                let isInUnreadBranch = word.branch.map { branch in !readLines.contains { branch.contains($0) } } ?? false
                return (isUnread || isInUnreadBranch) && canBeUse(word, owner: owner)
            }.map { word in
                let length = sources.writtenLength(of: name, path: path, line: word.line, column: word.column)
                return Place(path: path, line: word.line, column: word.column, endColumn: word.column + length)
            }
        }
    }

    private static func canBeUse(_ word: SourceLines.Word, owner: String?) -> Bool {
        switch word.role {
        case .member, .initializerLabel: true
        case .bare: !word.isLocalValue
        // The same declaration, for another platform.
        case .declaration(let type): type == owner
        case .other: false
        }
    }

    /// `plan` with such uses, each yellow with the reason `not_in_index`.
    static func adding(
        to plan: RenamePlan, querier: IndexQuerier, root: String?, sources: SourceLines = SourceLines()
    ) -> RenamePlan {
        guard let root else { return plan }
        let found = places(of: plan.usr, named: plan.oldName, querier: querier, root: root, sources: sources).map { place in
            RenameRange(
                path: place.path, line: place.line, column: place.column, endColumn: place.endColumn,
                tier: .yellowDisagreement, reasons: [.notInIndex], module: nil, source: .text
            )
        }
        return plan.replacingRanges(RenamePlanner.merged(plan.ranges, found), warnings: plan.warnings)
    }
}

extension IndexQuerier {
    /// Every occurrence in the file, which the index may have under its real path.
    func occurrences(inFile path: String) -> [SymbolOccurrence] {
        let real = (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.canonicalPathKey]))?.canonicalPath
        return Set([path, Self.canonical(path)] + (real.map { [$0] } ?? []))
            .flatMap { path in stores.flatMap { $0.db.symbolOccurrences(inFilePath: path) } }
    }

    /// `line:column` of the name at each of a file's `rows` that is of a symbol
    /// named `name`, labels aside.
    func places(of name: String, among rows: [SymbolOccurrence], sources: SourceLines) -> Set<String> {
        Set(rows.filter { RenamePlanner.baseName(of: $0.symbol.name) == name }.map { row in
            let (path, line, column) = (row.location.path, row.location.line, row.location.utf8Column)
            return "\(line):\(sources.column(of: name, path: path, line: line, column: column))"
        })
    }
}
