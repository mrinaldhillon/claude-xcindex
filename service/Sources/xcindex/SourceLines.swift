import Foundation

/// Source lines read once per plan, to check that the old name stands at a
/// range. Compared as UTF-8 bytes, which is what an index column counts.
final class SourceLines {
    private var files: [String: [ArraySlice<UInt8>]?] = [:]
    private var trees: [String: SwiftText] = [:]
    private var indexed: [String: [String: Set<String>]] = [:]

    /// Names the check does not judge: they appear in source under another
    /// spelling (a type name for `init`, brackets for `subscript`, a call
    /// for `callAsFunction`) or not at all.
    static let uncheckable: Set<String> = ["init", "deinit", "subscript", "callAsFunction"]

    static func isIdentifier(_ name: String) -> Bool {
        !name.isEmpty && name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    /// The line's bytes, or nil when there is no such line to read.
    private func text(path: String, line: Int) -> ArraySlice<UInt8>? {
        if files[path] == nil {
            files[path] = FileManager.default.contents(atPath: path).map { Self.lines(of: Array($0)) }
        }
        guard let lines = files[path] ?? nil, line >= 1, line <= lines.count else { return nil }
        return lines[line - 1]
    }

    private static func lines(of text: [UInt8]) -> [ArraySlice<UInt8>] {
        var lines: [ArraySlice<UInt8>] = []
        var start = 0
        text.withUnsafeBytes { bytes in
            while let base = bytes.baseAddress, start < bytes.count,
                  let end = memchr(base + start, 0x0A, bytes.count - start) {
                let offset = UnsafeRawPointer(end) - base
                lines.append(text[start ..< offset])
                start = offset + 1
            }
        }
        lines.append(text[start...])
        return lines
    }

    /// The places of the label `name` in the call at a line and column, or nil
    /// when the call cannot be read.
    func labels(_ name: String, path: String, line: Int, column: Int) -> [(line: Int, column: Int)]? {
        guard text(path: path, line: line) != nil, let lines = files[path] ?? nil else { return nil }
        let start = lines[line - 1].startIndex + column - 1
        return parsed(path)?.offsets(of: name, callAt: start)?.map { place(of: $0, in: lines) }
    }

    struct Word {
        let line: Int
        let column: Int
        let role: SwiftText.Role
        /// The lines of the innermost `#if` branch it is in.
        let branch: ClosedRange<Int>?
        let isLocalValue: Bool
        let isLocalType: Bool
    }

    /// The places of the word `name` in the file's code (`SwiftText.words`).
    func words(_ name: String, path: String) -> [Word] {
        guard text(path: path, line: 1) != nil, let lines = files[path] ?? nil else { return [] }
        return (parsed(path)?.words(name) ?? []).map { word in
            let (line, column) = place(of: word.offset, in: lines)
            return Word(
                line: line, column: column, role: word.role,
                branch: word.branch.map { place(of: $0.lowerBound, in: lines).line ... place(of: $0.upperBound, in: lines).line },
                isLocalValue: word.isLocalValue, isLocalType: word.isLocalType
            )
        }
    }

    /// `line:column` of `name` as a whole word anywhere in the file, comments
    /// and strings included: a look without parsing.
    func mentions(_ name: String, path: String) -> [String] {
        guard text(path: path, line: 1) != nil, let lines = files[path] ?? nil else { return [] }
        let needle = Array(name.utf8)
        return lines.enumerated().flatMap { number, line in
            line.withUnsafeBytes { Coverage.words(needle, in: $0) }.map { "\(number + 1):\($0 + 1)" }
        }
    }

    /// Whether a line of the file begins an `#if`.
    func hasConditions(path: String) -> Bool {
        guard text(path: path, line: 1) != nil, let lines = files[path] ?? nil else { return false }
        let mark = Array("#if".utf8)
        return lines.contains { $0.drop { $0 == 0x20 || $0 == 0x09 }.starts(with: mark) }
    }

    func isAttributed(_ attribute: String, path: String, line: Int, column: Int) -> Bool {
        offset(path: path, line: line, column: column).flatMap { parsed(path)?.hasAttribute(attribute, variableAt: $0) } ?? false
    }

    /// `line:column` of what the protocol at the place requires of `Self`.
    func selfRequirements(path: String, line: Int, column: Int) -> Set<String> {
        guard let start = offset(path: path, line: line, column: column), let lines = files[path] ?? nil else { return [] }
        return Set((parsed(path)?.selfRequirements(ofProtocolAt: start) ?? []).map { place(of: $0, in: lines) }.map { "\($0.line):\($0.column)" })
    }

    private func offset(path: String, line: Int, column: Int) -> Int? {
        text(path: path, line: line).map { $0.startIndex + column - 1 }
    }

    /// The names the index has at each `line:column` of the file, read once.
    func names(path: String, _ read: (String) -> [String: Set<String>]) -> [String: Set<String>] {
        if let known = indexed[path] { return known }
        let names = read(path)
        indexed[path] = names
        return names
    }

    private func parsed(_ path: String) -> SwiftText? {
        if let known = trees[path] { return known }
        let tree = (try? Data(contentsOf: URL(fileURLWithPath: path))).map { SwiftText(Array($0)) }
        trees[path] = tree
        return tree
    }

    /// Where `name` stands when a module selector is at the place, as in
    /// `Kit::Remote`: the index gives the selector's column. Else the column.
    func column(of name: String, path: String, line: Int, column: Int) -> Int {
        guard let text = text(path: path, line: line), column >= 1 else { return column }
        let module = text.dropFirst(column - 1).prefix(while: Self.continuesIdentifier)
        let separator = Array("::".utf8)
        guard !module.isEmpty, text[module.endIndex...].starts(with: separator) else { return column }
        let after = column + module.count + separator.count
        return holds(name: name, path: path, line: line, column: after) == true ? after : column
    }

    /// Lines are slices of the whole file, so an offset counts across them.
    private func place(of offset: Int, in lines: [ArraySlice<UInt8>]) -> (line: Int, column: Int) {
        let index = lines.lastIndex { $0.startIndex <= offset } ?? 0
        return (index + 1, offset - lines[index].startIndex + 1)
    }

    /// Whether the enum case at the place has a raw value of its own.
    func hasRawValue(path: String, line: Int, column: Int) -> Bool {
        offset(path: path, line: line, column: column).flatMap { parsed(path)?.hasRawValue(caseAt: $0) } ?? false
    }

    private func hasBacktick(path: String, line: Int, column: Int) -> Bool {
        text(path: path, line: line)?.dropFirst(column - 1).first == UInt8(ascii: "`")
    }

    /// How many bytes `name` takes at a place that holds it: two more in backticks.
    func writtenLength(of name: String, path: String, line: Int, column: Int) -> Int {
        name.utf8.count + (hasBacktick(path: path, line: line, column: column) ? 2 : 0)
    }

    /// The 1-based UTF-8 column of a 0-based UTF-16 offset in a line. The same
    /// number plus one when the line cannot be read, which holds for ASCII.
    func utf8Column(path: String, line: Int, utf16Offset: Int) -> Int {
        guard let text = string(path: path, line: line) else { return utf16Offset + 1 }
        let index = text.utf16.index(text.startIndex, offsetBy: utf16Offset, limitedBy: text.endIndex) ?? text.endIndex
        return text.utf8.distance(from: text.startIndex, to: index) + 1
    }

    /// The 0-based UTF-16 offset of a 1-based UTF-8 column in a line.
    func utf16Offset(path: String, line: Int, utf8Column: Int) -> Int {
        guard let text = string(path: path, line: line) else { return utf8Column - 1 }
        let index = text.utf8.index(text.startIndex, offsetBy: utf8Column - 1, limitedBy: text.endIndex) ?? text.endIndex
        return text.utf16.distance(from: text.startIndex, to: index)
    }

    private func string(path: String, line: Int) -> String? {
        text(path: path, line: line).flatMap { String(bytes: $0, encoding: .utf8) }
    }

    private static func continuesIdentifier(_ byte: UInt8) -> Bool {
        byte >= 0x80 || byte == UInt8(ascii: "_") || Character(UnicodeScalar(byte)).isLetter
            || Character(UnicodeScalar(byte)).isNumber
    }

    /// Whether `name` stands at `line`:`column` (1-based, UTF-8 bytes),
    /// optionally inside backticks; nil when that cannot be judged.
    func holds(name: String, path: String, line: Int, column: Int) -> Bool? {
        guard !Self.uncheckable.contains(name), Self.isIdentifier(name) else { return nil }
        guard let text = text(path: path, line: line), column >= 1 else {
            return (files[path] ?? nil) == nil ? nil : false
        }
        var start = text.startIndex + column - 1
        guard start <= text.endIndex else { return false }
        if start < text.endIndex, text[start] == UInt8(ascii: "`") {
            start += 1
        }
        let rest = text[start...]
        guard rest.starts(with: Array(name.utf8)) else { return false }
        // The name ends there: `ThingBase` does not hold `Thing`.
        return !(rest.dropFirst(name.utf8.count).first.map(Self.continuesIdentifier) ?? false)
    }
}
