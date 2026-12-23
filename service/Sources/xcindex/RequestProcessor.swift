import Foundation
import LanguageServerProtocol

/// Routes decoded requests to the appropriate query function.
///
/// Keeps an open `IndexQuerier` cached by store path so repeated queries
/// against the same project don't re-open the database each time. For
/// `planRename` requests also keeps an LSP subprocess cached per
/// (realpath-normalized) workspace root so the sourcekit-lsp spawn +
/// initialize handshake is paid once per session.
actor RequestProcessor {
    private var querierCache: [String: IndexQuerier] = [:]
    private var lspClientCache: [String: LSPClient] = [:]
    /// The session's folder, from the launch-time warm-up: named in the error
    /// when a call passes no project, never used in its place.
    private var sessionDirectory: String?

    /// Test hook: when non-nil, `lspClient(for:)` launches this binary
    /// instead of the auto-discovered sourcekit-lsp. Avoids relying on
    /// process-global `SOURCEKIT_LSP_PATH` mutation, which would leak
    /// across Swift Testing suites running in parallel.
    var lspBinaryOverrideForTesting: URL?

    func handle(_ request: Request) async -> Response {
        switch request.op {
        case "findRefs":
            return await handleFindRefs(request)
        case "findSymbol":
            return await handleFindSymbol(request)
        case "findDefinition":
            return await handleFindDefinition(request)
        case "findOverrides":
            return await handleFindOverrides(request)
        case "findConformances":
            return await handleFindConformances(request)
        case "blastRadius":
            return await handleBlastRadius(request)
        case "status":
            return await handleStatus(request)
        case "planRename":
            return await handlePlanRename(request)
        default:
            return Response(error: "Unknown op '\(request.op)'")
        }
    }

    // MARK: - findRefs

    private func handleFindRefs(_ request: Request) async -> Response {
        let usr = request.usr.flatMap { $0.isEmpty ? nil : $0 }
        let symbolName = request.symbolName.flatMap { $0.isEmpty ? nil : $0 }
        guard usr != nil || symbolName != nil else {
            return Response(error: "findRefs requires 'symbolName' or 'usr'")
        }
        do {
            let querier = try await makeQuerier(request)
            let asked = usr.map { AskedUSRs(all: [$0], exact: [$0], sdkLeftOut: nil) }
                ?? querier.usrs(asked: symbolName ?? "")
            // The rows of the symbols named exactly as asked come first, so a
            // bare name's functions, matched by their labels, never push a
            // property of that name (or ObjC's `init`) past the rows shown.
            let rows = querier.findRefs(usrs: asked.all, first: asked.exact)
            let occurrences = rows.filter { asked.exact.contains($0.usr) } + rows.filter { !asked.exact.contains($0.usr) }
            var found = Self.naming(stale: querier, Response(occurrences: occurrences))
            found.sdkFunctionsLeftOut = asked.sdkLeftOut
            // Name each symbol in the answer, so rows of same-named symbols
            // can be told apart.
            found.symbols = Set(occurrences.map(\.usr)).sorted().compactMap { querier.symbolSummary(usr: $0) }
            if let symbol = found.symbols?.first, found.symbols?.count == 1,
               let root = Coverage.projectRoot(projectPath: request.projectPath, storePath: querier.storePath) {
                // A file with no unit is named by the note on those.
                found.unindexedUses = UnindexedUses.places(of: symbol.usr, named: symbol.name, querier: querier, root: root)
                    .filter { querier.fileState($0.path) != .noUnit }
                    .map { "\(Coverage.relative($0.path, to: root)):\($0.line):\($0.column)" }
            }
            return Self.covering(
                found, querier: querier, request: request, name: symbolName ?? occurrences.first?.symbolName
            )
        } catch {
            return Response(error: error.localizedDescription)
        }
    }

    // MARK: - findSymbol

    private func handleFindSymbol(_ request: Request) async -> Response {
        guard let symbolName = request.symbolName, !symbolName.isEmpty else {
            return Response(error: "findSymbol requires 'symbolName'")
        }
        do {
            let querier = try await makeQuerier(request)
            let answer = querier.findSymbolAnswer(symbolName: symbolName)
            var response = Response(symbols: answer.symbols)
            response.sdkFunctionsLeftOut = answer.sdkLeftOut
            return response
        } catch {
            return Response(error: error.localizedDescription)
        }
    }

    // MARK: - findDefinition

    private func handleFindDefinition(_ request: Request) async -> Response {
        guard let usr = request.usr, !usr.isEmpty else {
            return Response(error: "findDefinition requires 'usr'")
        }
        do {
            let querier = try await makeQuerier(request)
            let found = querier.findDefinition(usr: usr).map { [$0] } ?? []
            let named = Self.naming(stale: querier, Response(occurrences: found))
            return Self.covering(named, querier: querier, request: request, name: found.first?.symbolName)
        } catch {
            return Response(error: error.localizedDescription)
        }
    }

    // MARK: - findOverrides

    private func handleFindOverrides(_ request: Request) async -> Response {
        guard let usr = request.usr, !usr.isEmpty else {
            return Response(error: "findOverrides requires 'usr'")
        }
        do {
            let querier = try await makeQuerier(request)
            let found = querier.findOverrides(usr: usr)
            let overridden = querier.findOverridden(usr: usr)
            var named = Self.naming(stale: querier, Response(occurrences: found))
            named.overridden = overridden
            let name = found.first?.symbolName ?? overridden.first?.name
            return Self.covering(named, querier: querier, request: request, name: name)
        } catch {
            return Response(error: error.localizedDescription)
        }
    }

    // MARK: - findConformances

    private func handleFindConformances(_ request: Request) async -> Response {
        guard let usr = request.usr, !usr.isEmpty else {
            return Response(error: "findConformances requires 'usr'")
        }
        do {
            let querier = try await makeQuerier(request)
            let found = querier.findConformances(usr: usr)
            let named = Self.naming(stale: querier, Response(occurrences: found))
            return Self.covering(named, querier: querier, request: request, name: found.first?.symbolName)
        } catch {
            return Response(error: error.localizedDescription)
        }
    }

    // MARK: - blastRadius

    private func handleBlastRadius(_ request: Request) async -> Response {
        guard let filePath = request.filePath, !filePath.isEmpty else {
            return Response(error: "blastRadius requires 'filePath'")
        }
        do {
            let querier = try await makeQuerier(request)
            let radius = querier.blastRadius(filePath: filePath)
            var response = Response(blastRadius: radius)
            Self.markStale(&response, querier: querier, among: [filePath] + radius.affectedFiles)
            response.askedFileState = "\(querier.fileState(filePath))"
            if let root = Coverage.projectRoot(projectPath: request.projectPath, storePath: querier.storePath) {
                response.uncoveredFiles = querier.uncoveredSources(under: root).map { Coverage.relative($0, to: root) }
                response.askedFileElsewhere = Coverage.elsewhere(filePath, root: root)
            }
            return response
        } catch {
            return Response(error: error.localizedDescription)
        }
    }

    // MARK: - status

    private func handleStatus(_ request: Request) async -> Response {
        do {
            let storePath = try DerivedDataLocator.indexStorePath(
                projectPath: request.projectPath,
                indexStorePath: request.indexStorePath,
                sessionDirectory: sessionDirectory
            )
            let querier = try await querierForStore(storePath, projectPath: request.projectPath)
            var status = querier.status(storePath: storePath)
            status.additionalStores = querier.stores.dropFirst().map(\.path)
            status.staleRebuiltByPackage = status.staleFiles.filter(querier.rebuiltByPackageOnly)
            let root = Coverage.projectRoot(projectPath: request.projectPath, storePath: storePath)
            status.otherPlatformFiles = querier.otherPlatformFiles(under: root).map { path in
                root.map { Coverage.relative(path, to: $0) } ?? path
            }
            if let root {
                status.projectRoot = root
                status.uncoveredFiles = querier.uncoveredSources(under: root).map { Coverage.relative($0, to: root) }
            }
            return Response(status: status)
        } catch {
            // Surface the real failure rather than a synthetic "fresh
            // empty index": a broken store, missing libIndexStore, or
            // a permissions error would otherwise render identically
            // to a project with zero edits.
            return Response(error: error.localizedDescription)
        }
    }

    /// `response` with the files its occurrences name that changed after
    /// the index last read them.
    private static func naming(stale querier: IndexQuerier, _ response: Response) -> Response {
        var named = response
        markStale(&named, querier: querier, among: (response.occurrences ?? []).map(\.path))
        return named
    }

    /// Set the stale files among `paths`, and which of them only a package's
    /// own build re-indexes.
    private static func markStale(_ response: inout Response, querier: IndexQuerier, among paths: [String]) {
        let stale = querier.staleFiles(among: paths)
        response.staleFiles = stale
        response.staleRebuiltByPackage = stale.filter(querier.rebuiltByPackageOnly)
    }

    /// `response` with the files that mention `name` where its uses may be
    /// missing from the answer: files whose code for another platform the
    /// index has not read since they changed, and, when a project root is
    /// known, files the index has no unit for.
    private static func covering(
        _ response: Response, querier: IndexQuerier, request: Request, name: String?
    ) -> Response {
        guard let name, case let base = RenamePlanner.baseName(of: name), !base.isEmpty else { return response }
        let root = Coverage.projectRoot(projectPath: request.projectPath, storePath: querier.storePath)
        let shown: (String) -> String = { path in root.map { Coverage.relative(path, to: $0) } ?? path }
        var covered = response
        let otherPlatform = querier.otherPlatformFiles(under: root, mentioning: base)
        if !otherPlatform.isEmpty {
            covered.otherPlatformFiles = otherPlatform.map(shown)
            covered.uncoveredName = base
        }
        if let root {
            let mentioning = Coverage.files(querier.uncoveredSources(under: root), mentioning: base)
            if !mentioning.isEmpty {
                covered.uncoveredFiles = mentioning.map(shown)
                covered.uncoveredName = base
            }
        }
        return covered
    }

    // MARK: - planRename

    private func handlePlanRename(_ request: Request) async -> Response {
        guard let usr = request.usr, !usr.isEmpty else {
            return Response(error: "planRename requires 'usr'")
        }
        guard let newName = request.newName, !newName.isEmpty else {
            return Response(error: "planRename requires 'newName'")
        }
        do {
            let querier = try await makeQuerier(request)
            let planner = RenamePlanner(querier: querier, isStale: { querier.fileState($0) == .stale })
            let indexstorePlan = planner.plan(usr: usr, newName: newName)

            // Refusals and empty plans skip LSP — reconciliation adds
            // nothing when there's nothing to verify.
            if indexstorePlan.refusal != nil || indexstorePlan.ranges.isEmpty {
                return Response(renamePlan: indexstorePlan)
            }
            let staleInPlan = querier.staleFiles(among: indexstorePlan.ranges.map(\.path))

            let reconciled = await reconcileWithLSP(
                plan: indexstorePlan,
                usr: usr,
                request: request,
                querier: querier
            )
            let root = Coverage.projectRoot(projectPath: request.projectPath, storePath: querier.storePath)
            let whole = UnindexedUses.adding(to: reconciled, querier: querier, root: root, sources: planner.sources)
            var response = Self.covering(
                Response(renamePlan: whole), querier: querier, request: request, name: whole.oldName
            )
            if response.uncoveredFiles != nil || response.otherPlatformFiles != nil {
                response.renamePlan = withWarnings(whole, appending: [.usesOutsideIndex])
            }
            response.staleFiles = staleInPlan
            response.staleRebuiltByPackage = staleInPlan.filter(querier.rebuiltByPackageOnly)
            return response
        } catch {
            return Response(error: error.localizedDescription)
        }
    }
}

