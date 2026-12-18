import Foundation
import MCP
import Testing
@testable import xcindex

/// A function asked by its bare name (#26). The index stores `items(above:)`,
/// labels included, so an exact match on `items` finds a property of that name
/// and leaves the functions out, or finds nothing at all.
@Suite("Bare names", .serialized)
struct BareNameTests {
    /// The canary package with one more file, built once for the suite. Its
    /// scratch goes with the test run's (scripts/swift-test.sh).
    static let store = Result {
        let package = try FixtureBuilder.copyCanaryPackage()
        let sources = package.appendingPathComponent("Sources/CanaryApp")
        try """
        struct Shelf {
            var items: [Int] = []
            func items(above floor: Int) -> [Int] { items.filter { $0 > floor } }
            func items(below ceiling: Int) -> [Int] { items.filter { $0 < ceiling } }
            func itemsInOrder() -> [Int] { items.sorted() }
        }

        enum Outline { case circle(radius: Int) }

        func stocked(_ shelf: Shelf) -> Int {
            func tally() -> Int { shelf.items(above: 1).count }
            return tally()
        }

        """.write(to: sources.appendingPathComponent("Shelf.swift"), atomically: true, encoding: .utf8)
        try """
        struct Pages {
            var list: [Int] = []
            mutating func append(page: Int) { list.append(page) }
            mutating func restock() { append(page: 1) }
        }

        """.write(to: sources.appendingPathComponent("Pages.swift"), atomically: true, encoding: .utf8)
        // A function's uses that sort before a property's of the same name.
        try """
        func weigh(_ bin: Bin) -> Int { bin.heft(times: 1) + bin.heft(times: 2) }
        struct Bin {
            var heft = 0
            func heft(times factor: Int) -> Int { heft * factor }
        }

        """.write(to: sources.appendingPathComponent("Bin.swift"), atomically: true, encoding: .utf8)
        // 101 functions called `crowd`, and 101 properties called `label`.
        try (0 ... 100).map { "func crowd(a\($0): Int) {}\nstruct Tag\($0) { let label = \($0) }\n" }.joined()
            .write(to: sources.appendingPathComponent("Crowd.swift"), atomically: true, encoding: .utf8)
        // A property and a function of one name, both used in one #expect: the
        // macro's expansion records each of them at the macro's own position.
        try """
        public struct Crate {
            public var load = 0
            public init() {}
            public func load(times factor: Int) -> Int { load * factor }
        }

        """.write(to: sources.appendingPathComponent("Crate.swift"), atomically: true, encoding: .utf8)
        try addTestTarget(to: package, file: "CrateTests.swift", source: """
        import CanaryApp
        import Testing

        @Test func crateLoad() {
            let crate = Crate()
            #expect(crate.load == crate.load(times: 1))
        }

        """)
        return try FixtureBuilder.buildSPMIndex(
            packagePath: package, sourceDir: sources, reuseScratch: nil, buildTests: true
        ).storePath
    }

    /// Give the canary copy at `package` a test target holding one file.
    static func addTestTarget(to package: URL, file: String, source: String) throws {
        let manifest = package.appendingPathComponent("Package.swift")
        try String(contentsOf: manifest, encoding: .utf8).replacingOccurrences(
            of: "            path: \"Sources/CanaryApp\"\n        ),\n",
            with: "            path: \"Sources/CanaryApp\"\n        ),\n"
                + "        .testTarget(\n            name: \"CanaryAppTests\",\n"
                + "            dependencies: [\"CanaryApp\"],\n            path: \"Tests/CanaryAppTests\"\n        ),\n"
        ).write(to: manifest, atomically: true, encoding: .utf8)
        let tests = package.appendingPathComponent("Tests/CanaryAppTests")
        try FileManager.default.createDirectory(at: tests, withIntermediateDirectories: true)
        try source.write(to: tests.appendingPathComponent(file), atomically: true, encoding: .utf8)
    }

    static func call(_ tool: String, _ name: String, maxResults: Int? = nil) async throws -> String {
        let storePath = try store.get()
        var arguments: [String: Value] = ["symbolName": .string(name), "indexStorePath": .string(storePath)]
        arguments["maxResults"] = maxResults.map { .int($0) }
        return await StalenessTests.text(Dispatcher.handle(
            name: tool,
            arguments: arguments,
            processor: RequestProcessor()
        ))
    }

