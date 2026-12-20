// SPDX-License-Identifier: GPL-3.0-or-later
// Keeps the list of windows and their most-recently-used order in memory, updated by
// Accessibility and NSWorkspace events, so pressing ⌘Tab never has to query other apps.
import Cocoa

final class TrackedWindow {
    let element: AXUIElement
    let id: CGWindowID
    let pid: pid_t
    var title: String
    var minimized: Bool
    /// Logical clock: bigger means used more recently.
    var used: UInt64 = 0

    init(element: AXUIElement, id: CGWindowID, pid: pid_t, title: String, minimized: Bool) {
        self.element = element
        self.id = id
        self.pid = pid
        self.title = title
        self.minimized = minimized
    }
}

enum SwitchItem {
    case window(TrackedWindow)
    /// An app whose windows are all on other Spaces (including full-screen apps).
    case app(NSRunningApplication)

    var pid: pid_t {
        switch self {
        case .window(let w): return w.pid
        case .app(let a): return a.processIdentifier
        }
    }

    var windowID: CGWindowID? {
        if case .window(let w) = self { return w.id }
        return nil
    }
}

private let perWindowNotifications = [
    kAXUIElementDestroyedNotification,
    kAXTitleChangedNotification,
    kAXWindowMiniaturizedNotification,
    kAXWindowDeminiaturizedNotification,
]

private let axCallback: AXObserverCallback = { _, element, notification, _ in
    MainActor.assumeIsolated { WindowTracker.shared.handle(element, notification as String) }
}

@MainActor
final class WindowTracker: NSObject {
    static let shared = WindowTracker()

    private var windows: [CGWindowID: TrackedWindow] = [:]
    private var observers: [pid_t: AXObserver] = [:]
    private var appUsed: [pid_t: UInt64] = [:]
    private var clock: UInt64 = 0
    private let me = getpid()

    func start() {
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(self, selector: #selector(appLaunched), name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        nc.addObserver(self, selector: #selector(appTerminated), name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        nc.addObserver(self, selector: #selector(appActivated), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        nc.addObserver(self, selector: #selector(spaceChanged), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)

        for app in NSWorkspace.shared.runningApplications { watch(app) }

        // Seed the recency order from the current front-to-back stacking order.
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for d in info.reversed() where (d[kCGWindowLayer as String] as? Int) == 0 {
            guard let id = d[kCGWindowNumber as String] as? CGWindowID,
                  let pid = d[kCGWindowOwnerPID as String] as? pid_t else { continue }
            let t = tick()
            windows[id]?.used = t
            appUsed[pid] = t
        }
        if let front = NSWorkspace.shared.frontmostApplication { appUsed[front.processIdentifier] = tick() }

        // Apps that didn't answer Accessibility yet (just launched, or permission granted a moment
        // ago) get picked up later. Cheap: only apps we aren't watching are touched.
        Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { _ in
            MainActor.assumeIsolated { WindowTracker.shared.watchMissing() }
        }
    }

    private func watchMissing() {
        for app in NSWorkspace.shared.runningApplications where observers[app.processIdentifier] == nil {
            watch(app)
        }
    }

    // MARK: Queries

    /// Everything to show in the switcher, most recently used first.
    func snapshot() -> [SwitchItem] {
        var onScreen = Set<CGWindowID>()
        var offScreenOwners = Set<pid_t>()
        let info = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for d in info where (d[kCGWindowLayer as String] as? Int) == 0 {
            guard let id = d[kCGWindowNumber as String] as? CGWindowID,
                  let pid = d[kCGWindowOwnerPID as String] as? pid_t else { continue }
            if (d[kCGWindowIsOnscreen as String] as? Bool) == true {
                onScreen.insert(id)
            } else if (d[kCGWindowAlpha as String] as? Double ?? 0) > 0,
                      let b = d[kCGWindowBounds as String] as? NSDictionary,
                      let r = CGRect(dictionaryRepresentation: b as CFDictionary),
                      r.width >= 100, r.height >= 100 {
                offScreenOwners.insert(pid) // most likely a window on another Space
            }
        }

        let apps = NSWorkspace.shared.runningApplications
        let hidden = Set(apps.filter(\.isHidden).map(\.processIdentifier))
        var result: [(UInt64, SwitchItem)] = []
        var hasWindowHere = Set<pid_t>()

        for w in windows.values where onScreen.contains(w.id) || w.minimized || hidden.contains(w.pid) {
            result.append((w.used, .window(w)))
            hasWindowHere.insert(w.pid)
        }
        for app in apps where observers[app.processIdentifier] != nil {
            let pid = app.processIdentifier
            if !hasWindowHere.contains(pid), offScreenOwners.contains(pid) {
                result.append((appUsed[pid] ?? 0, .app(app)))
            }
        }
        return result.sorted { $0.0 > $1.0 }.map(\.1)
    }

    func touch(_ w: TrackedWindow) {
        let t = tick()
        w.used = t
        appUsed[w.pid] = t
    }

    func touch(app pid: pid_t) { appUsed[pid] = tick() }

    // MARK: Workspace events

    @objc private func appLaunched(_ n: Notification) {
        if let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication { watch(app) }
    }

    @objc private func appTerminated(_ n: Notification) {
        guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        let pid = app.processIdentifier
        if let obs = observers.removeValue(forKey: pid) {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .commonModes)
        }
        for (id, w) in windows where w.pid == pid {
            windows[id] = nil
            Switcher.shared.forget(windowID: id)
        }
        appUsed[pid] = nil
        Switcher.shared.forget(pid: pid)
    }

