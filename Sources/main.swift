// Nook — menu bar app: corner double-taps + edge slides on the trackpad.
import Cocoa
import SwiftUI
import ServiceManagement
import CoreAudio
import Network

/// Menu bar mark: one solid trackpad tile with a corner bitten out and a dot sitting in that nook.
/// The nook sits top-right; when a corner fires it jumps to that corner for a moment.
enum StatusIcon {
    /// What the menu bar shows at rest: Nook's mark, or a red slashed microphone while Nook has the mic muted.
    /// A call app's own button does not show this mute, so the menu bar has to.
    static func idle() -> NSImage { Mic.muted ? micOff : make(lit: nil) }
    static let micOff: NSImage = {
        let cfg = NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold).applying(.init(paletteColors: [.systemRed]))
        let img = NSImage(systemSymbolName: "mic.slash.fill", accessibilityDescription: "Nook: microphone muted")?.withSymbolConfiguration(cfg) ?? make(lit: nil)
        img.isTemplate = false
        return img
    }()
    static func refresh() {
        guard let button = (NSApp.delegate as? AppDelegate)?.status?.button else { return }
        button.image = idle()
        button.toolTip = Mic.muted ? "Microphone muted by Nook" : nil
    }

    static func make(lit: Corner?) -> NSImage {
        let img = NSImage(size: NSSize(width: 20, height: 16), flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let tile = CGRect(x: 2, y: 2, width: 16, height: 12) // whole pixels: crisp at 1x
            let k: CGPoint = switch lit ?? .topRight {
            case .topLeft: CGPoint(x: tile.minX, y: tile.maxY)
            case .topRight: CGPoint(x: tile.maxX, y: tile.maxY)
            case .bottomLeft: CGPoint(x: tile.minX, y: tile.minY)
            case .bottomRight: CGPoint(x: tile.maxX, y: tile.minY)
            case .midLeft: CGPoint(x: tile.minX, y: tile.midY)
            case .midRight: CGPoint(x: tile.maxX, y: tile.midY)
            }
            let mid = lit?.isMid ?? false
            let sx: CGFloat = k.x == tile.minX ? 1 : -1, sy: CGFloat = mid ? 0 : (k.y == tile.minY ? 1 : -1)
            let bite: CGFloat = mid ? 5 : 6.4, dot: CGFloat = 2.5, off: CGFloat = 1
            let rounded = CGPath(roundedRect: tile, cornerWidth: 3, cornerHeight: 3, transform: nil)
            let clip = CGMutablePath()
            clip.addPath(rounded)
            clip.addEllipse(in: CGRect(x: k.x - bite, y: k.y - bite, width: bite * 2, height: bite * 2))
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.saveGState()
            ctx.addPath(clip); ctx.clip(using: .evenOdd)
            ctx.addPath(rounded); ctx.fillPath()
            ctx.restoreGState()
            let c = CGPoint(x: k.x + sx * off, y: k.y + sy * off)
            ctx.fillEllipse(in: CGRect(x: c.x - dot, y: c.y - dot, width: dot * 2, height: dot * 2))
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = "Nook"
        return img
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var status: NSStatusItem!
    var panel: PanelController?
    var tapRetry: Timer?
    var watchdog: Timer?
    var updateTimer: Timer?
    let net = NWPathMonitor()

    /// Quitting Nook must not leave the microphone muted with nothing on screen to say so.
    /// An update is different: the new copy starts straight away and shows the same state.
    func applicationWillTerminate(_ n: Notification) {
        if !Updater.relaunching, Mic.muted { Mic.setMuted(false) }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = StatusIcon.idle()
        status.button?.toolTip = Mic.muted ? "Microphone muted by Nook" : nil
        status.button?.target = self
        status.button?.action = #selector(togglePanel)
        status.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        panel = PanelController()

        if let err = Settings.reload() { HUD.shared.show(symbol: "exclamationmark.triangle", text: err) }

        // No bare system alert at launch: its "Open System Settings" button was easy to miss. The panel opens
        // instead (below) with one ALLOW button, which asks macOS and opens the right list by itself.
        if !EventTap.install() {
            // Picks up the permission as soon as it is granted, no relaunch needed.
            tapRetry = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] t in
                if !EventTap.install() { Model.nudge(); return }
                do {
                    t.invalidate(); self?.tapRetry = nil
                    Model.awaitingSwitch = false
                    Model.shared.accessibility = true
                    Log.write("accessibility granted, event tap installed")
                    Analytics.track("setup_access_granted")
                    HUD.shared.show(symbol: "checkmark.circle.fill", text: "Access allowed")
                    // Mid-setup, with the switch just flipped: put the trackpad on screen for the walkthrough.
                    if !Model.shared.welcomed {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { Tutorial.shared.start() }
                    }
                }
            }
        }

        AppDelegate.restartTouches()
        DeviceWatcher.start()
        // Keep the login item pointing at this copy of the app (it may have been moved or renamed).
        // Opening at login is the default. Installs from before 1.5.2 were given "off" without choosing it, so
        // they are switched on once; turning it off in the panel afterwards sticks. Scratch test copies stay out.
        if ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] == nil {
            if !UserDefaults.standard.bool(forKey: "loginDefaulted") {
                UserDefaults.standard.set(true, forKey: "loginDefaulted")
                if !Settings.config.openAtLogin { Settings.update { $0.openAtLogin = true } }
            }
            if Settings.config.openAtLogin, SMAppService.mainApp.status != .enabled { try? SMAppService.mainApp.register() }
        }
        Log.write("launch: login=\(SMAppService.mainApp.status == .enabled) trackpads=\(Model.shared.trackpads) accessibility=\(AXIsProcessTrusted()) eventTap=\(EventTap.tap != nil)")
        Log.write(Health.report())
        _ = Analytics.installID
        // fresh: a new install, about to go through setup. Otherwise an existing install that just updated.
        if Analytics.firstRun { Analytics.track("app_installed", ["fresh": !Settings.config.welcomed]) }
        Analytics.track("app_launched", ["accessibility": AXIsProcessTrusted(), "trackpads": Model.shared.trackpads,
                                         "welcomed": Settings.config.welcomed, "login_item": SMAppService.mainApp.status == .enabled])
        Analytics.daily()
        // Debug: open the walkthrough on its pick-a-shortcut step: --walkthrough-pick. For a scratch copy.
        if CommandLine.arguments.contains("--walkthrough-pick") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Tutorial.shared.start(); Tutorial.shared.jumpToPick() }
        }
        // Debug: with --open-panel, raise the app picker over the panel, say what is on screen, and quit: --pick-app.
        if CommandLine.arguments.contains("--pick-app") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { AppPicker.choose { _ in } }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in
                let p = AppPicker.panel
                print("picker showing=\(AppPicker.showing) visible=\(p?.isVisible ?? false) key=\(p?.isKeyWindow ?? false)",
                      "level=\(p?.level.rawValue ?? -1) folder=\(p?.directoryURL?.path ?? "-")",
                      "nook panel open=\(self?.panel?.isOpen ?? false) level=\(self?.panel?.panel.level.rawValue ?? -1)")
                p?.cancel(nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { print("after cancel showing=\(AppPicker.showing)"); exit(0) }
            }
        }
        // The first launch as a newer version. An update that installed itself leaves a note of what it replaced;
        // a reinstall is seen by the version changing. Someone set up before versions were kept came from 1.7.1 at most.
        let d = UserDefaults.standard
        let selfUpdated = d.string(forKey: "updatedFrom")
        let from = selfUpdated ?? d.string(forKey: "lastVersion") ?? (Settings.config.welcomed ? "1.7.1" : nil)
        d.removeObject(forKey: "updatedFrom")
        d.set(Updater.current, forKey: "lastVersion")
        if let from, from != Updater.current {
            Log.write("running \(Updater.current), updated from \(from)")
            if selfUpdated != nil { Analytics.track("app_updated", ["from": from]) }
            // Only a release with something to see says so. With setup unfinished the panel is about to open by itself.
            let news = WhatsNew.since(from, upTo: Updater.current)
            if !news.isEmpty, Settings.config.welcomed, AXIsProcessTrusted() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.showNews(news) }
            }
        }
        // Debug: show the what's-new card under the menu bar icon, say where it is, and quit: --whats-new.
        if CommandLine.arguments.contains("--whats-new") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                if let b = self?.status.button { WhatsNewToast.shared.show(WhatsNew.notes.reversed(), under: b) {} }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                let t = WhatsNewToast.shared.panel, b = self?.status.button
                let icon = b?.window.map { $0.convertToScreen(b!.convert(b!.bounds, to: nil)) } ?? .zero
                print("toast visible=\(t?.isVisible ?? false) alpha=\(t?.alphaValue ?? 0) frame=\(t?.frame ?? .zero) icon=\(icon) level=\(t?.level.rawValue ?? -1)")
                WhatsNewToast.shared.dismiss()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { print("after dismiss gone=\(WhatsNewToast.shared.panel == nil)"); exit(0) }
            }
        }
        // Debug: run a spot's app action twice and say what the Mac did: --try-app app:com.apple.calculator. For a scratch copy.
        if let j = CommandLine.arguments.firstIndex(of: "--try-app"), j + 1 < CommandLine.arguments.count {
            let action = CommandLine.arguments[j + 1]
            let state = { () -> String in
                let front = NSWorkspace.shared.frontmostApplication
                let url = AppRef.find(action)?.url
                let app = NSWorkspace.shared.runningApplications.first { r in url.map { AppRef.same(r, $0) } ?? false }
                return "front=\(front?.bundleIdentifier ?? "-") running=\(app != nil) hidden=\(app?.isHidden ?? false) window=\(app.map(AppRef.hasWindow) ?? false) pid=\(app?.processIdentifier ?? 0)"
            }
            print("before", state())
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Actions.run(action) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { print("after first", state(), "hud=\(HUD.shared.state.text)"); Actions.run(action) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { print("after second", state(), "hud=\(HUD.shared.state.text)"); Actions.run(action) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 9) { print("after third", state(), "hud=\(HUD.shared.state.text)"); exit(0) }
        }
        if Model.shared.trackpads == 0 { HUD.shared.show(symbol: "exclamationmark.triangle", text: "No trackpad found") }

        watchLifecycle()
        Updater.check()
        updateTimer = Timer.scheduledTimer(withTimeInterval: 24 * 3600, repeats: true) { _ in Updater.check(); Analytics.daily() }
        // A Mac that was offline at check time should not wait a day: look again the moment it has a network.
        net.pathUpdateHandler = { path in
            if path.status == .satisfied { DispatchQueue.main.asyncAfter(deadline: .now() + 3) { Updater.checkIfDue("back online") } }
        }
        net.start(queue: .global(qos: .utility))
        // Debug: act as if ALLOW was pressed, to check the system prompt and the notch reminder.
        if CommandLine.arguments.contains("--press-allow") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Model.requestAccessibility() }
        }
        // A fresh install without access: nobody should have to find a button. Ask macOS and open the Accessibility
        // list by itself, a beat after the panel has appeared; the notch then says to switch Nook on.
        if !Settings.config.welcomed, !AXIsProcessTrusted(), !CommandLine.arguments.contains("--press-allow") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                if !AXIsProcessTrusted(), !Model.awaitingSwitch { Model.requestAccessibility(auto: true) }
            }
        }
        // Debug: --tutorial shows the first-run walkthrough straight away.
        let lesson = CommandLine.arguments.contains("--tutorial")
            || (!Settings.config.welcomed && AXIsProcessTrusted() && Model.shared.trackpads > 0) // access is already there
        if lesson {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { Tutorial.shared.start() }
        } else if !Settings.config.welcomed || !AXIsProcessTrusted() || CommandLine.arguments.contains("--open-panel") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.togglePanel() }
        }
    }

    /// Sleep, wake, screen lock and fast user switching all stop the trackpad feed or the event tap.
    /// Start both fresh afterwards; never leave the cursor pinned across a sleep.
    func watchLifecycle() {
        let ws = NSWorkspace.shared.notificationCenter
        let recover: (String) -> Void = { why in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                Log.write("recover after \(why)")
                AppDelegate.restartTouches()
                if let t = EventTap.tap, !CGEvent.tapIsEnabled(tap: t) { CGEvent.tapEnable(tap: t, enable: true) }
                Analytics.daily()
            }
        }
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            Shared.sliding = false
            EventTap.unpin()
        }
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            recover("wake")
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { Updater.checkIfDue("woke up") } // Wi-Fi needs a moment
        }
        ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { _ in recover("screen wake") }
        ws.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { _ in recover("user switch") }
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { _ in recover("unlock") }
        // Belt and braces: macOS can switch the event tap off at any time; check every few seconds.
        watchdog = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
            if let t = EventTap.tap, !CGEvent.tapIsEnabled(tap: t) {
                CGEvent.tapEnable(tap: t, enable: true)
                Log.write("event tap was off; re-enabled")
            }
            StatusIcon.refresh() // the mic can be switched back on from elsewhere
        }
    }

    /// Opening Nook again (Finder, Spotlight, Launchpad) while it runs shows the panel:
    /// with no Dock icon or window, that is the only sign of life a new user gets.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if panel?.isOpen == false { togglePanel() }
        return false
    }

    /// The what's-new card. A click on it opens the panel with its labels pointed out, since that is where new things live.
    func showNews(_ lines: [WhatsNew.Line]) {
        guard let button = status.button, panel?.isOpen != true else { return }
        WhatsNewToast.shared.show(lines, under: button) { [weak self] in
            guard let self, let button = self.status.button, self.panel?.isOpen == false else { return }
            self.panel?.open(from: button)
            Model.shared.customizeHint = true
        }
    }

    @objc func togglePanel() {
        guard let button = status.button else { return }
        WhatsNewToast.shared.dismiss()
        if NSApp.currentEvent?.type == .rightMouseUp {
            if panel?.isOpen == true { panel?.close() }
            PopupMenu.show([PopItem(title: "Edit Config…", symbol: "doc.text", action: { AppDelegate.editConfig() }),
                            .separator,
                            PopItem(title: "Quit Nook", action: { NSApp.terminate(nil) })])
            return
        }
        panel?.toggle(from: button)
    }

    static func editConfig() {
        _ = Config.load() // makes sure the file exists
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-t", Config.url.path]
        try? p.run()
    }

    static func reloadConfig() {
        if let err = Settings.reload() {
            HUD.shared.show(symbol: "exclamationmark.triangle", text: err)
        } else {
            Model.shared.config = Settings.config
            HUD.shared.show(symbol: "checkmark.circle", text: "Config reloaded")
        }
    }

    static func restartTouches() {
        Model.shared.trackpads = TouchListener.shared.start()
        Actuator.reset()
    }
}