// MARK: - LSP reconciliation

extension RequestProcessor {
    /// Resolves the workspace, lazily spawns sourcekit-lsp if needed,
    /// and reconciles the indexstore-only plan with the server's
    /// `textDocument/references` response. Every failure mode adds a
    /// specific diagnostic warning so callers can remediate rather
    /// than guess why the plan wasn't LSP-verified. See
    /// `diagnoseLSPError(_:)` for the full taxonomy.
    private func reconcileWithLSP(
        plan: RenamePlan,
        usr: String,
        request: Request,
        querier: IndexQuerier
    ) async -> RenamePlan {
        guard let def = querier.findDefinition(usr: usr) else {
            return plan
        }

        guard let workspaceRoot = deriveWorkspaceRoot(request: request) else {
            return withWarnings(
                RenamePlanner.reconcile(plan, with: [], lspConsulted: false),
                appending: [.workspaceRootUnresolved]
            )
        }

        let diagnostics = WorkspaceDiagnostics(root: workspaceRoot)
        var projectWarnings: [RenameWarning] = []
        if diagnostics.isXcodeProject, !diagnostics.hasBuildServerBridge {
            projectWarnings.append(.compileCommandsMissing)
        }

        let client: LSPClient
        do {
            client = try await lspClient(for: workspaceRoot)
        } catch {
            let (code, stderrLine) = Self.diagnoseLSPError(error, phase: "launch")
            FileHandle.standardError.write(Data(
                "xcindex-lsp: skipping reconciliation — \(stderrLine)\n".utf8
            ))
            return withWarnings(
                RenamePlanner.reconcile(plan, with: [], lspConsulted: false),
                appending: projectWarnings + [code]
            )
        }

        do {
            let lspRefs = try await queryReferences(
                client: client, workspaceRoot: workspaceRoot, def: def
            )
            var extras = projectWarnings
            // Empty-from-Xcode-project is the classic "no build context"
            // case — point the user at xcode-build-server.
            if lspRefs.isEmpty, diagnostics.isXcodeProject, !diagnostics.hasBuildServerBridge {
                extras.append(.sourcekitLspNeedsCompileCommands)
            }
            let reconciled = RenamePlanner.reconcile(plan, with: lspRefs, lspConsulted: true)
            return withWarnings(reconciled, appending: extras)
        } catch {
            let (code, stderrLine) = Self.diagnoseLSPError(error, phase: "references")
            FileHandle.standardError.write(Data(
                "xcindex-lsp: \(stderrLine)\n".utf8
            ))
            return withWarnings(
                RenamePlanner.reconcile(plan, with: [], lspConsulted: false),
                appending: projectWarnings + [code]
            )
        }
    }

