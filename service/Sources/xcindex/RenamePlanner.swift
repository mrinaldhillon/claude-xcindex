import Foundation
import IndexStoreDB

// MARK: - RenamePlanner
//
// plan(usr:newName:) produces an indexstore-only plan; tier reconciliation
// against sourcekit-lsp is a separate step (`reconcile`, called by the
// caller after this returns). Per-occurrence classification:
//   • old name not at the range  → red-stale (wins over every other tier)
//   • file changed after its unit → red-stale
//   • name that cannot be read there → yellow-disagreement
//   • row the compiler generated, name not there → left out
//   • override / extension / ref → green-indexstore + reason (the override
//     case carries .override or .conformanceWitness depending on the relation)

/// The narrow read-only slice of `IndexQuerier` that `RenamePlanner`
/// exercises. Extracted so tests can substitute a hand-crafted fake
/// for branches (SDK-path refusal, synthesized-symbol refusal) that
/// a real SPM fixture can't reliably produce.
protocol RenamePlannerQueryBackend {
    func findDefinition(usr: String) -> OccurrenceResult?
    func findOverrides(usr: String) -> [OccurrenceResult]
    func findOverridden(usr: String) -> [SymbolResult]
    func memberwiseCalls(ofProperty usr: String) -> [SymbolOccurrence]
    func macroCompanions(ofProperty usr: String) -> [String]
    func codingCounterparts(of usr: String) -> [String]
    func nameIsStored(usr: String) -> Bool
    func occurrences(ofUSR usr: String, roles: SymbolRole) -> [SymbolOccurrence]
    func occurrences(inFile path: String) -> [SymbolOccurrence]
}

extension IndexQuerier: RenamePlannerQueryBackend {}

struct RenamePlanner {
    let querier: RenamePlannerQueryBackend
    /// True for a file that changed after the index last read it.
    let isStale: (String) -> Bool
    let isDisabled: Bool
    /// Reads each range's line once per plan, for the name check.
    private let sources = SourceLines()

    /// `isDisabled` is injectable so tests can exercise the kill-switch
    /// branch without mutating process-global env state.
    init(
        querier: RenamePlannerQueryBackend,
        isStale: @escaping (String) -> Bool = { _ in false },
        isDisabled: Bool = RenamePlanner.readEnvKillSwitch()
    ) {
        self.querier = querier
        self.isStale = isStale
        self.isDisabled = isDisabled
    }

    static func readEnvKillSwitch() -> Bool {
        ProcessInfo.processInfo.environment["XCINDEX_DISABLE_PLAN_RENAME"] == "1"
    }

    func plan(usr: String, newName: String) -> RenamePlan {
        let generatedAt = ISO8601DateFormatter().string(from: Date())
        let freshness = IndexFreshness(staleFiles: 0)

        if let refusal = preconditionRefusal(
            usr: usr, newName: newName, generatedAt: generatedAt, freshness: freshness
        ) {
            return refusal
        }

        // Resolve the definition to derive oldName and detect SDK /
        // synthesized cases. Missing definition refuses rather than
        // emitting an empty plan, so the caller can't read "no ranges"
        // as "nothing to rename" instead of "USR not found."
        guard let def = querier.findDefinition(usr: usr) else {
            return RenamePlan.refused(
                usr: usr, newName: newName,
                generatedAt: generatedAt, indexFreshness: freshness,
                refusal: RefusalReason.usrNotFound(usr: usr).refusal()
            )
        }
        let oldName = def.symbolName

        if let refusal = definitionRefusal(
            def: def, usr: usr, newName: newName, generatedAt: generatedAt, freshness: freshness
        ) {
            return refusal
        }

        let family = overrideFamily(of: usr)
        if let outside = family.outsideProject {
            return RenamePlan.refused(
                usr: usr, oldName: oldName, newName: newName,
                generatedAt: generatedAt, indexFreshness: freshness,
                refusal: RefusalReason.overridesSymbolOutsideProject(name: outside.name, usr: outside.usr).refusal()
            )
        }

        let labels = memberwiseLabels(usrs: family.usrs, name: Self.baseName(of: oldName))
        let ranges = Self.merged(collectRanges(usrs: family.usrs, oldName: oldName), labels.ranges)
        let staleFiles = Set(ranges.filter { $0.reasons.contains(.fileNewerThanUnit) }.map(\.path))
        return RenamePlan(
            usr: usr,
            oldName: oldName,
            newName: newName,
            generatedAt: generatedAt,
            indexFreshness: IndexFreshness(staleFiles: staleFiles.count),
            ranges: ranges,
            summary: PlanSummary.counting(ranges),
            refusal: nil,
            warnings: labels.allRead ? [] : [.callLabelsNotRead]
        )
    }
}

