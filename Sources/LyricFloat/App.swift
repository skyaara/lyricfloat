import AppKit
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

@main
enum LyricFloatMain {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)   // no Dock icon; lets the panel join other apps' full-screen Spaces
        withExtendedLifetime(delegate) { app.run() }
    }
}

struct ResizeEdges: OptionSet {
    let rawValue: Int
    static let left = ResizeEdges(rawValue: 1), right = ResizeEdges(rawValue: 2)
    static let top = ResizeEdges(rawValue: 4), bottom = ResizeEdges(rawValue: 8)

    /// Which edges a point (window coordinates, origin bottom-left) is on, limited to the
    /// directions `mode` allows (a corner then acts as its allowed side).
    static func hit(_ p: NSPoint, size: CGSize, mode: ResizeMode,
                    edgeBand: CGFloat = 7, cornerBand: CGFloat = 18) -> ResizeEdges {
        let w = size.width, h = size.height
        guard p.x >= 0, p.y >= 0, p.x <= w, p.y <= h else { return [] }
        let l = p.x < cornerBand, r = p.x > w - cornerBand, b = p.y < cornerBand, t = p.y > h - cornerBand
        var e: ResizeEdges
        if l && b { e = [.left, .bottom] }
        else if l && t { e = [.left, .top] }
        else if r && b { e = [.right, .bottom] }
        else if r && t { e = [.right, .top] }
        else if p.x < edgeBand { e = .left }
        else if p.x > w - edgeBand { e = .right }
        else if p.y < edgeBand { e = .bottom }
        else if p.y > h - edgeBand { e = .top }
        else { e = [] }
        switch mode {
        case .both: break
        case .width: e.subtract([.top, .bottom])
        case .height: e.subtract([.left, .right])
        case .locked: e = []
        }
        return e
    }

    /// The frame after dragging these edges by (dx, dy) from `start`, kept within the size limits
    /// with the opposite edges pinned.
    func resized(_ start: NSRect, dx: CGFloat, dy: CGFloat, min minS: CGSize, max maxS: CGSize) -> NSRect {
        var w = start.width, h = start.height
        if contains(.right) { w += dx }
        if contains(.left) { w -= dx }
        if contains(.top) { h += dy }
        if contains(.bottom) { h -= dy }
        w = Swift.min(maxS.width, Swift.max(minS.width, w))
        h = Swift.min(maxS.height, Swift.max(minS.height, h))
        let x = contains(.left) ? start.maxX - w : start.minX
        let y = contains(.bottom) ? start.maxY - h : start.minY
        return NSRect(x: x, y: y, width: w, height: h).integral
    }

    /// Native resize cursor for this edge/corner. At the size limits only the arrow that can
    /// still move is shown, like a standard macOS window.
    func cursor(size: CGSize, min minS: CGSize, max maxS: CGSize) -> NSCursor {
        let pos: NSCursor.FrameResizePosition
        switch self {
        case [.left, .top]: pos = .topLeft
        case [.right, .top]: pos = .topRight
        case [.left, .bottom]: pos = .bottomLeft
        case [.right, .bottom]: pos = .bottomRight
        case .left: pos = .left
        case .right: pos = .right
        case .top: pos = .top
        default: pos = .bottom
        }
        let horizontal = !isDisjoint(with: [.left, .right]), vertical = !isDisjoint(with: [.top, .bottom])
        let atMin = (!horizontal || size.width <= minS.width + 0.5) && (!vertical || size.height <= minS.height + 0.5)
        let atMax = (!horizontal || size.width >= maxS.width - 0.5) && (!vertical || size.height >= maxS.height - 0.5)
        let directions: NSCursor.FrameResizeDirection.Set = atMin ? .outward : atMax ? .inward : .all
        return NSCursor.frameResize(position: pos, directions: directions)
    }
}