// MARK: - Debug flags

if CommandLine.arguments.contains("--haptic-test") {
    // Fires each haptic once, a second apart, and prints whether the motor accepted it.
    for (name, id, k) in [("tick", Int32(3), Float(1.0)), ("arm", 4, 1.4), ("grab", 5, 1.6), ("thunk", 6, 2.0)] {
        print(name, Actuator.fire(id, k))
        Thread.sleep(forTimeInterval: 1)
    }
    exit(0)
}

if let i = CommandLine.arguments.firstIndex(of: "--render-hud"), i + 1 < CommandLine.arguments.count {
    // Draw the notch HUD (volume, brightness, text) under a fake notch to a PNG.
    _ = NSApplication.shared
    let rep = MainActor.assumeIsolated { () -> NSBitmapImageRep in
        func hud(_ sym: String, _ level: Double?, _ text: String, icon: NSImage? = nil, faded: Bool = false) -> some View {
            let st = HUDState()
            st.symbol = sym; st.level = level; st.text = text; st.visible = true; st.width = 216; st.topInset = 32
            st.icon = icon; st.faded = faded
            return HUDView(s: st).frame(width: 216, height: 66)
        }
        let view = VStack(spacing: 24) {
            hud("speaker.wave.2.fill", 0.62, "")
            hud("sun.max.fill", 0.45, "")
            hud("speaker.slash.fill", nil, "Muted")
            hud("switch.2", nil, "Switch Nook on")
            hud("checkmark.circle.fill", nil, "Access allowed")
            hud("arrow.up.forward.app", nil, "Calculator", icon: AppRef.icon("/System/Applications/Calculator.app"))
            hud("arrow.up.forward.app", nil, "Hid Calculator", icon: AppRef.icon("/System/Applications/Calculator.app"), faded: true)
            hud("questionmark.app", nil, "Can't find Flowstate")
        }
        .padding(30)
        .background(Color(red: 0.12, green: 0.12, blue: 0.14))
        let r = ImageRenderer(content: view)
        r.scale = 2
        return NSBitmapImageRep(cgImage: r.cgImage!)
    }
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
    exit(0)
}