    /// Run `textDocument/references` for the symbol at `def` and map the
    /// LSP locations into `LSPRefLocation`. Evicts a dead client from the
    /// cache before rethrowing so the next planRename re-launches.
    private func queryReferences(
        client: LSPClient, workspaceRoot: URL, def: OccurrenceResult
    ) async throws -> [LSPRefLocation] {
        // IndexStoreDB is 1-indexed UTF-8; LSP is 0-indexed UTF-16.
        let position = Position(
            line: def.line - 1,
            utf16index: SourceLines().utf16Offset(path: def.path, line: def.line, utf8Column: def.column)
        )
        let fileURL = URL(fileURLWithPath: def.path)
        let locations: [Location]
        do {
            locations = try await client.references(fileURL: fileURL, position: position)
        } catch {
            // A dead child or shut-down client must be dropped from the
            // cache so the next planRename re-launches instead of getting
            // the same corpse back. Probe liveness rather than the error
            // taxonomy: a transient timeout on a healthy client leaves
            // `isAlive` true and the cache intact.
            if await !client.isAlive {
                evictLSPClient(for: workspaceRoot)
            }
            throw error
        }

        return locations.compactMap { loc -> LSPRefLocation? in
            guard let path = loc.uri.fileURL?.path else { return nil }
            return LSPRefLocation(
                path: path,
                line: loc.range.lowerBound.line,
                character: loc.range.lowerBound.utf16index,
                endLine: loc.range.upperBound.line,
                endCharacter: loc.range.upperBound.utf16index
            )
        }
    }

