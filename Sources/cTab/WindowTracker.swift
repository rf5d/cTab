// SPDX-License-Identifier: GPL-3.0-or-later
// Keeps the list of windows and their most-recently-used order in memory, updated by Accessibility
// and NSWorkspace events, so pressing ⌘Tab never has to wait for another app. No timers, no polling.
import AppKit

final class TrackedWindow {
    let element: AXUIElement
    let id: CGWindowID
    let pid: pid_t
    var title: String
    /// The title has changed since it was read. Some apps retitle several times a second, so it is
    /// read again only when the switcher shows it.
    var titleIsStale = false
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

private final class TrackedApp {
    let app: NSRunningApplication
    let observer: AXObserver
    var used: UInt64 = 0

    init(app: NSRunningApplication, observer: AXObserver) {
        self.app = app
        self.observer = observer
    }
}

enum SwitchItem {
    case window(TrackedWindow)
    /// An app whose windows are all on other Spaces (including full-screen apps).
    case app(NSRunningApplication)
    /// An app that keeps running with all its windows closed.
    case background(NSRunningApplication)

    var pid: pid_t {
        switch self {
        case .window(let w): return w.pid
        case .app(let a), .background(let a): return a.processIdentifier
        }
    }

    var isBackground: Bool {
        if case .background = self { return true }
        return false
    }

    var windowID: CGWindowID? {
        if case .window(let w) = self { return w.id }
        return nil
    }
}

/// Window notifications carry the window's id as their context, so handling one takes no calls to the app.
private let windowNotifications = [
    kAXUIElementDestroyedNotification,
    kAXTitleChangedNotification,
    kAXWindowMiniaturizedNotification,
    kAXWindowDeminiaturizedNotification,
]

private let axCallback: AXObserverCallback = { _, element, notification, context in
    let id = CGWindowID(truncatingIfNeeded: UInt(bitPattern: context))
    MainActor.assumeIsolated {
        if id == 0 {
            WindowTracker.shared.appEvent(element, notification as String)
        } else {
            WindowTracker.shared.windowEvent(id, element, notification as String)
        }
    }
}

@MainActor
final class WindowTracker: NSObject {
    static let shared = WindowTracker()

    private var windows: [CGWindowID: TrackedWindow] = [:]
    private var apps: [pid_t: TrackedApp] = [:]
    private var clock: UInt64 = 0
    private var isRunning = false
    /// Apps that didn't answer when asked about their windows, and will be asked again.
    private var retrying = Set<pid_t>()

    func start() {
        guard !isRunning else { return }
        isRunning = true
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(self, selector: #selector(appLaunched), name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        nc.addObserver(self, selector: #selector(appTerminated), name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        nc.addObserver(self, selector: #selector(appActivated), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        nc.addObserver(self, selector: #selector(spaceChanged), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)

        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular { watch(app) }

        // Seed the recency order from the current front-to-back stacking order.
        for d in windowList(.optionOnScreenOnly).reversed() {
            guard let id = d[kCGWindowNumber] as? CGWindowID, let w = windows[id] else { continue }
            touch(w)
        }
        if let front = NSWorkspace.shared.frontmostApplication { noteActive(front) }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        for pid in Array(apps.keys) { unwatch(pid) }
    }

    // MARK: Queries

    /// Everything to show in the switcher, most recently used first; apps without windows at the end.
    func snapshot() -> [SwitchItem] {
        var existing = Set<CGWindowID>()
        var onScreen = Set<CGWindowID>()
        var offScreen: [pid_t: [CGWindowID]] = [:]
        let list = windowList(.optionAll)
        for d in list {
            guard let id = d[kCGWindowNumber] as? CGWindowID else { continue }
            existing.insert(id)
            if d[kCGWindowIsOnscreen] as? Bool == true {
                onScreen.insert(id)
            } else if d[kCGWindowLayer] as? Int == 0, d[kCGWindowAlpha] as? Double ?? 0 > 0,
                      let pid = d[kCGWindowOwnerPID] as? pid_t, apps[pid] != nil,
                      let b = d[kCGWindowBounds] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b as CFDictionary),
                      r.width >= 100, r.height >= 100 {
                offScreen[pid, default: []].append(id)
            }
        }
        // Now and then an app closes a window without a word.
        if !list.isEmpty {
            for id in windows.keys.filter({ !existing.contains($0) }) { remove(id) }
        }

        noteFrontWindow()

        var result: [(used: UInt64, id: UInt32, item: SwitchItem)] = []
        var hasWindow = Set<pid_t>()
        for w in windows.values where onScreen.contains(w.id) || w.minimized || apps[w.pid]?.app.isHidden == true {
            result.append((w.used, w.id, .window(w)))
            hasWindow.insert(w.pid)
        }
        offScreen = offScreen.filter { !hasWindow.contains($0.key) }
        if !offScreen.isEmpty {
            let visible = visibleSpaces()
            for (pid, ids) in offScreen {
                guard let app = apps[pid] else { continue }
                // If macOS won't say which Spaces are showing, better one tile too many than an app out of reach.
                if let visible, !ids.contains(where: { isOnOtherSpace($0, visible: visible) }) { continue }
                result.append((app.used, UInt32(pid), .app(app.app)))
                hasWindow.insert(pid)
            }
        }
        // Finder never quits, so it would always be here.
        let background = apps.filter { pid, app in
            !hasWindow.contains(pid) && app.app.activationPolicy == .regular && app.app.bundleIdentifier != "com.apple.finder"
        }.map { pid, app in (used: app.used, id: UInt32(pid), item: SwitchItem.background(app.app)) }

        // The id settles ties between windows that haven't been used yet, so they don't change places every time.
        return [result, background].flatMap { $0.sorted { ($0.used, $0.id) > ($1.used, $1.id) }.map(\.item) }
    }