    @Test("find_symbol by a bare name gives the property and every function of that name, each by its own name")
    func findSymbolByBareName() async throws {
        let items = try await Self.call("find_symbol", "items")
        #expect(items.hasPrefix("Found 3 symbol(s) named 'items':"))
        let names = items.split(separator: "\n").filter { $0.contains("Name:") }
            .map { $0.replacingOccurrences(of: "Name:", with: "").trimmingCharacters(in: .whitespaces) }
        #expect(names.first == "items", "the exact match comes first")
        #expect(Set(names) == ["items", "items(above:)", "items(below:)"])

        let circle = try await Self.call("find_symbol", "circle")
        #expect(circle.contains("circle(radius:)"), "an enum case with values is stored with its labels too")

        let full = try await Self.call("find_symbol", "items(above:)")
        #expect(full.hasPrefix("Found 1 symbol(s) named 'items(above:)':"))
    }

    @Test("find_references by a bare name groups the functions' uses beside the property's")
    func findReferencesByBareName() async throws {
        let items = try await Self.call("find_references", "items")
        #expect(items.hasPrefix("3 symbols named 'items'; pass usr for one."))
        #expect(items.contains("instanceMethod items(above:)  "))
        #expect(items.contains("/Shelf.swift:11:"), "the call of items(above:)")

        let one = try await Self.call("find_references", "fetchUser")
        #expect(one.hasPrefix("Found 3 reference(s) for 'fetchUser(id:)':"), "one symbol is named in full")
    }

    @Test("an empty answer names what the index leaves out, and a name's beginning matches nothing")
    func emptyAnswer() async throws {
        for (tool, name) in [("find_symbol", "tally"), ("find_references", "tally"), ("find_symbol", "fetch")] {
            let text = try await Self.call(tool, name)
            #expect(text.hasPrefix("No "))
            #expect(text.contains("declared inside a function"))
            #expect(text.contains("by its selector ('save:completion:')"))
        }
    }

    @Test("maxResults below 1 shows one row instead of stopping the server")
    func maxResultsBelowOne() async throws {
        for limit in [0, -1] {
            let text = try await Self.call("find_references", "items(above:)", maxResults: limit)
            #expect(text.hasPrefix("Found 2 reference(s) for 'items(above:)' (showing first 1):"))
        }
    }

    @Test("a bare name adds the project's functions, never the SDK's, and says what it left out")
    func sdkLeftOut() async throws {
        let append = try await Self.call("find_references", "append")
        #expect(append.hasPrefix("Found 2 reference(s) for 'append(page:)':"))
        #expect(!append.contains("s:Sa6append"), "Array.append is the SDK's")
        // The fixture's index holds the SDK's modules too: every `append` of the
        // SDK is counted, not only Array's that the fixture calls.
        #expect(append.contains(" functions of the SDK named 'append' are left out. Ask for one with its labels, such as 'append(_:)'."))
        let full = try await Self.call("find_references", "append(_:)")
        #expect(full.hasPrefix("Found 1 reference(s) for 'append(_:)':"), "a full name still finds the SDK's")
        let sorted = try await Self.call("find_references", "sorted")
        #expect(sorted.hasPrefix("No references found for 'sorted'."))
        #expect(sorted.contains("such as 'sorted()'"))
        let symbol = try await Self.call("find_symbol", "append")
        #expect(symbol.hasPrefix("Found 1 symbol(s) named 'append':"))
        #expect(symbol.contains("find_references answers their uses by a full name, such as 'append(_:)'"))
    }

    @Test("the rows of a symbol named exactly as asked come before those matched by labels")
    func exactRowsFirst() async throws {
        let heft = try await Self.call("find_references", "heft", maxResults: 2)
        #expect(heft.hasPrefix("2 symbols named 'heft'; pass usr for one. (showing first 2 of 5 references)"))
        #expect(heft.contains("instanceProperty heft  "), "the property's rows are shown")
        #expect(!heft.contains("instanceMethod heft(times:)  "), "the function's rows are cut")
    }