/// Lets this app change the cursor while another app is active. LyricFloat never activates
/// (so it can't steal focus), and macOS otherwise ignores cursor changes from background apps.
/// Uses the window server's private "SetsCursorInBackground" connection property, looked up at
/// runtime so a missing symbol just means no custom cursor.
enum BackgroundCursor {
    static func enable() {
        typealias DefaultConn = @convention(c) () -> Int32
        typealias SetProp = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
        guard let h = dlopen(nil, RTLD_NOW),
              let c = dlsym(h, "_CGSDefaultConnection"),
              let p = dlsym(h, "CGSSetConnectionProperty") else { return }
        let cid = unsafeBitCast(c, to: DefaultConn.self)()
        _ = unsafeBitCast(p, to: SetProp.self)(cid, cid, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
    }
}

/// Which edges of the floater can be dragged to resize it.
enum ResizeMode: String, CaseIterable {
    case both, width, height, locked
    var title: String {
        switch self {
        case .both: return "Width & Height"
        case .width: return "Width Only"
        case .height: return "Height Only"
        case .locked: return "Locked"
        }
    }
}

/// Never takes focus, so the full-screen app underneath keeps keyboard input.
/// Borderless windows can't be resized by AppKit, so edges and corners are tracked here.
final class FloaterPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    var onResizeEnded: (() -> Void)?
    var resizeMode: ResizeMode = ResizeMode(rawValue: UserDefaults.standard.string(forKey: "resizeMode") ?? "") ?? .both {
        didSet { UserDefaults.standard.set(resizeMode.rawValue, forKey: "resizeMode") }
    }

    func resizeCursor(for e: ResizeEdges) -> NSCursor {
        e.cursor(size: frame.size, min: contentMinSize, max: contentMaxSize)
    }

    /// Resize edges under the pointer, limited to the directions the Resize setting allows
    /// (a corner then acts as its allowed side).
    func edges(at p: NSPoint) -> ResizeEdges {
        ResizeEdges.hit(p, size: frame.size, mode: resizeMode)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, !ignoresMouseEvents {
            let e = edges(at: event.locationInWindow)
            if !e.isEmpty { trackResize(e); return }
        }
        super.sendEvent(event)
    }

    private func trackResize(_ e: ResizeEdges) {
        let start = frame
        let m0 = NSEvent.mouseLocation
        let minS = contentMinSize, maxS = contentMaxSize
        resizeCursor(for: e).set()
        defer {
            // Leave the edge cursor if the pointer is still on an edge, otherwise go back to the arrow.
            let p = mouseLocationOutsideOfEventStream
            let after = edges(at: p)
            (after.isEmpty ? NSCursor.arrow : resizeCursor(for: after)).set()
            onResizeEnded?()
        }

        while true {
            // Poll with a timeout and check the real button state, so a missed mouse-up can
            // never leave the window glued to the pointer (and ignoring every other click).
            guard let ev = nextEvent(matching: [.leftMouseDragged, .leftMouseUp],
                                     until: Date(timeIntervalSinceNow: 0.2),
                                     inMode: .eventTracking, dequeue: true) else {
                if NSEvent.pressedMouseButtons & 1 == 0 { break } else { continue }
            }
            if ev.type == .leftMouseUp { break }
            let m = NSEvent.mouseLocation
            setFrame(e.resized(start, dx: m.x - m0.x, dy: m.y - m0.y, min: minS, max: maxS), display: true)
            resizeCursor(for: e).set()   // flips to a one-way arrow when a limit is hit
        }
    }
}

final class FloaterHostingView: NSHostingView<FloaterView> {
    var onHover: ((Bool) -> Void)?
    /// Right-click menu (the same one as the menu bar icon, so Hide and Quit are reachable here too).
    var contextMenuProvider: (() -> NSMenu)?

