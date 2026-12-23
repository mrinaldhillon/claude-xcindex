import SwiftParser
import SwiftSyntax

/// One Swift file, parsed, for what the index leaves out: labels at a call,
/// and uses of a name in code it has nothing for. Offsets are UTF-8 bytes from
/// the start of the file.
struct SwiftText {
    struct Word {
        let offset: Int
        /// Written as a member: `x.name`, `.name`, `\.name`, `x.Module::name`.
        let isMember: Bool
        /// Inside an `#if`, whose code may not be compiled.
        let isConditional: Bool
    }

    private let tree: SourceFileSyntax

    init(_ text: [UInt8]) {
        tree = text.withUnsafeBufferPointer { Parser.parse(source: $0) }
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
                isMember: Self.isMember(token),
                isConditional: Self.isConditional(token)
            )
        }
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
    private static func name(of token: TokenSyntax) -> String {
        let text = token.text
        return text.count > 2 && text.hasPrefix("`") && text.hasSuffix("`") ? String(text.dropFirst().dropLast()) : text
    }

    private static func isMember(_ token: TokenSyntax) -> Bool {
        guard let reference = token.parent?.as(DeclReferenceExprSyntax.self), let parent = reference.parent else { return false }
        return parent.is(KeyPathPropertyComponentSyntax.self)
            || parent.as(MemberAccessExprSyntax.self)?.declName.id == reference.id
    }

    private static func isConditional(_ token: TokenSyntax) -> Bool {
        var node = token.parent
        while let current = node {
            if current.is(IfConfigClauseSyntax.self) { return true }
            node = current.parent
        }
        return false
    }
}