    /// Maps an error raised by `LSPClient.launch(...)` or
    /// `LSPClient.references(...)` to:
    ///   * the warning code appended to the plan (one per failure mode)
    ///   * the stderr line written alongside the response so callers
    ///     can correlate the warning to the underlying failure
    ///
    /// Exhaustive over `LSPClientError`; unrecognized errors fall
    /// through to the `sourcekit_lsp_error` catch-all. Adding a new
    /// `LSPClientError` case without handling it here triggers a
    /// compiler warning — keep the taxonomy honest.
    ///
    /// Internal for unit-test coverage of the taxonomy mapping.
    static func diagnoseLSPError(_ error: Error, phase: String) -> (code: RenameWarning, stderr: String) {
        if let lspError = error as? LSPClientError {
            switch lspError {
            case .binaryNotFound:
                return (.sourcekitLspNotFound, "binary not found: \(lspError.localizedDescription)")
            case .binaryNotExecutable(let path):
                // Distinct code from `.sourcekitLspNotFound`: the user
                // has a path set, it just lacks the exec bit. The
                // remediation is `chmod +x`, not reinstalling.
                return (.sourcekitLspBinaryNotExecutable, "binary not executable at \(path); run `chmod +x \(path)`")
            case .initializeTimeout:
                return (.sourcekitLspLaunchFailed, "initialize timed out during \(phase)")
            case .referencesTimeout:
                return (.sourcekitLspTimeout, "references query timed out")
            case .notRunning:
                return (.sourcekitLspNotRunning, "client already shut down during \(phase)")
            case .processTerminated:
                return (.sourcekitLspProcessTerminated, "child process exited during \(phase)")
            case .fileReadFailed(let path, let underlying):
                return (.lspFileReadFailed, "file read failed for \(path) during \(phase): \(underlying)")
            case .protocolError(let detail):
                return (.sourcekitLspProtocolError, "protocol error during \(phase): \(detail)")
            }
        }
        return (
            .sourcekitLspError,
            "unexpected error during \(phase) (\(type(of: error))): \(error.localizedDescription)"
        )
    }

