import Observation
import SwiftData
import SwiftUI

// Attributes that take a name and make others of it, and the names the
// compiler itself looks for.
@propertyWrapper struct Clamped<Bound: Comparable> {
    private var stored: Bound
    let limit: Bound
    var wrappedValue: Bound { get { stored } set { stored = min(newValue, limit) } }
    var projectedValue: Clamped<Bound> { self }
    init(wrappedValue: Bound, limit: Bound) { stored = wrappedValue; self.limit = limit }
    func reset() -> Bound { limit }
}
struct Gauge {
    @Clamped(limit: 10) var pressure = 3
    @Clamped(limit: over()) private var inner = 1
    func read() -> Int { pressure + _pressure.wrappedValue + $pressure.reset() + _inner.reset() }
}
func clamping(@Clamped(limit: 3) _ value: Int) -> Int { value + $value.reset() }
@resultBuilder struct Lines {
    static func buildBlock(_ parts: String...) -> String { parts.joined() }
    static func buildOptional(_ part: String?) -> String { part ?? "" }
    static func buildEither(first: String) -> String { first }
    static func buildEither(second: String) -> String { second }
}
@Lines func lines(_ flag: Bool) -> String { "a"; if flag { "b" } else { "c" }; if flag { separator } }
let separator = "-"
func build(@Lines _ content: () -> String) -> String { content() }
let built = build { separator; "x" }
extension DefaultStringInterpolation { mutating func appendInterpolation(padded value: Int) { appendLiteral(" \(value)") } }
let padded = "\(padded: 3)"
@dynamicCallable struct Dialer { func dynamicallyCall(withArguments numbers: [Int]) -> Int { numbers.count } }
let dialed = Dialer()(1, 2)

@Observable final class Model { var clicks = 0; @ObservationIgnored var ignored = 1; func click() { clicks += 1 } }
enum Context { @TaskLocal static var depth = 0 }
func deeper() -> Int { Context.$depth.withValue(1) { Context.depth } }
extension EnvironmentValues { @Entry var accent = 1 }
struct Panel: View {
    @State private var isOpen = false
    @State
    private var panel: Int
    @Binding var choice: Int
    @Environment(\.accent) private var accent
    @Bindable var model: Model
    init(choice: Binding<Int>, model: Model) { _choice = choice; _panel = State(initialValue: 1); self.model = model }
    var body: some View {
        VStack { Toggle("isOpen", isOn: $isOpen); Stepper("\(panel) \(accent)", value: $panel); Stepper("", value: $model.clicks); row }
            .onChange(of: isOpen) { _, now in choice = now ? 1 : 0 }
    }
    private var row: some View { Row(title: "row", choice: $choice) { Text("\(choice)") } footer: { EmptyView() } }
}
struct Row<Content: View, Footer: View>: View {
    var title: String
    @Binding var choice: Int
    @ViewBuilder var content: () -> Content
    @ViewBuilder var footer: () -> Footer
    var body: some View { Text(title); content(); footer() }
}
#Preview("panel") { Panel(choice: .constant(1), model: Model()) }
@Model final class Record {
    var heading: String
    @Relationship(deleteRule: .cascade) var children: [Leaflet] = []
    init(heading: String) { self.heading = heading }
}
@Model final class Leaflet { var size = 1; init() {} }
func query(_ limit: Int) -> FetchDescriptor<Record> {
    FetchDescriptor<Record>(predicate: #Predicate { $0.heading == "a" && $0.children.count < limit }, sortBy: [SortDescriptor(\.heading)])
}
