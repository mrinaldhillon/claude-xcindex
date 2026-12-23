import Foundation
import Kit

// Where reading the source as text goes wrong: regular expressions, module
// selectors, attributes that are calls, comments between a name's parts.
struct Sheet { var width: Int = 1; var caption: String?; var onClose: () -> Int = { 0 } }
func regexes(_ text: String) -> [Int] {
    let first = Sheet(width: 1, caption: text.contains(#/\)"/#) ? "a" : nil, onClose: { 1 })
    let second = Sheet(caption: text.contains(#/https?:///#) ? nil : "b") { 2 }
    return [first.width, second.onClose(), Sheet /* caption: */ (width: /* ) */ 3, caption: "): \(Sheet(width: 4).width)").width]
}
@propertyWrapper struct Stepped { var wrappedValue: Int; var step = 1; var projectedValue: Int { step } }
struct Stairs { @Stepped(step: 2) var height = 1; @Stepped var depth = 2; func climb() -> Int { height + $height + depth + $depth } }
func selectors() -> Int {
    let remote: Kit::Remote = Kit::Remote(level: 1)
    return Kit::kitFunction(scale: 2) + remote.Kit::doubled().level + App::Sheet(width: 2).width + Kit::kitConstant
}
#if NEVER_BUILT
func unbuiltText(_ text: String) -> Int { text.contains(#/"https?:///#) ? Sheet().width : App::Sheet().App::width }
#endif
