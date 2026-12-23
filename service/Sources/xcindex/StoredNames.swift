import Foundation
import IndexStoreDB

/// What the index tells of names that are also data: a Codable type's keys,
/// an enum's raw values, a saved SwiftData model and its properties. The
/// compiler's own encoding code is not in the index, so this goes by what a
/// type inherits from and what it declares.
extension IndexQuerier {
    /// The standard library's, by USR: Encodable and Decodable (Codable is the
    /// two; the alias is what a where clause names). A type of the project's
    /// may share the name.
    private static let codable: Set<String> = ["s:SE", "s:Se", "s:s7Codablea"]
    private static let codingKey = "s:s9CodingKeyP"
    private static let managedObject = "c:objc(cs)NSManagedObject"
    /// Raw types whose values are numbers: a case's name is not its raw value.
    private static let numbers: Set<String> = Set(["s:Si", "s:Su", "s:Sf", "s:Sd", "s:14CoreFoundation7CGFloatV", "s:12CoreGraphics7CGFloatV"]
        + ["4Int8", "5Int16", "5Int32", "5Int64", "6Int128", "5UInt8", "6UInt16", "6UInt32", "6UInt64", "7UInt128", "7Float16", "7Float80"]
        .map { "s:s\($0)V" })

    /// The coding key of the property or case `usr`, or what the coding key
    /// `usr` is for: the compiler pairs them by name, so they are renamed
    /// together.
    func codingCounterparts(of usr: String) -> [String] {
        guard let symbol = definition(of: usr), [.instanceProperty, .enumConstant].contains(symbol.symbol.kind),
              let parent = parent(of: symbol) else { return [] }
        let name = RenamePlanner.baseName(of: symbol.symbol.name)
        let keys = codingKeys(of: parent.usr)?.filter { $0.name == name }.map(\.usr) ?? []
        guard symbol.symbol.kind == .enumConstant, let type = definition(of: parent.usr).flatMap(self.parent),
              codingKeys(of: type.usr)?.contains(where: { $0.usr == usr }) == true else { return keys }
        return keys + members(of: type.usr).map(\.symbol)
            .filter { [.instanceProperty, .enumConstant].contains($0.kind) && RenamePlanner.baseName(of: $0.name) == name }.map(\.usr)
    }

    /// Whether `usr` is, or is a case of, the coding keys of an enum case's
    /// values: `RoundCodingKeys` of `case round(radius: Int)`. The compiler
    /// finds them by that name, and their cases by the values' labels.
    func isCodingKeyOfCase(usr: String) -> Bool {
        guard let symbol = definition(of: usr) else { return false }
        if symbol.symbol.kind == .enumConstant {
            return parent(of: symbol).map { $0.usr != usr && $0.kind == .enum && isCodingKeyOfCase(usr: $0.usr) } ?? false
        }
        guard [.enum, .struct, .typealias].contains(symbol.symbol.kind), symbol.symbol.name.hasSuffix("CodingKeys"),
              let type = parent(of: symbol), type.kind == .enum else { return false }
        let prefix = symbol.symbol.name.dropLast("CodingKeys".count)
        return members(of: type.usr).contains { member in
            let name = RenamePlanner.baseName(of: member.symbol.name)
            return member.symbol.kind == .enumConstant && name.prefix(1).uppercased() + name.dropFirst() == prefix
        }
    }

    /// Whether the name of `usr` is itself written as data, where nothing in
    /// the source (a raw value, coding keys) gives another name for it.
    func nameIsStored(usr: String) -> Bool {
        guard let symbol = definition(of: usr) else { return false }
        if symbol.symbol.kind == .class {
            return isSavedModel(usr) || isManagedObject(usr)
        }
        guard let parent = parent(of: symbol) else { return false }
        switch symbol.symbol.kind {
        case .instanceProperty:
            if isManagedObject(parent.usr) {
                let place = symbol.location
                return SourceLines().isAttributed("NSManaged", path: place.path, line: place.line, column: place.utf8Column)
            }
            guard !isComputed(symbol.symbol.usr) else { return false }
            return isSavedModel(parent.usr) || (isCodable(parent.usr) && codingKeys(of: parent.usr) == nil)
        case .enumConstant:
            guard codingKeys(of: parent.usr) == nil else { return false }
            let bases = bases(of: parent.usr)
            if bases[Self.codingKey] != nil { return true }
            // A raw type is no protocol. Without a value of its own a case has
            // its name, unless the raw values are numbers.
            let raw = bases.filter { [.struct, .class, .enum].contains($0.value) }.map(\.key)
            return raw.isEmpty ? isCodable(parent.usr) : !raw.contains(where: Self.numbers.contains)
        default:
            return false
        }
    }

