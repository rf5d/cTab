// SPDX-License-Identifier: GPL-3.0-or-later
import Cocoa
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A hung app must never stall the switcher.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.25)

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "rectangle.stack", accessibilityDescription: "cTab")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item

        let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if AXIsProcessTrustedWithOptions(prompt) {
            start()
        } else {
            // Wait until the user grants Accessibility in System Settings.
            Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
                guard AXIsProcessTrusted() else { return }
                timer.invalidate()
                MainActor.assumeIsolated { self?.start() }
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        setNativeSwitcher(true)
    }

    private func start() {
        WindowTracker.shared.start()
        HotKey.install()
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let previews = NSMenuItem(title: "Show Window Previews", action: #selector(togglePreviews), keyEquivalent: "")
        previews.target = self
        previews.state = Switcher.shared.previewsEnabled ? .on : .off
        if #unavailable(macOS 14) { previews.action = nil } // needs macOS 14 screenshots API
        menu.addItem(previews)

        let login = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)

        menu.addItem(.separator())
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        menu.addItem(NSMenuItem(title: "cTab \(version)", action: nil, keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Quit cTab", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    @objc private func togglePreviews() {
        Switcher.shared.previewsEnabled.toggle()
        if Switcher.shared.previewsEnabled && !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
        }
    }

    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled { try service.unregister() } else { try service.register() }
        } catch {
            NSSound.beep()
        }
    }
}
