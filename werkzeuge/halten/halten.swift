import AppKit
import CoreGraphics
if !AXIsProcessTrusted() { print("Bedienungshilfen fuer das Terminal fehlen"); exit(2) }
let taste = CGKeyCode(Int(CommandLine.arguments[1]) ?? 124)
let dauer = Double(CommandLine.arguments[2]) ?? 3
let q = CGEventSource(stateID: .hidSystemState)
CGEvent(keyboardEventSource: q, virtualKey: taste, keyDown: true)?.post(tap: .cghidEventTap)
Thread.sleep(forTimeInterval: 0.4)
let ende = Date().addingTimeInterval(dauer - 0.4)
while Date() < ende {
    let e = CGEvent(keyboardEventSource: q, virtualKey: taste, keyDown: true)
    e?.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
    e?.post(tap: .cghidEventTap)
    Thread.sleep(forTimeInterval: 0.05)
}
CGEvent(keyboardEventSource: q, virtualKey: taste, keyDown: false)?.post(tap: .cghidEventTap)
