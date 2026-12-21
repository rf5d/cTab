// SPDX-License-Identifier: GPL-3.0-or-later
// App life cycle, the permission cTab depends on, and the menu-bar menu.
import AppKit
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    /// True while cTab owns ⌘Tab; false while it waits for permission and the system switcher works as usual.
    private var isRunning = false
    private var permissionTimer: Timer?
    private var activity: NSObjectProtocol?

    /// macOS 27.3 moved window managers and the like out of the Accessibility page.
    private var permissionPage: String {
        if #available(macOS 27.3, *) { return "System & App Protection Override" }
        if #available(macOS 27, *) { return "Device Control and Data Access" }
        return "Accessibility"
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // cTab is idle until ⌘Tab, which is just what App Nap looks for; a napping app would miss the moment.
        // This costs nothing while idle and lets the Mac sleep as usual.
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                         reason: "Respond to ⌘Tab at once")

        // A hung app must never stall the switcher.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.25)

        let menu = NSMenu()
        menu.delegate = self
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.menu = menu
        statusItem = item

        // The system posts this when any app's privacy permissions change.
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque(), { _, _, _, _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { (NSApp.delegate as? AppDelegate)?.permissionsChanged() }
            }
        }, "com.apple.tcc.access.changed" as CFString, nil, .deliverImmediately)

        updatePermission()
        updateIcon()
        if !isRunning { askForPermission() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        setNativeSwitcher(true)
    }

    // MARK: Permission

    private func permissionsChanged() {
        // The answer can lag a little behind the notification.
        for delay in [0.1, 1.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                MainActor.assumeIsolated { (NSApp.delegate as? AppDelegate)?.updatePermission() }
            }
        }
    }

    private func updatePermission() {
        let trusted = AXIsProcessTrusted()
        if trusted && !isRunning {
            isRunning = HotKey.install()
            if isRunning { WindowTracker.shared.start() }
        } else if !trusted && isRunning {
            HotKey.uninstall()
            Switcher.shared.cancel()
            WindowTracker.shared.stop()
            isRunning = false
        } else if isRunning {
            return
        }
        updateIcon()

        // Belt and braces while waiting, in case the notification never comes. Nothing polls once cTab works.
        permissionTimer?.invalidate()
        permissionTimer = nil
        if !isRunning {
            let timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: false) { _ in
                MainActor.assumeIsolated { (NSApp.delegate as? AppDelegate)?.updatePermission() }
            }
            timer.tolerance = 0.5
            permissionTimer = timer
        }
    }

    private func askForPermission() {
        if #available(macOS 27.3, *) {
            // There is no system prompt any more: get listed under “Recently Requested” and open the page.
            _ = CGRequestPostEventAccess()
            openPermissionSettings()
        } else {
            _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        }
    }

    @objc private func openPermissionSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Menu

    private func updateIcon() {
        statusItem?.button?.image = NSImage(systemSymbolName: isRunning ? "rectangle.stack" : "exclamationmark.triangle",
                                            accessibilityDescription: "cTab")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector?, on: Bool = false) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.state = on ? .on : .off
            menu.addItem(item)
        }

        if !isRunning {
            add("⌘Tab Is Not Active: Allow cTab in “\(permissionPage)”…", #selector(openPermissionSettings))
            menu.addItem(.separator())
        }
        if #available(macOS 14, *) {
            add("Show Window Previews", #selector(togglePreviews), on: Switcher.shared.previewsEnabled)
        }
        add("Launch at Login", #selector(toggleLogin), on: SMAppService.mainApp.status == .enabled)
        menu.addItem(.separator())
        add("cTab \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev")", nil)
        menu.addItem(NSMenuItem(title: "Quit cTab", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    @objc private func togglePreviews() {
        Switcher.shared.previewsEnabled.toggle()
        if Switcher.shared.previewsEnabled && !CGPreflightScreenCaptureAccess() {
            _ = CGRequestScreenCaptureAccess()
        }
    }

    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled { try service.unregister() } else { try service.register() }
        } catch {
            NSLog("cTab: could not change the login item: \(error.localizedDescription)")
        }
        // The user turned it off in System Settings before: only they can turn it back on.
        if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }
}
