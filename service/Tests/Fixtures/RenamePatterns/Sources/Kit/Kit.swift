// A module whose public names another module uses, some under the same names.
public struct Remote: Equatable {
    public var level: Int
    public static let zeroRemote = Remote(level: 0)
    public init(level: Int) { self.level = level }
    public func doubled() -> Remote { Remote(level: level * 2) }
}

public protocol Service {
    associatedtype Output
    var isReady: Bool { get }
    static var serviceName: String { get }
    func perform(_ input: Int) -> Output
    func fallback() -> Int
}

public extension Service {
    func fallback() -> Int { 0 }
    var summary: String { "\(Self.serviceName) \(isReady)" }
}

public func kitFunction(scale: Int = 1) -> Int { scale }
public let kitConstant = 4
public enum Shared { case kitCase }
open class OpenBase {
    public init() {}
    open func refresh(force: Bool) -> Int { 1 }
    open var title: String { "base" }
}
@available(*, deprecated, renamed: "kitFunction")
public func oldKitFunction() -> Int { kitFunction() }