    /// Return a copy of `plan` with `extras` appended to `warnings`,
    /// preserving order and deduping against existing entries.
    private func withWarnings(_ plan: RenamePlan, appending extras: [RenameWarning]) -> RenamePlan {
        guard !extras.isEmpty else { return plan }
        var merged = plan.warnings
        for warning in extras where !merged.contains(warning) {
            merged.append(warning)
        }
        return RenamePlan(
            usr: plan.usr,
            oldName: plan.oldName,
            newName: plan.newName,
            generatedAt: plan.generatedAt,
            indexFreshness: plan.indexFreshness,
            ranges: plan.ranges,
            summary: plan.summary,
            refusal: plan.refusal,
            warnings: merged
        )
    }

    // MARK: - Warm-up

    /// Opens and caches the querier for a project ahead of the first query.
    /// IndexStoreDB init scans the whole DataStore (seconds on a large app);
    /// paid here, it overlaps the model's thinking instead of the first tool
    /// call, which queues behind this on the actor and reuses the result.
    /// Returns false, silently, when there is no index to open.
    @discardableResult
    func warmUp(projectPath: String?, indexStorePath: String? = nil) async -> Bool {
        sessionDirectory = projectPath
        do {
            let storePath = try DerivedDataLocator.indexStorePath(
                projectPath: projectPath,
                indexStorePath: indexStorePath
            )
            _ = try await querierForStore(storePath, projectPath: projectPath)
            return true
        } catch {
            return false
        }
    }

    // MARK: - Helpers

    private func makeQuerier(_ request: Request) async throws -> IndexQuerier {
        let storePath = try DerivedDataLocator.indexStorePath(
            projectPath: request.projectPath,
            indexStorePath: request.indexStorePath,
            sessionDirectory: sessionDirectory
        )
        return try await querierForStore(storePath, projectPath: request.projectPath)
    }

    /// The cached querier for a store, or a new one, with the project's local
    /// package stores attached and every store refreshed against the sources.
    /// Opening awaits the unit reader, and the actor takes other requests
    /// meanwhile, so the cache is checked again before a second querier is
    /// built for the same store.
    private func querierForStore(_ storePath: String, projectPath: String? = nil) async throws -> IndexQuerier {
        let querier: IndexQuerier
        if let cached = querierCache[storePath] {
            querier = cached
        } else {
            let reader = try await UnitReader.open(storePath: storePath, libraryPath: indexStoreLibraryPath())
            if let cached = querierCache[storePath] {
                querier = cached
            } else {
                querier = try IndexQuerier(storePath: storePath, reader: reader)
                querierCache[storePath] = querier
            }
        }
        if let root = Coverage.projectRoot(projectPath: projectPath, storePath: storePath) {
            await attachPackageStores(to: querier, under: root)
        }
        try querier.refresh()
        return querier
    }

    /// Attach the local package stores under `root` that the querier does not
    /// read yet. A store that cannot be opened is skipped and said on stderr;
    /// the answer then comes from the stores that could.
    private func attachPackageStores(to querier: IndexQuerier, under root: String) async {
        let attached = Set(querier.stores.map { IndexQuerier.canonical($0.path) })
        for path in Coverage.packageStores(of: querier.listFiles(under: root).packages) where !attached.contains(IndexQuerier.canonical(path)) {
            do {
                let reader = try await UnitReader.open(storePath: path, libraryPath: indexStoreLibraryPath())
                try querier.addStore(path: path, reader: reader)
            } catch {
                FileHandle.standardError.write(Data("xcindex: skipping package store \(path): \(error)\n".utf8))
            }
        }
    }

    private func lspClient(for workspaceRoot: URL) async throws -> LSPClient {
        let key = Self.cacheKey(for: workspaceRoot)
        if let cached = lspClientCache[key] {
            return cached
        }
        let client = try await LSPClient.launch(
            workspaceRoot: workspaceRoot,
            binaryOverride: lspBinaryOverrideForTesting
        )
        lspClientCache[key] = client
        return client
    }

    private func evictLSPClient(for workspaceRoot: URL) {
        lspClientCache.removeValue(forKey: Self.cacheKey(for: workspaceRoot))
    }