// MARK: - Preconditions + range construction

extension RenamePlanner {
    /// Refuse before definition resolution: env kill-switch and invalid
    /// identifier. Returns the refusal plan, or nil to proceed.
    private func preconditionRefusal(
        usr: String, newName: String, generatedAt: String, freshness: IndexFreshness
    ) -> RenamePlan? {
        if isDisabled {
            return RenamePlan.refused(
                usr: usr, newName: newName,
                generatedAt: generatedAt, indexFreshness: freshness,
                refusal: RefusalReason.disabledByEnv.refusal()
            )
        }
        if let reason = IdentifierValidator.validate(newName) {
            return RenamePlan.refused(
                usr: usr, newName: newName,
                generatedAt: generatedAt, indexFreshness: freshness,
                refusal: RefusalReason.invalidIdentifier(details: reason).refusal()
            )
        }
        return nil
    }

    /// Refuse after definition resolution: SDK-owned or synthesized
    /// symbols. Returns the refusal plan, or nil to proceed.
    private func definitionRefusal(
        def: OccurrenceResult, usr: String, newName: String,
        generatedAt: String, freshness: IndexFreshness
    ) -> RenamePlan? {
        let oldName = def.symbolName
        if let reason = unrenameableReason(usr: usr, name: Self.baseName(of: oldName)) {
            return RenamePlan.refused(
                usr: usr, oldName: oldName, newName: newName,
                generatedAt: generatedAt, indexFreshness: freshness,
                refusal: reason.refusal()
            )
        }
        if Self.isGenerated(def.path) {
            return RenamePlan.refused(
                usr: usr, oldName: oldName, newName: newName,
                generatedAt: generatedAt, indexFreshness: freshness,
                refusal: RefusalReason.generatedSource(path: def.path).refusal()
            )
        }
        if isSDKPath(def.path) {
            return RenamePlan.refused(
                usr: usr, oldName: oldName, newName: newName,
                generatedAt: generatedAt, indexFreshness: freshness,
                refusal: RefusalReason.sdkSymbolRename(defPath: def.path).refusal()
            )
        }
        if def.path.isEmpty || def.line == 0 {
            return RenamePlan.refused(
                usr: usr, oldName: oldName, newName: newName,
                generatedAt: generatedAt, indexFreshness: freshness,
                refusal: RefusalReason.synthesizedSymbolNotRenameable.refusal()
            )
        }
        return nil
    }

    /// Why no plan can be made for a symbol by what it is: a name that is not
    /// written at its uses (`init`, `subscript`) or takes no identifier in its
    /// place (an operator), or a parameter, of whose uses the index holds some.
    private func unrenameableReason(usr: String, name: String) -> RefusalReason? {
        let kind = querier.occurrences(ofUSR: usr, roles: [.definition, .declaration]).first?.symbol.kind
        if let kind, Self.namesKnownToCompiler[name]?.contains(kind) == true {
            return .nameKnownToCompiler(name: name)
        }
        if SourceLines.uncheckable.contains(name) || !SourceLines.isIdentifier(name) {
            return .notAPlainIdentifier(name: name)
        }
        return kind == .parameter ? .localSymbol(name: name) : nil
    }

    /// Names the compiler looks for in a declaration of such a kind, without a
    /// protocol that requires them: of a result builder, a property wrapper, a
    /// string interpolation, `@dynamicCallable`, `@main` and `Codable`
    /// (swift: include/swift/AST/KnownIdentifiers.def).
    private static let namesKnownToCompiler: [String: Set<IndexSymbolKind>] = {
        let builders = [
            "buildBlock", "buildPartialBlock", "buildExpression", "buildOptional", "buildIf", "buildEither", "buildArray",
            "buildLimitedAvailability", "buildFinalResult"
        ]
        var names = Dictionary(uniqueKeysWithValues: (builders + ["main"]).map { ($0, Set([IndexSymbolKind.staticMethod, .classMethod])) })
        for name in ["callAsFunction", "dynamicallyCall", "appendInterpolation"] { names[name] = [.instanceMethod] }
        for name in ["wrappedValue", "projectedValue"] { names[name] = [.instanceProperty] }
        names["CodingKeys"] = [.enum, .struct, .typealias]
        return names
    }()

