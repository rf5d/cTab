// SPDX-License-Identifier: GPL-3.0-or-later
// cTab — Windows-style ⌘Tab for macOS: switch between windows, not apps, in most-recently-used order.
import Cocoa

// Top-level code runs on the main thread; tell the compiler so.
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate() // NSApplication holds its delegate weakly; this stays alive while run() runs
    app.delegate = delegate
    app.setActivationPolicy(.accessory)

    // Whatever happens, give the user their native ⌘Tab back on exit.
    for sig in [SIGINT, SIGTERM, SIGHUP] {
        signal(sig) { _ in setNativeSwitcher(true); exit(0) }
    }

    app.run()
}