if let i = CommandLine.arguments.firstIndex(of: "--render-panel"), i + 1 < CommandLine.arguments.count {
    // Draw the real panel (native controls included) in an on-screen window and save it as a PNG.
    // Add --light for light mode, --issue to show the Accessibility banner.
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let m = Model.shared
    m.refresh()
    m.trackpads = 1
    m.accessibility = !CommandLine.arguments.contains("--issue")
    m.welcomed = !CommandLine.arguments.contains("--welcome")
    if let j = CommandLine.arguments.firstIndex(of: "--volume"), j + 1 < CommandLine.arguments.count {
        m.volume = Double(CommandLine.arguments[j + 1]) ?? m.volume
    }
    m.config.appearance = CommandLine.arguments.contains("--light") ? "light" : "dark" // snapshot shows its own mode selected
    if let j = CommandLine.arguments.firstIndex(of: "--brightness"), j + 1 < CommandLine.arguments.count {
        m.brightness = Double(CommandLine.arguments[j + 1]) ?? m.brightness
    }
    if CommandLine.arguments.contains("--update") { m.update = .init(version: "1.4", url: Updater.api) }
    if CommandLine.arguments.contains("--apps") { // spots that open apps: by identity, by path, and one that is gone
        m.config.corners["topLeft"] = "app:com.apple.calculator"
        m.config.corners["midLeft"] = "open:/System/Applications/Utilities/Activity Monitor.app"
        m.config.corners["bottomLeft"] = "app:com.example.gone.Flowstate"
        m.dropSpot = CommandLine.arguments.contains("--drop") ? .midRight : nil
    }
    if CommandLine.arguments.contains("--picker") { m.picking = .midLeft } // the list of apps, over the panel
    if let j = CommandLine.arguments.firstIndex(of: "--picker-find"), j + 1 < CommandLine.arguments.count { m.pickerSeed = CommandLine.arguments[j + 1] }
    // --picker-type: the search is typed once the list is up, a letter at a time, as a person would.
    var typed = 0.0
    if let j = CommandLine.arguments.firstIndex(of: "--picker-type"), j + 1 < CommandLine.arguments.count {
        let text = CommandLine.arguments[j + 1]
        for n in 1...max(text.count, 1) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 + 0.12 * Double(n)) { m.pickerSeed = String(text.prefix(n)) }
        }
        typed = 0.6 + 0.12 * Double(text.count)
    }
    if CommandLine.arguments.contains("--picker-lit") { DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { m.pickerMove(1); m.pickerMove(1) } }
    if CommandLine.arguments.contains("--mids") { m.config.corners["midLeft"] = "micMute"; m.config.corners["midRight"] = "next" }
    m.panelShown = true
    let host = NSHostingView(rootView: PanelView(solidBackground: true).environmentObject(m))
    host.frame.size = host.fittingSize
    let w = NSWindow(contentRect: NSRect(origin: NSPoint(x: 40, y: 40), size: host.frame.size),
                     styleMask: .borderless, backing: .buffered, defer: false)
    w.appearance = NSAppearance(named: CommandLine.arguments.contains("--light") ? .aqua : .darkAqua)
    w.isOpaque = false
    w.backgroundColor = .clear
    w.contentView = host
    w.orderFrontRegardless()
    let out = CommandLine.arguments[i + 1]
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2 + typed) {
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
        exit(0)
    }
    app.run()
}

