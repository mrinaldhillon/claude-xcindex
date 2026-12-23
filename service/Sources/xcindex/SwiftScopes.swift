import SwiftSyntax

/// What a word is, by where it stands, for code the index has nothing for:
/// there only the source can tell a use from a label or a local variable.
extension SwiftText {
    enum Role: Equatable {
        /// After a dot: `x.name`, `.name`, `\.name`, `x.Module::name`.
        case member
        /// Alone in an expression, or an `if let name`.
        case bare
        /// The name a declaration gives, in a type (its name) or in none.
        case declaration(owner: String?)
        /// A label in the call of a type or an initializer.
        case initializerLabel
        /// Another label, a parameter, a local declaration, a type's name.
        case other
    }

    static func role(of token: TokenSyntax) -> Role {
        guard let parent = token.parent else { return .other }
        if let reference = parent.as(DeclReferenceExprSyntax.self) {
            let isMember = reference.parent?.is(KeyPathPropertyComponentSyntax.self) == true
                || reference.parent?.as(MemberAccessExprSyntax.self)?.declName.id == reference.id
            return isMember ? .member : .bare
        }
        if let capture = parent.as(ClosureCaptureSyntax.self) {
            return capture.initializer == nil ? .bare : .other
        }
        if parent.is(IdentifierPatternSyntax.self) {
            if let binding = parent.parent?.as(OptionalBindingConditionSyntax.self) {
                return binding.initializer == nil ? .bare : .other
            }
            return parent.parent?.is(PatternBindingSyntax.self) == true ? declaration(at: parent) : .other
        }
        if parent.asProtocol(NamedDeclSyntax.self)?.name.id == token.id || parent.as(EnumCaseElementSyntax.self)?.name.id == token.id {
            return declaration(at: parent)
        }
        let isLabel = parent.as(LabeledExprSyntax.self)?.label?.id == token.id
            || parent.as(MultipleTrailingClosureElementSyntax.self)?.label.id == token.id
        return isLabel && isOfType(callOf: parent) ? .initializerLabel : .other
    }

    /// `.declaration` with the type `node` is a member of, or `.other` inside a
    /// function's body.
    private static func declaration(at node: Syntax) -> Role {
        var current = node.parent
        while let node = current {
            if isBody(node) { return .other }
            if node.is(MemberBlockSyntax.self), let type = node.parent {
                if let extended = type.as(ExtensionDeclSyntax.self) {
                    let name = extended.extendedType.trimmedDescription.prefix { $0 != "<" }
                    return .declaration(owner: name.split(separator: ".").last.map(String.init))
                }
                return .declaration(owner: type.asProtocol(NamedDeclSyntax.self).map { name(of: $0.name) })
            }
            current = node.parent
        }
        return .declaration(owner: nil)
    }

    /// Whether the call or attribute a label is in names a type: `Card(…)`,
    /// `.init(…)`, `Module.Card<Int>(…)`, `@Clamped(…)`.
    private static func isOfType(callOf label: Syntax) -> Bool {
        guard let holder = label.parent?.parent else { return false }
        if holder.is(AttributeSyntax.self) { return true }
        guard var callee = holder.as(FunctionCallExprSyntax.self)?.calledExpression else { return false }
        if let generic = callee.as(GenericSpecializationExprSyntax.self) { callee = generic.expression }
        let named = callee.as(MemberAccessExprSyntax.self)?.declName ?? callee.as(DeclReferenceExprSyntax.self)
        guard let base = named?.baseName else { return false }
        return base.tokenKind == .keyword(.`init`) || name(of: base).first?.isUppercase == true
    }

    private static func isBody(_ node: Syntax) -> Bool {
        node.is(CodeBlockSyntax.self) || node.is(ClosureExprSyntax.self) || node.is(AccessorBlockSyntax.self)
    }

    // MARK: Local names

    /// Whether `name`, alone at `token`, is a parameter or a local variable or
    /// function there. Goes out through what encloses the token.
    static func isLocalValue(_ name: String, at token: TokenSyntax) -> Bool {
        var inner = Syntax(token)
        while let outer = inner.parent {
            if binds(name, outer, around: inner) { return true }
            inner = outer
        }
        return false
    }

    private static func binds(_ name: String, _ outer: Syntax, around inner: Syntax) -> Bool {
        if let clause = outer.as(FunctionDeclSyntax.self)?.signature.parameterClause
            ?? outer.as(InitializerDeclSyntax.self)?.signature.parameterClause
            ?? outer.as(SubscriptDeclSyntax.self)?.parameterClause {
            return hasParameter(name, clause)
        }
        if let signature = outer.as(ClosureExprSyntax.self)?.signature, inner.id != Syntax(signature).id {
            return hasParameter(name, signature)
        }
        if let statements = outer.as(CodeBlockItemListSyntax.self), !isTopLevel(statements) {
            return statements.contains { declares(name, $0, before: inner) }
        }
        return patterns(of: outer, holdingIn: inner).contains { declares(name, in: $0) }
    }

