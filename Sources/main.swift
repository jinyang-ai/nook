// Nook — menu bar app: corner double-taps + edge slides on the trackpad.
import Cocoa
import SwiftUI
import ServiceManagement
import CoreAudio

/// Menu bar mark: one solid trackpad tile with a corner bitten out and a dot sitting in that nook.
/// The nook sits top-right; when a corner fires it jumps to that corner for a moment.
enum StatusIcon {
    static func make(lit: Corner?) -> NSImage {
        let img = NSImage(size: NSSize(width: 20, height: 16), flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let tile = CGRect(x: 2, y: 2, width: 16, height: 12) // whole pixels: crisp at 1x
            let k: CGPoint = switch lit ?? .topRight {
            case .topLeft: CGPoint(x: tile.minX, y: tile.maxY)
            case .topRight: CGPoint(x: tile.maxX, y: tile.maxY)
            case .bottomLeft: CGPoint(x: tile.minX, y: tile.minY)
            case .bottomRight: CGPoint(x: tile.maxX, y: tile.minY)
            }
            let sx: CGFloat = k.x == tile.minX ? 1 : -1, sy: CGFloat = k.y == tile.minY ? 1 : -1
            let bite: CGFloat = 6.4, dot: CGFloat = 2.5, off: CGFloat = 1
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

    func applicationDidFinishLaunching(_ n: Notification) {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = StatusIcon.make(lit: nil)
        status.button?.target = self
        status.button?.action = #selector(togglePanel)
        status.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        panel = PanelController()

        if let err = Settings.reload() { HUD.shared.show(symbol: "exclamationmark.triangle", text: err) }

        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        if !EventTap.install() {
            // Picks up the permission as soon as it is granted, no relaunch needed.
            tapRetry = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] t in
                if EventTap.install() {
                    t.invalidate(); self?.tapRetry = nil
                    Model.shared.accessibility = true
                    Log.write("accessibility granted, event tap installed")
                    HUD.shared.show(symbol: "checkmark.circle.fill", text: "Accessibility allowed")
                }
            }
        }

        AppDelegate.restartTouches()
        DeviceWatcher.start()
        // Keep the login item pointing at this copy of the app (it may have been moved or renamed).
        if Settings.config.openAtLogin, SMAppService.mainApp.status != .enabled { try? SMAppService.mainApp.register() }
        Log.write("launch: login=\(SMAppService.mainApp.status == .enabled) trackpads=\(Model.shared.trackpads) accessibility=\(AXIsProcessTrusted()) eventTap=\(EventTap.tap != nil)")
        if Model.shared.trackpads == 0 { HUD.shared.show(symbol: "exclamationmark.triangle", text: "No trackpad found") }

        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { AppDelegate.restartTouches() }
        }
        if CommandLine.arguments.contains("--open-panel") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.togglePanel() }
        }
    }

    @objc func togglePanel() {
        guard let button = status.button else { return }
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
        func hud(_ sym: String, _ level: Double?, _ text: String) -> some View {
            let st = HUDState()
            st.symbol = sym; st.level = level; st.text = text; st.visible = true; st.width = 216; st.topInset = 32
            return HUDView(s: st).frame(width: 216, height: 66)
        }
        let view = VStack(spacing: 24) {
            hud("speaker.wave.2.fill", 0.62, "")
            hud("sun.max.fill", 0.45, "")
            hud("speaker.slash.fill", nil, "Muted")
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
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
        exit(0)
    }
    app.run()
}

if CommandLine.arguments.contains("--selftest") {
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