if let i = CommandLine.arguments.firstIndex(of: "--render-toast"), i + 1 < CommandLine.arguments.count {
    // Draw the what's-new card to a PNG. Add --light for light mode, --two for a second line.
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    var lines = Array(WhatsNew.notes.reversed())
    if CommandLine.arguments.contains("--two") { lines.append(.init(version: "1.7", title: "Two more spots, halfway up each side.", how: "DOUBLE-TAP THE MIDDLE OF AN EDGE")) }
    let host = NSHostingView(rootView: WhatsNewView(lines: lines).padding(20))
    host.frame.size = host.fittingSize
    let w = NSWindow(contentRect: NSRect(origin: NSPoint(x: 40, y: 40), size: host.frame.size), styleMask: .borderless, backing: .buffered, defer: false)
    w.appearance = NSAppearance(named: CommandLine.arguments.contains("--light") ? .aqua : .darkAqua)
    w.isOpaque = false
    w.backgroundColor = .clear
    w.contentView = host
    w.orderFrontRegardless()
    let out = CommandLine.arguments[i + 1]
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
        exit(0)
    }
    app.run()
}

if let i = CommandLine.arguments.firstIndex(of: "--render-onboarding"), i + 1 < CommandLine.arguments.count {
    // First run from start to finish: the real panel and the real gesture engine, fed synthetic touches.
    // Saves a PNG of every state into the folder given and checks that the walkthrough moves on only when each gesture is done.
    // The macOS grant is the one thing stood in for (accessibility is set by hand). Gestures change nothing on this Mac.
    guard ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil else {
        print("set CFFIXED_USER_HOME to a scratch folder first: this run writes a config"); exit(2)
    }
    let dir = CommandLine.arguments[i + 1]
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    Log.muted = true
    Shared.lastKey = -100
    var fired: [String] = []
    Actions.sink = { fired.append($0) }
    Model.dryRun = true
    let m = Model.shared
    m.refresh()
    m.trackpads = 1; m.accessibility = false; m.welcomed = false
    m.volume = 0.45; m.muted = false; m.brightness = 0.8; m.hasBrightness = true; m.hasVolume = true
    m.config.appearance = CommandLine.arguments.contains("--light") ? "light" : "dark"
    m.panelShown = true
    let host = NSHostingView(rootView: PanelView(solidBackground: true).environmentObject(m))
    host.frame.size = host.fittingSize
    let w = NSWindow(contentRect: NSRect(origin: NSPoint(x: 40, y: 40), size: host.frame.size),
                     styleMask: .borderless, backing: .buffered, defer: false)
    w.appearance = NSAppearance(named: .darkAqua)
    w.isOpaque = false
    w.backgroundColor = .clear
    w.contentView = host
    w.orderFrontRegardless()

    var failures = 0
    func check(_ name: String, _ ok: Bool) { print(ok ? "  ok  " : "  FAIL", name); if !ok { failures += 1 } }
    func snap(_ name: String) {
        host.frame.size = host.fittingSize
        w.setContentSize(host.frame.size)
        host.layoutSubtreeIfNeeded()
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: dir + "/" + name + ".png"))
    }
    let engine = Engine()
    var clock = 0.0
    engine.clock = { clock }
    func feed(_ frames: [(Double, [Touch])]) { for (t, touches) in frames { clock = t; engine.frame(touches, cfg: Config()) } }
    func tap(at t: Double, x: Float, y: Float) -> [(Double, [Touch])] {
        [(t, [Touch(id: 1, x: x, y: y, size: 1, major: 9)]), (t + 0.04, [Touch(id: 1, x: x, y: y, size: 1, major: 9)]), (t + 0.08, [])]
    }
    func doubleTap(at t: Double, x: Float, y: Float) -> [(Double, [Touch])] { tap(at: t, x: x, y: y) + tap(at: t + 0.2, x: x, y: y) }
    func slide(at t: Double, x: Float, from: Float = 0.3, to: Float = 0.75) -> [(Double, [Touch])] { // one finger along an edge
        var f: [(Double, [Touch])] = []
        for k in 0...26 { f.append((t + Double(k) * 0.016, [Touch(id: 7, x: x, y: from + (to - from) * Float(min(k, 20)) / 20, size: 1, major: 9)])) }
        return f + [(t + 0.5, [])]
    }
    let lesson = Tutorial.shared
    func snapLesson(_ name: String) {
        guard let v = lesson.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { check("tutorial window for \(name)", false); return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: dir + "/" + name + ".png"))
    }
    let steps: [(Double, () -> Void)] = [
        (1.2, {
            check("first open: setup card shows, access not yet allowed", !m.welcomed && !m.accessibility)
            snap("1-first-open")
            m.accessibility = true // what the app sets the moment macOS reports the grant
        }),
        (1.0, { snap("2-access-allowed"); lesson.start() }), // the app starts it by itself once access is granted
        (0.9, {
            check("walkthrough opens on the left edge, seven steps", lesson.isOpen && Shared.tutorial && lesson.steps.count == 7
                  && lesson.current == .slide(.left, "brightness") && lesson.phase == .touch)
            snapLesson("3-touch-here")
            feed(doubleTap(at: 10, x: 0.03, y: 0.97)) // top-left is play: still runs, but is not what was asked
        }),
        (0.3, {
            check("another corner still runs for real and does not move the step", fired == ["corner topLeft"] && lesson.index == 0 && !lesson.done)
            feed(slide(at: 20, x: 0.97, from: 0.75, to: 0.3))
        }),
        (0.3, {
            check("sliding the other edge does not pass the step", lesson.index == 0 && lesson.phase == .touch)
            lesson.touches([CGPoint(x: 0.5, y: 0.5)])
            check("a touch in the middle is not the edge", lesson.phase == .touch)
            lesson.touches([CGPoint(x: 0.04, y: 0.7)])
            check("touching the left edge asks for the slide down", lesson.phase == .down)
        }),
        (0.5, {
            lesson.touches([])
            snapLesson("4-slide-down")
            feed(slide(at: 30, x: 0.03))
        }),
        (0.3, {
            check("sliding up first does not count", lesson.phase == .down && lesson.travel == 0)
            feed(slide(at: 32, x: 0.03, from: 0.75, to: 0.55))
        }),
        (0.3, {
            check("a short slide down is not enough", lesson.phase == .down && lesson.travel > 0.3 && lesson.travel < 1)
            m.brightness = 0.55
            lesson.touches([CGPoint(x: 0.04, y: 0.55)])
            snapLesson("5-sliding-down")
            feed(slide(at: 34, x: 0.03, from: 0.55, to: 0.3))
        }),
        (0.5, {
            check("halfway down asks for the slide back up", lesson.phase == .up && !lesson.done)
            lesson.touches([])
            snapLesson("6-slide-up")
            feed(slide(at: 36, x: 0.03))
        }),
        (0.3, {
            check("down then up completes the step", lesson.done && lesson.index == 0)
            m.brightness = 0.8
            snapLesson("7-left-edge-done")
        }),
        (1.5, {
            check("moves on to the right edge", lesson.current == .slide(.right, "volume") && !lesson.done && lesson.phase == .touch)
            lesson.touches([CGPoint(x: 0.97, y: 0.7)])
            feed(slide(at: 40, x: 0.97, from: 0.75, to: 0.3) + slide(at: 42, x: 0.97))
        }),
        (1.8, {
            lesson.touches([])
            check("right edge down and up moves on to mute", lesson.current == .corner(.topRight, "mute"))
            snapLesson("8-mute")
            feed(doubleTap(at: 50, x: 0.97, y: 0.97))
        }),
        (0.3, {
            check("first double-tap mutes for real and the step waits for a second", lesson.muteTaps == 1 && !lesson.done && fired.contains("corner topRight"))
            snapLesson("9-muted")
            feed(doubleTap(at: 60, x: 0.97, y: 0.97))
        }),
        (1.8, {
            check("second double-tap moves on to screenshot", lesson.current == .corner(.bottomRight, Tutorial.screenshot))
            feed(doubleTap(at: 70, x: 0.97, y: 0.03))
        }),
        (0.3, {
            check("screenshot runs for real and completes the step", lesson.done && fired.contains("corner bottomRight"))
            snapLesson("10-screenshot-done")
        }),
        (1.5, {
            check("screenshot moves on to mute mic at middle right", lesson.current == .corner(.midRight, "micMute") && !lesson.done)
            snapLesson("11-mic")
            feed(doubleTap(at: 80, x: 0.97, y: 0.5))
        }),
        (0.3, {
            check("first double-tap there mutes the mic and the step waits for a second",
                  lesson.muteTaps == 1 && lesson.micMuted && !lesson.done && fired.contains("corner midRight"))
            snapLesson("12-mic-muted")
            feed(doubleTap(at: 90, x: 0.97, y: 0.5))
        }),
        (1.8, {
            check("second double-tap unmutes and moves on to the empty spot", !lesson.micMuted && lesson.current == .pick(.midLeft) && !lesson.done)
            snapLesson("13-pick")
            feed(doubleTap(at: 100, x: 0.03, y: 0.5))
            lesson.pick(.midRight, "next")
        }),
        (0.3, {
            check("the empty spot does nothing until it is filled, and only that spot can be", !lesson.done && !fired.contains("corner midLeft")
                  && (m.config.corners["midLeft"] ?? "none") == "none" && m.config.corners["midRight"] == "micMute")
            lesson.pickingApp = true // "Open app…" in the list: the apps cover the pad
        }),
        (2.0, {
            check("the list of apps opens inside the walkthrough and fills up", lesson.pickingApp && m.pickerCount > 10 && !lesson.done)
            snapLesson("13b-pick-app")
            lesson.pick(.midLeft, "app:com.apple.calculator")
        }),
        (0.4, {
            check("an app picked there fills the spot, closes the list and completes the step", lesson.done && !lesson.pickingApp
                  && m.config.corners["midLeft"] == "app:com.apple.calculator")
            snapLesson("14a-picked-app")
            m.update { $0.corners["midLeft"] = "next" }
        }),
        (0.3, {
            check("picking an action fills the spot and completes the step", lesson.done && m.config.corners["midLeft"] == "next" && Settings.config.corners["midLeft"] == "next")
            snapLesson("14-picked")
        }),
        (1.5, {
            check("last screen shows the two corners left", lesson.current == .finale && lesson.rest == [.topLeft, .bottomLeft])
            snapLesson("15-finale")
            check("setup is not over until Done", !m.welcomed)
            lesson.finish(skipped: false)
        }),
        (0.8, {
            check("Done closes the walkthrough", !lesson.isOpen && !Shared.tutorial)
            check("welcomed is saved to the config", m.welcomed && Settings.config.welcomed)
            check("after Done the panel points at its corner labels", m.customizeHint)
            snap("16-everyday")
        }),
    ]
    func run(_ k: Int) {
        guard k < steps.count else { print(failures == 0 ? "all passed" : "\(failures) failed"); exit(failures == 0 ? 0 : 1) }
        DispatchQueue.main.asyncAfter(deadline: .now() + steps[k].0) { steps[k].1(); run(k + 1) }
    }
    run(0)
    app.run()
}

