import Foundation
import Testing
@testable import xcindex

/// The parser goes down as deep as the source does. A concurrency thread's
/// stack ended there at some 45 closures in one another, and the server with it.
@Suite("Reading Swift source")
struct SwiftTextTests {
    @Test("a deeply nested file is read, or read in part", arguments: [60, 200, 2000])
    func deepNesting(depth: Int) async {
        let source = "let card = 1\n" + String(repeating: "VStack { ", count: depth) + "card" + String(repeating: " }", count: depth)
        let words = await Task.detached { SwiftText(Array(source.utf8)).words("card").count }.value
        #expect(words >= 1)
        #expect(depth > 200 || words == 2)
    }
}
