import Foundation
import Testing
@testable import xcindex

/// The rule `UnitTable.selectedOutputFiles` applies, on hand-made unit tables:
/// per (main file, module), every unit at least as new as the source answers;
/// when none is, the newest; a missing source answers nothing; units without a
/// main file always answer.
@Suite("Unit selection")
struct UnitSelectionTests {
    private static let base = Date(timeIntervalSince1970: 1_000_000)

    private static func unit(
        _ output: String, main: String, module: String = "App", at offset: TimeInterval
    ) -> UnitInfo {
        UnitInfo(
            name: output, outputFile: output, mainFile: main, moduleName: module,
            isSystem: false, modified: base.addingTimeInterval(offset)
        )
    }

    private static func select(_ units: [UnitInfo], sources: [String: TimeInterval]) -> [String] {
        UnitTable(units: units).selectedOutputFiles { path in
            sources[path].map { base.addingTimeInterval($0) }
        }
    }

    @Test("the platform conditions of a file are those of its #if lines", arguments: [
        ("#if os(\n    iOS)\n#endif", [.system]),
        ("let s = \"\"\"\n#if os(iOS)\n\"\"\"", []),
        ("#if DEBUG\n#elseif arch(arm64) && targetEnvironment(simulator)\n#endif", [.architecture, .environment]),
        ("#if canImport(UIKit)\n#endif", [.system])
    ] as [(String, Set<PlatformCondition>)])
    func platformConditions(source: String, conditions: Set<PlatformCondition>) throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("conditions-\(UUID().uuidString).swift")
        defer { try? FileManager.default.removeItem(at: file) }
        try source.write(to: file, atomically: true, encoding: .utf8)
        #expect(Coverage.platformConditions(file.path) == conditions)
    }

    @Test("a unit older than its source does not answer beside a current one")
    func olderUnitDropped() {
        let picked = Self.select(
            [Self.unit("sim.o", main: "/A.swift", at: 10), Self.unit("dev.o", main: "/A.swift", at: 30)],
            sources: ["/A.swift": 20]
        )
        #expect(picked == ["dev.o"])
    }

    @Test("every current variant answers")
    func currentVariantsKept() {
        let picked = Self.select(
            [Self.unit("sim.o", main: "/A.swift", at: 30), Self.unit("dev.o", main: "/A.swift", at: 40)],
            sources: ["/A.swift": 20]
        )
        #expect(picked == ["dev.o", "sim.o"])
    }

    @Test("when every unit is older than the source, the newest answers")
    func newestWhenAllOlder() {
        let picked = Self.select(
            [Self.unit("sim.o", main: "/A.swift", at: 10), Self.unit("dev.o", main: "/A.swift", at: 15)],
            sources: ["/A.swift": 20]
        )
        #expect(picked == ["dev.o"])
    }

    @Test("a source that no longer exists answers nothing")
    func missingSourceDropped() {
        let picked = Self.select([Self.unit("gone.o", main: "/Gone.swift", at: 10)], sources: [:])
        #expect(picked.isEmpty)
    }

    @Test("units without a main file always answer")
    func moduleUnitsKept() {
        let picked = Self.select([Self.unit("Foundation.pcm", main: "", at: 0)], sources: [:])
        #expect(picked == ["Foundation.pcm"])
    }

    @Test("one source compiled into two modules is chosen per module")
    func perModule() {
        let picked = Self.select(
            [
                Self.unit("a-old.o", main: "/S.swift", module: "A", at: 10),
                Self.unit("a-new.o", main: "/S.swift", module: "A", at: 30),
                Self.unit("b-old.o", main: "/S.swift", module: "B", at: 12)
            ],
            sources: ["/S.swift": 20]
        )
        #expect(picked == ["a-new.o", "b-old.o"])
    }

    @Test("across stores, one store's older unit does not answer beside another's current one")
    func acrossStoresOlderDropped() {
        let xcode = UnitTable(units: [Self.unit("xcode.o", main: "/A.swift", at: 30)])
        let package = UnitTable(units: [Self.unit("package.o", main: "/A.swift", at: 10)])
        let picked = UnitTable.selected(across: [xcode, package]) { _ in Self.base.addingTimeInterval(20) }
        #expect(picked == [["xcode.o"], []])
    }

    @Test("across stores, a file only one store holds answers from it")
    func acrossStoresOnlyOneHolds() {
        let xcode = UnitTable(units: [Self.unit("app.o", main: "/App.swift", at: 30)])
        let package = UnitTable(units: [Self.unit("tests.o", main: "/Tests.swift", module: "AppTests", at: 30)])
        let picked = UnitTable.selected(across: [xcode, package]) { _ in Self.base.addingTimeInterval(20) }
        #expect(picked == [["app.o"], ["tests.o"]])
    }

    @Test("across stores, when every unit is older than the source, the newest of them answers")
    func acrossStoresNewestWhenAllOlder() {
        let xcode = UnitTable(units: [Self.unit("xcode.o", main: "/A.swift", at: 10)])
        let package = UnitTable(units: [Self.unit("package.o", main: "/A.swift", at: 15)])
        let picked = UnitTable.selected(across: [xcode, package]) { _ in Self.base.addingTimeInterval(20) }
        #expect(picked == [[], ["package.o"]])
    }
}