    func definition(of usr: String) -> SymbolOccurrence? {
        occurrences(ofUSR: usr, roles: [.definition]).first { !$0.location.isSystem }
    }

    /// The type `occurrence` is declared in, directly or in an extension of it.
    func parent(of occurrence: SymbolOccurrence) -> Symbol? {
        guard let parent = occurrence.relations.first(where: { $0.roles.contains(.childOf) })?.symbol else { return nil }
        guard parent.kind == .extension else { return parent }
        return occurrences(relatedToUSR: parent.usr, roles: [.extendedBy]).first?.symbol
    }

    /// The type and its extensions: the index gives each a symbol of its own,
    /// and relates members and conformances to the one they are written in.
    private func declarations(of usr: String) -> [String] {
        let extensions = occurrences(ofUSR: usr, roles: [.extendedBy]).flatMap(\.relations)
            .filter { $0.roles.contains(.extendedBy) }.map(\.symbol.usr)
        return [usr] + Set(extensions).sorted()
    }

    private func members(of usr: String) -> [SymbolOccurrence] {
        declarations(of: usr).flatMap { occurrences(relatedToUSR: $0, roles: [.childOf]) }
    }

    private func isCodable(_ usr: String) -> Bool {
        bases(of: usr).keys.contains(where: Self.codable.contains)
    }

    /// What the type conforms to or inherits from, by USR: where it is declared
    /// and in its extensions, and what the protocols among them ask for in turn,
    /// in a where clause too. A superclass is not followed: a subclass's own
    /// properties are encoded only by code it writes.
    private func bases(of usr: String) -> [String: IndexSymbolKind] {
        var found: [String: IndexSymbolKind] = [:]
        var pending = [usr]
        while let next = pending.popLast() {
            for base in directBases(of: next) + selfRequirements(ofProtocol: next) where found[base.usr] == nil {
                found[base.usr] = base.kind
                // The standard library's (`s:s…`, `s:S…`) lead to none that is
                // not here already, and are looked up in every file.
                if base.kind == .protocol, !base.usr.hasPrefix("s:s"), !base.usr.hasPrefix("s:S") { pending.append(base.usr) }
            }
        }
        return found
    }

    private func directBases(of usr: String) -> [Symbol] {
        declarations(of: usr).flatMap { occurrences(relatedToUSR: $0, roles: [.baseOf]) }.map(\.symbol)
    }

    /// `protocol Saved where Self: Codable`: the index has the names, not that
    /// the protocol inherits from them.
    private func selfRequirements(ofProtocol usr: String) -> [Symbol] {
        guard let symbol = definition(of: usr), symbol.symbol.kind == .protocol else { return [] }
        let place = symbol.location
        let required = SourceLines().selfRequirements(path: place.path, line: place.line, column: place.utf8Column)
        guard !required.isEmpty else { return [] }
        return occurrences(inFile: place.path)
            .filter { required.contains("\($0.location.line):\($0.location.utf8Column)") }.map(\.symbol)
    }

    private func isManagedObject(_ usr: String) -> Bool {
        var visited: Set<String> = []
        var next: String? = usr
        while let current = next, visited.insert(current).inserted {
            if current == Self.managedObject { return true }
            next = directBases(of: current).first { $0.kind == .class }?.usr
        }
        return false
    }

    /// The cases of the type's `CodingKeys`, which may be another enum's alias;
    /// nil when it declares none.
    private func codingKeys(of usr: String) -> [Symbol]? {
        guard let keys = members(of: usr).first(where: { $0.symbol.name == "CodingKeys" && !$0.roles.contains(.implicit) })
        else { return nil }
        var source = keys.symbol.usr
        if keys.symbol.kind == .typealias {
            source = occurrences(inFile: keys.location.path).first {
                $0.symbol.kind == .enum && $0.location.line == keys.location.line && $0.location.utf8Column > keys.location.utf8Column
            }?.symbol.usr ?? source
        }
        return members(of: source).map(\.symbol).filter { $0.kind == .enumConstant }
    }

    /// A class with what the macro `@Model` writes into it.
    private func isSavedModel(_ usr: String) -> Bool {
        members(of: usr).contains { $0.symbol.name == "schemaMetadata" }
    }

    /// A property with a getter written in the source.
    private func isComputed(_ usr: String) -> Bool {
        occurrences(relatedToUSR: usr, roles: [.accessorOf]).contains {
            $0.symbol.subKind == .accessorGetter && $0.roles.contains(.definition) && !$0.roles.contains(.implicit)
        }
    }
}
