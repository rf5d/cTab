// SPDX-License-Identifier: GPL-3.0-or-later
// The switcher panel and its keyboard state machine. The panel and its cell layers are
// created once and reused; showing the switcher only re-lays out existing layers.
import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit

enum Defaults {
    static let previews = "showPreviews"
}

private struct Metrics {
    let cell: CGSize
    let icon: CGFloat
    /// How far tiles may shrink to fit the screen before the list starts scrolling.
    let minScale: CGFloat
    static let icons = Metrics(cell: CGSize(width: 104, height: 104), icon: 60, minScale: 0.65)
    static let previews = Metrics(cell: CGSize(width: 232, height: 172), icon: 64, minScale: 0.5)
    static let pad: CGFloat = 12
    static let footer: CGFloat = 34 // the selected window's title, under the grid
}

private enum Badge {
    case minimized, otherSpace

    /// Small white-on-dark symbols, rendered once.
    static let images: [Badge: CGImage] = {
        var result: [Badge: CGImage] = [:]
        let config = NSImage.SymbolConfiguration(pointSize: 40, weight: .bold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.white, NSColor(white: 0.1, alpha: 0.85)]))
        for (badge, name) in [(Badge.minimized, "minus.circle.fill"), (.otherSpace, "arrow.up.forward.circle.fill")] {
            var rect = NSRect(x: 0, y: 0, width: 64, height: 64)
            if let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config),
               let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) {
                result[badge] = cg
            }
        }
        return result
    }()
}

@MainActor
final class Switcher {
    static let shared = Switcher()

    var previewsEnabled = UserDefaults.standard.bool(forKey: Defaults.previews) {
        didSet {
            UserDefaults.standard.set(previewsEnabled, forKey: Defaults.previews)
            if !previewsEnabled { dropThumbnails() }
        }
    }

