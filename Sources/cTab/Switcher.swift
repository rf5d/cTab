// SPDX-License-Identifier: GPL-3.0-or-later
// The switcher panel and its keyboard state machine. The panel and its cell layers are
// created once and reused; showing the switcher only re-lays out existing layers.
import Cocoa
import ScreenCaptureKit

enum Defaults {
    static let previews = "showPreviews"
}

private struct Metrics {
    let cell: CGSize
    let pad: CGFloat
    static let icons = Metrics(cell: CGSize(width: 116, height: 112), pad: 14)
    static let previews = Metrics(cell: CGSize(width: 232, height: 172), pad: 14)
}

@MainActor
final class Switcher {
    static let shared = Switcher()

    var previewsEnabled = UserDefaults.standard.bool(forKey: Defaults.previews) {
        didSet {
            UserDefaults.standard.set(previewsEnabled, forKey: Defaults.previews)
            if !previewsEnabled { thumbs.removeAll() }
        }
    }

    private(set) var isActive = false
    private let panel: NSPanel
    private let canvas = Canvas()
    private var cells: [Cell] = []
    private var items: [SwitchItem] = []
    private var selection = 0
    private var columns = 1
    private var scale: CGFloat = 2
    private var pendingShow: DispatchWorkItem?
    private var apps: [pid_t: (name: String, icon: CGImage?)] = [:]
    private var thumbs: [CGWindowID: CGImage] = [:]

    private init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.appearance = NSAppearance(named: .vibrantDark)

        let background = NSVisualEffectView()
        background.material = .hudWindow
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 16
        background.layer?.masksToBounds = true
        canvas.wantsLayer = true
        canvas.autoresizingMask = [.width, .height]
        background.addSubview(canvas)
        panel.contentView = background
    }

    // MARK: Keyboard (called from the event tap; returns true to swallow the event)

    func handle(_ type: CGEventType, keyCode: Int64, flags: CGEventFlags) -> Bool {
        let command = flags.contains(.maskCommand)
        switch type {
        case .flagsChanged:
            if isActive && !command { end(commit: true) } // ⌘ released: switch
            return false
        case .keyDown:
            if keyCode == 48 && command { // Tab
                let back = flags.contains(.maskShift)
                if isActive { move(back ? -1 : 1) } else { begin(backward: back) }
                return true
            }
            guard isActive else { return false }
            switch keyCode {
            case 53: end(commit: false)     // Esc
            case 36, 76: end(commit: true)  // Return, Enter
            case 123: move(-1)              // ←
            case 124: move(1)               // →
            case 126: move(-columns)        // ↑
            case 125: move(columns)         // ↓
            default: break
            }
            return true
        case .keyUp:
            return isActive || (keyCode == 48 && command)
        default:
            return false
        }
    }

    // MARK: State machine

    private func begin(backward: Bool) {
        items = WindowTracker.shared.snapshot()
        guard !items.isEmpty else { return }
        isActive = true
        // Item 0 is normally where you are now, so start on the next one — like Windows.
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let first = items[0].pid == frontPID ? 1 : 0
        selection = backward ? items.count - 1 : min(first, items.count - 1)
        // A quick ⌘Tab switches without the panel ever flashing on screen.
        let work = DispatchWorkItem { MainActor.assumeIsolated { Switcher.shared.present() } }
        pendingShow = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(120), execute: work)
    }

    private func present() {
        guard isActive else { return }
        layout()
        panel.orderFrontRegardless()
        if previewsEnabled { captureThumbnails() }
    }

    private func move(_ delta: Int) {
        let n = items.count
        guard n > 0 else { return }
        selection = ((selection + delta) % n + n) % n
        highlight()
    }

    private func end(commit: Bool) {
        isActive = false
        pendingShow?.cancel()
        pendingShow = nil
        panel.orderOut(nil)
        if commit, items.indices.contains(selection) { activate(items[selection]) }
        items = []
    }

    private func activate(_ item: SwitchItem) {
        switch item {
        case .window(let w):
            let appElement = AXUIElementCreateApplication(w.pid)
            if NSRunningApplication(processIdentifier: w.pid)?.isHidden == true {
                appElement.set(kAXHiddenAttribute, kCFBooleanFalse)
            }
            if w.minimized { w.element.set(kAXMinimizedAttribute, kCFBooleanFalse) }
            bringToFront(pid: w.pid, windowID: w.id, element: w.element)
            WindowTracker.shared.touch(w)
        case .app(let app):
            // macOS moves to the app's Space by itself.
            AXUIElementCreateApplication(app.processIdentifier).set(kAXFrontmostAttribute, kCFBooleanTrue)
            app.activate(options: [])
            WindowTracker.shared.touch(app: app.processIdentifier)
        }
    }

    // MARK: Mouse

    func hover(at point: CGPoint) {
        guard isActive, let i = index(at: point), i != selection else { return }
        selection = i
        highlight()
    }

    func click(at point: CGPoint) {
        guard isActive, let i = index(at: point) else { return }
        selection = i
        end(commit: true)
    }

    private func index(at point: CGPoint) -> Int? {
        cells.prefix(items.count).firstIndex { $0.frame.contains(point) }
    }

    // MARK: Drawing

    private func layout() {
        let m = previewsEnabled ? Metrics.previews : Metrics.icons
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
            ?? NSScreen.main ?? NSScreen.screens[0]
        let area = screen.visibleFrame
        scale = screen.backingScaleFactor
        columns = min(items.count, max(1, Int((area.width * 0.9 - 2 * m.pad) / m.cell.width)))
        let rows = (items.count + columns - 1) / columns
        let size = CGSize(width: CGFloat(columns) * m.cell.width + 2 * m.pad,
                          height: CGFloat(rows) * m.cell.height + 2 * m.pad)
        panel.setFrame(NSRect(x: (area.midX - size.width / 2).rounded(), y: (area.midY - size.height / 2).rounded(),
                              width: size.width, height: size.height), display: false)
        canvas.frame = CGRect(origin: .zero, size: size)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        while cells.count < items.count {
            let cell = Cell()
            canvas.layer?.addSublayer(cell)
            cells.append(cell)
        }
        for (i, cell) in cells.enumerated() {
            cell.isHidden = i >= items.count
            guard i < items.count else { continue }
            cell.frame = CGRect(x: m.pad + CGFloat(i % columns) * m.cell.width,
                                y: size.height - m.pad - CGFloat(i / columns + 1) * m.cell.height,
                                width: m.cell.width, height: m.cell.height)
            configure(i)
        }
        CATransaction.commit()
        highlight()
    }

    private func configure(_ i: Int) {
        let item = items[i]
        let info = appInfo(item.pid)
        var title = info.name
        var dimmed = false
        if case .window(let w) = item {
            if !w.title.isEmpty { title = w.title }
            dimmed = w.minimized
        }
        cells[i].configure(title: title, icon: info.icon,
                           thumb: previewsEnabled ? item.windowID.flatMap { thumbs[$0] } : nil,
                           previews: previewsEnabled, dimmed: dimmed, scale: scale)
    }

    private func highlight() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let accent = NSColor.controlAccentColor.withAlphaComponent(0.55).cgColor
        for (i, cell) in cells.enumerated() { cell.backgroundColor = i == selection ? accent : nil }
        CATransaction.commit()
    }

    // MARK: Caches

    /// Pre-renders an app's icon when it launches, so showing the switcher costs nothing.
    func warm(_ app: NSRunningApplication) { _ = appInfo(app.processIdentifier, app) }

    func forget(pid: pid_t) { apps[pid] = nil }
    func forget(windowID: CGWindowID) { thumbs[windowID] = nil }

    private func appInfo(_ pid: pid_t, _ known: NSRunningApplication? = nil) -> (name: String, icon: CGImage?) {
        if let cached = apps[pid] { return cached }
        let app = known ?? NSRunningApplication(processIdentifier: pid)
        var rect = NSRect(x: 0, y: 0, width: 128, height: 128)
        let info = (name: app?.localizedName ?? "", icon: app?.icon?.cgImage(forProposedRect: &rect, context: nil, hints: nil))
        apps[pid] = info
        return info
    }

    /// Window previews (optional, macOS 14+, needs Screen Recording permission). Cached images
    /// are shown at once; fresh ones replace them as they arrive.
    private func captureThumbnails() {
        guard #available(macOS 14.0, *) else { return }
        let wanted = Set(items.compactMap(\.windowID))
        let box = CGSize(width: (Metrics.previews.cell.width - 16) * scale, height: (Metrics.previews.cell.height - 38) * scale)
        Task { @MainActor in
            guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else { return }
            for window in content.windows where wanted.contains(window.windowID) {
                let k = min(box.width / max(window.frame.width, 1), box.height / max(window.frame.height, 1))
                let config = SCStreamConfiguration()
                config.width = max(1, Int(window.frame.width * k))
                config.height = max(1, Int(window.frame.height * k))
                config.showsCursor = false
                guard let image = try? await SCScreenshotManager.captureImage(
                    contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: config) else { continue }
                thumbs[window.windowID] = image
                if isActive, let i = items.firstIndex(where: { $0.windowID == window.windowID }) {
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    configure(i)
                    CATransaction.commit()
                }
            }
        }
    }
}