    override func rightMouseDown(with event: NSEvent) {
        guard let menu = contextMenuProvider?() else { return super.rightMouseDown(with: event) }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
    private var area: NSTrackingArea?
    private var showingResizeCursor = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let a = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(a)
        area = a
    }
    override func mouseEntered(with event: NSEvent) { super.mouseEntered(with: event); onHover?(true) }
    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHover?(false)
        if showingResizeCursor { NSCursor.arrow.set(); showingResizeCursor = false }
    }
    override func cursorUpdate(with event: NSEvent) {
        if let panel = window as? FloaterPanel, !panel.edges(at: event.locationInWindow).isEmpty {
            panel.resizeCursor(for: panel.edges(at: event.locationInWindow)).set()
        } else {
            super.cursorUpdate(with: event)
        }
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        guard let panel = window as? FloaterPanel else { return }
        let e = panel.edges(at: event.locationInWindow)
        if !e.isEmpty {
            panel.resizeCursor(for: e).set()
            showingResizeCursor = true
        } else if showingResizeCursor {
            NSCursor.arrow.set()
            showingResizeCursor = false
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private let model = PlayerModel()
    private var panel: FloaterPanel!
    private var statusItem: NSStatusItem!
    private var demoBackdrop: NSWindow?
    private var welcome: OnboardingWindowController?
    private var hotKeyRef: EventHotKeyRef?
    /// Opts out of App Nap, which otherwise throttles our timers and redraws whenever
    /// another app is focused, freezing the lyrics.
    private var activity: NSObjectProtocol?
    /// Whether the floater is meant to be on screen. Bumped generation lets a slow fade-out
    /// notice it was overtaken by a show (⌥⌘L pressed twice quickly) and leave the window up.
    private var shown = false
    private var visibilityGeneration = 0

    private var clickThrough = UserDefaults.standard.bool(forKey: "clickThrough") {
        didSet {
            UserDefaults.standard.set(clickThrough, forKey: "clickThrough")
            panel.ignoresMouseEvents = clickThrough
            if clickThrough { model.hovering = false }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Decided before the floater is built: placing its window saves an origin, which would
        // make a brand-new user look like an earlier one and skip the welcome.
        let needsWelcome = OnboardingModel.isNeeded()
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
            reason: "Keeps synced lyrics animating while other apps are focused")
        BackgroundCursor.enable()
        buildPanel()
        buildDemoBackdrop()
        buildStatusItem()
        registerHotKey()
        model.onClose = { [weak self] in
            self?.appendDiagnostics("ACTION close (floater button)\n")
            self?.hide()
        }
        model.start()
        // Dev aid for screenshots: LYRICFLOAT_FORCE_HOVER=1 keeps the hover state on.
        if ProcessInfo.processInfo.environment["LYRICFLOAT_FORCE_HOVER"] == "1" { model.hovering = true }
        if needsWelcome { showWelcome() }
        else if UserDefaults.standard.object(forKey: "visible") as? Bool ?? true { show() }
        startDiagnostics()
        if ProcessInfo.processInfo.environment["LYRICFLOAT_SELFTEST"] == "1" { startSelfTest() }
        if ProcessInfo.processInfo.environment["LYRICFLOAT_SELFTEST"] == "menu" {
            // Dev aid: hold the main run loop in event-tracking mode, exactly as an open menu does.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                self.appendDiagnostics("SELFTEST menu-open start\n")
                // Sample the probe from inside the tracking loop, the way an open menu runs.
                let end = Date().addingTimeInterval(6)
                while Date() < end {
                    RunLoop.main.run(mode: .eventTracking, before: Date().addingTimeInterval(1))
                    self.appendDiagnostics(String(format: "SELFTEST in-menu probeAge=%.2fs\n", Date().timeIntervalSince(self.model.lastProbe)))
                }
                self.appendDiagnostics("SELFTEST menu-open end\n")
            }
        }
    }

    /// Dev aid: flips settings like a user clicking through the menu, to reproduce glitches.
    private var selfTestStep = 0
    private func startSelfTest() {
        let t = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let step = self.selfTestStep % 4
                self.selfTestStep += 1
                let what: String
                switch step {
                case 0: self.model.style = self.model.style == .album ? .glass : .album; what = "style=\(self.model.style)"
                case 1:
                    let all = TextSize.allCases
                    self.model.textSize = all[(all.firstIndex(of: self.model.textSize)! + 1) % all.count]
                    what = "textSize=\(self.model.textSize)"
                case 2: self.model.karaoke.toggle(); what = "karaoke=\(self.model.karaoke)"
                default: self.model.beats.toggle(); what = "beats=\(self.model.beats)"
                }
                self.appendDiagnostics("SELFTEST \(what)\n")
            }
        }
        RunLoop.main.add(t, forMode: .common)
    }

    func applicationWillTerminate(_ notification: Notification) {
        AudioBeat.shared.stopNow()
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
    }

    private func appendDiagnostics(_ line: String) {
        guard let h = try? FileHandle(forWritingTo: diagURL) else { return }
        h.seekToEndOfFile()
        h.write(line.data(using: .utf8)!)
        try? h.close()
    }

    // MARK: Diagnostics (~/Library/Logs/LyricFloat.log, last ~2000 lines)

    private var diagTimer: Timer?
    private static let clockFormat: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f
    }()
    private let diagURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/LyricFloat.log")

    private func startDiagnostics() {
        // Keep history across launches (so a glitch survives a restart); start fresh only when large.
        let size = (try? FileManager.default.attributesOfItem(atPath: diagURL.path)[.size] as? Int) ?? 0
        if size == 0 || size > 2_000_000 { try? "".write(to: diagURL, atomically: true, encoding: .utf8) }
        appendDiagnostics("--- launch \(Date())\n")
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.writeDiagnostics() }
        }
        RunLoop.main.add(t, forMode: .common)
        diagTimer = t
    }

    private var lastDiagnostics = Date.distantPast

    private func writeDiagnostics() {
        let now = Date()
        // Every second while lyrics are moving on screen; otherwise a line every 10 s is plenty.
        let live = shown && model.state == .playing
        guard live || now.timeIntervalSince(lastDiagnostics) >= 10 else { return }
        lastDiagnostics = now
        let f = Self.clockFormat
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?"
        let line = String(format: "%@ front=%@ visible=%d activeSpace=%d onscreen=%d state=%@ pos=%.1f frameAge=%.2fs pollAge=%.2fs pollMs=%.0f hover=%d tap=%d audio=%.2f beat=%.2f signal=%d lyrics=%@ style=%@ text=%@ resize=%@ beats=%d clickThrough=%d size=%.0fx%.0f line=%d drawn=%d clockJump=%.3f events=%d sweepErr=%.1f clock=%d\n",
                          f.string(from: now), front,
                          panel.occlusionState.contains(.visible) ? 1 : 0,
                          panel.isOnActiveSpace ? 1 : 0,
                          panel.isVisible ? 1 : 0,
                          "\(model.state)", model.position(at: now),
                          min(999, now.timeIntervalSince(model.lastFrame)),
                          min(999, now.timeIntervalSince(model.lastPollDone)),
                          model.lastPollMs, model.hovering ? 1 : 0,
                          AudioBeat.shared.running ? 1 : 0, AudioBeat.shared.levels().level,
                          AudioBeat.shared.levels().beat, AudioBeat.shared.levels().hasSignal ? 1 : 0,
                          model.lyricsSummary, model.style.rawValue, model.textSize.rawValue, panel.resizeMode.rawValue,
                          model.beats ? 1 : 0, clickThrough ? 1 : 0, panel.frame.width, panel.frame.height,
                          model.expectedLine, model.drawnLine, model.maxClockJump, model.spotifyEvents,
                          SweepLineView.current?.sweepError() ?? -1, model.clock)
        model.maxClockJump = 0
        guard let h = try? FileHandle(forWritingTo: diagURL) else { return }
        h.seekToEndOfFile()
        h.write(line.data(using: .utf8)!)
        if h.offsetInFile > 2_000_000 { h.truncateFile(atOffset: 0) }
        try? h.close()
    }

    // MARK: Panel

    /// Dev aid for recording resizes: LYRICFLOAT_DEMO_BACKDROP=WxH puts a plain gradient window
    /// of that size behind the floater, centred on its screen, so a recorder can frame both.
    private func buildDemoBackdrop() {
        guard let spec = ProcessInfo.processInfo.environment["LYRICFLOAT_DEMO_BACKDROP"],
              let screen = panel.screen ?? NSScreen.main else { return }
        let parts = spec.split(separator: "x").compactMap { Double($0) }
        guard parts.count == 2 else { return }
        let size = NSSize(width: parts[0], height: parts[1])
        let frame = NSRect(x: screen.frame.midX - size.width / 2, y: screen.frame.midY - size.height / 2,
                           width: size.width, height: size.height)
        let w = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.title = "Backdrop"
        w.isReleasedWhenClosed = false
        let view = NSView(frame: NSRect(origin: .zero, size: size))
        view.wantsLayer = true
        let g = CAGradientLayer()
        g.frame = view.bounds
        g.colors = [NSColor(srgbRed: 0.059, green: 0.102, blue: 0.192, alpha: 1).cgColor,
                    NSColor(srgbRed: 0.110, green: 0.176, blue: 0.322, alpha: 1).cgColor]
        g.startPoint = CGPoint(x: 0, y: 1)
        g.endPoint = CGPoint(x: 1, y: 0)
        view.layer?.addSublayer(g)
        // LYRICFLOAT_DEMO_BACKDROP_IMAGE=/path.png fills it with a picture instead (a film still).
        if let path = ProcessInfo.processInfo.environment["LYRICFLOAT_DEMO_BACKDROP_IMAGE"],
           let image = NSImage(contentsOfFile: path) {
            g.contents = image
            g.contentsGravity = .resizeAspectFill
            g.colors = nil
        }
        w.contentView = view
        w.level = .normal
        w.orderFrontRegardless()
        panel.level = .floating   // stays above the backdrop when a recorder raises it
        panel.orderFrontRegardless()
        demoBackdrop = w
    }

    private func buildPanel() {
        let size = savedSize() ?? FloaterView.baseSize
        panel = FloaterPanel(contentRect: NSRect(origin: .zero, size: size),
                             styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.title = "LyricFloat"
        // Dev aid for screen recorders that only see normal-level windows: LYRICFLOAT_DEMO=1.
        if ProcessInfo.processInfo.environment["LYRICFLOAT_DEMO"] == "1" {
            panel.isFloatingPanel = false
            panel.level = .normal
        }
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.ignoresMouseEvents = clickThrough
        panel.delegate = self
        panel.contentMinSize = FloaterView.minSize
        panel.contentMaxSize = FloaterView.maxSize

        let host = FloaterHostingView(rootView: FloaterView(model: model))
        host.frame = NSRect(origin: .zero, size: size)
        host.sizingOptions = []              // the window decides the size, not SwiftUI
        host.autoresizingMask = [.width, .height]
        host.onHover = { [weak self] inside in
            guard let self, !self.clickThrough else { return }
            // Dev aid for screenshots: LYRICFLOAT_FORCE_HOVER=1 keeps the hover look on.
            if ProcessInfo.processInfo.environment["LYRICFLOAT_FORCE_HOVER"] == "1" { return }
            self.model.hovering = inside
        }
        host.contextMenuProvider = { [weak self] in
            let menu = NSMenu()
            self?.menuNeedsUpdate(menu)
            return menu
        }
        panel.contentView = host
        panel.onResizeEnded = { [weak self] in self?.panel.invalidateShadow() }
        panel.setFrameOrigin(savedOrigin() ?? defaultOrigin())
    }

    private func defaultOrigin() -> NSPoint {
        let screen = NSScreen.main?.visibleFrame ?? .init(x: 0, y: 0, width: 1440, height: 900)
        let size = panel?.frame.size ?? FloaterView.baseSize
        return NSPoint(x: screen.midX - size.width / 2, y: screen.minY + 70)
    }

    private func savedOrigin() -> NSPoint? {
        guard let s = UserDefaults.standard.string(forKey: "origin") else { return nil }
        let p = NSPointFromString(s)
        let frame = NSRect(origin: p, size: savedSize() ?? FloaterView.baseSize)
        return NSScreen.screens.contains { $0.frame.intersects(frame) } ? p : nil
    }

    private func savedSize() -> CGSize? {
        guard let s = UserDefaults.standard.string(forKey: "size") else { return nil }
        let size = NSSizeFromString(s)
        return size.width >= FloaterView.minSize.width && size.height >= FloaterView.minSize.height ? size : nil
    }

    func windowDidResize(_ notification: Notification) {
        UserDefaults.standard.set(NSStringFromSize(panel.frame.size), forKey: "size")
        UserDefaults.standard.set(NSStringFromPoint(panel.frame.origin), forKey: "origin")
        panel.invalidateShadow()
    }

    func windowDidMove(_ notification: Notification) {
        UserDefaults.standard.set(NSStringFromPoint(panel.frame.origin), forKey: "origin")
    }

    private func show() {
        visibilityGeneration += 1
        shown = true
        model.visible = true
        if !panel.isVisible { panel.alphaValue = 0 }   // mid-fade-out: turn around from where it is
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.25; panel.animator().alphaValue = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.panel.invalidateShadow() }
        UserDefaults.standard.set(true, forKey: "visible")
    }

    private func hide() {
        visibilityGeneration += 1
        let generation = visibilityGeneration
        shown = false
        model.visible = false
        model.hovering = false   // the pointer may never get a mouse-exited for a window that's gone
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.2; panel.animator().alphaValue = 0 },
                                             completionHandler: {
            // A show() that ran during the fade wins.
            guard self.visibilityGeneration == generation else { return }
            self.panel.orderOut(nil)
        })
        UserDefaults.standard.set(false, forKey: "visible")
    }

    /// The first-launch guide. The floater comes up when it closes.
    @objc private func showWelcome() {
        appendDiagnostics("ACTION showWelcome\n")
        if let welcome { welcome.show(); return }
        let controller = OnboardingWindowController(player: model) { [weak self] in
            guard let self else { return }
            self.welcome = nil
            if !self.shown { self.show() }
        }
        welcome = controller
        controller.show()
    }

    @objc private func toggleVisible() {
        appendDiagnostics("ACTION toggleVisible\n")
        shown ? hide() : show()
    }

    // MARK: Menu bar

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = BubbleMark.menuBarImage()
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        if let t = model.track {
            let header = NSMenuItem(title: "\(t.name) — \(t.artist)", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            menu.addItem(.separator())
        }

        // Top level: what you reach for while listening. Settings you set once live in three
        // submenus, each one level deep with its choices listed under section headings.
        let showItem = item(shown ? "Hide Lyrics" : "Show Lyrics", #selector(toggleVisible))
        showItem.keyEquivalent = "l"
        showItem.keyEquivalentModifierMask = [.command, .option]
        menu.addItem(showItem)
        let through = item("Click-Through", #selector(toggleClickThrough), on: clickThrough)
        through.toolTip = "Clicks pass through the lyrics to the window behind them."
        menu.addItem(through)
        menu.addItem(.separator())

        let look = NSMenu()
        look.addItem(.sectionHeader(title: "Style"))
        for style in FloaterStyle.allCases {
            let i = item(style.title, #selector(pickStyle(_:)), on: model.style == style)
            i.representedObject = style.rawValue
            look.addItem(i)
        }
        look.addItem(.separator())
        look.addItem(.sectionHeader(title: "Text Size"))
        for size in TextSize.allCases {
            let i = item(size.title, #selector(pickTextSize(_:)), on: model.textSize == size)
            i.representedObject = size.rawValue
            look.addItem(i)
        }
        look.addItem(.separator())
        look.addItem(item("Karaoke Sweep", #selector(toggleKaraoke), on: model.karaoke))
        look.addItem(item("Beat Visualizer", #selector(toggleBeats), on: model.beats))
        menu.addItem(submenu("Appearance", look))

        let window = NSMenu()
        window.addItem(item("Move to Bottom Center", #selector(resetPosition)))
        window.addItem(item("Reset Size", #selector(resetSize)))
        window.addItem(.separator())
        window.addItem(.sectionHeader(title: "Resize"))
        for mode in ResizeMode.allCases {
            let i = item(mode.title, #selector(pickResizeMode(_:)), on: panel.resizeMode == mode)
            i.representedObject = mode.rawValue
            window.addItem(i)
        }
        menu.addItem(submenu("Window", window))

        let timing = NSMenu()
        timing.autoenablesItems = false   // so Reset can be greyed out when there is nothing to reset
        timing.addItem(item("Show Lyrics Earlier (+0.25s)", #selector(nudgeEarlier)))
        timing.addItem(item("Show Lyrics Later (−0.25s)", #selector(nudgeLater)))
        timing.addItem(.separator())
        let reset = item("Reset", #selector(resetOffset))
        reset.isEnabled = model.offset != 0
        timing.addItem(reset)
        // The nudge shows in the title, so a song that's off is easy to spot without opening it.
        menu.addItem(submenu(model.offset == 0 ? "Lyrics Timing" : String(format: "Lyrics Timing (%+.2fs)", model.offset), timing))
        menu.addItem(.separator())

        if model.needsPermission {
            menu.addItem(item("Open Automation Settings…", #selector(openAutomationSettings)))
        }
        menu.addItem(item("Open at Login", #selector(toggleLogin), on: SMAppService.mainApp.status == .enabled))
        menu.addItem(item("Welcome Guide…", #selector(showWelcome)))
        menu.addItem(.separator())
        let info = Bundle.main.infoDictionary
        let release = info?["LFReleaseName"] as? String ?? info?["CFBundleShortVersionString"] as? String ?? "dev"
        let version = NSMenuItem(title: "LyricFloat \(release)", action: nil, keyEquivalent: "")
        version.isEnabled = false
        menu.addItem(version)
        menu.addItem(item("Quit LyricFloat", #selector(quit), key: "q"))
    }

    private func submenu(_ title: String, _ menu: NSMenu) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.submenu = menu
        return i
    }

    private func item(_ title: String, _ action: Selector, on: Bool = false, key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = self
        i.state = on ? .on : .off
        return i
    }

    @objc private func toggleClickThrough() { appendDiagnostics("ACTION toggleClickThrough\n"); clickThrough.toggle() }
    @objc private func toggleKaraoke() { appendDiagnostics("ACTION toggleKaraoke\n"); model.karaoke.toggle() }
    @objc private func toggleBeats() { appendDiagnostics("ACTION toggleBeats\n"); model.beats.toggle() }
    @objc private func pickTextSize(_ sender: NSMenuItem) {
        appendDiagnostics("ACTION pickTextSize \(sender.representedObject ?? "")\n")
        if let raw = sender.representedObject as? String, let size = TextSize(rawValue: raw) {
            withAnimation(.easeInOut(duration: 0.25)) { model.textSize = size }
        }
    }
    @objc private func pickResizeMode(_ sender: NSMenuItem) {
        appendDiagnostics("ACTION pickResizeMode \(sender.representedObject ?? "")\n")
        if let raw = sender.representedObject as? String, let mode = ResizeMode(rawValue: raw) {
            panel.resizeMode = mode
        }
    }
    @objc private func pickStyle(_ sender: NSMenuItem) {
        appendDiagnostics("ACTION pickStyle \(sender.representedObject ?? "")\n")
        if let raw = sender.representedObject as? String, let s = FloaterStyle(rawValue: raw) {
            withAnimation(.easeInOut(duration: 0.4)) { model.style = s }
        }
    }
    @objc private func nudgeEarlier() { appendDiagnostics("ACTION nudgeEarlier\n"); model.offset += 0.25 }
    @objc private func nudgeLater() { appendDiagnostics("ACTION nudgeLater\n"); model.offset -= 0.25 }
    @objc private func resetOffset() { appendDiagnostics("ACTION resetOffset\n"); model.offset = 0 }
    @objc private func resetPosition() { appendDiagnostics("ACTION resetPosition\n");
        NSAnimationContext.runAnimationGroup { $0.duration = 0.3; panel.animator().setFrameOrigin(defaultOrigin()) }
    }
    @objc private func resetSize() { appendDiagnostics("ACTION resetSize\n");
        let b = FloaterView.baseSize, f = panel.frame
        let frame = NSRect(x: f.midX - b.width / 2, y: f.minY, width: b.width, height: b.height)
        NSAnimationContext.runAnimationGroup { $0.duration = 0.25; panel.animator().setFrame(frame, display: true) }
    }
    @objc private func openAutomationSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)
    }
    @objc private func toggleLogin() { appendDiagnostics("ACTION toggleLogin\n");
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled { try service.unregister() } else { try service.register() }
        } catch {
            appendDiagnostics("loginItem error \(error)\n")
        }
        // macOS may need the user to switch it on in Login Items before it takes effect.
        if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }
    @objc private func quit() { NSApp.terminate(nil) }

    // MARK: Global hotkey (⌥⌘L)

    private func registerHotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, _, userData in
            guard let userData else { return noErr }
            let delegate = Unmanaged<AppDelegate>.fromOpaque(userData).takeUnretainedValue()
            DispatchQueue.main.async { delegate.toggleVisible() }
            return noErr
        }, 1, &spec, selfPtr, nil)

        let id = EventHotKeyID(signature: OSType(0x4C59_4654), id: 1) // 'LYFT'
        RegisterEventHotKey(UInt32(kVK_ANSI_L), UInt32(cmdKey | optionKey), id,
                            GetApplicationEventTarget(), 0, &hotKeyRef)
    }
}