    /// The patterns of a statement whose names hold in its part `inner`.
    private static func patterns(of statement: Syntax, holdingIn inner: Syntax) -> [Syntax] {
        if let statement = statement.as(IfExprSyntax.self), inner.id == Syntax(statement.body).id {
            return statement.conditions.map { Syntax($0) }
        }
        if let loop = statement.as(WhileStmtSyntax.self), inner.id == Syntax(loop.body).id {
            return loop.conditions.map { Syntax($0) }
        }
        if let loop = statement.as(ForStmtSyntax.self), inner.id != Syntax(loop.sequence).id { return [Syntax(loop.pattern)] }
        if let clause = statement.as(SwitchCaseSyntax.self) { return [Syntax(clause.label)] }
        return statement.as(CatchClauseSyntax.self).map { [Syntax($0.catchItems)] } ?? []
    }

    /// Whether the statement gives `name` a value or a function of its own that
    /// holds at `later`: a function holds in its whole block.
    private static func declares(_ name: String, _ item: CodeBlockItemSyntax, before later: Syntax) -> Bool {
        if let function = item.item.as(FunctionDeclSyntax.self) { return Self.name(of: function.name) == name }
        guard item.position < later.position else { return false }
        if let variable = item.item.as(VariableDeclSyntax.self) {
            return variable.bindings.contains { declares(name, in: Syntax($0.pattern)) }
        }
        return item.item.as(GuardStmtSyntax.self)?.conditions.contains { declares(name, in: Syntax($0)) } == true
    }

    private static func hasParameter(_ name: String, _ clause: FunctionParameterClauseSyntax) -> Bool {
        clause.parameters.contains { Self.name(of: $0.secondName ?? $0.firstName) == name }
    }

    private static func hasParameter(_ name: String, _ signature: ClosureSignatureSyntax) -> Bool {
        if signature.capture?.items.contains(where: { $0.initializer != nil && Self.name(of: $0.name) == name }) == true { return true }
        return switch signature.parameterClause {
        case .simpleInput(let names): names.contains { Self.name(of: $0.name) == name }
        case .parameterClause(let clause): clause.parameters.contains { Self.name(of: $0.secondName ?? $0.firstName) == name }
        case nil: false
        }
    }

    /// Whether a pattern in `node` gives `name` a value of its own. `if let name`
    /// does not: it goes on naming what is outside, and is renamed with it.
    private static func declares(_ name: String, in node: Syntax) -> Bool {
        node.tokens(viewMode: .sourceAccurate).contains { token in
            guard let pattern = token.parent?.as(IdentifierPatternSyntax.self), Self.name(of: token) == name else { return false }
            return pattern.parent?.as(OptionalBindingConditionSyntax.self).map { $0.initializer != nil } ?? true
        }
    }

    /// Whether `name` at `token` is a generic parameter, or a type among a
    /// function body's statements. A type's own members are left alone: the
    /// index has those. A name after a dot (`Kit.Failure`) is neither.
    static func isLocalType(_ name: String, at token: TokenSyntax) -> Bool {
        if let before = token.previousToken(viewMode: .sourceAccurate)?.tokenKind, before == .period || before == .colonColon {
            return false
        }
        var node = token.parent
        while let current = node {
            if let generic = current.asProtocol(WithGenericParametersSyntax.self),
               generic.genericParameterClause?.parameters.contains(where: { Self.name(of: $0.name) == name }) == true {
                return true
            }
            if let statements = current.as(CodeBlockItemListSyntax.self), !isTopLevel(statements),
               statements.contains(where: { declaresType(name, $0.item) }) {
                return true
            }
            node = current.parent
        }
        return false
    }

    /// Whether the statements are a file's own, those of its `#if`s included.
    private static func isTopLevel(_ statements: CodeBlockItemListSyntax) -> Bool {
        var node = statements.parent
        while let current = node {
            if isBody(current) { return false }
            node = current.parent
        }
        return true
    }

    private static func declaresType(_ name: String, _ item: CodeBlockItemSyntax.Item) -> Bool {
        guard case .decl(let declaration) = item, let named = declaration.asProtocol(NamedDeclSyntax.self) else { return false }
        let isType = declaration.is(StructDeclSyntax.self) || declaration.is(EnumDeclSyntax.self)
            || declaration.is(ClassDeclSyntax.self) || declaration.is(ActorDeclSyntax.self) || declaration.is(TypeAliasDeclSyntax.self)
        return isType && Self.name(of: named.name) == name
    }
}
