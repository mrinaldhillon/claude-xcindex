import Foundation

/// Reads Swift source as far as telling its words from what is in strings and
/// comments, for what the index leaves out: labels at a call, and uses of a
/// name. It knows strings' interpolations and nested comments, not regex
/// literals.
struct SwiftText {
    private let text: [UInt8]

    init(_ text: [UInt8]) {
        self.text = text
    }

    /// Offsets of the word `name` in code: not in a comment or a string, but
    /// in a string's interpolation.
    func words(_ name: String) -> [Int] {
        var found: [Int] = []
        _ = collectWords(Array(name.utf8), from: 0, inInterpolation: false, into: &found)
        return found
    }

    /// Whether a dot stands right before `offset`: a member's use.
    func isAfterDot(_ offset: Int) -> Bool {
        byte(offset - 1) == UInt8(ascii: ".")
    }

    private func collectWords(_ name: [UInt8], from start: Int, inInterpolation: Bool, into found: inout [Int]) -> Int? {
        var index = start
        var depth = 0
        while let current = byte(index) {
            if case let next = skipTrivia(index), next > index {
                index = next
            } else if let quote = stringStart(index) {
                let end = skipString(quote, hashes: quote - index) { parenthesis in
                    collectWords(name, from: parenthesis + 1, inInterpolation: true, into: &found)
                }
                index = end ?? index + 1
            } else if case let end = skipWord(index), end > index {
                if matches(name, at: index) { found.append(index) }
                index = end
            } else {
                if current == UInt8(ascii: "(") { depth += 1 }
                if current == UInt8(ascii: ")") {
                    if inInterpolation, depth == 0 { return index + 1 }
                    depth -= 1
                }
                index += 1
            }
        }
        return inInterpolation ? nil : index
    }

    /// Offsets of `label` among the labels of the call that starts at `start`
    /// (at `Card`, or at the `init` of `.init(…)`): in its parentheses, and of
    /// its trailing closures. Nil when the call cannot be followed to its end.
    func offsets(of label: String, callAt start: Int) -> [Int]? {
        let label = Array(label.utf8)
        var found: [Int] = []
        var index = skipTrivia(skipWord(start))
        if byte(index) == UInt8(ascii: "<") {
            guard let end = skipGenericArguments(index) else { return nil }
            index = skipTrivia(end)
        }
        if byte(index) == UInt8(ascii: "."), case let word = skipTrivia(index + 1), matches(Array("init".utf8), at: word) {
            index = skipTrivia(skipWord(word))
        }
        if byte(index) == UInt8(ascii: "(") {
            guard let end = scanArguments(from: index + 1, label: label, into: &found) else { return nil }
            index = skipTrivia(end)
        }
        guard byte(index) == UInt8(ascii: "{") else { return found }
        guard var end = skipBalanced(index) else { return nil }
        // Further trailing closures are labelled: `Card { … } footer: { … }`.
        while case let word = skipTrivia(end), let colon = colon(afterWordAt: word),
              case let brace = skipTrivia(colon + 1), byte(brace) == UInt8(ascii: "{") {
            if matches(label, at: word) { found.append(word) }
            guard let next = skipBalanced(brace) else { return nil }
            end = next
        }
        return found
    }

    /// Reads an argument list to its closing parenthesis; the offset after it.
    private func scanArguments(from start: Int, label: [UInt8], into found: inout [Int]) -> Int? {
        var index = start
        var atArgument = true
        while let current = byte(index) {
            if case let next = skipTrivia(index), next > index {
                index = next
            } else if current == UInt8(ascii: ")") {
                return index + 1
            } else if current == UInt8(ascii: ",") {
                atArgument = true
                index += 1
            } else if atArgument, let colon = colon(afterWordAt: index) {
                // Still at an argument after a label: `init(title:footer:)`.
                if matches(label, at: index) { found.append(index) }
                index = colon + 1
            } else {
                atArgument = false
                guard let next = skipToken(index) else { return nil }
                index = next
            }
        }
        return nil
    }

    // MARK: Tokens

    private func byte(_ index: Int) -> UInt8? {
        index >= 0 && index < text.count ? text[index] : nil
    }

    private func isWordByte(_ byte: UInt8) -> Bool {
        byte >= 0x80 || byte == UInt8(ascii: "_") || (UInt8(ascii: "0") ... UInt8(ascii: "9")).contains(byte)
            || (UInt8(ascii: "a") ... UInt8(ascii: "z")).contains(byte | 0x20)
    }

