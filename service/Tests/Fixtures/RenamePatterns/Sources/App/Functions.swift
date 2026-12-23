import Foundation

// Overloads, references, defaults, trailing closures and calls in odd places.
func over() -> Int { 1 }
func over(_ value: Int) -> Int { value }
func over(value: String) -> Int { value.count }
func references() -> Int {
    let first: () -> Int = over
    let second = over(_:)
    let third = over(value:)
    return first() + second(2) + third("three")
}
struct Machine {
    var speed = 1
    func run(_ steps: Int, then finish: () -> Int) -> Int { steps + finish() }
    func many(start: () -> Int, middle: () -> Int = { 0 }, end: () -> Int) -> Int { start() + middle() + end() }
    mutating func faster(by amount: Int = 1) { speed += amount }
    static func build() -> Machine { Machine() }
    func curried(_ value: Int) -> (Int) -> Int { { $0 + value } }
}
func machines() -> Int {
    var machine = Machine.build()
    machine.faster()
    machine.faster(by: 2)
    let unbound = Machine.run(machine)
    let bound = machine.curried
    return machine.run(1) { 2 } + machine.many { 1 } middle: { 2 } end: { 3 } + unbound(1) { 4 } + bound(1)(2)
        + machine
        .run(
            3,
            then: over
        )
}
func variadic(_ values: Int..., scale: Int = 1) -> Int { values.reduce(0, +) * scale }
func generic<Item: Comparable>(_ one: Item, _ two: Item) -> Item { max(one, two) }
func auto(_ value: @autoclosure () -> Int) -> Int { value() }
func usesAll() async -> Int {
    async let later = slow()
    defer { _ = over() }
    let mapped = [1, 2].map(over).reduce(0, +)
    return await later + variadic(1, 2, scale: over()) + generic(over(), 3) + auto(over()) + mapped
}
func slow() async -> Int { 1 }
/* over() in a comment /* over() nested */ over() */
func texts() -> String { "over() \(over()) \("in \(over(2))") " + #"raw \(over()) \#(over())"# + """
    many \(over(value: "a")) over()
    """ }
func nested() -> Int {
    struct Local { var member = 1 }
    enum LocalEnum { case north }
    func helper(_ local: Local) -> Int { local.member }
    return LocalEnum.north == .north ? helper(Local()) : 0
}
@available(*, unavailable, renamed: "over()")
func gone() -> Int { 0 }
func `default`() -> Int { 1 }
func ticked() -> Int { `default`() + `over`() }
struct Callable { func callAsFunction(_ value: Int) -> Int { value }; subscript(_ index: Int) -> Int { index } }
func calling() -> Int { let callable = Callable(); return callable(1) + callable[2] }
struct Vector { var dx = 0; static func + (left: Vector, right: Vector) -> Vector { Vector(dx: left.dx + right.dx) } }
prefix operator √
prefix func √ (value: Double) -> Double { value.squareRoot() }
func operating() -> Int { (Vector(dx: 1) + Vector(dx: 2)).dx + Int(√4) }
@_cdecl("exported_symbol") public func exportedSymbol() -> Int32 { 1 }
struct Entry { static func main() {} }
extension Array where Element == Int { func total() -> Int { reduce(0, +) } }
extension Int { var squared: Int { self * self } }
func extended() -> Int { [1, 2].total() + 3.squared }