    /// Every symbol that is renamed with `usr`: what it overrides or
    /// implements, the overrides and implementations of those, a property's
    /// coding key or a key's property, and so on until
    /// none is new. `outsideProject` is one of them the project does not
    /// declare, whose name cannot change.
    private func overrideFamily(of usr: String) -> (usrs: [String], outsideProject: SymbolResult?) {
        var usrs = [usr]
        var visited: Set<String> = [usr]
        var next = 0
        while next < usrs.count {
            let overridden = querier.findOverridden(usr: usrs[next])
            if let outside = overridden.first(where: { $0.definitionPath.map(isSDKPath) ?? true }) {
                return (usrs, outside)
            }
            let related = overridden.map(\.usr) + querier.findOverrides(usr: usrs[next]).map(\.usr)
                + querier.codingCounterparts(of: usrs[next])
            usrs += related.filter { visited.insert($0).inserted }
            next += 1
        }
        return (usrs, nil)
    }

    /// Collect, dedupe, and order rename ranges for `usrs`. IndexStoreDB
    /// assigns separate USRs to overriding declarations, so each one's
    /// occurrences are visited independently.
    private func collectRanges(usrs: [String], oldName: String) -> [RenameRange] {
        let stored = Set(usrs.filter(querier.nameIsStored(usr:)))

        // Same role set as findRefs so the two tools stay consistent. A
        // macro's `$name` and `_name` keep their first character.
        let roles: SymbolRole = [.definition, .declaration, .reference, .call, .read, .write, .overrideOf]
        let marked = usrs.flatMap(querier.macroCompanions(ofProperty:))
        let occurrences = usrs.flatMap { querier.occurrences(ofUSR: $0, roles: roles) }.map { (occ: $0, mark: 0) }
            + marked.flatMap { querier.occurrences(ofUSR: $0, roles: roles) }.map { (occ: $0, mark: 1) }

        // Dedupe by (path, line, column) — matches findRefs semantics.
        var seen = Set<String>()
        var ranges: [RenameRange] = []
        for (occ, mark) in occurrences {
            guard !occ.location.isSystem else { continue }
            let (path, line) = (occ.location.path, occ.location.line)
            let column = mark > 0 ? occ.location.utf8Column + mark : sources.column(
                of: Self.baseName(of: occ.symbol.name), path: path, line: line, column: occ.location.utf8Column
            )
            let range = buildRange(
                occ: occ, column: column, isMarked: mark > 0, oldName: oldName, isStored: stored.contains(occ.symbol.usr)
            )
            // A use written `Self` follows the type by itself.
            if range.reasons.contains(.nameNotAtRange), !range.reasons.contains(.fileNewerThanUnit),
               sources.holds(name: "Self", path: path, line: line, column: column) == true {
                continue
            }
            // A row the compiler generated (`Self(...)`, a macro call, a class
            // that inherits an implementation) where the name is not written:
            // there is nothing to rename, unless the file has changed since.
            if occ.roles.contains(.implicit), range.reasons.contains(.nameNotAtRange),
               !range.reasons.contains(.fileNewerThanUnit) {
                continue
            }
            // A second row for `Signal` at the `nested` of `case Signal.nested`:
            // the index has the name that is written there.
            if range.reasons.contains(.nameNotAtRange), !range.reasons.contains(.fileNewerThanUnit),
               isOfAnother(path: path, line: line, column: column) {
                continue
            }
            guard seen.insert("\(path):\(line):\(column)").inserted else { continue }
            ranges.append(range)
        }

        ranges.sort(by: RenameRange.locationOrder)
        return ranges
    }

    /// Whether the index has, at a place that does not hold the name looked
    /// for, a symbol whose name does stand there.
    private func isOfAnother(path: String, line: Int, column: Int) -> Bool {
        querier.occurrences(inFile: path).contains {
            $0.location.line == line && $0.location.utf8Column == column && !$0.roles.contains(.implicit)
                && sources.holds(name: Self.baseName(of: $0.symbol.name), path: path, line: line, column: column) == true
        }
    }

    /// The labels of a struct's stored properties at the calls of its
    /// memberwise initializer, read in the source (`SwiftText`): the index
    /// does not always hold them. `allRead` is false when a call could not be
    /// followed to its end.
    private func memberwiseLabels(usrs: [String], name: String) -> (ranges: [RenameRange], allRead: Bool) {
        var ranges: [RenameRange] = []
        var allRead = true
        for call in usrs.flatMap(querier.memberwiseCalls(ofProperty:)) {
            let path = call.location.path
            let stale = isStale(path)
            guard let places = sources.labels(
                name, path: path, line: call.location.line, column: call.location.utf8Column
            ) else {
                allRead = false
                continue
            }
            ranges += places.map { place in
                RenameRange(
                    path: path, line: place.line, column: place.column,
                    endColumn: place.column + sources.writtenLength(of: name, path: path, line: place.line, column: place.column),
                    tier: stale ? .redStale : .greenIndexstore,
                    reasons: stale ? [.memberwiseLabel, .fileNewerThanUnit] : [.memberwiseLabel],
                    module: nil, source: .indexstore
                )
            }
        }
        return (ranges, allRead)
    }