    /// The offset after the word at `index`, its backticks included.
    private func skipWord(_ index: Int) -> Int {
        var end = index
        if byte(end) == UInt8(ascii: "`") { end += 1 }
        while let current = byte(end), isWordByte(current) { end += 1 }
        if end > index, byte(end) == UInt8(ascii: "`") { end += 1 }
        return end
    }

    /// Whether the word at `index` is `name`, in backticks or not.
    private func matches(_ name: [UInt8], at index: Int) -> Bool {
        let word = text[min(index, text.count) ..< skipWord(index)]
        return Array(word.first == UInt8(ascii: "`") ? word.dropFirst().dropLast() : word) == name
    }

    /// The offset of the colon that follows the word at `index`, if one does.
    private func colon(afterWordAt index: Int) -> Int? {
        let end = skipWord(index)
        guard end > index, case let next = skipTrivia(end), byte(next) == UInt8(ascii: ":") else { return nil }
        return next
    }

    private func starts(_ token: String, at index: Int) -> Bool {
        text.dropFirst(index).starts(with: Array(token.utf8))
    }

    /// The offset after white space and comments (which nest) from `index`.
    private func skipTrivia(_ index: Int) -> Int {
        var index = index
        while let current = byte(index) {
            if [0x20, 0x09, 0x0A, 0x0D].contains(current) {
                index += 1
            } else if starts("//", at: index) {
                while let next = byte(index), next != 0x0A { index += 1 }
            } else if starts("/*", at: index) {
                index = skipBlockComment(index)
            } else {
                break
            }
        }
        return index
    }

    private func skipBlockComment(_ index: Int) -> Int {
        var index = index + 2
        while index < text.count, !starts("*/", at: index) {
            index = starts("/*", at: index) ? skipBlockComment(index) : index + 1
        }
        return min(index + 2, text.count)
    }

    /// The offset after one word, string, bracketed group or other character;
    /// nil when a string or a group has no end.
    private func skipToken(_ index: Int) -> Int? {
        guard let current = byte(index) else { return nil }
        if isWordByte(current) || current == UInt8(ascii: "`") { return max(skipWord(index), index + 1) }
        if [UInt8(ascii: "("), UInt8(ascii: "["), UInt8(ascii: "{")].contains(current) { return skipBalanced(index) }
        if let quote = stringStart(index) { return skipString(quote, hashes: quote - index, interpolation: skipBalanced) }
        return index + 1
    }

    /// The offset of the first quote of a string that starts at `index`, after
    /// its number signs.
    private func stringStart(_ index: Int) -> Int? {
        var quote = index
        while byte(quote) == UInt8(ascii: "#") {
            quote += 1
        }
        return byte(quote) == UInt8(ascii: "\"") ? quote : nil
    }

    /// The offset after the group that opens at `index`.
    private func skipBalanced(_ index: Int) -> Int? {
        var index = index + 1
        while let current = byte(index) {
            if case let next = skipTrivia(index), next > index {
                index = next
            } else if [UInt8(ascii: ")"), UInt8(ascii: "]"), UInt8(ascii: "}")].contains(current) {
                return index + 1
            } else {
                guard let next = skipToken(index) else { return nil }
                index = next
            }
        }
        return nil
    }

    private func skipGenericArguments(_ index: Int) -> Int? {
        var index = index
        var depth = 0
        while let current = byte(index) {
            if starts("->", at: index) {
                index += 2
                continue
            }
            if current == UInt8(ascii: "<") { depth += 1 }
            if current == UInt8(ascii: ">") { depth -= 1 }
            guard let next = skipToken(index) else { return nil }
            index = next
            if depth == 0 { return index }
        }
        return nil
    }

    /// The offset after the string whose first quote is at `index`, opened
    /// with `hashes` number signs. `interpolation` reads one from its opening
    /// parenthesis and gives the offset after it.
    private func skipString(_ index: Int, hashes: Int, interpolation: (Int) -> Int?) -> Int? {
        let marks = String(repeating: "#", count: hashes)
        let quotes = starts("\"\"\"", at: index) ? "\"\"\"" : "\""
        var index = index + quotes.utf8.count
        while index < text.count {
            if starts(quotes + marks, at: index) {
                return index + quotes.utf8.count + hashes
            }
            if starts("\\" + marks + "(", at: index) {
                guard let end = interpolation(index + 1 + hashes) else { return nil }
                index = end
            } else if starts("\\" + marks, at: index) {
                index += 2 + hashes
            } else if quotes.utf8.count == 1, text[index] == 0x0A {
                return nil
            } else {
                index += 1
            }
        }
        return nil
    }
}
