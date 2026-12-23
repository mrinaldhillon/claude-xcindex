import Foundation
import Testing
@testable import xcindex

/// SwiftPM builds a dependency from source and indexes it, and a build plugin
/// writes sources that are indexed too. Neither is the project's to rename: a
/// checkout is fetched again, and an output written again.
@Suite("plan_rename outside the project's own sources")
struct OutsideProjectTests {
    private static func write(_ files: [String: String], to root: URL) throws {
        for (path, text) in files {
            let file = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
    }

    private static let store = Result { () throws -> String in
        let base = FixtureBuilder.temporaryRoot.appendingPathComponent("xcindex-outside-\(UUID().uuidString)")
        let (dep, app) = (base.appendingPathComponent("Dep"), base.appendingPathComponent("App"))
        try write([
            "Package.swift": """
            // swift-tools-version: 6.0
            import PackageDescription
            let package = Package(name: "Dep", products: [.library(name: "Dep", targets: ["Dep"])], targets: [.target(name: "Dep")])

            """,
            "Sources/Dep/Dep.swift": """
            public protocol Renderer { func draw(at point: Int) }
            open class Screen { public init() {}; open func show() {} }

            """
        ], to: dep)
        for arguments in [["init", "-q", "-b", "main"], ["add", "."], [
            "-c", "user.name=test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false", "commit", "-q", "-m", "Dep"
        ]] {
            _ = try #require(runCommand("/usr/bin/git", args: ["-C", dep.path] + arguments))
        }
        try write([
            "Package.swift": """
            // swift-tools-version: 6.0
            import PackageDescription
            let package = Package(name: "App", dependencies: [.package(url: "\(dep.absoluteString)", branch: "main")], targets: [
                .target(name: "App", dependencies: [.product(name: "Dep", package: "Dep")], plugins: ["Make"]),
                .plugin(name: "Make", capability: .buildTool())
            ])

            """,
            "Plugins/Make/Make.swift": """
            import Foundation
            import PackagePlugin
            @main struct Make: BuildToolPlugin {
                func createBuildCommands(context: PluginContext, target: Target) async throws -> [Command] {
                    let made = context.pluginWorkDirectoryURL.appending(path: "Made.swift")
                    return [.buildCommand(
                        displayName: "Make", executable: URL(filePath: "/bin/sh"),
                        arguments: ["-c", "echo 'struct Made { let own = kept() }' > '\\(made.path())'"], outputFiles: [made]
                    )]
                }
            }

            """,
            "Sources/App/App.swift": """
            import Dep
            struct Mine: Renderer { func draw(at point: Int) {} }
            final class Window: Screen { override func show() {}; func own() { show() } }
            func kept() -> Int { 1 }
            func uses(_ renderer: any Renderer) { renderer.draw(at: kept()); _ = Made().own }

            """
        ], to: app)
        return try FixtureBuilder.buildSPMIndex(
            packagePath: app, sourceDir: app, reuseScratch: app.appendingPathComponent(".build")
        ).storePath
    }

    private static func plans(_ name: String) async throws -> [RenamePlan] {
        let querier = try await IndexQuerier.open(storePath: store.get())
        let usrs = querier.findSymbol(symbolName: name).map(\.usr)
        try #require(!usrs.isEmpty)
        return usrs.map { RenamePlanner(querier: querier).plan(usr: $0, newName: "renamed") }
    }

    @Test("a dependency's name, and what implements or overrides it, is refused", arguments: ["draw(at:)", "show()", "Renderer"])
    func dependency(name: String) async throws {
        for plan in try await Self.plans(name) {
            #expect(["sdk_symbol_rename", "overrides_symbol_outside_project"].contains(plan.refusal?.reason))
            #expect(plan.ranges.isEmpty)
        }
    }

    @Test("what a build plugin writes is refused, and a use in it is red")
    func pluginOutput() async throws {
        #expect(try await Self.plans("Made").map(\.refusal?.reason) == ["generated_source"])
        let kept = try #require(try await Self.plans("kept()").first)
        let made = kept.ranges.filter { $0.path.hasSuffix("Made.swift") }
        #expect(made.count == 1)
        #expect(made.allSatisfy { $0.tier == .redStale && $0.reasons.contains(.generatedSource) })
        #expect(kept.ranges.filter { $0.tier == .greenIndexstore }.count == 2)
    }

    @Test("the build folders of SwiftPM and Xcode are told from the project's own", arguments: [
        ("/p/.build/checkouts/dep/Sources/Dep/D.swift", true, false),
        ("/d/DerivedData/App-x/SourcePackages/checkouts/dep/Sources/D.swift", true, false),
        ("/p/.build/plugins/outputs/app/App/destination/Make/Made.swift", false, true),
        ("/d/DerivedData/App-x/SourcePackages/plugins/app.output/App/Make/Made.swift", false, true),
        ("/d/DerivedData/App-x/Build/Intermediates.noindex/App.build/DerivedSources/G.swift", false, true),
        ("/p/Sources/App/checkouts/Cart.swift", false, false), ("/p/Plugins/Make/Make.swift", false, false)
    ])
    func folders(path: String, isOutside: Bool, isGenerated: Bool) {
        #expect(RenamePlanner.isOutsideProject(path) == isOutside)
        #expect(RenamePlanner.isGenerated(path) == isGenerated)
    }
}