    /// `ranges` and those of `others` at places it does not have, in order.
    static func merged(_ ranges: [RenameRange], _ others: [RenameRange]) -> [RenameRange] {
        var seen = Set(ranges.map(rangeKey))
        return (ranges + others.filter { seen.insert(rangeKey($0)).inserted }).sorted(by: RenameRange.locationOrder)
    }

    /// `column` is where the name starts, past a macro's mark (`$count`,
    /// `isMarked`) or a module selector.
    private func buildRange(
        occ: SymbolOccurrence, column: Int, isMarked: Bool, oldName: String, isStored: Bool
    ) -> RenameRange {
        let path = occ.location.path
        let line = occ.location.line

        // IndexStoreDB names methods as full selectors ("fetchUser(id:)");
        // the source identifier is just the base name. Strip the
        // argument-label suffix for range-end computation.
        let baseName = Self.baseName(of: occ.symbol.name.isEmpty || isMarked ? oldName : occ.symbol.name)

        // Range end: byte length of the identifier in UTF-8, its backticks
        // included. Unverified for a name that isn't a plain identifier,
        // which gets downgraded to yellow-disagreement.
        let endColumn = column + sources.writtenLength(of: baseName, path: path, line: line, column: column)
        let baseNameIsIdentifier = SourceLines.isIdentifier(baseName)

        var reasons = [kindOfUse(occ)]
        var tier: RenameTier = .greenIndexstore

        if !baseNameIsIdentifier {
            tier = .yellowDisagreement
            reasons.append(.rangeEndComputedUnverified)
        }

        // Swift imports `fetchWithID:` as `fetch(withID:)`, and `@objc(name)`
        // renames for Objective-C: the new name is not simply put in place of
        // the other language's.
        // An Objective-C enum's name is also what Swift leaves out of its
        // cases': `.dark` is `ShadeDark` of `Shade`.
        if baseName != Self.baseName(of: oldName)
            || (occ.roles.contains(.definition) && occ.symbol.kind == .enum && occ.symbol.usr.hasPrefix("c:@E@")) {
            tier = .yellowDisagreement
            reasons.append(.objcBridge)
        }

        // The new name here also changes what is written as data, unless the
        // case has a raw value of its own.
        if isStored, occ.roles.contains(.definition), !(occ.symbol.kind == .enumConstant
            && sources.isAssigned(path: path, line: line, column: endColumn)) {
            tier = .yellowDisagreement
            reasons.append(.nameIsStored)
        }

        // A file that changed after its unit, or a range whose line no
        // longer holds the old name, is not safe to edit as it stands: red
        // wins over every other tier. Green means the name was read there, so
        // a name that cannot be checked by text (an operator, init, subscript,
        // callAsFunction, a file that cannot be read) is yellow.
        let holds = sources.holds(name: baseName, path: path, line: line, column: column)
        if holds == nil {
            tier = .yellowDisagreement
            reasons.append(.nameNotChecked)
        }
        if isStale(path) {
            tier = .redStale
            reasons.append(.fileNewerThanUnit)
        }
        if Self.isGenerated(path) {
            tier = .redStale
            reasons.append(.generatedSource)
        }
        if holds == false {
            tier = .redStale
            reasons.append(.nameNotAtRange)
        }

        return RenameRange(
            path: path,
            line: line,
            column: column,
            endColumn: endColumn,
            tier: tier,
            reasons: reasons,
            module: nil,
            source: .indexstore
        )
    }

    /// What the occurrence is: a range's first reason. IndexStoreDB uses
    /// .overrideOf for BOTH subclass overrides and protocol-witness
    /// declarations — told apart by the overridden symbol's enclosing kind (see
    /// Queries.findConformances for the authoritative witness pattern).
    private func kindOfUse(_ occ: SymbolOccurrence) -> RenameReason {
        if occ.roles.contains(.overrideOf) {
            return isProtocolWitness(occ) ? .conformanceWitness : .override
        }
        return occ.roles.contains(.extendedBy) ? .extensionMember : .directReference
    }

    /// The name as it is written, without a function's labels ("fetchUser(id:)"
    /// → "fetchUser") or a selector's further parts ("save:completion:" →
    /// "save"). Any other name is returned unchanged.
    static func baseName(of name: String) -> String {
        guard let end = name.firstIndex(where: { $0 == "(" || $0 == ":" }), end != name.startIndex else { return name }
        return String(name[..<end])
    }

