import Foundation

// Every place a stored or computed variable's name is written.
var globalCount = 1
let (globalLeft, globalRight) = (1, 2)
struct Store {
    var amount: Int = 1
    var note: String?
    var onChange: () -> Int = { 0 }
    var onEnd: () -> Int = { 0 }
    let fixed = 2
    lazy var delayed: Int = amount + 1
    static var total = 0
    private(set) var hidden = 0
    var observed = 0 { willSet { _ = newValue } didSet { _ = oldValue } }
    var computed: Int { get { amount } set { amount = newValue } }
    subscript(key: Int) -> Int { get { amount + key } set { amount = newValue } }
}
func memberwise() -> [Int] {
    let all = [
        Store(amount: 1), Store.init(amount: 2, note: "note: amount: 3"), .init(note: nil),
        Store(amount: 3) { 1 } onEnd: { 2 },
        Store(amount: 4, onChange: { Store(amount: 5).amount }, onEnd: { 6 })
    ]
    let make = Store.init(amount:note:onChange:onEnd:delayed:hidden:observed:)
    _ = make
    return all.map(\.amount) + all.map { $0.amount } + all.map(\Store.computed)
}
extension Store {
    init(twice: Int) { self.init(amount: twice * 2, note: "\(twice)") }
    func shorthand() -> Int {
        if let note { return note.count }
        guard let note else { return 0 }
        let captured = { [amount, note] in amount + note.count }
        return captured() + (note.isEmpty ? 0 : 1)
    }
    func shadow(amount: Int) -> Int { let note = "local"; return self.amount + amount + note.count }
}
func paths() -> Int {
    var store = Store()
    let path = \Store.note?.count
    let nested: KeyPath<Outer, Int> = \.inner.depth
    store.amount += 1
    store[3] = store.amount
    (store.amount, store.observed) = (store.observed, store.amount)
    globalCount += globalLeft + globalRight + Store.total
    withUnsafeMutablePointer(to: &store.amount) { $0.pointee += 1 }
    return (store[keyPath: path] ?? 0) + Outer()[keyPath: nested] + store.delayed + store.hidden + store.fixed
}
func tuples() -> Int { let named = (amount: 1, other: 2); let (amount, _) = named; return named.amount + amount }
struct Punned { var `class`: String; var `repeat` = 1; var café = 1; var ünit = 2 }
func punned() -> Int { let p = Punned(class: "a", repeat: 2, café: 3); let é = "é"; return p.`class`.count + p.class.count + p.`repeat` + p.café + p.ünit + é.count + p.café }
@dynamicMemberLookup struct Lens<Whole> {
    var whole: Whole
    subscript<Piece>(dynamicMember path: KeyPath<Whole, Piece>) -> Piece { whole[keyPath: path] }
}
func lensed() -> Int { let lens = Lens(whole: Store()); return lens.amount + lens.whole.amount }
class Watched: NSObject {
    @objc dynamic var level = 1
    @objc func tapped(_ sender: Any) {}
    func wire() -> [Any] { [#selector(tapped(_:)), #selector(getter: level), #keyPath(level), #keyPath(Watched.level), Selector(("tapped:"))] }
}
#if NEVER_BUILT
func unbuilt() -> Int { Store().amount + over() }
let unbuiltType: Outer.Inner? = nil
#endif
