// SPDX-License-Identifier: GPL-3.0-or-later
// Intercepts ⌘Tab at the session level, before the Dock's own switcher sees it.
import Cocoa

enum HotKey {
    private static var tap: CFMachPort?

    @MainActor
    static func install() {
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: callback, userInfo: nil) else {
            NSLog("cTab: could not create the event tap (is Accessibility permission granted?)")
            return
        }
        self.tap = tap
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        setNativeSwitcher(false)
    }

    private static let callback: CGEventTapCallBack = { _, type, event, _ in
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = HotKey.tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        let flags = event.flags
        let swallow = MainActor.assumeIsolated { Switcher.shared.handle(type, keyCode: code, flags: flags) }
        return swallow ? nil : Unmanaged.passUnretained(event)
    }
}