    /// True when an `.overrideOf` occurrence is a protocol-conformance
    /// witness rather than a subclass override. Walks the overridden
    /// symbol's definition and checks whether its enclosing type is a
    /// protocol — the same signal `Queries.findConformances` uses.
    private func isProtocolWitness(_ occ: SymbolOccurrence) -> Bool {
        for relation in occ.relations where relation.roles.contains(.overrideOf) {
            let overriddenUSR = relation.symbol.usr
            let defs = querier.occurrences(ofUSR: overriddenUSR, roles: [.definition])
            for def in defs {
                for parent in def.relations where parent.roles.contains(.childOf) {
                    if parent.symbol.kind == .protocol {
                        return true
                    }
                }
            }
        }
        return false
    }

    // MARK: - Reconciliation

    /// Merge an indexstore-only plan with sourcekit-lsp locations:
    ///
    ///   • indexstore ∩ LSP agree            → green-verified
    ///   • indexstore only (LSP didn't see)  → yellow-disagreement (source=indexstore)
    ///   • LSP only (indexstore didn't see)  → yellow-lsp-only (source=sourcekit-lsp)
    ///   • red-stale ranges stay red-stale, and unchecked names yellow
    ///
    /// URIs are realpath-normalized on both sides so `/private/var/...`
    /// matches `/var/...`. An empty `lspLocations` array with
    /// `lspConsulted: false` returns the plan with a warnings entry so
    /// the caller can tell "we didn't ask LSP" from "LSP answered with
    /// nothing."
    static func reconcile(
        _ plan: RenamePlan,
        with lspLocations: [LSPRefLocation],
        lspConsulted: Bool = true
    ) -> RenamePlan {
        // Pass-through when LSP wasn't available: add a warning so
        // consumers know the green-indexstore tiers aren't verified.
        guard lspConsulted else { return unreconciledPlan(plan) }

        let sources = SourceLines()
        let lspKeys = Set(lspLocations.map { lspKey($0, sources) })
        let indexstoreKeys = Set(plan.ranges.map(rangeKey))
        let combined = (upgradedRanges(plan.ranges, lspKeys: lspKeys)
            + lspOnlyRanges(lspLocations, name: baseName(of: plan.oldName), indexstoreKeys: indexstoreKeys, sources: sources))
            .sorted(by: RenameRange.locationOrder)

        var warnings = plan.warnings
        if lspLocations.isEmpty, !warnings.contains(.reconciliationEmpty) {
            warnings.append(.reconciliationEmpty)
        }

        return plan.replacingRanges(combined, warnings: warnings)
    }

    /// Pass-through copy with a `.reconciliationUnavailable` warning,
    /// used when sourcekit-lsp was never consulted.
    private static func unreconciledPlan(_ plan: RenamePlan) -> RenamePlan {
        var updated = plan.warnings
        if !updated.contains(.reconciliationUnavailable) {
            updated.append(.reconciliationUnavailable)
        }
        return plan.replacingWarnings(updated)
    }

    /// URIs are realpath-normalized on both sides so `/private/var/...`
    /// matches `/var/...`.
    private static func realpath(_ path: String) -> String {
        (path as NSString).resolvingSymlinksInPath
    }

    // LSP: 0-indexed line + utf16 character. IndexStoreDB: 1-indexed line
    // + utf8 column, which a plan's ranges use throughout.
    private static func lspKey(_ loc: LSPRefLocation, _ sources: SourceLines) -> String {
        let column = sources.utf8Column(path: loc.path, line: loc.line + 1, utf16Offset: loc.character)
        return "\(realpath(loc.path)):\(loc.line + 1):\(column)"
    }

    private static func rangeKey(_ range: RenameRange) -> String {
        "\(realpath(range.path)):\(range.line):\(range.column)"
    }

    /// Upgrade tiers for ranges that also appear in LSP output.
    private static func upgradedRanges(
        _ ranges: [RenameRange], lspKeys: Set<String>
    ) -> [RenameRange] {
        ranges.map { range in
            // LSP agrees on where a use is; what made a range yellow or red
            // (its text, a stored name) is not its to clear.
            if range.tier != .greenIndexstore, range.tier != .greenVerified {
                return range
            }
            if lspKeys.contains(rangeKey(range)) {
                return range.withTier(.greenVerified)
            }
            // Empty LSP response: don't downgrade individual ranges;
            // surfaced as degraded via the top-level warning path instead.
            if lspKeys.isEmpty {
                return range
            }
            // `.lspDidNotEcho`, not `.sourcekitLspOnly`: this range is from
            // indexstore and LSP failed to echo it. The inverse reason
            // would read backwards to JSON consumers.
            return range.withTier(.yellowDisagreement).withReasonsMerged([.lspDidNotEcho])
        }
    }