    @Test("a bare name keeps every row of the symbol named exactly so, where a function of that name has one there too")
    func exactRowsKept() async throws {
        let symbols = try await Self.call("find_symbol", "load")
        let lines = symbols.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let property = try #require(lines.firstIndex(of: "Name: load").map { lines[$0 + 1] })
        let usr = property.replacingOccurrences(of: "USR:", with: "").trimmingCharacters(in: .whitespaces)
        let byUSR = try await StalenessTests.text(Dispatcher.handle(
            name: "find_references",
            arguments: ["usr": .string(usr), "indexStorePath": .string(Self.store.get())],
            processor: RequestProcessor()
        ))
        let alone = try #require(byUSR.split(separator: "\n").first.flatMap { $0.split(separator: " ").dropFirst().first })
        #expect(byUSR.contains("CrateTests.swift"), "the #expect's row is the property's")

        let bare = try await Self.call("find_references", "load")
        #expect(bare.contains("\(usr)  — \(alone) reference(s)"), "the property keeps its \(alone) rows: \(bare)")
    }

    @Test("a bare name of more than 100 of the project's functions is answered")
    func manyFunctions() async throws {
        // On a real project a bare `init` meant 16,015 references and 53 seconds,
        // nearly all of them the SDK's; the project's own 599 took 3.9 seconds.
        let crowd = try await Self.call("find_references", "crowd")
        #expect(crowd.hasPrefix("101 symbols named 'crowd'; pass usr for one. (showing first 100 of 101 references)"))
        #expect(crowd.contains("1 symbol has no row shown."))
    }

    @Test("symbols and rows are counted before the rows are cut")
    func countsBeforeTheCut() {
        func row(_ usr: String, _ name: String, _ line: Int) -> OccurrenceResult {
            OccurrenceResult(usr: usr, symbolName: name, path: "/p/A.swift", line: line, column: 1, roles: ["call"])
        }
        let rows = [row("s:1", "a", 1), row("s:1", "a", 2), row("s:2", "a(b:)", 3), row("s:2", "a(b:)", 4), row("s:3", "a(c:)", 5)]
        let lines = Dispatcher.referenceLines(rows, limit: 3, name: "a", symbols: [])
        #expect(lines.first == "3 symbols named 'a'; pass usr for one. (showing first 3 of 5 references)")
        #expect(lines.contains { $0.contains("a(b:)") && $0.hasSuffix("— 1 of 2 reference(s):") })
        #expect(lines.contains("1 symbol has no row shown. Raise maxResults, or pass the usr of one from find_symbol."))

        let cutToOne = Dispatcher.referenceLines(rows, limit: 2, name: "a", symbols: [])
        #expect(cutToOne.first?.hasPrefix("3 symbols named 'a'") == true, "one symbol left after the cut is not the only one")
    }

    @Test("find_symbol gives every exact match, and cuts only those matched by labels")
    func findSymbolLimit() async throws {
        func symbol(_ index: Int, _ name: String) -> SymbolResult {
            SymbolResult(usr: "s:\(name)\(index)", name: name, kind: "constructor", language: "swift", definitionPath: nil, definitionLine: nil)
        }
        let exact = (0 ..< 105).map { symbol($0, "label") }
        let all = Dispatcher.symbolLines(exact, name: "label")
        #expect(all.first == "Found 105 symbol(s) named 'label':\n")
        #expect(all.filter { $0.contains("USR:") }.count == 105)

        let mixed = [symbol(0, "init"), symbol(1, "init")] + (0 ..< 105).map { symbol($0, "init(a\($0):)") }
        let cut = Dispatcher.symbolLines(mixed, name: "init")
        #expect(cut.first == "Found 107 symbol(s) named 'init' (showing the 2 named exactly so and the first 100 of 105 with labels; a name with its labels, such as 'init(a0:)', narrows them):\n")
        #expect(cut.filter { $0.contains("USR:") }.count == 102)

        let label = try await Self.call("find_symbol", "label")
        #expect(label.hasPrefix("Found 101 symbol(s) named 'label':"))
    }
}
