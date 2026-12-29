import AppKit
import ServiceManagement

@MainActor
final class ClockPanel: NSPanel {
    private let label = NSTextField(labelWithString: "")

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 66, height: 26),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        title = "かたすみ時計"
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .ignoresCycle]
        hidesOnDeactivate = false
        isMovable = false
        isRestorable = false
        ignoresMouseEvents = true
        isOpaque = false
        hasShadow = true
        backgroundColor = .clear
        animationBehavior = .none

        let capsule = NSView(frame: NSRect(origin: .zero, size: frame.size))
        capsule.wantsLayer = true
        capsule.layer?.cornerRadius = 13
        capsule.layer?.backgroundColor = NSColor(
            deviceRed: 0.14, green: 0.13, blue: 0.19, alpha: 0.94
        ).cgColor
        capsule.layer?.borderColor = NSColor(white: 1, alpha: 0.2).cgColor
        capsule.layer?.borderWidth = 1

        label.font = .monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
        label.textColor = .white
        label.translatesAutoresizingMaskIntoConstraints = false
        capsule.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: capsule.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: capsule.centerYAnchor),
        ])
        contentView = capsule
    }

    func show(time: String) {
        label.stringValue = time
    }

    func updateHover(at pointer: NSPoint) {
        let opacity: CGFloat = frame.contains(pointer) ? 0 : 1
        if alphaValue != opacity {
            alphaValue = opacity
        }
    }

    func place(on screen: NSScreen, left: Bool, showsSeconds: Bool) {
        let width: CGFloat = showsSeconds ? 90 : 66
        let height: CGFloat = 26
        let margin: CGFloat = 12
        let x = left ? screen.frame.minX + margin : screen.frame.maxX - margin - width
        let y = screen.frame.maxY - max(34, screen.safeAreaInsets.top + 8) - height
        setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
    }
}