    /// LSP-only ranges (occurrences LSP found that indexstore didn't).
    /// These commonly surface macro-generated call sites. One where the name
    /// is not written (`Self`, the end of a macro's expansion) is left out.
    private static func lspOnlyRanges(
        _ lspLocations: [LSPRefLocation], name: String, indexstoreKeys: Set<String>, sources: SourceLines
    ) -> [RenameRange] {
        lspLocations
            .filter { !indexstoreKeys.contains(lspKey($0, sources)) }
            .compactMap { loc in
                let column = sources.utf8Column(path: loc.path, line: loc.line + 1, utf16Offset: loc.character)
                guard sources.holds(name: name, path: loc.path, line: loc.line + 1, column: column) != false else { return nil }
                return RenameRange(
                    path: loc.path,
                    line: loc.line + 1,
                    column: column,
                    endColumn: column + sources.writtenLength(of: name, path: loc.path, line: loc.line + 1, column: column),
                    tier: .yellowLspOnly,
                    reasons: [.sourcekitLspOnly, .macroAdjacent],
                    module: nil,
                    source: .sourcekitLsp
                )
            }
    }

    /// A file the build writes, and writes again: an edit there does not last.
    static func isGenerated(_ path: String) -> Bool {
        path.contains("/DerivedSources/")
    }

    private func isSDKPath(_ path: String) -> Bool {
        return RenamePlanner.isSDKPath(path)
    }

    /// Heuristic match for Xcode toolchain / SDK / user-toolchain paths.
    /// Internal so tests can exercise the classification without
    /// arranging a real SDK-resolved USR. Covers the common cases;
    /// LSP-backed reconciliation refines borderline results.
    static func isSDKPath(_ path: String) -> Bool {
        let prefixes = [
            "/Applications/Xcode.app/",
            "/Applications/Xcode-beta.app/",
            "/Library/Developer/CommandLineTools/"
        ]
        let infixes = [
            "/XcodeDefault.xctoolchain/",
            "/usr/lib/swift/",
            "/.sdk/",
            // User-installed toolchains — swift.org installer drops
            // these under ~/Library/Developer/Toolchains; swiftly
            // manages its own toolchain tree under ~/.swiftly.
            "/Library/Developer/Toolchains/",
            "/.swiftly/toolchains/"
        ]
        if prefixes.contains(where: path.hasPrefix) {
            return true
        }
        if infixes.contains(where: path.contains) {
            return true
        }
        return false
    }
}

// MARK: - Plan + range value types (Codable for JSON emission)

struct RenamePlan: Codable {
    let usr: String
    let oldName: String
    let newName: String
    let generatedAt: String
    let indexFreshness: IndexFreshness
    let ranges: [RenameRange]
    let summary: PlanSummary
    let refusal: Refusal?
    let warnings: [RenameWarning]
    /// True when `ranges` has been capped below the caller's
    /// `maxRanges`. `summary` still counts every range the planner
    /// produced; consumers driving Edit calls need to re-invoke with a
    /// larger cap to see the rest.
    let truncated: Bool

    init(
        usr: String,
        oldName: String,
        newName: String,
        generatedAt: String,
        indexFreshness: IndexFreshness,
        ranges: [RenameRange],
        summary: PlanSummary,
        refusal: Refusal?,
        warnings: [RenameWarning],
        truncated: Bool = false
    ) {
        self.usr = usr
        self.oldName = oldName
        self.newName = newName
        self.generatedAt = generatedAt
        self.indexFreshness = indexFreshness
        self.ranges = ranges
        self.summary = summary
        self.refusal = refusal
        self.warnings = warnings
        self.truncated = truncated
    }

    static func refused(
        usr: String,
        oldName: String = "",
        newName: String,
        generatedAt: String,
        indexFreshness: IndexFreshness,
        refusal: Refusal
    ) -> RenamePlan {
        RenamePlan(
            usr: usr,
            oldName: oldName,
            newName: newName,
            generatedAt: generatedAt,
            indexFreshness: indexFreshness,
            ranges: [],
            summary: .zero,
            refusal: refusal,
            warnings: []
        )
    }

    /// Return a copy with `ranges` (and recomputed `summary`) replaced —
    /// used by reconciliation to emit the merged range set.
    func replacingRanges(_ newRanges: [RenameRange], warnings newWarnings: [RenameWarning]) -> RenamePlan {
        RenamePlan(
            usr: usr,
            oldName: oldName,
            newName: newName,
            generatedAt: generatedAt,
            indexFreshness: indexFreshness,
            ranges: newRanges,
            summary: PlanSummary.counting(newRanges),
            refusal: refusal,
            warnings: newWarnings,
            truncated: truncated
        )
    }

