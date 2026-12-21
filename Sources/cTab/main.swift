// SPDX-License-Identifier: GPL-3.0-or-later
// cTab — Windows-style Alt+Tab for macOS: ⌘Tab switches between windows, not apps, in most-recently-used order.
import AppKit

// A second copy would fight the first one over ⌘Tab.
if let id = Bundle.main.bundleIdentifier,
   NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { $0.processIdentifier != getpid() }) {
    exit(0)
}

// The system remembers that its own ⌘Tab is off even after the process that turned it off is gone,
// so every way out has to turn it back on. (Normal quit: AppDelegate.applicationWillTerminate.)
//
// Polite signals are handled on a background queue, so quitting works even if the main thread is stuck.
let signalSources = [SIGINT, SIGTERM, SIGHUP].map { number -> DispatchSourceSignal in
    signal(number, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
    source.setEventHandler {
        setNativeSwitcher(true)
        exit(0)
    }
    source.resume()
    return source
}
// Crashes: best effort, then let the system record the crash as usual.
for number in [SIGILL, SIGTRAP, SIGABRT, SIGBUS, SIGSEGV, SIGFPE] {
    signal(number) { number in
        signal(number, SIG_DFL)
        setNativeSwitcher(true)
        raise(number)
    }
}

// Top-level code runs on the main thread; tell the compiler so.
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate() // NSApplication holds its delegate weakly; this stays alive while run() runs
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
