import IndexStoreDB

/// Where a name stands in the source, for a row of the index: not always at
/// the row's own column.
extension IndexQuerier {
    /// The column of the occurrence's name. It is past a module selector,
    /// where the index gives the module (`Kit::Remote`), and nil where the
    /// source has another symbol's name: the compiler writes a second row for
    /// `Signal` at the `nested` of `case Signal.nested`. The index's own column
    /// when the file has changed since, or the place cannot be judged.
    func writtenColumn(of occurrence: SymbolOccurrence, sources: SourceLines) -> Int? {
        let (path, line, column) = (occurrence.location.path, occurrence.location.line, occurrence.location.utf8Column)
        let name = RenamePlanner.baseName(of: occurrence.symbol.name)
        guard sources.holds(name: name, path: path, line: line, column: column) == false,
              fileState(path) != .stale else { return column }
        let written = sources.column(of: name, path: path, line: line, column: column)
        guard written == column else { return written }
        // The compiler's own rows stand where nothing is written.
        guard !occurrence.roles.contains(.implicit) else { return column }
        let isOfAnother = occurrences(inFile: path).contains {
            $0.location.line == line && $0.location.utf8Column == column && !$0.roles.contains(.implicit)
                && sources.holds(name: RenamePlanner.baseName(of: $0.symbol.name), path: path, line: line, column: column) == true
        }
        return isOfAnother ? nil : column
    }
}