    private(set) var isActive = false
    private let panel: NSPanel
    private let canvas = Canvas()
    private let clip = CALayer()      // the visible part of the grid
    private let content = CALayer()   // all cells; moved up and down inside `clip` to scroll
    private let titleLayer = CATextLayer()
    private static let titleStyle: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: NSColor.white]
    private static let appStyle: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor(white: 1, alpha: 0.55)]
    private var cells: [Cell] = []
    private var items: [SwitchItem] = []
    private var selection = 0
    private var columns = 1
    private var rows = 1
    private var visibleRows = 1
    private var firstRow = 0
    private var cellHeight: CGFloat = 0
    private var scrolled: CGFloat = 0
    private var cellScale: CGFloat = 1
    private var scale: CGFloat = 2
    private var pendingShow: DispatchWorkItem?
    private var isShown = false
    /// Counts openings, so late work can tell that its switcher is long gone.
    private var session = 0
    private var releaseTimer: Timer?
    private var lastTab: (time: CFTimeInterval, fromTap: Bool) = (0, false)
    private var mouseAtOpening = CGPoint.zero
    private var apps: [pid_t: (name: String, icon: CGImage?)] = [:]
    private var thumbs: [CGWindowID: CGImage] = [:]

    private init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.appearance = NSAppearance(named: .vibrantDark)

        let background = NSVisualEffectView()
        background.material = .hudWindow
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 18
        background.layer?.masksToBounds = true
        canvas.wantsLayer = true
        canvas.autoresizingMask = [.width, .height]
        background.addSubview(canvas)
        panel.contentView = background

        clip.masksToBounds = true
        clip.addSublayer(content)
        canvas.layer?.addSublayer(clip)

        titleLayer.alignmentMode = .center
        titleLayer.truncationMode = .middle
        canvas.layer?.addSublayer(titleLayer)
    }

    // MARK: Keyboard

    /// ⌘Tab or ⌘⇧Tab as a registered hot key: opens the switcher.
    func hotKeyPressed(backward: Bool) {
        if !isActive {
            begin(backward: backward)
        } else {
            // While open, Tab normally arrives through the event tap. macOS hides keys from taps
            // while a password field has focus, though; hot keys still work there.
            tab(backward: backward, fromTap: false)
        }
    }

    /// One more Tab while open. If the same press arrives both ways, only the first one counts.
    private func tab(backward: Bool, fromTap: Bool) {
        let now = CACurrentMediaTime()
        if fromTap != lastTab.fromTap && now - lastTab.time < 0.015 { return }
        lastTab = (now, fromTap)
        move(backward ? -1 : 1)
    }

    /// Everything else, from the event tap, only while open. Returns true to swallow the event.
    func handle(_ type: CGEventType, keyCode: Int, flags: CGEventFlags) -> Bool {
        guard isActive else { return false }
        switch type {
        case .flagsChanged:
            if !flags.contains(.maskCommand) { end(commit: true) } // ⌘ released: switch
            return false
        case .keyDown:
            switch keyCode {
            case kVK_Tab: tab(backward: flags.contains(.maskShift), fromTap: true)
            case kVK_Escape: end(commit: false)
            case kVK_Return, kVK_ANSI_KeypadEnter: end(commit: true)
            case kVK_LeftArrow: move(-1)
            case kVK_RightArrow: move(1)
            case kVK_UpArrow: moveRow(-1)
            case kVK_DownArrow: moveRow(1)
            default: break
            }
            return true
        default:
            return true
        }
    }

    // MARK: State machine

    private var isCommandDown: Bool {
        CGEventSource.flagsState(.combinedSessionState).contains(.maskCommand)
            || CGEventSource.flagsState(.hidSystemState).contains(.maskCommand)
    }

    private func begin(backward: Bool) {
        items = WindowTracker.shared.snapshot()
        guard !items.isEmpty else { return }
        isActive = true
        session += 1
        lastTab = (CACurrentMediaTime(), false)
        HotKey.setTapEnabled(true)

        // Item 0 is normally the window you are in, so start on the next one — like Windows.
        // Not if you have just minimized it, or if the front app has no windows at all.
        var first = items[0].pid == NSWorkspace.shared.frontmostApplication?.processIdentifier ? 1 : 0
        if case .window(let w) = items[0], w.minimized { first = 0 }
        // And a quick ⌘Tab only ever goes to a window: apps without one take a deliberate choice.
        let last = items.lastIndex { !$0.isBackground } ?? items.count - 1
        selection = backward ? last : min(first, last)

        // ⌘ may already be up: a quick tap can end before the event tap is on.
        guard isCommandDown else { return end(commit: true) }
        // And should its release ever slip past the tap, don't leave the switcher hanging.
        let timer = Timer(timeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated { Switcher.shared.checkRelease() }
        }
        RunLoop.main.add(timer, forMode: .common)
        releaseTimer = timer

        // A quick ⌘Tab switches without the panel ever flashing on screen.
        let work = DispatchWorkItem { MainActor.assumeIsolated { Switcher.shared.present() } }
        pendingShow = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(120), execute: work)
    }

    private func checkRelease() {
        if isActive && !isCommandDown { end(commit: true) }
    }

    private func present() {
        guard isActive, !isShown, layout() else { return }
        isShown = true
        mouseAtOpening = NSEvent.mouseLocation
        highlight()
        panel.orderFrontRegardless()
        if previewsEnabled { captureThumbnails() }
        // Titles that changed since last time are read only now, when someone is looking, and after
        // the panel is up, so that a slow app can't delay it.
        let shown = session
        DispatchQueue.main.async { MainActor.assumeIsolated { Switcher.shared.refreshTitles(shown) } }
    }

    private func refreshTitles(_ shown: Int) {
        guard isShown, session == shown, WindowTracker.shared.refreshTitles(items) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for i in items.indices { configure(i) }
        CATransaction.commit()
        highlight()
    }

    private func move(_ delta: Int) {
        let n = items.count
        guard n > 0 else { return }
        select(((selection + delta) % n + n) % n)
    }

    /// Up or down one row in the same column, wrapping around; a short last row takes its last tile.
    private func moveRow(_ delta: Int) {
        if !isShown { present() } // the grid's shape isn't known before that
        guard isShown else { return }
        let row = (selection / columns + delta + rows) % rows
        select(min(row * columns + selection % columns, items.count - 1))
    }

    private func select(_ i: Int) {
        guard i != selection else { return }
        selection = i
        if isShown { highlight() }
    }

    func cancel() {
        if isActive { end(commit: false) }
    }

    private func end(commit: Bool) {
        isActive = false
        isShown = false
        HotKey.setTapEnabled(false)
        releaseTimer?.invalidate()
        releaseTimer = nil
        pendingShow?.cancel()
        pendingShow = nil
        panel.orderOut(nil)
        if commit, items.indices.contains(selection) { activate(items[selection]) }
        items = []
        if previewsEnabled { scheduleThumbnailCleanup() }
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
        case .background(let app):
            // Like a click in the Dock: the app gets to reopen its window.
            if let url = app.bundleURL {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
            } else {
                app.activate(options: [])
            }
            WindowTracker.shared.touch(app: app.processIdentifier)
        }
    }

    // MARK: Mouse

    func hover(at point: CGPoint) {
        // The panel often opens right under the pointer: that alone must not change the selection.
        let mouse = NSEvent.mouseLocation
        guard isShown, hypot(mouse.x - mouseAtOpening.x, mouse.y - mouseAtOpening.y) > 4, let i = index(at: point) else { return }
        select(i)
    }

    func click(at point: CGPoint) {
        guard isShown, let i = index(at: point) else { return }
        selection = i
        end(commit: true)
    }

    /// Scrolls by whole rows: one per wheel notch, or per row's height of finger travel on a trackpad.
    func scroll(by delta: CGFloat, precise: Bool) {
        guard isShown, rows > visibleRows, delta != 0 else { return }
        var steps = delta > 0 ? 1 : -1
        if precise {
            scrolled += delta
            steps = Int(scrolled / cellHeight)
            scrolled -= CGFloat(steps) * cellHeight
        }
        let row = min(max(selection / columns - steps, 0), rows - 1)
        select(min(row * columns + selection % columns, items.count - 1))
    }

    private func index(at point: CGPoint) -> Int? {
        guard let canvasLayer = canvas.layer, clip.frame.contains(point) else { return nil }
        let p = content.convert(point, from: canvasLayer)
        return cells.prefix(items.count).firstIndex { $0.frame.contains(p) }
    }

    // MARK: Drawing

    /// Sizes the panel and fills the tiles. Returns false if there is no screen to show them on.
    private func layout() -> Bool {
        let m = previewsEnabled ? Metrics.previews : Metrics.icons
        let pad = Metrics.pad, footer = Metrics.footer
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else { return false }
        let area = screen.visibleFrame
        scale = screen.backingScaleFactor
        let n = items.count
        let maxWidth = area.width * 0.9 - 2 * pad
        let maxHeight = area.height * 0.85 - 2 * pad - footer

        // Too many windows: first shrink the tiles (down to a readable minimum), then scroll.
        func grid(_ s: CGFloat) -> (cols: Int, rows: Int) {
            let cols = min(n, max(1, Int(maxWidth / (m.cell.width * s))))
            return (cols, (n + cols - 1) / cols)
        }
        var s: CGFloat = 1
        while s > m.minScale, CGFloat(grid(s).rows) * m.cell.height * s > maxHeight { s -= 0.05 }
        s = max(s, m.minScale)
        let g = grid(s)
        let cell = CGSize(width: (m.cell.width * s).rounded(), height: (m.cell.height * s).rounded())
        cellScale = s
        columns = g.cols
        rows = g.rows
        cellHeight = cell.height
        visibleRows = min(rows, max(1, Int(maxHeight / cell.height)))
        firstRow = 0
        scrolled = 0

        let gridSize = CGSize(width: CGFloat(columns) * cell.width, height: CGFloat(visibleRows) * cell.height)
        // Never narrower than a readable title.
        let size = CGSize(width: max(gridSize.width + 2 * pad, 320), height: gridSize.height + 2 * pad + footer)
        panel.setFrame(NSRect(x: (area.midX - size.width / 2).rounded(), y: (area.midY - size.height / 2).rounded(),
                              width: size.width, height: size.height), display: false)
        canvas.frame = CGRect(origin: .zero, size: size)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        clip.frame = CGRect(x: ((size.width - gridSize.width) / 2).rounded(), y: pad + footer,
                            width: gridSize.width, height: gridSize.height)
        content.frame = CGRect(x: 0, y: 0, width: gridSize.width, height: CGFloat(rows) * cell.height)
        titleLayer.frame = CGRect(x: pad + 8, y: pad + 4, width: size.width - 2 * pad - 16, height: 20)
        titleLayer.contentsScale = scale
        while cells.count < n {
            let c = Cell()
            content.addSublayer(c)
            cells.append(c)
        }
        for (i, c) in cells.enumerated() {
            c.isHidden = i >= n
            guard i < n else { continue }
            c.frame = CGRect(x: CGFloat(i % columns) * cell.width,
                             y: CGFloat(rows - i / columns - 1) * cell.height,
                             width: cell.width, height: cell.height)
            configure(i)
        }
        CATransaction.commit()
        return true
    }

    private func describe(_ i: Int) -> (title: String, app: String, badge: Badge?) {
        let item = items[i]
        let app = appInfo(item.pid).name
        switch item {
        case .window(let w):
            return (w.title.isEmpty ? app : w.title, app, w.minimized ? .minimized : nil)
        case .app:
            return (app, "Other desktop", .otherSpace)
        case .background:
            return (app, "No open windows", nil)
        }
    }

    private func configure(_ i: Int) {
        let d = describe(i)
        let m = previewsEnabled ? Metrics.previews : Metrics.icons
        cells[i].configure(title: d.title, icon: appInfo(items[i].pid).icon,
                           thumb: previewsEnabled ? items[i].windowID.flatMap { thumbs[$0] } : nil,
                           previews: previewsEnabled, badge: d.badge.flatMap { Badge.images[$0] }, dimmed: items[i].isBackground,
                           iconSize: (m.icon * cellScale).rounded(), scale: scale)
    }

    private func highlight() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, cell) in cells.enumerated() { cell.isSelected = i == selection }

        // Keep the selected row on screen.
        if rows > visibleRows {
            let row = selection / max(columns, 1)
            if row < firstRow { firstRow = row } else if row >= firstRow + visibleRows { firstRow = row - visibleRows + 1 }
        }
        content.frame.origin.y = -CGFloat(rows - firstRow - visibleRows) * cellHeight

        // The selected window's title, large, under the grid; the app name dimmer after it.
        if items.indices.contains(selection) {
            let d = describe(selection)
            let text = NSMutableAttributedString(string: d.title, attributes: Self.titleStyle)
            if d.app != d.title {
                text.append(NSAttributedString(string: "  —  " + d.app, attributes: Self.appStyle))
            }
            titleLayer.string = text
        }
        CATransaction.commit()
    }

    // MARK: Caches

    /// Pre-renders an app's icon when it launches, so showing the switcher costs nothing.
    func warm(_ app: NSRunningApplication) {
        autoreleasepool {
            var icon: CGImage?
            if let image = app.icon { icon = renderIcon(image) }
            apps[app.processIdentifier] = (name: app.localizedName ?? "", icon: icon)
        }
    }

    func forget(pid: pid_t) { apps[pid] = nil }
    func forget(windowID: CGWindowID) { thumbs[windowID] = nil }

    private func appInfo(_ pid: pid_t) -> (name: String, icon: CGImage?) {
        apps[pid] ?? (name: "", icon: nil)
    }

    /// One small bitmap per app (64 KB) instead of the icon's full set of sizes.
    private func renderIcon(_ image: NSImage) -> CGImage? {
        let pixels = 128
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels), from: .zero, operation: .copy, fraction: 1)
        return context.makeImage()
    }

    /// Window previews (optional, macOS 14+, needs Screen Recording permission). Cached images
    /// are shown at once; fresh ones replace them as they arrive.
    private func captureThumbnails() {
        guard #available(macOS 14.0, *), CGPreflightScreenCaptureAccess() else { return }
        let wanted = items.compactMap(\.windowID)
        let shown = session
        let box = CGSize(width: (Metrics.previews.cell.width * cellScale - 16) * scale,
                         height: (Metrics.previews.cell.height * cellScale - 40) * scale)
        Task { @MainActor in
            guard let shareable = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else { return }
            let windows = Dictionary(shareable.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
            for id in wanted {
                guard isShown, session == shown else { return } // closed meanwhile: don't waste work
                guard let window = windows[id] else { continue }
                let k = min(box.width / max(window.frame.width, 1), box.height / max(window.frame.height, 1), scale)
                let config = SCStreamConfiguration()
                config.width = max(1, Int(window.frame.width * k))
                config.height = max(1, Int(window.frame.height * k))
                config.showsCursor = false
                guard let image = try? await SCScreenshotManager.captureImage(
                    contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: config) else { continue }
                guard isShown, session == shown else { return }
                thumbs[id] = image
                if let i = items.firstIndex(where: { $0.windowID == id }) {
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    configure(i)
                    CATransaction.commit()
                }
            }
        }
    }

    /// Previews are the one thing here that takes real memory. Keep them for a minute of back and forth,
    /// then only those of minimized windows, which can't be captured again.
    private func scheduleThumbnailCleanup() {
        let closed = session
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
            MainActor.assumeIsolated {
                let switcher = Switcher.shared
                if !switcher.isActive, switcher.session == closed { switcher.dropThumbnails(keepMinimized: true) }
            }
        }
    }

    private func dropThumbnails(keepMinimized: Bool = false) {
        thumbs = keepMinimized ? thumbs.filter { WindowTracker.shared.isMinimized($0.key) } : [:]
        cells.forEach { $0.dropThumbnail() }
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

    override func scrollWheel(with event: NSEvent) {
        Switcher.shared.scroll(by: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas)
    }
}

