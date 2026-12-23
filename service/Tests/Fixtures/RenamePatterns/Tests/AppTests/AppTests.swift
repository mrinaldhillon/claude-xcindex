@testable import App
import Kit
import Testing

@Suite struct AppTests {
    let store = Store(amount: 1)
    @Test("over() in a title", arguments: [1, 2]) func overs(value: Int) async throws {
        #expect(over(value) == value)
        #expect(store.amount == 1 && Store(amount: value, note: "x").note != nil)
        let first = try #require([Outer.Inner()].first)
        #expect(first.depth == 1)
        #expect(throws: Failure.self) { try throwing() }
        #expect(throws: Failure.broken) { try throwing() }
        #expect(Kit.Remote(level: 2).doubled().level == 4)
        await confirmation { confirm in confirm() }
    }
    @Test func `raw identifier`() { #expect(Signal.start.isIdle) }
}
