import Foundation
import Kit

// Families: requirements, implementations, overrides, defaults, inheritance.
struct Local: Service {
    var isReady: Bool { true }
    static var serviceName: String { "local" }
    func perform(_ input: Int) -> String { "\(input)" }
}
struct Louder: Service {
    let isReady = false
    static let serviceName = "louder"
    typealias Output = Int
    func perform(_ input: Int) -> Int { input }
    func fallback() -> Int { 7 }
}
func serve<Provider: Service>(_ provider: Provider) -> Int { _ = provider.perform(1); _ = type(of: provider).serviceName; return provider.fallback() }
func serveAny(_ provider: any Service) -> String { provider.summary + "\(provider.isReady)" }

class Parent: OpenBase { override func refresh(force: Bool) -> Int { super.refresh(force: force) + 1 }; class func factory() -> Int { 1 } }
class Child: Parent { override func refresh(force: Bool) -> Int { 3 }; override var title: String { "child" }; override class func factory() -> Int { 2 } }
func hierarchy(_ base: OpenBase, _ child: Child) -> Int { base.refresh(force: true) + child.refresh(force: false) + child.title.count + Child.factory() }

protocol Loads { func load() -> Int }
protocol Reloads: Loads { func load() -> Int; func reload() -> Int }
class Unaware { func load() -> Int { 1 } }
class Adopts: Unaware, Reloads { func reload() -> Int { load() } }
extension Reloads { func reload() -> Int { 0 } }
struct Defaulted: Reloads { func load() -> Int { 2 } }
func loading(_ loads: any Loads, _ reloads: any Reloads) -> Int { loads.load() + reloads.load() + reloads.reload() + Adopts().load() }

// The SDK's requirements, by conformance and by override.
struct Listed: Sequence, IteratorProtocol, Hashable, CustomStringConvertible, Identifiable {
    var id = 1
    mutating func next() -> Int? { nil }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
    static func == (left: Listed, right: Listed) -> Bool { left.id == right.id }
    var description: String { "listed" }
    var ownName: Int { id }
}
final class Described: NSObject { override var description: String { "d" }; func own() -> Int { 1 } }
@objc protocol Optionally { @objc optional func maybe() -> Int; @objc optional var perhaps: Int { get } }
final class Does: NSObject, Optionally { func maybe() -> Int { 1 } }
func optionally(_ value: any Optionally) -> Int { (value.maybe?() ?? 0) + (value.perhaps ?? 0) }
