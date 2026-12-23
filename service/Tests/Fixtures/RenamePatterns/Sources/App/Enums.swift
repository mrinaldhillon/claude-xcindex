// Cases, their patterns, and names that are also data.
enum Signal: Equatable {
    case idle, busy(Int), named(label: String, count: Int = 1)
    indirect case nested(Signal)
    var isIdle: Bool { self == .idle }
    static let start = Signal.idle
}
func patterns(_ signal: Signal, _ list: [Signal?]) -> Int {
    if case .busy(let value) = signal { return value }
    if case let .named(label, count) = signal { return label.count + count }
    guard case .nested(.idle) = signal else { return 0 }
    for case .busy(let value)? in list where signal != .idle { return value }
    switch signal {
    case .idle, .nested(.busy): return 1
    case .named(label: _, count: 1): return 2
    case Signal.nested, .busy, .named: return 3
    }
}
let builder: (Int) -> Signal = Signal.busy
enum Digit: Int, CaseIterable { case one = 1, two }
enum Word: String { case hello, bye = "goodbye" }
enum Empty { static let constant = Digit.allCases.count }
func raw() -> [Any?] { [Digit(rawValue: 1), Word.hello.rawValue, Word(rawValue: "goodbye") == .bye, Empty.constant] }

struct Saved: Codable { var identifier: Int; var nickname: String?; var shown: String { nickname ?? "" } }
struct Mapped: Codable {
    var first: Int; var second: Int; var local = 0
    enum CodingKeys: String, CodingKey { case first; case second = "2nd" }
}
struct Handwritten: Decodable {
    var part: Int
    private enum CodingKeys: CodingKey { case part }
    init(from decoder: any Decoder) throws { part = try decoder.container(keyedBy: CodingKeys.self).decode(Int.self, forKey: .part) }
}
enum Choice: Codable { case yes, no(reason: String) }
protocol Persisted: Codable {}
struct Kept: Persisted { var kept = 1 }
enum Spread: String {
    case spread
        = "s"
}