    private static func cacheKey(for workspaceRoot: URL) -> String {
        (workspaceRoot.path as NSString).resolvingSymlinksInPath
    }

    /// Test-only window into the cache. Avoids spelling
    /// `lspClientCache` across `@testable` — the property can stay
    /// `private` while the test verifies eviction semantics.
    func lspClientCacheCount() -> Int {
        lspClientCache.count
    }

    func querierCacheCount() -> Int {
        querierCache.count
    }

    func setLspBinaryOverrideForTesting(_ binary: URL?) {
        lspBinaryOverrideForTesting = binary
    }

    /// Tear down every cached sourcekit-lsp subprocess and close every index
    /// database. Called on normal EOF and from the SIGINT/SIGTERM handlers in
    /// main.swift; idempotent.
    ///
    /// Dropping the queriers closes their IndexStoreDB databases, and a closed
    /// database is moved to `v13/saved` under its `$TMPDIR/xcindex-db-<key>`
    /// folder. The next server start takes `saved` over and imports only the
    /// units that changed, instead of building the database again from the
    /// whole store.
    func shutdownAll() async {
        let clients = Array(lspClientCache.values)
        lspClientCache.removeAll()
        for client in clients {
            await client.shutdown()
        }
        querierCache.removeAll()
    }

    /// Pick a sensible workspace root to hand to sourcekit-lsp.
    ///
    /// Priority:
    ///  1. `projectPath` if given: parent of .xcodeproj/.xcworkspace,
    ///     or the directory itself for SPM packages.
    ///  2. Otherwise walk up from `indexStorePath` looking for a
    ///     `Package.swift` or a sibling .xcodeproj/.xcworkspace — a
    ///     best-effort fallback for callers that pass only the store.
    private func deriveWorkspaceRoot(request: Request) -> URL? {
        if let projectPath = request.projectPath, !projectPath.isEmpty {
            let url = URL(fileURLWithPath: projectPath)
            let ext = url.pathExtension
            if ext == "xcodeproj" || ext == "xcworkspace" {
                return url.deletingLastPathComponent()
            }
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: projectPath, isDirectory: &isDir),
               isDir.boolValue {
                return url
            }
            return url.deletingLastPathComponent()
        }

        if let indexStorePath = request.indexStorePath, !indexStorePath.isEmpty {
            var url = URL(fileURLWithPath: indexStorePath)
            for _ in 0 ..< 10 {
                url = url.deletingLastPathComponent()
                if url.path == "/" {
                    break
                }
                let pkg = url.appendingPathComponent("Package.swift").path
                if FileManager.default.fileExists(atPath: pkg) {
                    return url
                }
                if let contents = try? FileManager.default.contentsOfDirectory(atPath: url.path),
                   contents.contains(where: { $0.hasSuffix(".xcodeproj") || $0.hasSuffix(".xcworkspace") }) {
                    return url
                }
            }
        }
        return nil
    }
}

// MARK: - Workspace diagnostics

/// Classifies a workspace root as SwiftPM vs. Xcode-project and checks
/// for the build-context bridge that sourcekit-lsp needs to answer
/// semantic queries. A `.xcodeproj`/`.xcworkspace` without a
/// `compile_commands.json` or `buildServer.json` at the root is the
/// canonical "LSP will return empty" configuration — we surface it as
/// a `compile_commands_missing` warning so users can install
/// xcode-build-server instead of wondering why ranges aren't verified.
struct WorkspaceDiagnostics {
    let isXcodeProject: Bool
    let hasBuildServerBridge: Bool

    init(root: URL) {
        let fm = FileManager.default
        let contents = (try? fm.contentsOfDirectory(atPath: root.path)) ?? []

        let hasPackageSwift = contents.contains("Package.swift")
        let hasXcodeWorkspace = contents.contains(where: {
            $0.hasSuffix(".xcodeproj") || $0.hasSuffix(".xcworkspace")
        })
        // Treat mixed repos (both Package.swift *and* an xcodeproj) as
        // SPM — the package build is what sourcekit-lsp can resolve
        // without extra setup.
        self.isXcodeProject = hasXcodeWorkspace && !hasPackageSwift

        let bridgeFiles = ["compile_commands.json", "buildServer.json"]
        self.hasBuildServerBridge = bridgeFiles.contains(where: {
            fm.fileExists(atPath: root.appendingPathComponent($0).path)
        })
    }
}
