import Foundation
import SwiftParser
import SwiftSyntax

/// One Swift file, parsed, for what the index leaves out: labels at a call,
/// and uses of a name in code it has nothing for. Offsets are UTF-8 bytes from
/// the start of the file.
struct SwiftText {
    struct Word {
        let offset: Int
        let role: Role
        /// From the first byte to the last of the innermost `#if` branch the
        /// word is in.
        let branch: Range<Int>?
        /// Alone, and a parameter or a local variable there; or, of a type's
        /// name, a generic parameter or a type declared in a function.
        let isLocalValue: Bool
        let isLocalType: Bool
    }

    private let tree: SourceFileSyntax

    /// The parser calls itself as deep as the source goes, and stops at a depth
    /// that a concurrency thread's half megabyte of stack does not hold: so it
    /// gets a thread with a larger one.
    init(_ text: [UInt8]) {
        nonisolated(unsafe) var parsed: SourceFileSyntax?
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            parsed = text.withUnsafeBufferPointer { Parser.parse(source: $0) }
            done.signal()
        }
        thread.stackSize = 64 << 20
        thread.qualityOfService = .userInitiated
        thread.start()
        done.wait()
        tree = parsed ?? SourceFileSyntax(statements: [], endOfFileToken: .endOfFileToken())
    }

    /// The places of `name` in code: not in a comment, a string or a regular
    /// expression, but in a string's interpolation. A module's name in a
    /// module selector (`Kit::Remote`) is not one.
    func words(_ name: String) -> [Word] {
        tree.tokens(viewMode: .sourceAccurate).filter { token in
            Self.isName(token) && Self.name(of: token) == name && token.parent?.is(ModuleSelectorSyntax.self) != true
        }.map { token in
            Word(
                offset: token.positionAfterSkippingLeadingTrivia.utf8Offset,
                role: Self.role(of: token),
                branch: Self.branch(of: token),
                isLocalValue: Self.isLocalValue(name, at: token),
                isLocalType: Self.isLocalType(name, at: token)
            )
        }
    }

    /// Whether the declaration of the variable named at `offset` has `attribute`.
    func hasAttribute(_ attribute: String, variableAt offset: Int) -> Bool {
        var node = tree.token(at: AbsolutePosition(utf8Offset: offset))?.parent
        while let current = node, !current.is(VariableDeclSyntax.self) { node = current.parent }
        return node?.as(VariableDeclSyntax.self)?.attributes.contains {
            $0.as(AttributeSyntax.self)?.attributeName.trimmedDescription == attribute
        } == true
    }

    /// Offsets of the types that the protocol named at `offset` requires of
    /// `Self` in its where clause.
    func selfRequirements(ofProtocolAt offset: Int) -> [Int] {
        let declaration = tree.token(at: AbsolutePosition(utf8Offset: offset))?.parent?.as(ProtocolDeclSyntax.self)
        let requirements = declaration?.genericWhereClause?.requirements ?? []
        return requirements.compactMap { $0.requirement.as(ConformanceRequirementSyntax.self) }
            .filter { $0.leftType.trimmedDescription == "Self" }
            .flatMap { $0.rightType.tokens(viewMode: .sourceAccurate).filter(Self.isName) }
            .map(\.positionAfterSkippingLeadingTrivia.utf8Offset)
    }

    /// Whether the enum case named at `offset` is given a raw value.
    func hasRawValue(caseAt offset: Int) -> Bool {
        tree.token(at: AbsolutePosition(utf8Offset: offset))?.parent?.as(EnumCaseElementSyntax.self)?.rawValue != nil
    }

    /// Whether something in the file has Swift Testing's `@Test` or `@Suite`.
    var declaresTests: Bool {
        tree.tokens(viewMode: .sourceAccurate).contains { token in
            guard token.tokenKind == .atSign, let attribute = token.parent?.as(AttributeSyntax.self) else { return false }
            return ["Test", "Suite", "Testing.Test", "Testing.Suite"].contains(attribute.attributeName.trimmedDescription)
        }
    }

    /// The names called in the conditions of `#if` and `#elseif`: `os`,
    /// `canImport`, `arch` and the like.
    var conditionNames: Set<String> {
        let conditions = tree.tokens(viewMode: .sourceAccurate).filter { [.poundIf, .poundElseif].contains($0.tokenKind) }
            .compactMap { $0.parent?.as(IfConfigClauseSyntax.self)?.condition }
        return Set(conditions.flatMap { $0.tokens(viewMode: .sourceAccurate) }.filter { token in
            guard let name = token.parent?.as(DeclReferenceExprSyntax.self) else { return false }
            return name.parent?.as(FunctionCallExprSyntax.self)?.calledExpression.id == ExprSyntax(name).id
        }.map(\.text))
    }

    /// Offsets of `label` among the labels of the call or the attribute that
    /// names a type at `start` (at `Card`, or at the `init` of `.init(…)`),
    /// those of its trailing closures and of `Card.init(title:)` included. Nil
    /// when the call cannot be read.
    func offsets(of label: String, callAt start: Int) -> [Int]? {
        guard let token = tree.token(at: AbsolutePosition(utf8Offset: start)) else { return nil }
        var node = Syntax(token)
        while let parent = node.parent {
            if let labels = Self.labels(of: parent, naming: node) {
                guard !parent.hasError else { return nil }
                return labels.filter { Self.name(of: $0) == label }.map(\.positionAfterSkippingLeadingTrivia.utf8Offset)
            }
            guard Self.isPartOfName(parent, from: node) else { return [] }
            node = parent
        }
        return []
    }

    /// The labels `node` is followed by in `parent`; nil when `parent` is not
    /// where they are.
    private static func labels(of parent: Syntax, naming node: Syntax) -> [TokenSyntax]? {
        if let call = parent.as(FunctionCallExprSyntax.self), call.calledExpression.id == node.id {
            return call.arguments.compactMap(\.label) + call.additionalTrailingClosures.map(\.label)
        }
        if let attribute = parent.as(AttributeSyntax.self), attribute.attributeName.id == node.id {
            guard case .argumentList(let arguments) = attribute.arguments else { return [] }
            return arguments.compactMap(\.label)
        }
        if let reference = parent.as(DeclReferenceExprSyntax.self), let names = reference.argumentNames {
            return names.arguments.map(\.name)
        }
        if let member = parent.as(MemberAccessExprSyntax.self), let names = member.declName.argumentNames,
           member.declName.baseName.tokenKind == .keyword(.`init`) {
            return names.arguments.map(\.name)
        }
        return nil
    }

    /// Whether `parent` goes on naming what `node` names: `Card` in
    /// `Module.Card<Int>.init`.
    private static func isPartOfName(_ parent: Syntax, from node: Syntax) -> Bool {
        if let member = parent.as(MemberAccessExprSyntax.self) {
            return member.declName.id == node.id || member.declName.baseName.tokenKind == .keyword(.`init`)
        }
        return parent.is(DeclReferenceExprSyntax.self) || parent.is(GenericSpecializationExprSyntax.self)
            || parent.is(IdentifierTypeSyntax.self) || parent.is(MemberTypeSyntax.self)
    }

    private static func isName(_ token: TokenSyntax) -> Bool {
        switch token.tokenKind {
        case .identifier, .keyword: true
        default: false
        }
    }

    /// The token's text without backticks.
    static func name(of token: TokenSyntax) -> String {
        let text = token.text
        return text.count > 2 && text.hasPrefix("`") && text.hasSuffix("`") ? String(text.dropFirst().dropLast()) : text
    }

    private static func branch(of token: TokenSyntax) -> Range<Int>? {
        var node = token.parent
        while let current = node {
            if current.is(IfConfigClauseSyntax.self) {
                return current.positionAfterSkippingLeadingTrivia.utf8Offset ..< current.endPositionBeforeTrailingTrivia.utf8Offset
            }
            node = current.parent
        }
        return nil
    }
}