    /// Return a copy with only `warnings` replaced.
    func replacingWarnings(_ newWarnings: [RenameWarning]) -> RenamePlan {
        RenamePlan(
            usr: usr,
            oldName: oldName,
            newName: newName,
            generatedAt: generatedAt,
            indexFreshness: indexFreshness,
            ranges: ranges,
            summary: summary,
            refusal: refusal,
            warnings: newWarnings,
            truncated: truncated
        )
    }

    /// Return a copy of this plan with `ranges` capped at `limit`.
    /// Leaves `summary` untouched so consumers see the real totals.
    func capped(at limit: Int) -> RenamePlan {
        guard ranges.count > limit else { return self }
        return RenamePlan(
            usr: usr,
            oldName: oldName,
            newName: newName,
            generatedAt: generatedAt,
            indexFreshness: indexFreshness,
            ranges: Array(ranges.prefix(limit)),
            summary: summary,
            refusal: refusal,
            warnings: warnings,
            truncated: true
        )
    }
}

struct IndexFreshness: Codable {
    /// Files among the plan's ranges that changed after the index last read
    /// them; their ranges are red with `file_newer_than_unit`.
    let staleFiles: Int
}

/// `column` and `endColumn` are 1-indexed UTF-8 byte columns, whichever
/// source the range is from; sourcekit-lsp's UTF-16 offsets are converted.
/// The range covers a name's backticks, so the new name replaces it whole.
struct RenameRange: Codable {
    let path: String
    let line: Int
    let column: Int
    let endColumn: Int
    let tier: RenameTier
    let reasons: [RenameReason]
    let module: String?
    let source: OccurrenceSource

    /// Stable ordering for plan output: by path, then line, then column.
    static func locationOrder(_ lhs: RenameRange, _ rhs: RenameRange) -> Bool {
        if lhs.path != rhs.path {
            return lhs.path < rhs.path
        }
        if lhs.line != rhs.line {
            return lhs.line < rhs.line
        }
        return lhs.column < rhs.column
    }

    /// Returns a copy with `tier` replaced. Used during reconciliation.
    func withTier(_ tier: RenameTier) -> RenameRange {
        RenameRange(
            path: path, line: line, column: column, endColumn: endColumn,
            tier: tier, reasons: reasons, module: module, source: source
        )
    }

    /// Returns a copy with `newReasons` appended (deduped), preserving
    /// original order. Used during reconciliation to annotate
    /// indexstore-only ranges that LSP disagreed with.
    func withReasonsMerged(_ newReasons: [RenameReason]) -> RenameRange {
        var merged = reasons
        for reason in newReasons where !merged.contains(reason) {
            merged.append(reason)
        }
        return RenameRange(
            path: path, line: line, column: column, endColumn: endColumn,
            tier: tier, reasons: merged, module: module, source: source
        )
    }
}

/// Minimal LSP-location shape for reconciliation. Kept separate from
/// LanguageServerProtocol.Location so RenamePlanner compiles without
/// importing the LSP types (handy for unit tests that hand-craft
/// locations without touching the LSP package).
struct LSPRefLocation {
    let path: String
    let line: Int // 0-indexed (LSP convention)
    let character: Int // 0-indexed character in the line
    let endLine: Int
    let endCharacter: Int
}

enum RenameTier: String, Codable {
    case greenVerified = "green-verified"
    case greenIndexstore = "green-indexstore"
    case yellowDisagreement = "yellow-disagreement"
    case yellowLspOnly = "yellow-lsp-only"
    case redStale = "red-stale"
}

/// Typed codes for the `warnings` field on a plan. Keeping the raw
/// values in sync with docs/tools-reference.md#Warnings is a
/// compile-time contract now that `RenamePlan.warnings` is
/// `[RenameWarning]` instead of `[String]`.
enum RenameWarning: String, Codable, Equatable {
    case reconciliationUnavailable = "reconciliation_unavailable"
    case reconciliationEmpty = "reconciliation_empty"
    case workspaceRootUnresolved = "workspace_root_unresolved"
    case sourcekitLspNotFound = "sourcekit_lsp_not_found"
    case sourcekitLspBinaryNotExecutable = "sourcekit_lsp_binary_not_executable"
    case sourcekitLspLaunchFailed = "sourcekit_lsp_launch_failed"
    case sourcekitLspTimeout = "sourcekit_lsp_timeout"
    case sourcekitLspNotRunning = "sourcekit_lsp_not_running"
    case sourcekitLspProcessTerminated = "sourcekit_lsp_process_terminated"
    case sourcekitLspProtocolError = "sourcekit_lsp_protocol_error"
    case sourcekitLspError = "sourcekit_lsp_error"
    case sourcekitLspNeedsCompileCommands = "sourcekit_lsp_needs_compile_commands"
    case compileCommandsMissing = "compile_commands_missing"
    case lspFileReadFailed = "lsp_file_read_failed"
    /// The old name appears in Swift files the index has no unit for; the
    /// plan cannot include uses there.
    case usesOutsideIndex = "uses_outside_index"
    /// A call of the memberwise initializer could not be read to its end, so
    /// the property's label there may be missing from the plan.
    case callLabelsNotRead = "call_labels_not_read"
}

