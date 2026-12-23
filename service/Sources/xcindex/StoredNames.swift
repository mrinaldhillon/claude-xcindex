import Foundation
import IndexStoreDB

/// What the index tells of names that are also data: a Codable type's keys,
/// an enum's raw values, a saved SwiftData model and its properties. The
/// compiler's own encoding code is not in the index, so this goes by what a
/// type inherits from and what it declares.
extension IndexQuerier {
    /// The standard library's, by USR: Encodable and Decodable (Codable is the
    /// two), String and CodingKey. A type of the project's may share the name.
    private static let codable: Set<String> = ["s:SE", "s:Se"]
    private static let namedByCase: Set<String> = codable.union(["s:SS", "s:s9CodingKeyP"])

    /// The coding key of the property `usr`, or the property of the coding key
    /// `usr`: the compiler pairs them by name, so they are renamed together.
    func codingCounterparts(of usr: String) -> [String] {
        guard let symbol = definition(of: usr), let parent = parent(of: symbol) else { return [] }
        switch symbol.symbol.kind {
        case .instanceProperty:
            return codingKeys(of: parent.usr)?.filter { $0.name == symbol.symbol.name }.map(\.usr) ?? []
        case .enumConstant:
            guard parent.name == "CodingKeys", let type = definition(of: parent.usr).flatMap(self.parent) else { return [] }
            return members(of: type.usr)
                .filter { $0.symbol.kind == .instanceProperty && $0.symbol.name == symbol.symbol.name }.map(\.symbol.usr)
        default:
            return []
        }
    }

    /// Whether the name of `usr` is itself written as data, where nothing in
    /// the source (a raw value, coding keys) gives another name for it.
    func nameIsStored(usr: String) -> Bool {
        guard let symbol = definition(of: usr) else { return false }
        if symbol.symbol.kind == .class {
            return isSavedModel(usr)
        }
        guard let parent = parent(of: symbol) else { return false }
        switch symbol.symbol.kind {
        case .instanceProperty:
            guard !isComputed(symbol.symbol.usr) else { return false }
            return isSavedModel(parent.usr)
                || (!baseUSRs(of: parent.usr).isDisjoint(with: Self.codable) && codingKeys(of: parent.usr) == nil)
        case .enumConstant:
            return !baseUSRs(of: parent.usr).isDisjoint(with: Self.namedByCase)
        default:
            return false
        }
    }

    func definition(of usr: String) -> SymbolOccurrence? {
        occurrences(ofUSR: usr, roles: [.definition]).first { !$0.location.isSystem }
    }

    /// The type `occurrence` is declared in, directly or in an extension of it.
    private func parent(of occurrence: SymbolOccurrence) -> Symbol? {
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

    /// What the type conforms to or inherits from, where it is declared and in
    /// its extensions, and what the protocols among them inherit from in turn.
    /// A superclass is not followed: a subclass's own properties are encoded
    /// only by code it writes.
    private func baseUSRs(of usr: String) -> Set<String> {
        var found: Set<String> = []
        var pending = [usr]
        while let next = pending.popLast() {
            let bases = declarations(of: next).flatMap { occurrences(relatedToUSR: $0, roles: [.baseOf]) }.map(\.symbol)
            for base in bases where found.insert(base.usr).inserted && base.kind == .protocol {
                pending.append(base.usr)
            }
        }
        return found
    }

    /// The cases of the type's `CodingKeys`; nil when it declares none.
    private func codingKeys(of usr: String) -> [Symbol]? {
        guard let keys = members(of: usr).first(where: { $0.symbol.name == "CodingKeys" && !$0.roles.contains(.implicit) })
        else { return nil }
        return members(of: keys.symbol.usr).map(\.symbol).filter { $0.kind == .enumConstant }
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