    /// Re-reads titles that have changed. Returns whether any did. An app that doesn't answer is asked once.
    func refreshTitles(_ items: [SwitchItem]) -> Bool {
        var changed = false
        var silent = Set<pid_t>()
        for case .window(let w) in items where w.titleIsStale && !silent.contains(w.pid) {
            guard let title: String = w.element.get(kAXTitleAttribute) else {
                silent.insert(w.pid)
                continue
            }
            w.titleIsStale = false
            if title != w.title {
                w.title = title
                changed = true
            }
        }
        return changed
    }

    func isMinimized(_ id: CGWindowID) -> Bool { windows[id]?.minimized == true }

    func touch(_ w: TrackedWindow) {
        clock += 1
        w.used = clock
        apps[w.pid]?.used = clock
    }

    func touch(app pid: pid_t) {
        clock += 1
        apps[pid]?.used = clock
    }

    // MARK: Workspace events

    private func app(in n: Notification) -> NSRunningApplication? {
        n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
    }

    @objc private func appLaunched(_ n: Notification) {
        if let app = app(in: n) { watch(app) }
    }

    @objc private func appTerminated(_ n: Notification) {
        if let app = app(in: n) { unwatch(app.processIdentifier) }
    }

    @objc private func appActivated(_ n: Notification) {
        if let app = app(in: n) { noteActive(app) }
    }

    @objc private func spaceChanged(_ n: Notification) {
        // Accessibility only lists windows of the current Space, so pick up the ones we haven't seen.
        for pid in apps.keys { scan(pid) }
    }

    private func noteActive(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        // Self-heal: start watching an app we missed, or pick up windows we didn't see.
        if apps[pid] == nil { watch(app) } else { scan(pid) }
        touch(app: pid)
        touchFocusedWindow(of: pid)
    }

    // MARK: Accessibility events

    fileprivate func appEvent(_ element: AXUIElement, _ notification: String) {
        let pid = element.pid
        if notification == kAXWindowCreatedNotification {
            add(element, pid: pid)
        } else if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid { // focused window changed
            touchFocusedWindow(of: pid)
        }
    }

    fileprivate func windowEvent(_ id: CGWindowID, _ element: AXUIElement, _ notification: String) {
        guard let w = windows[id] else { return }
        switch notification {
        case kAXTitleChangedNotification: w.titleIsStale = true
        case kAXWindowMiniaturizedNotification: w.minimized = true
        case kAXWindowDeminiaturizedNotification: w.minimized = false
        case kAXUIElementDestroyedNotification: if CFEqual(element, w.element) { remove(id) }
        default: break
        }
    }

    // MARK: Internals

    /// Makes sure the window the user is in comes first, even if its app never reported the focus change.
    /// Otherwise ⌘Tab could "switch" to the very same window and seem to do nothing.
    private func noteFrontWindow() {
        guard let front = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
        for d in windowList(.optionOnScreenOnly) { // front to back
            guard d[kCGWindowLayer] as? Int == 0, d[kCGWindowOwnerPID] as? pid_t == front,
                  let id = d[kCGWindowNumber] as? CGWindowID, let w = windows[id] else { continue }
            if windows.values.contains(where: { $0.used > w.used }) { touch(w) }
            return
        }
    }

    private func windowList(_ option: CGWindowListOption) -> [NSDictionary] {
        CGWindowListCopyWindowInfo([option, .excludeDesktopElements], kCGNullWindowID) as? [NSDictionary] ?? []
    }