private final class Cell: CALayer {
    private let iconLayer = CALayer()
    private let thumbLayer = CALayer()
    private let badgeLayer = CALayer()
    private let label = CATextLayer()
    private static let selectedFill = NSColor(white: 1, alpha: 0.16).cgColor
    private static let selectedBorder = NSColor(white: 1, alpha: 0.22).cgColor

    var isSelected = false {
        didSet {
            guard isSelected != oldValue else { return }
            backgroundColor = isSelected ? Cell.selectedFill : nil
            borderWidth = isSelected ? 1 : 0
        }
    }

    override init() {
        super.init()
        cornerRadius = 12
        borderColor = Cell.selectedBorder
        thumbLayer.cornerRadius = 6
        thumbLayer.masksToBounds = true
        for layer in [thumbLayer, iconLayer, badgeLayer] {
            layer.contentsGravity = .resizeAspect
            addSublayer(layer)
        }
        label.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        label.fontSize = 11
        label.foregroundColor = NSColor(white: 1, alpha: 0.85).cgColor
        label.truncationMode = .end
        label.alignmentMode = .left
        addSublayer(label)
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("not used") }

    func dropThumbnail() { thumbLayer.contents = nil }

    func configure(title: String, icon: CGImage?, thumb: CGImage?, previews: Bool, badge: CGImage?, dimmed: Bool,
                   iconSize: CGFloat, scale: CGFloat) {
        for layer in [self, iconLayer, thumbLayer, badgeLayer, label] { layer.contentsScale = scale }
        iconLayer.contents = icon
        iconLayer.opacity = dimmed ? 0.4 : 1
        label.opacity = dimmed ? 0.5 : 1
        thumbLayer.contents = thumb
        badgeLayer.contents = badge
        badgeLayer.isHidden = badge == nil
        let b = bounds

        if previews {
            // Thumbnail on top, a small icon and the title underneath (like Windows).
            label.isHidden = false
            label.string = title
            label.alignmentMode = .left
            iconLayer.frame = CGRect(x: 10, y: 8, width: 18, height: 18)
            label.frame = CGRect(x: 34, y: 9, width: b.width - 44, height: 15)
            let box = CGRect(x: 8, y: 32, width: b.width - 16, height: b.height - 40)
            thumbLayer.isHidden = thumb == nil
            thumbLayer.frame = box
            let badgeSize = min(22, box.height / 3)
            badgeLayer.frame = CGRect(x: box.maxX - badgeSize - 4, y: box.maxY - badgeSize - 4, width: badgeSize, height: badgeSize)
            if thumb == nil { // no preview yet: a big icon in its place
                iconLayer.frame = CGRect(x: box.midX - iconSize / 2, y: box.midY - iconSize / 2, width: iconSize, height: iconSize)
                label.frame.origin.x = 10
                label.frame.size.width = b.width - 20
            }
        } else {
            // Icon with a short title under it; the full title of the selection is under the grid.
            thumbLayer.isHidden = true
            label.isHidden = false
            label.string = title
            label.alignmentMode = .center
            label.frame = CGRect(x: 5, y: 7, width: b.width - 10, height: 15)
            let above = label.frame.maxY + 2 // the icon is centred in the space above the title
            let icon = CGRect(x: ((b.width - iconSize) / 2).rounded(), y: (above + (b.height - above - iconSize) / 2).rounded(),
                              width: iconSize, height: iconSize)
            iconLayer.frame = icon
            let badgeSize = (iconSize * 0.36).rounded()
            badgeLayer.frame = CGRect(x: icon.maxX - badgeSize * 0.8, y: icon.minY - badgeSize * 0.2,
                                      width: badgeSize, height: badgeSize)
        }
    }
}
