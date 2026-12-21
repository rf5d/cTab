// SPDX-License-Identifier: GPL-3.0-or-later
// Keyboard input. While the switcher is closed, cTab only owns two registered hot keys (⌘Tab and ⌘⇧Tab):
// no other keystroke ever reaches it, and typing never waits for it. The event tap that reads the rest
// of the keyboard (arrows, Esc, releasing ⌘) is on only while the switcher is open.
import AppKit
import Carbon.HIToolbox

private let backwardID: UInt32 = 2

private let hotKeyCallback: EventHandlerUPP = { _, event, _ in
    var id = EventHotKeyID()
    GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                      MemoryLayout<EventHotKeyID>.size, nil, &id)
    let backward = id.id == backwardID
    MainActor.assumeIsolated { Switcher.shared.hotKeyPressed(backward: backward) }
    return noErr
}

private let tapCallback: CGEventTapCallBack = { _, type, event, _ in
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        MainActor.assumeIsolated { if Switcher.shared.isActive { HotKey.setTapEnabled(true) } }
        return Unmanaged.passUnretained(event)
    }
    let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
    let flags = event.flags
    let swallow = MainActor.assumeIsolated { Switcher.shared.handle(type, keyCode: code, flags: flags) }
    return swallow ? nil : Unmanaged.passUnretained(event)
}

@MainActor
enum HotKey {
    private static var tap: CFMachPort?
    private static var tapSource: CFRunLoopSource?
    private static var handler: EventHandlerRef?
    private static var hotKeys: [EventHotKeyRef] = []

    /// Takes ⌘Tab over from the system. Returns false, changing nothing, if macOS doesn't allow it (yet).
    static func install() -> Bool {
        guard tap == nil else { return true }
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: tapCallback, userInfo: nil) else { return false }
        CGEvent.tapEnable(tap: tap, enable: false)
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        self.tap = tap
        tapSource = source

        setNativeSwitcher(false) // the system matches its own ⌘Tab before anyone else's hot keys
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetEventDispatcherTarget(), hotKeyCallback, 1, &spec, nil, &handler)
        for (id, modifiers) in [(UInt32(1), cmdKey), (backwardID, cmdKey | shiftKey)] {
            var ref: EventHotKeyRef?
            let hotKeyID = EventHotKeyID(signature: 0x6354_6162, id: id) // "cTab"
            if RegisterEventHotKey(UInt32(kVK_Tab), UInt32(modifiers), hotKeyID, GetEventDispatcherTarget(), 0, &ref) == noErr, let ref {
                hotKeys.append(ref)
            }
        }
        if hotKeys.count < 2 {
            NSLog("cTab: could not register the ⌘Tab hot keys")
            uninstall()
            return false
        }
        return true
    }

    /// Gives ⌘Tab back to the system.
    static func uninstall() {
        // A live tap whose permission is gone can freeze all keyboard and mouse input: get rid of it first.
        if let tap { CFMachPortInvalidate(tap) }
        if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
        tap = nil
        tapSource = nil
        hotKeys.forEach { UnregisterEventHotKey($0) }
        hotKeys = []
        if let handler { RemoveEventHandler(handler) }
        handler = nil
        setNativeSwitcher(true)
    }

    static func setTapEnabled(_ enabled: Bool) {
        if let tap { CGEvent.tapEnable(tap: tap, enable: enabled) }
    }
}