    @objc private func appActivated(_ n: Notification) {
        guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        let pid = app.processIdentifier
        appUsed[pid] = tick()
        // Self-heal: start watching an app we missed, or pick up windows we didn't see.
        if observers[pid] == nil { watch(app) } else { scan(pid) }
        if let focused: AXUIElement = AXUIElementCreateApplication(pid).get(kAXFocusedWindowAttribute),
           let w = add(focused, pid: pid) {
            touch(w)
        }
    }

    @objc private func spaceChanged(_ n: Notification) {
        // Accessibility only lists windows of the current Space, so pick up the ones we haven't seen.
        for pid in observers.keys { scan(pid) }
    }

    // MARK: Accessibility events

    func handle(_ element: AXUIElement, _ notification: String) {
        switch notification {
        case kAXWindowCreatedNotification:
            add(element, pid: element.pid)
        case kAXFocusedWindowChangedNotification:
            let pid = element.pid
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
            let role: String? = element.get(kAXRoleAttribute)
            let focused: AXUIElement? = role == kAXWindowRole ? element : AXUIElementCreateApplication(pid).get(kAXFocusedWindowAttribute)
            if let focused, let w = add(focused, pid: pid) { touch(w) }
        case kAXUIElementDestroyedNotification:
            if let w = find(element) {
                windows[w.id] = nil
                Switcher.shared.forget(windowID: w.id)
            }
        case kAXTitleChangedNotification:
            if let w = find(element) { w.title = element.get(kAXTitleAttribute) ?? w.title }
        case kAXWindowMiniaturizedNotification:
            find(element)?.minimized = true
        case kAXWindowDeminiaturizedNotification:
            find(element)?.minimized = false
        default:
            break
        }
    }

    // MARK: Internals

    private func tick() -> UInt64 {
        clock += 1
        return clock
    }

    private func watch(_ app: NSRunningApplication, attempt: Int = 0) {
        let pid = app.processIdentifier
        guard app.activationPolicy == .regular, pid != me, observers[pid] == nil, !app.isTerminated else { return }
        var created: AXObserver?
        guard AXObserverCreate(pid, axCallback, &created) == .success, let obs = created else { return }
        let appElement = AXUIElementCreateApplication(pid)
        guard AXObserverAddNotification(obs, appElement, kAXWindowCreatedNotification as CFString, nil) == .success else {
            // A freshly launched app answers Accessibility only after a moment.
            if attempt < 8 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25 * Double(attempt + 1)) {
                    MainActor.assumeIsolated { WindowTracker.shared.watch(app, attempt: attempt + 1) }
                }
            }
            return
        }
        AXObserverAddNotification(obs, appElement, kAXFocusedWindowChangedNotification as CFString, nil)
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .commonModes)
        observers[pid] = obs
        scan(pid)
        Switcher.shared.warm(app)
    }

    private func scan(_ pid: pid_t) {
        guard let list: [AXUIElement] = AXUIElementCreateApplication(pid).get(kAXWindowsAttribute) else { return }
        for w in list { add(w, pid: pid) }
    }

    @discardableResult
    private func add(_ element: AXUIElement, pid: pid_t) -> TrackedWindow? {
        guard let id = windowID(of: element) else { return nil }
        if let known = windows[id] { return known }
        let role: String? = element.get(kAXRoleAttribute)
        let subrole: String? = element.get(kAXSubroleAttribute)
        guard role == kAXWindowRole, subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole else { return nil }
        let w = TrackedWindow(element: element, id: id, pid: pid,
                              title: element.get(kAXTitleAttribute) ?? "",
                              minimized: element.get(kAXMinimizedAttribute) ?? false)
        windows[id] = w
        if let obs = observers[pid] {
            for n in perWindowNotifications { AXObserverAddNotification(obs, element, n as CFString, nil) }
        }
        return w
    }

    private func find(_ element: AXUIElement) -> TrackedWindow? {
        if let id = windowID(of: element), let w = windows[id] { return w }
        return windows.values.first { CFEqual($0.element, element) }
    }
}
