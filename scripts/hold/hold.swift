import AppKit
import CoreGraphics
if !AXIsProcessTrusted() { print("Accessibility permission for the Terminal is missing"); exit(2) }
let taste = CGKeyCode(Int(CommandLine.arguments[1]) ?? 124)
let duration = Double(CommandLine.arguments[2]) ?? 3
let q = CGEventSource(stateID: .hidSystemState)
CGEvent(keyboardEventSource: q, virtualKey: taste, keyDown: true)?.post(tap: .cghidEventTap)
Thread.sleep(forTimeInterval: 0.4)
let end = Date().addingTimeInterval(duration - 0.4)
while Date() < end {
    let e = CGEvent(keyboardEventSource: q, virtualKey: taste, keyDown: true)
    e?.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
    e?.post(tap: .cghidEventTap)
    Thread.sleep(forTimeInterval: 0.05)
}
CGEvent(keyboardEventSource: q, virtualKey: taste, keyDown: false)?.post(tap: .cghidEventTap)
