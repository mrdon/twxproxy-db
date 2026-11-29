// click X Y [right|double]: a real mouse click at global screen coordinates (CGEvent).
import Cocoa
let a = CommandLine.arguments
if a.count < 3 { print("usage: click X Y [right|double]"); exit(2) }
let p = CGPoint(x: Double(a[1])!, y: Double(a[2])!)
let right = a.count > 3 && a[3] == "right"
let dbl = a.count > 3 && a[3] == "double"
if a[1] == "-1" { print("PostEvent access:", CGPreflightPostEventAccess(), "AX trusted:", AXIsProcessTrusted()); exit(0) }
let down: CGEventType = right ? .rightMouseDown : .leftMouseDown
let up: CGEventType = right ? .rightMouseUp : .leftMouseUp
let btn: CGMouseButton = right ? .right : .left
func post(_ t: CGEventType, _ n: Int64 = 1) {
  let e = CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: btn)!
  e.setIntegerValueField(.mouseEventClickState, value: n)
  e.post(tap: .cghidEventTap)
}
post(.mouseMoved); usleep(150_000)
post(down); usleep(60_000); post(up)
if dbl { usleep(60_000); post(down, 2); usleep(60_000); post(up, 2) }
