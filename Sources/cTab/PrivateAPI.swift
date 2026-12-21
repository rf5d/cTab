// SPDX-License-Identifier: GPL-3.0-or-later
// Private macOS APIs. They are resolved at runtime (dlsym), not linked, so if a future macOS
// removes one, cTab loses a refinement instead of failing to launch.
import AppKit

private let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
private let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)

private func sym<T>(_ name: String, _: T.Type) -> T? {
    guard let p = dlsym(rtldDefault, name) ?? skyLight.flatMap({ dlsym($0, name) }) else { return nil }
    return unsafeBitCast(p, to: T.self)
}

private typealias GetWindowFn = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
private typealias HotKeyFn = @convention(c) (Int32, Bool) -> CGError
private typealias PSNFn = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
private typealias SetFrontFn = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> CGError
private typealias PostEventFn = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> CGError
private typealias ConnectionFn = @convention(c) () -> Int32
private typealias DisplaySpacesFn = @convention(c) (Int32) -> Unmanaged<CFArray>?
private typealias WindowSpacesFn = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?

private enum Fn {
    static let getWindow = sym("_AXUIElementGetWindow", GetWindowFn.self)
    static let setHotKey = sym("CGSSetSymbolicHotKeyEnabled", HotKeyFn.self)
    static let psnForPID = sym("GetProcessForPID", PSNFn.self)
    static let setFront = sym("_SLPSSetFrontProcessWithOptions", SetFrontFn.self)
    static let postEvent = sym("SLPSPostEventRecordTo", PostEventFn.self)
    static let connection = sym("CGSMainConnectionID", ConnectionFn.self)
    static let displaySpaces = sym("CGSCopyManagedDisplaySpaces", DisplaySpacesFn.self)
    static let windowSpaces = sym("CGSCopySpacesForWindows", WindowSpacesFn.self)
}

/// The CGWindowID behind an Accessibility window element.
func windowID(of element: AXUIElement) -> CGWindowID? {
    var id: CGWindowID = 0
    guard let f = Fn.getWindow, f(element, &id) == .success, id != 0 else { return nil }
    return id
}

/// Turns the system ⌘Tab / ⌘⇧Tab switcher (symbolic hot keys 1 and 2) on or off.
func setNativeSwitcher(_ enabled: Bool) {
    guard let f = Fn.setHotKey else { return }
    _ = f(1, enabled)
    _ = f(2, enabled)
}

/// The Spaces showing right now, one per display. nil if macOS won't tell.
func visibleSpaces() -> Set<UInt64>? {
    guard let connection = Fn.connection, let f = Fn.displaySpaces,
          let displays = f(connection())?.takeRetainedValue() as? [NSDictionary] else { return nil }
    let ids = displays.compactMap { ($0["Current Space"] as? NSDictionary)?["id64"] as? UInt64 }
    return ids.isEmpty ? nil : Set(ids)
}

/// Whether a window lives on a Space that isn't showing. An off-screen window on a *visible* Space
/// is one its app has closed or hidden, not somewhere the user could go.
func isOnOtherSpace(_ id: CGWindowID, visible: Set<UInt64>) -> Bool {
    guard let connection = Fn.connection, let f = Fn.windowSpaces else { return true }
    let allSpaces: Int32 = 7
    guard let spaces = f(connection(), allSpaces, [NSNumber(value: id)] as CFArray)?.takeRetainedValue() as? [NSNumber] else { return false }
    return !spaces.isEmpty && !spaces.contains { visible.contains($0.uint64Value) }
}

/// Brings exactly one window to the front and makes it key — like clicking it — without pulling
/// the app's other windows forward (the technique AltTab and yabai use). Falls back to Accessibility.
func bringToFront(pid: pid_t, windowID wid: CGWindowID, element: AXUIElement) {
    var psn = ProcessSerialNumber()
    if let psnFor = Fn.psnForPID, let setFront = Fn.setFront, let post = Fn.postEvent, psnFor(pid, &psn) == 0 {
        _ = setFront(&psn, wid, 0x200) // kCPSUserGenerated
        // A synthetic click addressed to the window but far outside its content, so nothing gets pressed.
        // The record is 0xF8 bytes long, but newer WindowServers read a little past that: keep the slack.
        var record = [UInt8](repeating: 0, count: 0x100)
        record[0x04] = 0xF8
        record[0x3A] = 0x10
        record.withUnsafeMutableBytes { raw in
            let outside = CGPoint(x: 300_000, y: 300_000)
            raw.storeBytes(of: outside, toByteOffset: 0x10, as: CGPoint.self)
            raw.storeBytes(of: outside, toByteOffset: 0x20, as: CGPoint.self)
            raw.storeBytes(of: wid, toByteOffset: 0x3C, as: CGWindowID.self)
        }
        for phase: UInt8 in [1, 2] { // mouse down, mouse up
            record[0x08] = phase
            _ = record.withUnsafeMutableBufferPointer { post(&psn, $0.baseAddress!) }
        }
    } else {
        AXUIElementCreateApplication(pid).set(kAXFrontmostAttribute, kCFBooleanTrue)
    }
    AXUIElementPerformAction(element, kAXRaiseAction as CFString)
}