// Debug: swap this copy for the app in a local zip, without relaunching: --self-update <zip> <version>. For a scratch copy.
if let i = CommandLine.arguments.firstIndex(of: "--self-update"), i + 2 < CommandLine.arguments.count {
    let why = Updater.install(zip: URL(fileURLWithPath: CommandLine.arguments[i + 1]), expecting: CommandLine.arguments[i + 2])
    print(why ?? "installed"); exit(why == nil ? 0 : 1)
}
// Debug: the microphone's state, or with "toggle" flip it for the whole Mac: --mic [toggle]
if let i = CommandLine.arguments.firstIndex(of: "--mic") {
    if CommandLine.arguments.dropFirst(i + 1).first == "toggle" { print(Mic.setMuted(!Mic.muted) ? "set" : "cannot mute this mic") }
    print("inputs: \(Mic.inputs().count), default muted: \(Mic.muted)")
    exit(0)
}
// Debug: the real check against GitHub, with download and swap, without relaunching. For a scratch copy.
if CommandLine.arguments.contains("--check-update") {
    Updater.check { print($0); exit(0) }
    RunLoop.main.run()
}
if CommandLine.arguments.contains("--test") {
    // Gesture engine tests: synthetic touch frames in, recorded gestures out. No trackpad needed.
    Log.muted = true
    Shared.lastKey = -100
    var fired: [String] = []
    Actions.sink = { fired.append($0) }
    var failures = 0
    func scenario(_ name: String, expect: [String], cfg: Config = Config(), _ build: (inout [(Double, [Touch])]) -> Void) {
        var frames: [(Double, [Touch])] = []
        build(&frames)
        let e = Engine()
        var clock = 0.0
        e.clock = { clock }
        fired = []
        for (t, touches) in frames { clock = t; e.frame(touches, cfg: cfg) }
        let got = Array(Set(fired)).sorted()
        let ok = got == expect.sorted()
        if !ok { failures += 1 }
        print(ok ? "  ok  " : "  FAIL", name, ok ? "" : "expected \(expect) got \(got)")
    }
    func tap(_ f: inout [(Double, [Touch])], at t: Double, x: Float, y: Float, dur: Double = 0.08, id: Int32 = 1, major: Float = 9) {
        f.append((t, [Touch(id: id, x: x, y: y, size: 1, major: major)]))
        f.append((t + dur / 2, [Touch(id: id, x: x, y: y, size: 1, major: major)]))
        f.append((t + dur, []))
    }
    func slide(_ f: inout [(Double, [Touch])], at t: Double, x: Float, from y0: Float, to y1: Float, steps: Int = 20, major: Float = 9) {
        for i in 0...steps {
            let y = y0 + (y1 - y0) * Float(i) / Float(steps)
            f.append((t + Double(i) * 0.016, [Touch(id: 7, x: x, y: y, size: 1, major: major)]))
        }
        f.append((t + Double(steps + 1) * 0.016, []))
    }
    print("Corner double-tap")
    scenario("double-tap top-right fires", expect: ["corner topRight"]) { f in
        tap(&f, at: 0, x: 0.96, y: 0.95); tap(&f, at: 0.2, x: 0.96, y: 0.95) }
    scenario("each corner maps correctly", expect: ["corner topLeft", "corner bottomLeft", "corner bottomRight"]) { f in
        tap(&f, at: 0, x: 0.03, y: 0.97); tap(&f, at: 0.2, x: 0.03, y: 0.97)
        tap(&f, at: 2, x: 0.03, y: 0.03); tap(&f, at: 2.2, x: 0.03, y: 0.03)
        tap(&f, at: 4, x: 0.97, y: 0.03); tap(&f, at: 4.2, x: 0.97, y: 0.03) }
    scenario("single tap does nothing", expect: []) { f in tap(&f, at: 0, x: 0.96, y: 0.95) }
    let mids: Config = { var c = Config(); c.corners["midLeft"] = "micMute"; c.corners["midRight"] = "next"; return c }()
    scenario("middle left is plain trackpad until it is set", expect: []) { f in
        tap(&f, at: 0, x: 0.03, y: 0.5); tap(&f, at: 0.2, x: 0.03, y: 0.5) }
    scenario("middle right fires out of the box", expect: ["corner midRight"]) { f in
        tap(&f, at: 0, x: 0.97, y: 0.5); tap(&f, at: 0.2, x: 0.97, y: 0.5) }
    scenario("middle right set to nothing never fires", expect: [], cfg: { var c = Config(); c.corners["midRight"] = "none"; return c }()) { f in
        tap(&f, at: 0, x: 0.97, y: 0.5); tap(&f, at: 0.2, x: 0.97, y: 0.5) }
    scenario("double-tap the middle of each edge fires", expect: ["corner midLeft", "corner midRight"], cfg: mids) { f in
        tap(&f, at: 0, x: 0.03, y: 0.5); tap(&f, at: 0.2, x: 0.03, y: 0.5)
        tap(&f, at: 2, x: 0.97, y: 0.45); tap(&f, at: 2.2, x: 0.97, y: 0.55) }
    scenario("between a corner and the middle nothing fires", expect: [], cfg: mids) { f in
        tap(&f, at: 0, x: 0.03, y: 0.72); tap(&f, at: 0.2, x: 0.03, y: 0.72) }
    scenario("a corner tap then a middle tap do nothing", expect: [], cfg: mids) { f in
        tap(&f, at: 0, x: 0.03, y: 0.97); tap(&f, at: 0.2, x: 0.03, y: 0.5) }
    scenario("corners still fire with the middles set", expect: ["corner topLeft"], cfg: mids) { f in
        tap(&f, at: 0, x: 0.03, y: 0.97); tap(&f, at: 0.2, x: 0.03, y: 0.97) }
    scenario("a slide from the middle slides and does not fire", expect: ["slide left"], cfg: mids) { f in
        slide(&f, at: 0, x: 0.03, from: 0.5, to: 0.8); slide(&f, at: 1, x: 0.03, from: 0.5, to: 0.2) }
    scenario("taps too far apart do nothing", expect: []) { f in
        tap(&f, at: 0, x: 0.96, y: 0.95); tap(&f, at: 0.9, x: 0.96, y: 0.95) }
    scenario("taps in different corners do nothing", expect: []) { f in
        tap(&f, at: 0, x: 0.96, y: 0.95); tap(&f, at: 0.2, x: 0.04, y: 0.95) }
    scenario("long press does nothing", expect: []) { f in
        tap(&f, at: 0, x: 0.96, y: 0.95, dur: 0.6); tap(&f, at: 0.8, x: 0.96, y: 0.95, dur: 0.6) }
    scenario("taps in the middle do nothing", expect: []) { f in
        tap(&f, at: 0, x: 0.5, y: 0.5); tap(&f, at: 0.2, x: 0.5, y: 0.5) }
    scenario("two fingers do nothing", expect: []) { f in
        for t in [0.0, 0.2] {
            f.append((t, [Touch(id: 1, x: 0.96, y: 0.95, size: 1, major: 9), Touch(id: 2, x: 0.5, y: 0.5, size: 1, major: 9)]))
            f.append((t + 0.08, [])) } }
    scenario("wrist-sized contact does nothing", expect: []) { f in
        tap(&f, at: 0, x: 0.96, y: 0.95, major: 16); tap(&f, at: 0.2, x: 0.96, y: 0.95, major: 16) }
    scenario("tap that moves is not a tap", expect: []) { f in
        for t in [0.0, 0.2] {
            f.append((t, [Touch(id: 1, x: 0.96, y: 0.95, size: 1, major: 9)]))
            f.append((t + 0.04, [Touch(id: 1, x: 0.90, y: 0.88, size: 1, major: 9)]))
            f.append((t + 0.08, [])) } }
    scenario("off corner never fires", expect: [], cfg: { var c = Config(); c.corners["topRight"] = "none"; return c }()) { f in
        tap(&f, at: 0, x: 0.96, y: 0.95); tap(&f, at: 0.2, x: 0.96, y: 0.95) }
    print("Edge slide")
    scenario("slide up the right edge", expect: ["slide right"]) { f in slide(&f, at: 0, x: 0.97, from: 0.3, to: 0.7) }
    scenario("slide down the left edge", expect: ["slide left"]) { f in slide(&f, at: 0, x: 0.03, from: 0.7, to: 0.3) }
    scenario("slide in the middle does nothing", expect: []) { f in slide(&f, at: 0, x: 0.5, from: 0.3, to: 0.7) }
    scenario("tiny wobble does not start a slide", expect: []) { f in slide(&f, at: 0, x: 0.97, from: 0.5, to: 0.51) }
    scenario("wrist on the edge does nothing", expect: []) { f in slide(&f, at: 0, x: 0.97, from: 0.3, to: 0.7, major: 16) }
    scenario("sideways swipe off the edge does nothing", expect: []) { f in
        for i in 0...20 { f.append((Double(i) * 0.016, [Touch(id: 7, x: 0.97 - Float(i) * 0.02, y: 0.5 + Float(i) * 0.002, size: 1, major: 9)])) }
        f.append((0.4, [])) }
    scenario("edge set to off does nothing", expect: [], cfg: { var c = Config(); c.rightEdge = "none"; return c }()) { f in
        slide(&f, at: 0, x: 0.97, from: 0.3, to: 0.7) }
    Shared.lastKey = 0.0
    scenario("typing guard blocks a slide right after a key press", expect: []) { f in slide(&f, at: 0.1, x: 0.97, from: 0.3, to: 0.7) }
    Shared.lastKey = -100
    print("Updates")
    for (a, b, want) in [("v1.10", "1.9", true), ("1.2", "1.2", false), ("v1.3", "1.2", true), ("1.2", "1.3", false), ("2", "1.9.9", true)] {
        let ok = Updater.isNewer(a, than: b) == want
        if !ok { failures += 1 }
        print(ok ? "  ok  " : "  FAIL", "\(a) newer than \(b) = \(want)")
    }
    do {
        let why = Updater.signedLikeThis(Bundle.main.bundleURL)
        if why != nil { failures += 1 }
        print(why == nil ? "  ok  " : "  FAIL", "this copy passes its own signature check", why ?? "")
    }
    do {
        let new = WhatsNew.since("1.7.1", upTo: "1.8"), skipped = WhatsNew.since("1.5", upTo: "1.8")
        let ok = new.map(\.version) == ["1.8"] && skipped.first?.version == "1.8" && skipped.count <= 3
            && WhatsNew.since("1.8", upTo: "1.8").isEmpty && WhatsNew.since("1.7", upTo: "1.7.1").isEmpty
            && WhatsNew.since("1.7.1", upTo: "1.7.2").isEmpty
        if !ok { failures += 1 }
        print(ok ? "  ok  " : "  FAIL", "an update says what is new once, and a release with nothing to see says nothing")
    }
    print("Analytics")
    for (action, want) in [("mute", "mute"), ("micMute", "micMute"), ("keys:cmd+shift+4", "keys"), ("shell:say hello", "shell"), ("open:~/Desktop/x", "open"),
                           ("brightness", "brightness"), ("something:secret", "other"), ("", "other")] {
        let ok = Analytics.kind(action) == want && !Analytics.enabled // never sends under --test
        if !ok { failures += 1 }
        print(ok ? "  ok  " : "  FAIL", "\"\(action)\" is reported as \(want)")
    }
    do {
        let ok = !Updater.due(now: 1799, lastAnswer: 0, checking: false) && Updater.due(now: 1800, lastAnswer: 0, checking: false)
            && !Updater.due(now: 99_999, lastAnswer: 0, checking: true)
        if !ok { failures += 1 }
        print(ok ? "  ok  " : "  FAIL", "coming back online checks for an update, at most every half hour and never two at once")
    }
    print("Open app")
    do {
        let calc = "open:/System/Applications/Calculator.app"
        let ok = Actions.appName(calc) == "Calculator" && Catalog.info(calc, in: Catalog.corner).name == "Open Calculator"
            && Actions.appName("open:~/Apps/My Thing.app") == "My Thing" && Analytics.kind(calc) == "open"
            && Actions.appName("open:https://example.com/x.app") == nil && Actions.appName("open:~/Desktop/notes.txt") == nil
            && Catalog.info("open:https://example.com", in: Catalog.corner).name == "Open link"
        if !ok { failures += 1 }
        print(ok ? "  ok  " : "  FAIL", "a spot set to an app is named after it, and only \"open\" is ever reported")
    }
    do {
        let apps = AppEntry.installed()
        let calcURL = URL(fileURLWithPath: "/System/Applications/Calculator.app"), byID = AppRef.action(for: calcURL)
        let gone = AppRef.find("app:com.example.gone.flowstate")
        let ident = byID == "app:com.apple.calculator" && AppRef.find(byID)?.name == "Calculator"
            && AppRef.find(byID)?.url?.lastPathComponent == "Calculator.app" && Catalog.info(byID, in: Catalog.corner).name == "Open Calculator"
            && gone != nil && gone?.url == nil && gone?.name == "Flowstate" && Analytics.kind(byID) == "app"
            && AppRef.find("mute") == nil && AppRef.find("open:https://example.com") == nil
        if !ident { failures += 1 }
        print(ident ? "  ok  " : "  FAIL", "an app is remembered by its identity, found wherever it is, and keeps a name once gone")
        func fit(_ q: String, _ n: String) -> Int? { Fuzzy.match(q, in: n)?.rank }
        let fuzzy = fit("calc", "Calculator") == 0 && fit("chr", "Google Chrome") == 1 && fit("chrome", "Google Chrome") == 1
            && fit("appstore", "App Store") == 2 && fit("vsc", "Visual Studio Code") == 3
            && Fuzzy.match("vsc", in: "Visual Studio Code")?.at == [0, 7, 14] && fit("ulat", "Calculator") == 4
            && fit("gpt", "ChatGPT") == 1 && fit("time", "FaceTime") == 1 && fit("chatgpt", "ChatGPT") == 0
            && fit("gchm", "Google Chrome") == 6 && fit("cafe", "Café Notes") == 0 && fit("xyz", "Calculator") == nil
            && fit("visual st", "Visual Studio Code") == 0 && fit("a", "Calculator") == nil && fit("c", "Google Chrome") == 1
            && Fuzzy.typo("chorme", in: "Google Chrome") != nil && Fuzzy.typo("chrme", in: "Google Chrome") != nil
            && Fuzzy.typo("spotfy", in: "Spotify") != nil && Fuzzy.typo("chrom", in: "Chess") == nil && Fuzzy.typo("notes", in: "Notion") == nil
            && Fuzzy.typo("cal", in: "Calculator") == nil && Fuzzy.slips(Array("abcd"), Array("abdc")) == 1
        if !fuzzy { failures += 1 }
        print(fuzzy ? "  ok  " : "  FAIL", "search forgives: the start of any word, words run together, initials, inside a word, one slip")
        do {
            let e = { (n: String, u: Bool) in AppEntry(path: "/x/" + (u ? "Utilities/" : "") + n + ".app", name: n, utility: u) }
            let inst = [e("Alpha", false), e("Beta", false), e("Gamma", false), e("Disk Thing", true), e("Old", false)]
            let now = Date(), ago = { (d: Double) in now.addingTimeInterval(-d * 86400) }
            let used = ["/x/Alpha.app": ago(1), "/x/Beta.app": ago(3), "/x/Gamma.app": ago(2), "/x/Old.app": ago(40)]
            let sh = AppEntry.shelf(installed: inst, open: ["/x/Beta.app"], dock: ["/x/Old.app", "/x/Gone.app"], used: { used[$0] }, now: now,
                                    exists: { $0 != "/x/Gone.app" })
            // Open first, then by last use; Old is only there for the Dock; a Dock tile whose app is gone is left out.
            let ok = sh.yours.map(\.name) == ["Beta", "Alpha", "Gamma", "Old"] && sh.all.map(\.name) == ["Alpha", "Beta", "Gamma", "Old"]
                && sh.utilities.map(\.name) == ["Disk Thing"]
            if !ok { failures += 1 }
            print(ok ? "  ok  " : "  FAIL", "your apps come first (open, then lately used, then the Dock), utilities fold away", ok ? "" : "\(sh.yours.map(\.name))")
        }
        do {
            let s = CGSize(width: 300, height: 150)
            let ok = Corner.nearest(CGPoint(x: 10, y: 10), in: s) == .topLeft && Corner.nearest(CGPoint(x: 290, y: 75), in: s) == .midRight
                && Corner.nearest(CGPoint(x: 140, y: 140), in: s) == .bottomLeft && Corner.nearest(CGPoint(x: 160, y: 60), in: s) == .midRight
            if !ok { failures += 1 }
            print(ok ? "  ok  " : "  FAIL", "an app dropped on the drawn trackpad lands on the nearest spot")
        }
        do {
            let all = AppEntry.installed().map(\.path), safari = AppRef.real("/Applications/Safari.app")
            let home = NSHomeDirectory()
            let ok = Set(all).count == all.count && all.allSatisfy { AppRef.real($0) == $0 } && all.filter { $0.hasSuffix("/Safari.app") } == [safari]
                && AppEntry.listable("/Applications/X.app") && !AppEntry.listable(home + "/Downloads/X.app") && !AppEntry.listable("/Volumes/Disk/X.app")
                && AppEntry.listable(home + "/Applications/X.app")
            if !ok { failures += 1 }
            print(ok ? "  ok  " : "  FAIL", "each app goes by one path (Safari is behind a link), and apps in private folders are not looked at")
        }
        do {
            ListKeys.set { $0 }; let one = ListKeys.held; ListKeys.set { $0 }; ListKeys.clear()
            let ok = one && !ListKeys.held
            if !ok { failures += 1 }
            print(ok ? "  ok  " : "  FAIL", "the list of apps gives the arrow keys back when it goes")
        }
        do {
            // What a person types, and what has to come up first. The apps used lately (Claude, Chrome) win a tie.
            let e = { (n: String, alts: [String]) in AppEntry(path: "/x/" + n + ".app", name: n, alts: alts) }
            let claude = e("Claude", []), chrome = e("Google Chrome", ["Chrome"]), gpt = e("ChatGPT", ["chat", "openai"])
            let code = e("Visual Studio Code", ["Code", "VSCode", "microsoft"]), chess = e("Chess", []), calc = e("Calculator", [])
            let shelf = AppEntry.Shelf(yours: [claude, chrome], all: [calc, gpt, chess, claude, chrome, code], utilities: [])
            let top = { (q: String) in AppList.find(q, in: shelf).first?.app.name }
            let names = { (q: String) in AppList.find(q, in: shelf).map(\.app.name) }
            let ok = top("chrom") == "Google Chrome" && names("chrom") == ["Google Chrome"] && top("chatgpt") == "ChatGPT" && top("gpt") == "ChatGPT"
                && top("openai") == "ChatGPT" && top("vscode") == "Visual Studio Code" && top("code") == "Visual Studio Code"
                && top("chorme") == "Google Chrome" && top("c") == "Claude" && names("c").prefix(2) == ["Claude", "Google Chrome"]
                && top("ch") == "Google Chrome" && top("calc") == "Calculator" && names("zzz").isEmpty
                && AppList.find("openai", in: shelf).first?.at == [] && AppList.find("gpt", in: shelf).first?.at == [4, 5, 6]
            if !ok { failures += 1 }
            print(ok ? "  ok  " : "  FAIL", "search finds the app by any of its names, forgives a slip, and puts the apps in use first",
                  ok ? "" : "\(names("chrom")) \(names("c")) \(names("ch")) \(names("vscode")) \(names("chorme"))")
        }
        let m = Model.shared
        m.pickerCount = 3; m.pickerSel = nil
        m.pickerMove(1); let first = m.pickerSel; m.pickerMove(1); m.pickerMove(1); m.pickerMove(1); let last = m.pickerSel
        m.pickerMove(-1); let back = m.pickerSel; m.pickerSel = nil; m.pickerMove(-1); let up = m.pickerSel
        let keys = first == 0 && last == 2 && back == 1 && up == 2
        if !keys { failures += 1 }
        print(keys ? "  ok  " : "  FAIL", "arrow keys walk the list of apps and stop at its ends")
        let ok = apps.contains { $0.name == "Calculator" } && apps.contains { $0.name == "Finder" }
            && !apps.contains { $0.path == Bundle.main.bundlePath } && Set(apps.map(\.path)).count == apps.count
            && apps.map(\.name) == apps.map(\.name).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        if !ok { failures += 1 }
        print(ok ? "  ok  " : "  FAIL", "the list of apps has the Mac's own (\(apps.count) here), by name, each once, without Nook")
    }
    print("Mic")
    do {
        let ok = Catalog.corner.contains { $0.id == "micMute" } && !Actions.needsAccessibility.contains("micMute")
        if !ok { failures += 1 }
        print(ok ? "  ok  " : "  FAIL", "Mute mic is a preset and works without Accessibility")
    }
    do {
        func load(_ json: String) -> Config? { try? JSONDecoder().decode(Config.self, from: Data(json.utf8)) }
        let old = load(#"{"corners": {"topLeft": "next", "topRight": "mute", "bottomLeft": "lock", "bottomRight": "none"}}"#)
        let off = load(#"{"corners": {"topLeft": "next", "midRight": "none"}}"#)
        let ok = Config().corners["midRight"] == "micMute" && Config().corners["midLeft"] == "none"
            && old?.corners["midRight"] == "micMute" && old?.corners["topLeft"] == "next" && old?.corners["bottomRight"] == "none"
            && off?.corners["midRight"] == "none"
        if !ok { failures += 1 }
        print(ok ? "  ok  " : "  FAIL", "middle right is Mute mic by default, also in a setup saved before it existed, and stays off once set to nothing")
    }
    print(failures == 0 ? "all passed" : "\(failures) failed")
    exit(failures == 0 ? 0 : 1)
}

if CommandLine.arguments.contains("--selftest") {
    print(Health.report())
    print("MultitouchSupport:", MT.createList != nil && MT.register != nil && MT.start != nil)
    print("DisplayServices:", DS.get != nil && DS.set != nil)
    print("trackpads:", TouchListener.shared.start())
    TouchListener.shared.stop()
    if let dev = Audio.device() {
        print("volume:", Audio.get(dev, Audio.volumeSel, Float32(0)) as Any, "muted:", Audio.get(dev, kAudioDevicePropertyMute, UInt32(0)) as Any)
    }
    if let id = Brightness.builtinDisplay(), let get = DS.get { var b: Float = 0; _ = get(id, &b); print("brightness:", b) }
    print("accessibility:", AXIsProcessTrusted())
    print("config:", Config.url.path, Settings.reload() ?? "ok")
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
