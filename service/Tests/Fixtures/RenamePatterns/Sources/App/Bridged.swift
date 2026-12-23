import CBridge
import Foundation

// Objective-C and C, under the names Swift gives them.
final class Listener: NSObject, BridgeDelegate {
    var heard = 0
    func bridgeDidLoad(_ item: Int32) { heard += Int(item) }
    @objc(renamedForObjC) func swiftSide() -> Int { heard }
}
func bridged() -> Int {
    let object = BridgeObject.sharedBridge()
    let listener = Listener()
    object.delegate = listener
    object.loadItem(3)
    object.amount += bridge_add(1, 2) + bridgeNamed(1)
    let shade: BridgeShade = .dark
    return Int(object.sum(of: 1, with: 2)) + Int(object.amount) + listener.swiftSide() + (shade == .light ? 1 : 0)
}