enum RenameReason: String, Codable {
    case directReference = "direct_reference"
    case override
    case conformanceWitness = "conformance_witness"
    case extensionMember = "extension_member"
    case memberwiseLabel = "memberwise_label"
    case nameIsStored = "name_is_stored"
    case notInIndex = "not_in_index"
    case generatedSource = "generated_source"
    case objcBridge = "objc_bridge"
    case macroAdjacent = "macro_adjacent"
    case sourcekitLspOnly = "sourcekit_lsp_only"
    case lspDidNotEcho = "lsp_did_not_echo"
    case fileNewerThanUnit = "file_newer_than_unit"
    case nameNotAtRange = "name_not_at_range"
    case nameNotChecked = "name_not_checked"
    case sdkSymbol = "sdk_symbol"
    case rangeEndComputedUnverified = "range_end_computed_unverified"
    case compileCommandsMissing = "compile_commands_missing"
    case synthesizedSymbol = "synthesized_symbol"
}

enum OccurrenceSource: String, Codable {
    case indexstore
    case sourcekitLsp = "sourcekit-lsp"
    case sourcekitLspTimeout = "sourcekit-lsp-timeout"
    case text
}

struct PlanSummary: Codable {
    let greenVerified: Int
    let greenIndexstore: Int
    let yellowDisagreement: Int
    let yellowLspOnly: Int
    let redStale: Int

    static let zero = PlanSummary(
        greenVerified: 0, greenIndexstore: 0,
        yellowDisagreement: 0, yellowLspOnly: 0, redStale: 0
    )

    static func counting(_ ranges: [RenameRange]) -> PlanSummary {
        var verified = 0, indexstore = 0, disagreement = 0, lspOnly = 0, stale = 0
        for range in ranges {
            switch range.tier {
            case .greenVerified: verified += 1
            case .greenIndexstore: indexstore += 1
            case .yellowDisagreement: disagreement += 1
            case .yellowLspOnly: lspOnly += 1
            case .redStale: stale += 1
            }
        }
        return PlanSummary(
            greenVerified: verified,
            greenIndexstore: indexstore,
            yellowDisagreement: disagreement,
            yellowLspOnly: lspOnly,
            redStale: stale
        )
    }

    enum CodingKeys: String, CodingKey {
        case greenVerified = "green_verified"
        case greenIndexstore = "green_indexstore"
        case yellowDisagreement = "yellow_disagreement"
        case yellowLspOnly = "yellow_lsp_only"
        case redStale = "red_stale"
    }
}

// MARK: - Identifier validation

enum IdentifierValidator {
    /// Swift keywords that cannot be used as plain identifiers.
    /// Contextual keywords (async, await, throws) are admissible as names
    /// with backticks; we reject them here to avoid surprising the user.
    private static let keywords: Set<String> = [
        "associatedtype", "class", "deinit", "enum", "extension",
        "fileprivate", "func", "import", "init", "inout", "internal",
        "let", "open", "operator", "private", "precedencegroup",
        "protocol", "public", "rethrows", "static", "struct", "subscript",
        "typealias", "var",
        "break", "case", "catch", "continue", "default", "defer", "do",
        "else", "fallthrough", "for", "guard", "if", "in", "repeat",
        "return", "switch", "throw", "throws", "try", "while",
        "Any", "as", "await", "false", "is", "nil", "self", "Self",
        "super", "true"
    ]

    /// Returns nil if `name` is a valid Swift identifier for rename use,
    /// otherwise a short human-readable reason suitable for the refusal
    /// message.
    static func validate(_ name: String) -> String? {
        if name.isEmpty {
            return "empty identifier"
        }
        if keywords.contains(name) {
            return "'\(name)' is a Swift keyword"
        }

        guard let first = name.unicodeScalars.first else { return "empty identifier" }
        let letters = CharacterSet.letters
        let digits = CharacterSet.decimalDigits

        if !(letters.contains(first) || first == "_") {
            return "identifier must start with a letter or underscore, got '\(name.prefix(1))'"
        }

        for scalar in name.unicodeScalars.dropFirst() {
            let valid = letters.contains(scalar) || digits.contains(scalar) || scalar == "_"
            if !valid {
                return "'\(scalar)' is not valid in an identifier"
            }
        }

        return nil
    }
}
