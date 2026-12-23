import Kit
import struct Kit.Remote
import func Kit.kitFunction

// Nested, generic, constrained, aliased and composed types.
struct Outer {
    struct Inner { var depth = 1; struct Deepest { static let floor = 0 } }
    typealias Pair = (Inner, Inner)
    var inner = Inner()
}
extension Outer.Inner { var twice: Int { depth * 2 } }
extension Outer.Inner.Deepest { static func dig() -> Int { floor } }

protocol Named { associatedtype Tag; var tag: Tag { get } }
protocol Marked {}
struct Tagged<Label, Content: Named>: Named where Content.Tag == Int {
    typealias Tag = Int
    var label: Label
    var content: Content
    var tag: Int { content.tag }
}
extension Tagged where Label: Marked { func onlyMarked(_ other: Label) -> Content.Tag { content.tag } }
struct Plain: Named, Marked { var tag = 3 }
typealias Both = Named & Marked
typealias Handler<Value> = (Value) async throws -> Plain
func existential(_ one: any Marked, _ two: some Both) -> Bool { one is Plain && (two as Any) is Plain }
func metatypes() -> [Any.Type] { [Plain.self, Outer.Inner.self, (any Marked).self, Plain?.self, [Plain].self] }
func casts(_ any: Any) -> Plain? {
    switch any {
    case let plain as Plain: return plain
    case is Outer.Inner: return nil
    default: return any as? Plain
    }
}

// A typed error, where the index has it and where it does not.
enum Failure: Error { case broken }
typealias Fetch = (Int) async throws(Failure) -> Int
func throwing() throws(Failure) -> Int { throw .broken }
func catching() -> Int {
    do throws(Failure) { return try throwing() } catch { return error == .broken ? 1 : 2 }
}
let fetching: @Sendable (Int) async throws(Failure) -> Int = { _ in throw Failure.broken }

// The same name in two modules, qualified and not.
struct Collide { var level = 9; var remote = Kit.Remote(level: 1) }
func qualified() -> Int { Kit.kitFunction(scale: 2) + Remote.zeroRemote.level + kitConstant + Collide().level }
func sharedCase() -> Shared { Kit.Shared.kitCase }

struct Resource: ~Copyable { var handle = 1; consuming func close() -> Int { handle } }
final class Node<Element> { var next: Node<Element>?; var element: Element; init(_ element: Element) { self.element = element } }
struct Selfish {
    static func make() -> Self { Self() }
    static let shape = Selfish.make()
    struct Part { init(size: Int) {} }
    func part() -> Part { Self.Part(size: 1) }
}
func opaque() -> some Named { Plain() }
@globalActor actor Isolated { static let shared = Isolated(); var state = 0; func bump() { state += 1 } }
typealias OnIsolated = @Isolated (Int) -> Void
@Isolated func isolatedWork() async -> Int { 1 }
func isolatedClosure() { let work = { @Isolated in 1 }; _ = work }
