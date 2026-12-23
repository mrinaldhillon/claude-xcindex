import Foundation
import IndexStoreDB

/// Uses of a symbol that its plan misses because the index does: the compiler
/// leaves some out (a typed error in a function type), and holds none under an
/// `#if` that was not compiled or in a file of no target. Found by reading the
/// project's Swift sources for the name, without the places where the index has
/// a symbol of that name.
///
/// By text alone a member cannot be told from a local variable, a parameter or
/// a label of that name, so for a member only a use after a dot counts, and
/// only where the index has not read the code: elsewhere it holds every use of
/// a member, and such a word is a tuple's label.
enum UnindexedUses {
    private static let types: Set<IndexSymbolKind> = [.class, .struct, .enum, .protocol, .typealias]
    private static let members: Set<IndexSymbolKind> = [
        .instanceProperty, .staticProperty, .classProperty, .instanceMethod, .staticMethod, .classMethod, .enumConstant
    ]

    struct Place: Equatable {
        let path: String
        let line: Int
        let column: Int
        let endColumn: Int
    }

    /// Such uses of the symbol `usr`, named `fullName`, under `root`.
    static func places(of usr: String, named fullName: String, querier: IndexQuerier, root: String) -> [Place] {
        guard let kind = querier.definition(of: usr)?.symbol.kind else { return [] }
        let isType = types.contains(kind)
        guard isType || members.contains(kind) else { return [] }
        let name = RenamePlanner.baseName(of: fullName)
        let sources = SourceLines()
        return Coverage.files(Coverage.swiftSources(under: root), mentioning: name).flatMap { path -> [Place] in
            let words = sources.words(name, path: path).filter { _, word in
                isType ? !word.isLocalName : (word.isMember && (word.isConditional || querier.fileState(path) == .noUnit))
            }.map(\.place)
            guard !words.isEmpty else { return [] }
            let known = querier.places(of: name, in: path)
            return words.filter { !known.contains("\($0.line):\($0.column)") }.map { word in
                let length = sources.writtenLength(of: name, path: path, line: word.line, column: word.column)
                return Place(path: path, line: word.line, column: word.column, endColumn: word.column + length)
            }
        }
    }

    /// `plan` with such uses, each yellow with the reason `not_in_index`.
    static func adding(to plan: RenamePlan, querier: IndexQuerier, root: String?) -> RenamePlan {
        guard let root else { return plan }
        let found = places(of: plan.usr, named: plan.oldName, querier: querier, root: root).map { place in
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

    /// `line:column` of every occurrence in the file of a symbol named `name`,
    /// labels aside.
    func places(of name: String, in path: String) -> Set<String> {
        Set(occurrences(inFile: path).filter { RenamePlanner.baseName(of: $0.symbol.name) == name }
            .map { "\($0.location.line):\($0.location.utf8Column)" })
    }
}