@MainActor
final class ClockApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private enum Preference {
        static let visible = "clockVisible"
        static let left = "clockOnLeft"
        static let seconds = "showSeconds"
        static let allDisplays = "showOnAllDisplays"
    }

    private let defaults = UserDefaults.standard
    private let formatter = DateFormatter()
    private var statusItem: NSStatusItem?
    private var panels: [CGDirectDisplayID: ClockPanel] = [:]
    private var timer: Timer?
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private let hoverInterval: TimeInterval = 0.075
    private var nextHoverTime: TimeInterval = 0
    private var pendingHover: Timer?
    private var lastPointer: NSPoint?

    func applicationDidFinishLaunching(_ notification: Notification) {
        defaults.register(defaults: [Preference.visible: true])
        createMenu()

        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(
            self, selector: #selector(refreshPanels),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil
        )
        workspace.addObserver(
            self, selector: #selector(refreshPanels),
            name: NSWorkspace.didWakeNotification, object: nil
        )
        let notifications = NotificationCenter.default
        notifications.addObserver(
            self, selector: #selector(restartClock),
            name: .NSSystemClockDidChange, object: nil
        )
        notifications.addObserver(
            self, selector: #selector(restartClock),
            name: .NSSystemTimeZoneDidChange, object: nil
        )

        refreshPanels()
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        refreshPanels()
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopHoverTracking()
    }

    private func createMenu() {
        let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(
            systemSymbolName: "clock", accessibilityDescription: "かたすみ時計"
        )
        statusItem.button?.toolTip = "かたすみ時計"

        let positions = NSMenu()
        positions.delegate = self
        positions.addItem(menuItem("右上", action: #selector(placeRight)))
        positions.addItem(menuItem("左上", action: #selector(placeLeft)))

        let position = NSMenuItem(title: "位置", action: nil, keyEquivalent: "")
        position.submenu = positions

        let quit = menuItem("終了", action: #selector(quitApp))
        quit.keyEquivalent = "q"

        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(menuItem("時計を表示", action: #selector(toggleVisibility)))
        menu.addItem(position)
        menu.addItem(menuItem("秒を表示", action: #selector(toggleSeconds)))
        menu.addItem(menuItem("すべてのディスプレイに表示", action: #selector(toggleDisplays)))
        menu.addItem(.separator())
        menu.addItem(quit)
        statusItem.menu = menu
        self.statusItem = statusItem
    }

    private func menuItem(_ title: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    func menuWillOpen(_ menu: NSMenu) {
        for item in menu.items {
            let isOn: Bool
            switch item.action {
            case #selector(toggleVisibility): isOn = defaults.bool(forKey: Preference.visible)
            case #selector(placeRight): isOn = !defaults.bool(forKey: Preference.left)
            case #selector(placeLeft): isOn = defaults.bool(forKey: Preference.left)
            case #selector(toggleSeconds): isOn = defaults.bool(forKey: Preference.seconds)
            case #selector(toggleDisplays): isOn = defaults.bool(forKey: Preference.allDisplays)
            default: continue
            }
            item.state = isOn ? .on : .off
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        // Menu tracking can consume pointer events before the local monitor sees them.
        updateHover()
    }

    @objc private func toggleVisibility() { toggle(Preference.visible) }
    @objc private func toggleSeconds() { toggle(Preference.seconds) }
    @objc private func toggleDisplays() { toggle(Preference.allDisplays) }
    @objc private func placeRight() { set(false, for: Preference.left) }
    @objc private func placeLeft() { set(true, for: Preference.left) }
    @objc private func quitApp() { NSApp.terminate(nil) }

    private func toggle(_ key: String) {
        set(!defaults.bool(forKey: key), for: key)
    }

    private func set(_ value: Bool, for key: String) {
        defaults.set(value, forKey: key)
        refreshPanels()
    }

    @objc private func refreshPanels() {
        let screens = NSScreen.screens
        let targetScreens = defaults.bool(forKey: Preference.allDisplays)
            ? screens : Array(screens.prefix(1))
        var nextPanels: [CGDirectDisplayID: ClockPanel] = [:]

        if defaults.bool(forKey: Preference.visible) {
            let left = defaults.bool(forKey: Preference.left)
            let showsSeconds = defaults.bool(forKey: Preference.seconds)
            for screen in targetScreens {
                let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]
                guard let displayID = (number as? NSNumber)?.uint32Value else { continue }
                let panel = panels[displayID] ?? ClockPanel()
                panel.place(on: screen, left: left, showsSeconds: showsSeconds)
                nextPanels[displayID] = panel
            }
        }

        for (displayID, panel) in panels where nextPanels[displayID] == nil {
            panel.orderOut(nil)
        }
        panels = nextPanels
        refreshHoverTracking()
        restartClock()
        for panel in panels.values {
            panel.orderFrontRegardless()
        }
    }

    private func refreshHoverTracking() {
        guard !panels.isEmpty else {
            stopHoverTracking()
            return
        }

        if pendingHover == nil {
            startMouseMonitors()
        }
        // A panel can move under a stationary pointer.
        updateHover()
    }

    private func startMouseMonitors() {
        // Clicks pass through the panels. Observe movement in other apps and our own.
        let movement: NSEvent.EventTypeMask = [
            .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged
        ]
        if globalMouseMonitor == nil {
            globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: movement) { [weak self] _ in
                self?.mouseMoved()
            }
        }
        if localMouseMonitor == nil {
            localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: movement) { [weak self] event in
                self?.mouseMoved()
                return event
            }
        }
    }

    private func mouseMoved() {
        guard pendingHover == nil, !panels.isEmpty else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if now >= nextHoverTime {
            nextHoverTime = now + hoverInterval
            updateHover()
            return
        }

        // A second event within the interval starts a burst. Avoid paying for
        // global event delivery and monitor registration on every sample.
        stopGlobalMouseMonitor()
        scheduleHoverCheck(after: nextHoverTime - now)
    }

    private func scheduleHoverCheck(after delay: TimeInterval) {
        let timer = Timer(
            timeInterval: delay, target: self, selector: #selector(checkPointer),
            userInfo: nil, repeats: false
        )
        pendingHover = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @objc private func checkPointer() {
        pendingHover = nil
        let pointer = NSEvent.mouseLocation
        if pointer == lastPointer {
            // Re-arm before the final read so movement during registration isn't lost.
            startMouseMonitors()
            updateHover()
            return
        }
        updateHover(at: pointer)
        scheduleHoverCheck(after: hoverInterval)
    }

    private func stopGlobalMouseMonitor() {
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
            self.globalMouseMonitor = nil
        }
    }

    private func stopHoverTracking() {
        pendingHover?.invalidate()
        pendingHover = nil
        nextHoverTime = 0
        lastPointer = nil
        stopGlobalMouseMonitor()
        if let localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
            self.localMouseMonitor = nil
        }
    }

    private func updateHover(at pointer: NSPoint = NSEvent.mouseLocation) {
        guard !panels.isEmpty else { return }
        lastPointer = pointer
        for panel in panels.values {
            panel.updateHover(at: pointer)
        }
    }

    @objc private func restartClock() {
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = defaults.bool(forKey: Preference.seconds) ? "HH:mm:ss" : "HH:mm"
        tick()
    }

    @objc private func tick() {
        timer?.invalidate()
        timer = nil
        guard !panels.isEmpty else { return }

        let now = Date()
        let text = formatter.string(from: now)
        for panel in panels.values {
            panel.show(time: text)
        }

        // Update on a second or minute boundary, without waking once a second in minute mode.
        let interval: TimeInterval = defaults.bool(forKey: Preference.seconds) ? 1 : 60
        let nextBoundary = (floor(now.timeIntervalSince1970 / interval) + 1) * interval
        let nextTick = Timer(
            fireAt: Date(timeIntervalSince1970: nextBoundary),
            interval: 0,
            target: self,
            selector: #selector(tick),
            userInfo: nil,
            repeats: false
        )
        RunLoop.main.add(nextTick, forMode: .common)
        timer = nextTick
    }
}

if CommandLine.arguments.dropFirst().first == "--register-at-login" {
    let loginItem = SMAppService.mainApp
    do {
        if loginItem.status != .enabled {
            try loginItem.register()
        }
    } catch {
        fputs("Could not register login item: \(error)\n", stderr)
        exit(EXIT_FAILURE)
    }
    switch loginItem.status {
    case .enabled:
        print("Login item is enabled.")
        exit(EXIT_SUCCESS)
    case .requiresApproval:
        fputs("Login item requires approval in System Settings.\n", stderr)
        exit(EXIT_FAILURE)
    default:
        fputs("Login item status: \(loginItem.status.rawValue)\n", stderr)
        exit(EXIT_FAILURE)
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = ClockApp()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