private final class Canvas: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) { Switcher.shared.hover(at: convert(event.locationInWindow, from: nil)) }
    override func mouseDown(with event: NSEvent) { Switcher.shared.click(at: convert(event.locationInWindow, from: nil)) }
}

private final class Cell: CALayer {
    private let iconLayer = CALayer()
    private let thumbLayer = CALayer()
    private let label = CATextLayer()

    override init() {
        super.init()
        cornerRadius = 10
        for layer in [thumbLayer, iconLayer] {
            layer.contentsGravity = .resizeAspect
            addSublayer(layer)
        }
        label.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        label.fontSize = 11
        label.foregroundColor = NSColor.white.cgColor
        label.truncationMode = .end
        addSublayer(label)
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("not used") }

    func configure(title: String, icon: CGImage?, thumb: CGImage?, previews: Bool, dimmed: Bool, scale: CGFloat) {
        for layer in [self, iconLayer, thumbLayer, label] { layer.contentsScale = scale }
        label.string = title
        iconLayer.contents = icon
        thumbLayer.contents = thumb
        iconLayer.opacity = dimmed ? 0.45 : 1
        thumbLayer.opacity = dimmed ? 0.45 : 1
        thumbLayer.isHidden = thumb == nil
        let b = bounds
        if previews, thumb != nil {
            thumbLayer.frame = CGRect(x: 8, y: 30, width: b.width - 16, height: b.height - 38)
            iconLayer.frame = CGRect(x: 8, y: 7, width: 18, height: 18)
            label.frame = CGRect(x: 30, y: 8, width: b.width - 38, height: 15)
            label.alignmentMode = .left
        } else {
            iconLayer.frame = CGRect(x: (b.width - 64) / 2, y: (b.height - 64) / 2 + 10, width: 64, height: 64)
            label.frame = CGRect(x: 6, y: 10, width: b.width - 12, height: 15)
            label.alignmentMode = .center
        }
    }
}