    private func touchFocusedWindow(of pid: pid_t) {
        if let focused: AXUIElement = AXUIElementCreateApplication(pid).get(kAXFocusedWindowAttribute),
           let w = add(focused, pid: pid) {
            touch(w)
        }
    }

    private func watch(_ app: NSRunningApplication, attempt: Int = 0) {
        let pid = app.processIdentifier
        guard isRunning, pid != getpid(), apps[pid] == nil, !app.isTerminated else { return }
        var observer: AXObserver?
        let appElement = AXUIElementCreateApplication(pid)
        guard app.activationPolicy == .regular,
              AXObserverCreate(pid, axCallback, &observer) == .success, let observer,
              AXObserverAddNotification(observer, appElement, kAXWindowCreatedNotification as CFString, nil) == .success else {
            // A freshly launched app becomes a regular one, and answers Accessibility, only after a moment.
            // If it takes longer than this, activating it is another chance.
            if attempt < 6 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25 * Double(attempt + 1)) {
                    MainActor.assumeIsolated { WindowTracker.shared.watch(app, attempt: attempt + 1) }
                }
            }
            return
        }
        AXObserverAddNotification(observer, appElement, kAXFocusedWindowChangedNotification as CFString, nil)
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        apps[pid] = TrackedApp(app: app, observer: observer)
        Switcher.shared.warm(app)
        scan(pid)
        if app.isActive { touchFocusedWindow(of: pid) }
    }

    private func unwatch(_ pid: pid_t) {
        guard let app = apps.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(app.observer), .commonModes)
        for id in windows.values.filter({ $0.pid == pid }).map(\.id) { remove(id) }
        Switcher.shared.forget(pid: pid)
    }

    /// Picks up the app's windows we don't know yet. An app that has been idle for long can be too slow
    /// to answer the first time, so it is asked again a few times, less and less often.
    private func scan(_ pid: pid_t, attempt: Int = 0) {
        guard apps[pid] != nil else { return }
        if let list: [AXUIElement] = AXUIElementCreateApplication(pid).get(kAXWindowsAttribute) {
            var answered = true
            for w in list where add(w, pid: pid) == nil && !isAnswering(w) {
                answered = false
                break
            }
            if answered { return }
        }
        guard attempt < 5, retrying.insert(pid).inserted else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5 * Double(1 << attempt)) {
            MainActor.assumeIsolated {
                let tracker = WindowTracker.shared
                tracker.retrying.remove(pid)
                tracker.scan(pid, attempt: attempt + 1)
            }
        }
    }

    /// Tells a window we don't want from one whose app didn't answer.
    private func isAnswering(_ element: AXUIElement) -> Bool {
        let role: String? = element.get(kAXRoleAttribute)
        return role != nil
    }

    /// Whether a window is one to switch to. Apps that draw their own windows often leave the subrole out
    /// or make one up: there, a title and a reasonable size tell a real window from a tooltip or a popup.
    private func isSwitchable(role: String?, subrole: String?, title: String, size: CGSize) -> Bool {
        guard role == kAXWindowRole else { return false }
        switch subrole {
        case kAXStandardWindowSubrole, kAXDialogSubrole: return true
        case kAXFloatingWindowSubrole, kAXSystemFloatingWindowSubrole, kAXSystemDialogSubrole: return false
        default: return !title.isEmpty && size.width >= 100 && size.height >= 50
        }
    }

    @discardableResult
    private func add(_ element: AXUIElement, pid: pid_t) -> TrackedWindow? {
        guard let observer = apps[pid]?.observer, let id = windowID(of: element) else { return nil }
        if let known = windows[id] { return known }
        guard let v = element.get([kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXMinimizedAttribute, kAXSizeAttribute])
        else { return nil }
        let title = v[2] as? String ?? ""
        var size = CGSize.zero
        if CFGetTypeID(v[4] as CFTypeRef) == AXValueGetTypeID() { AXValueGetValue(v[4] as! AXValue, .cgSize, &size) }
        guard isSwitchable(role: v[0] as? String, subrole: v[1] as? String, title: title, size: size) else { return nil }
        let w = TrackedWindow(element: element, id: id, pid: pid, title: title, minimized: v[3] as? Bool ?? false)
        windows[id] = w
        for n in windowNotifications {
            AXObserverAddNotification(observer, element, n as CFString, UnsafeMutableRawPointer(bitPattern: UInt(id)))
        }
        return w
    }

    private func remove(_ id: CGWindowID) {
        windows[id] = nil
        Switcher.shared.forget(windowID: id)
    }
}
