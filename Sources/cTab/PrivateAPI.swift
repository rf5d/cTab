// SPDX-License-Identifier: GPL-3.0-or-later
// Private macOS APIs. They are resolved at runtime (dlsym), not linked, so if a future macOS
// removes one, cTab degrades to public Accessibility calls instead of failing to launch.
import Cocoa

private let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
private let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)

private func sym<T>(_ name: String, _: T.Type) -> T? {
    guard let p = skyLight.flatMap({ dlsym($0, name) }) ?? dlsym(rtldDefault, name) else { return nil }
    return unsafeBitCast(p, to: T.self)
}

private typealias GetWindowFn = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
private typealias HotKeyFn = @convention(c) (Int32, Bool) -> CGError
private typealias PSNFn = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
private typealias SetFrontFn = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> CGError
private typealias PostEventFn = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> CGError

private enum Fn {
    static let getWindow = sym("_AXUIElementGetWindow", GetWindowFn.self)
    static let setHotKey = sym("CGSSetSymbolicHotKeyEnabled", HotKeyFn.self)
    static let psnForPID = sym("GetProcessForPID", PSNFn.self)
    static let setFront = sym("_SLPSSetFrontProcessWithOptions", SetFrontFn.self)
    static let postEvent = sym("SLPSPostEventRecordTo", PostEventFn.self)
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
    for key: Int32 in [1, 2] { _ = f(key, enabled) }
}

/// Brings exactly one window to the front and makes it key — like clicking it — without pulling
/// the app's other windows forward (the technique AltTab uses). Falls back to Accessibility.
func bringToFront(pid: pid_t, windowID wid: CGWindowID, element: AXUIElement) {
    var psn = ProcessSerialNumber()
    if let psnFor = Fn.psnForPID, let setFront = Fn.setFront, let post = Fn.postEvent, psnFor(pid, &psn) == 0 {
        _ = setFront(&psn, wid, 0x200) // kCPSUserGenerated
        var record = [UInt8](repeating: 0, count: 0xF8)
        record[0x04] = 0xF8
        record[0x3A] = 0x10
        withUnsafeBytes(of: wid.littleEndian) { for (i, b) in $0.enumerated() { record[0x3C + i] = b } }
        for i in 0x20..<0x30 { record[i] = 0xFF }
        for phase: UInt8 in [1, 2] {
            record[0x08] = phase
            _ = record.withUnsafeMutableBufferPointer { post(&psn, $0.baseAddress!) }
        }
    } else {
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    }
    AXUIElementPerformAction(element, kAXRaiseAction as CFString)
}
