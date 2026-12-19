import Cocoa
import SwiftUI
import ServiceManagement

// MARK: - Theme (monochrome; color only for warnings)

enum Theme {
    static let card = Color.white.opacity(0.055)
    static let cardHover = Color.white.opacity(0.085)
    static let stroke = Color.white.opacity(0.08)
    static let warn = Color(red: 1.0, green: 0.6, blue: 0.25)
    static let fill = LinearGradient(colors: [Color.white.opacity(0.78), Color.white], startPoint: .bottom, endPoint: .top)
    static let spring = Animation.spring(response: 0.3, dampingFraction: 0.78)
    static let snappy = Animation.spring(response: 0.22, dampingFraction: 0.7)
}

// MARK: - Haptics (felt through the trackpad)

enum Haptic {
    static var enabled: Bool { Settings.config.haptics }
    /// Trackpad motor first (strong, crisp); the public API if that isn't available.
    private static func play(_ id: Int32, _ intensity: Float, fallback: NSHapticFeedbackManager.FeedbackPattern) {
        guard enabled else { return }
        if !Actuator.fire(id, intensity) {
            NSHapticFeedbackManager.defaultPerformer.perform(fallback, performanceTime: .now)
        }
    }
    /// Light click: slider steps.
    static func tick() { play(3, 1.0, fallback: .alignment) }
    /// Firm: the second tap of a double-tap landed, so the action is about to run.
    static func thunk() { play(6, 2.0, fallback: .levelChange) }
    /// First tap landed in a corner: the corner is armed.
    static func arm() { play(4, 1.4, fallback: .alignment) }
    /// An edge slide just engaged (a wrist never gets this).
    static func grab() { play(5, 1.6, fallback: .generic) }
    /// Pushing past 0% or 100%: two quick knocks, like hitting a wall.
    static func wall() {
        play(6, 2.0, fallback: .levelChange)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.075) { play(6, 2.0, fallback: .levelChange) }
    }

    private static var lastT = 0.0
    private static var speed = 0.0

    /// Step clicks that adapt to speed: every 5% when slow and precise, 10% normally, 20% on a fast swipe.
    /// 50% gets a firmer click; reaching either end gets one too.
    static func detents(from old: Double, to new: Double) {
        guard old != new else { return }
        let t = now()
        let dt = t - lastT
        lastT = t
        let v = dt > 0.25 ? 0 : abs(new - old) / max(dt, 0.004) // level per second
        speed = dt > 0.25 ? v : speed * 0.7 + v * 0.3
        if (new <= 0 && old > 0) || (new >= 1 && old < 1) { thunk(); return }
        if (old < 0.5) != (new < 0.5) { thunk(); return }
        let step = speed < 0.35 ? 0.05 : (speed < 1.2 ? 0.10 : 0.20)
        if Int((old / step).rounded(.down)) != Int((new / step).rounded(.down)) { tick() }
    }
}

/// Tracks a slide pushing past either end: one wall knock per push, and the notch tab stretches.
enum Overscroll {
    private static var amount = 0.0
    private static var knocked = false
    static func push(_ delta: Double) {
        amount += abs(delta)
        if !knocked, amount > 0.015 { knocked = true; Haptic.wall() }
        HUD.shared.stretch(min(1, amount / 0.12))
    }
    static func reset() {
        guard amount > 0 || knocked else { return }
        amount = 0
        knocked = false
        HUD.shared.stretch(0)
    }
}

// MARK: - Action catalog

struct ActionInfo: Identifiable { let id: String; let name: String; let symbol: String }

enum Catalog {
    static let corner: [ActionInfo] = [
        .init(id: "mute", name: "Mute sound", symbol: "speaker.slash.fill"),
        .init(id: "micMute", name: "Mute mic", symbol: "mic.slash.fill"),
        .init(id: "playPause", name: "Play or pause", symbol: "playpause.fill"),
        .init(id: "next", name: "Next track", symbol: "forward.fill"),
        .init(id: "previous", name: "Previous track", symbol: "backward.fill"),
        .init(id: "missionControl", name: "Mission Control", symbol: "rectangle.3.group"),
        .init(id: "keys:cmd+shift+4", name: "Screenshot", symbol: "camera.viewfinder"),
        .init(id: "lock", name: "Lock screen", symbol: "lock.fill"),
        .init(id: "none", name: "Nothing", symbol: "circle.dashed"),
    ]
    static let edge: [ActionInfo] = [
        .init(id: "brightness", name: "Brightness", symbol: "sun.max.fill"),
        .init(id: "volume", name: "Volume", symbol: "speaker.wave.2.fill"),
        .init(id: "none", name: "Off", symbol: "circle.dashed"),
    ]

    static func info(_ id: String, in list: [ActionInfo]) -> ActionInfo {
        if let a = list.first(where: { $0.id == id }) { return a }
        if id.hasPrefix("keys:") { return .init(id: id, name: String(id.dropFirst(5)), symbol: "command") }
        if id.hasPrefix("shell:") { return .init(id: id, name: "Shell command", symbol: "terminal") }
        if id.hasPrefix("open:") { return .init(id: id, name: "Open link", symbol: "arrow.up.forward.app") }
        return .init(id: id, name: id, symbol: "questionmark.circle")
    }
}

// MARK: - Popup menus (native NSMenu, so SwiftUI labels keep their custom look)

struct PopItem {
    var title: String
    var symbol: String? = nil
    var checked = false
    var action: (() -> Void)? = nil
    static let separator = PopItem(title: "-")
}

final class MenuTarget: NSObject {
    let fn: () -> Void
    init(_ fn: @escaping () -> Void) { self.fn = fn }
    @objc func fire() { fn() }
}

enum PopupMenu {
    /// At the pointer, or hanging under `view` when the menu opens by itself and the pointer is elsewhere.
    static func show(_ items: [PopItem], under view: NSView? = nil) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for it in items {
            if it.title == "-" { menu.addItem(.separator()); continue }
            let i = NSMenuItem(title: it.title, action: nil, keyEquivalent: "")
            if let fn = it.action {
                let t = MenuTarget(fn)
                i.target = t
                i.action = #selector(MenuTarget.fire)
                i.representedObject = t // keeps the target alive
            } else {
                i.isEnabled = false
            }
            if let sym = it.symbol { i.image = NSImage(systemSymbolName: sym, accessibilityDescription: nil) }
            i.state = it.checked ? .on : .off
            menu.addItem(i)
        }
        if let view, view.window != nil {
            menu.popUp(positioning: nil, at: NSPoint(x: view.bounds.minX, y: view.isFlipped ? view.bounds.maxY + 5 : view.bounds.minY - 5), in: view)
        } else {
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
    }
}

/// A place in a SwiftUI view that AppKit can hang a menu from.
final class MenuAnchor { weak var view: NSView? }
struct MenuAnchorView: NSViewRepresentable {
    let anchor: MenuAnchor
    func makeNSView(context: Context) -> NSView { let v = NSView(); anchor.view = v; return v }
    func updateNSView(_ v: NSView, context: Context) { anchor.view = v }
}

// MARK: - Model (main thread)

final class Model: ObservableObject {
    static let shared = Model()
    /// Set by --render-onboarding: the walkthrough must never raise a real macOS prompt.
    nonisolated(unsafe) static var dryRun = false
    enum Focus { case volume, brightness }

    @Published var config = Settings.config
    @Published var volume = 0.0
    @Published var muted = false
    @Published var brightness = 0.0
    @Published var focus = Focus.brightness
    @Published var askedAccess = false // ALLOW was pressed this launch
    @Published var customizeHint = false // just after the walkthrough: the panel points at its corner labels
    @Published var accessibility = AXIsProcessTrusted()
    @Published var enabled = true
    @Published var editingCorners = false
    @Published var flash: Corner?
    @Published var flashCount = 0
    @Published var login = false
    @Published var trackpads = 0
    @Published var panelShown = false
    struct Update: Equatable { let version: String; let url: URL }
    @Published var update: Update?
    @Published var welcomed = Settings.config.welcomed
    var hasVolume = true
    var hasBrightness = true

    func refresh() {
        let c = Settings.config
        if c.corners != config.corners || c.leftEdge != config.leftEdge || c.rightEdge != config.rightEdge
            || c.haptics != config.haptics { config = c }
        accessibility = AXIsProcessTrusted()
        login = SMAppService.mainApp.status == .enabled
        enabled = TouchListener.shared.enabled
        if Audio.slideLevel == nil {
            if let c = Audio.current() { volume = Double(c.level); muted = c.muted; hasVolume = true } else { hasVolume = false }
        }
        if Brightness.slideLevel == nil {
            if let b = Brightness.current() { brightness = Double(b); hasBrightness = true } else { hasBrightness = false }
        }
    }

    func levelChanged(volume v: Double, muted m: Bool) {
        if m != muted { withAnimation(Theme.snappy) { muted = m } }
        volume = v
        if focus != .volume { withAnimation(Theme.spring) { focus = .volume } }
    }
    func levelChanged(brightness b: Double) {
        brightness = b
        if focus != .brightness { withAnimation(Theme.spring) { focus = .brightness } }
    }

    func finishWelcome() {
        guard !welcomed else { return }
        withAnimation(Theme.spring) { welcomed = true }
        Settings.update { $0.welcomed = true }
        if !Model.dryRun { Analytics.track("setup_finished") }
        // Now that the panel has explained why, ask for Accessibility.
        if !Model.dryRun, !AXIsProcessTrusted() {
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
        }
    }

    func flashCorner(_ c: Corner) {
        flash = c
        // Echo in the menu bar: the corner's dot swells, then settles.
        if let button = (NSApp.delegate as? AppDelegate)?.status.button {
            button.image = StatusIcon.make(lit: c)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { button.image = StatusIcon.idle() }
        }
        flashCount += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in if self?.flash == c { self?.flash = nil } }
    }

    func update(_ change: (inout Config) -> Void) {
        Settings.update(change)
        config = Settings.config
    }

    func setEnabled(_ on: Bool) {
        TouchListener.shared.enabled = on
        withAnimation(Theme.spring) { enabled = on }
        NSApp.delegate.flatMap { $0 as? AppDelegate }?.status.button?.appearsDisabled = !on
    }

    func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            HUD.shared.show(symbol: "exclamationmark.triangle", text: "Login item: \(error.localizedDescription)")
        }
        withAnimation(Theme.snappy) { login = SMAppService.mainApp.status == .enabled }
        let on = login
        Settings.update { $0.openAtLogin = on }
    }

    static let settingsApp = "com.apple.systempreferences"
    static var settingsInFront: Bool { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == settingsApp }

    /// Opens System Settings on the Accessibility list and brings it forward. On some Macs the first open left
    /// the pane behind (or never showed it), so it is checked a moment later and opened once more another way.
    static func openAccessibilitySettings(retry: Bool = true) {
        let pane = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        NSWorkspace.shared.open(URL(string: pane)!, configuration: cfg) { _, err in
            if let err { Log.write("settings: open failed (\(err.localizedDescription))") }
        }
        guard retry else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            guard !AXIsProcessTrusted(), !settingsInFront else { return }
            Log.write("settings: not in front after opening, trying again")
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = [pane]
            try? p.run()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                NSRunningApplication.runningApplications(withBundleIdentifier: settingsApp).first?.activate()
            }
        }
    }

    /// Ask macOS for Accessibility, then open the right Settings pane.
    /// The ask is what puts Nook in that pane's list, switched off (checked on macOS 26 with a never-trusted copy);
    /// opening the pane closes the system alert, so the user lands on the list with one switch to flip.
    /// `auto`: Nook did this by itself at first launch, nobody pressed ALLOW.
    static func requestAccessibility(auto: Bool = false) {
        if !AXIsProcessTrusted() {
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
        }
        Log.write("\(auto ? "opening settings by itself" : "allow pressed") (accessibility: \(AXIsProcessTrusted()))")
        Analytics.track(auto ? "setup_settings_auto" : "setup_allow_pressed")
        awaitingSwitch = !AXIsProcessTrusted()
        waitTicks = 0
        Model.shared.askedAccess = true
        // The system alert takes the front as it appears (seen on macOS 26: the pane opened behind it), so the
        // pane is opened once the alert is up, and openAccessibilitySettings checks and opens it again if needed.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { openAccessibilitySettings() }
    }

    /// True from pressing ALLOW until macOS reports the grant. A first run showed people stop at the list,
    /// thinking the alert was the permission, so the notch keeps saying what is left (see nudge).
    nonisolated(unsafe) static var awaitingSwitch = false
    nonisolated(unsafe) static var waitTicks = 0   // seconds since ALLOW without the switch being flipped
    nonisolated(unsafe) static var idleTicks = 0   // seconds with the panel closed and ALLOW never pressed
    nonisolated(unsafe) static var nudges = 0

    /// Called every second while Accessibility is still off. Says the one thing left to do, in the notch:
    /// flip the switch (after ALLOW), or come back and press ALLOW (if the panel was closed without it).
    static func nudge() {
        if awaitingSwitch {
            waitTicks += 1
            if settingsInFront {
                HUD.shared.show(symbol: "switch.2", text: "Switch Nook on", hold: 2.5, quiet: true)
            } else if waitTicks % 15 == 0 {
                HUD.shared.show(symbol: "switch.2", text: "Switch Nook on in Settings", hold: 3)
            }
            return
        }
        guard (NSApp.delegate as? AppDelegate)?.panel?.isOpen != true else { idleTicks = 0; return }
        idleTicks += 1
        // Three times at most per launch: a reminder, not a nag.
        if nudges < 3, idleTicks % 30 == 5 {
            nudges += 1
            HUD.shared.show(symbol: "hand.tap.fill", text: Model.shared.welcomed ? "Nook needs Accessibility" : "Finish setup in the menu bar", hold: 3.5)
        }
    }
}

// MARK: - Interaction primitives

/// Press = squish, hover = gentle lift. Used by every control.
/// Capsule outline. SwiftUI's Capsule stroke draws stray flat edges on its sides on macOS 26; this one doesn't.
struct Pill: InsettableShape {
    var amount: CGFloat = 0
    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: amount, dy: amount)
        return RoundedRectangle(cornerRadius: min(r.width, r.height) / 2, style: .circular).path(in: r)
    }
    func inset(by a: CGFloat) -> Pill { Pill(amount: amount + a) }
}

struct Squish: ButtonStyle {
    var scale: CGFloat = 0.95
    func makeBody(configuration: Configuration) -> some View { SquishBody(configuration: configuration, scale: scale) }
}

private struct SquishBody: View {
    let configuration: ButtonStyleConfiguration
    let scale: CGFloat
    @State private var hover = false
    var body: some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : (hover ? 1.015 : 1))
            .brightness(hover && !configuration.isPressed ? 0.04 : 0)
            .animation(Theme.snappy, value: configuration.isPressed)
            .animation(.easeOut(duration: 0.18), value: hover)
            .onHover { hover = $0 }
    }
}

/// Rounded card background; "active" inverts toward white.
struct CardBackground: View {
    var radius: CGFloat = 14
    var active = false
    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(active ? Color.white.opacity(0.14) : Theme.card)
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(active ? Color.white.opacity(0.35) : Theme.stroke))
    }
}

extension View {
    /// Staggered entrance: each section rises in slightly after the one above.
    func appear(_ index: Int, _ shown: Bool) -> some View {
        self.opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 6)
            .animation(Theme.spring.delay(shown ? Double(index) * 0.03 : 0), value: shown)
    }
}

// MARK: - Panel (dot-matrix, monochrome, one red accent)

enum N {
    /// A color that follows the panel's appearance (dark, light or system).
    static func dynamic(_ dark: NSColor, _ light: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light })
    }
    static let ink = dynamic(.white, NSColor(white: 0.07, alpha: 1))                 // text, dots, fills
    static let paper = dynamic(NSColor(red: 0.035, green: 0.035, blue: 0.04, alpha: 1),
                               NSColor(red: 0.953, green: 0.949, blue: 0.937, alpha: 1)) // panel background
    static let well = dynamic(.black, NSColor(red: 0.9, green: 0.898, blue: 0.886, alpha: 1)) // dial face
    static let red = Color(red: 0.87, green: 0.11, blue: 0.13)
    static let dim = dynamic(NSColor(white: 1, alpha: 0.42), NSColor(white: 0, alpha: 0.5))
    static let faint = dynamic(NSColor(white: 1, alpha: 0.18), NSColor(white: 0, alpha: 0.26))
    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

struct PanelView: View {
    @EnvironmentObject var m: Model
    var solidBackground = false // for snapshots
    static let width: CGFloat = 340

    enum Issue: Equatable { case unsupported, noTrackpad, noAccess }
    var issue: Issue? {
        if !Health.touch { return .unsupported }
        if m.trackpads == 0 { return .noTrackpad }
        // During first-run setup, Accessibility is step 01 of the welcome, not a red warning.
        return !m.accessibility && m.welcomed ? .noAccess : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header.appear(0, shown)
            if !m.welcomed {
                WelcomeStrip().transition(.opacity.combined(with: .move(edge: .top)))
            }
            if let issue {
                IssueStrip(issue: issue).transition(.opacity.combined(with: .move(edge: .top)))
            }
            VStack(alignment: .leading, spacing: 10) {
                SectionHead(index: "01", title: "LEVELS", note: "DRAG ↕")
                LevelsSection()
            }.appear(1, shown)
            VStack(alignment: .leading, spacing: 10) {
                SectionHead(index: "02", title: "TRACKPAD", note: m.customizeHint ? nil : "CLICK A LABEL")
                if m.customizeHint {
                    // Straight after the walkthrough: say, once, that every corner and edge can be changed here.
                    HStack(spacing: 7) {
                        Circle().fill(N.red).frame(width: 6, height: 6)
                        Typed(text: "MAKE IT YOURS: CLICK ANY CORNER OR EDGE TO CHANGE IT")
                            .font(N.mono(9.5, .medium)).tracking(0.8).lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                TrackpadMap().opacity(m.enabled ? 1 : 0.45)
            }.appear(2, shown)
            VStack(alignment: .leading, spacing: 10) {
                SectionHead(index: "03", title: "SETTINGS", note: nil)
                SettingsSection()
            }.appear(3, shown)
            footer.appear(4, shown)
        }
        .padding(.horizontal, 16)
        .padding(.top, 18)
        .padding(.bottom, 14)
        .frame(width: Self.width)
        .background(background)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(N.ink.opacity(0.12), lineWidth: 1))
        .foregroundStyle(N.ink)
        .focusEffectDisabled() // no keyboard focus rings on the chips
        .animation(Theme.spring, value: issue)
        .animation(Theme.spring, value: m.welcomed)
        .animation(Theme.spring, value: m.enabled)
    }

    var shown: Bool { solidBackground || m.panelShown }

    var background: some View {
        ZStack {
            N.paper
            DotGrid(pitch: 11, radius: 0.7, color: N.ink.opacity(0.07))
        }
    }

    var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Nook").font(.system(size: 24, weight: .regular, design: .serif))
                Text("MORE FROM YOUR TRACKPAD").font(N.mono(9.5)).tracking(1.2).foregroundStyle(N.dim)
            }
            Spacer()
            PowerChip(on: m.enabled) { m.setEnabled(!m.enabled) }
        }
    }

    var footer: some View {
        HStack(spacing: 0) {
            // Edit Config and Quit live in the menu bar icon's right-click menu.
            Spacer()
            if let u = m.update {
                // A newer release takes the credit's spot until installed.
                HStack(spacing: 6) {
                    Circle().fill(N.red).frame(width: 5, height: 5)
                    TextButton("UPDATE \(u.version) ↗") { NSWorkspace.shared.open(u.url) }
                }
                .padding(.trailing, -8)
                .transition(.opacity)
            } else {
                CreditLink()
            }
        }
    }
}

/// Quiet maker's mark in the footer; brightens on hover and opens the GitHub profile.
struct CreditLink: View {
    @State private var hover = false
    var body: some View {
        Button { NSWorkspace.shared.open(URL(string: "https://github.com/jinyang-ai")!) } label: {
            Text("BUILT BY JINYANG-AI")
                .overlay(alignment: .trailing) {
                    // Arrow slides in outside the text, so the text stays flush right.
                    Image(systemName: "arrow.up.right").font(.system(size: 6.5, weight: .bold))
                        .opacity(hover ? 1 : 0)
                        .offset(x: hover ? 10 : 6)
                }
            .font(N.mono(8.5)).tracking(1)
            .foregroundStyle(hover ? N.ink.opacity(0.8) : N.ink.opacity(0.22))
            .animation(.easeOut(duration: 0.15), value: hover)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { hover = $0 }
        .help("github.com/jinyang-ai")
    }
}

// MARK: Decoration

struct DotGrid: View {
    let pitch: CGFloat
    let radius: CGFloat
    let color: Color
    var body: some View {
        Canvas { ctx, size in
            var path = Path()
            var y = pitch / 2
            while y < size.height {
                var x = pitch / 2
                while x < size.width {
                    path.addEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
                    x += pitch
                }
                y += pitch
            }
            ctx.fill(path, with: .color(color))
        }
    }
}

/// "+" registration marks in the panel's corners.
struct Crosshairs: View {
    var body: some View {
        GeometryReader { g in
            let i: CGFloat = 11
            let pts = [CGPoint(x: i, y: i), CGPoint(x: g.size.width - i, y: i),
                       CGPoint(x: i, y: g.size.height - i), CGPoint(x: g.size.width - i, y: g.size.height - i)]
            Path { p in
                for c in pts {
                    p.move(to: CGPoint(x: c.x - 3.5, y: c.y)); p.addLine(to: CGPoint(x: c.x + 3.5, y: c.y))
                    p.move(to: CGPoint(x: c.x, y: c.y - 3.5)); p.addLine(to: CGPoint(x: c.x, y: c.y + 3.5))
                }
            }
            .stroke(N.ink.opacity(0.28), lineWidth: 0.8)
        }
    }
}

struct SectionHead: View {
    let index: String
    let title: String
    let note: String?
    var body: some View {
        HStack(spacing: 8) {
            Text(index).foregroundStyle(N.faint)
            Text(title).foregroundStyle(N.dim)
            Rectangle().fill(N.ink.opacity(0.1)).frame(height: 1)
            if let note { Text(note).foregroundStyle(N.faint) }
        }
        .font(N.mono(9.5, .medium))
        .tracking(1.3)
    }
}

// MARK: Header controls

/// "● ON" / "○ OFF" chip. The red dot breathes while gestures are live.
struct PowerChip: View {
    let on: Bool
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Circle()
                    .fill(on ? N.red : Color.clear)
                    .overlay(Circle().strokeBorder(on ? Color.clear : N.dim, lineWidth: 1))
                    .frame(width: 7, height: 7)
                    .phaseAnimator(on ? [1.0, 0.45] : [1.0]) { v, p in v.opacity(p) } animation: { _ in .easeInOut(duration: 1.1) }
                Text(on ? "ON" : "OFF").font(N.mono(11, .semibold)).tracking(1.5)
                    .contentTransition(.numericText())
            }
            .foregroundStyle(hover ? N.paper : N.ink)
            .padding(.horizontal, 12).frame(height: 28)
            .background(Capsule().fill(hover ? N.ink : N.ink.opacity(0.08)))
            .overlay(Pill().inset(by: 0.5).stroke(N.ink.opacity(0.18), lineWidth: 1))
            .animation(Theme.snappy, value: on)
            .animation(.easeOut(duration: 0.12), value: hover)
            .contentShape(Capsule())
        }
        .buttonStyle(Squish(scale: 0.92))
        .focusable(false)
        .onHover { hover = $0 }
        .help(on ? "Gestures are on. Click to pause." : "Gestures are paused. Click to turn on.")
    }
}

/// First run: three steps in the order they have to happen, each ticking itself off live.
/// Accessibility comes first, because most corner actions do nothing without it.
struct WelcomeStrip: View {
    @EnvironmentObject var m: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("SET UP · 2 STEPS").font(N.mono(10.5, .semibold)).tracking(1)
                Spacer()
                TextButton("SKIP") { Tutorial.shared.finish(skipped: true); Model.shared.finishWelcome() }
                    .padding(.trailing, -8)
            }
            HStack(spacing: 8) {
                step("01", "ALLOW ACCESSIBILITY", done: m.accessibility, dot: m.accessibility)
                if !m.accessibility {
                    InvertButton(m.askedAccess ? "SETTINGS →" : "ALLOW →") { Model.requestAccessibility() }
                        .modifier(Beckon(on: !m.askedAccess))
                }
            }
            .frame(height: 24)
            HStack(spacing: 8) {
                step("02", "TAKE THE WALKTHROUGH", done: false, dot: !m.accessibility)
                if m.accessibility {
                    InvertButton("START →") { Tutorial.shared.start() }
                }
            }
            .frame(height: 24)
            Text(hint)
                .font(N.mono(8.5)).tracking(1).foregroundStyle(N.dim)
                .contentTransition(.opacity)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(N.ink.opacity(0.35), style: StrokeStyle(lineWidth: 1.2, lineCap: .round, dash: [0.01, 4])))
        .animation(Theme.spring, value: m.accessibility)
    }

    /// One line under the steps: always says what to do next.
    var hint: String {
        if !m.accessibility {
            return m.askedAccess ? "SYSTEM SETTINGS OPENED ON A LIST. FLIP THE SWITCH NEXT TO NOOK. NOTHING OPENED? PRESS SETTINGS AGAIN."
                                 : "PRESS ALLOW. A LIST OPENS: FLIP THE SWITCH NEXT TO NOOK. THAT SWITCH IS THE PERMISSION."
        }
        return "A SMALL TRACKPAD APPEARS ON SCREEN. TRY EACH GESTURE FOR REAL. UNDER A MINUTE."
    }

    func step(_ n: String, _ text: String, done: Bool, dot: Bool) -> some View {
        HStack(spacing: 8) {
            Text(n).font(N.mono(9.5)).foregroundStyle(N.faint)
            Text(text).font(N.mono(9.5, .medium)).tracking(1).foregroundStyle(done ? N.dim : N.ink)
                .strikethrough(done, color: N.dim)
            Spacer()
            if dot {
                ZStack {
                    Circle().strokeBorder(N.ink.opacity(done ? 0 : 0.3), lineWidth: 1)
                    Circle().fill(done ? N.red : Color.clear).scaleEffect(done ? 1 : 0.2)
                }
                .frame(width: 9, height: 9)
                .animation(.spring(response: 0.35, dampingFraction: 0.55), value: done)
            }
        }
    }
}

struct IssueStrip: View {
    @EnvironmentObject var m: Model
    let issue: PanelView.Issue
    var title: String {
        switch issue {
        case .noAccess: "ACCESSIBILITY IS OFF"
        case .noTrackpad: "NO TRACKPAD FOUND"
        case .unsupported: "TRACKPAD ACCESS CHANGED"
        }
    }
    var detail: String {
        switch issue {
        case .noAccess: "NEEDED FOR KEYS & LOCK"
        case .noTrackpad: "GESTURES START ON THEIR OWN"
        case .unsupported: "THIS MACOS NEEDS A NEWER NOOK"
        }
    }
    var button: String {
        switch issue {
        case .noAccess: m.askedAccess ? "SETTINGS →" : "ALLOW →"
        case .noTrackpad: "RETRY"
        case .unsupported: "UPDATES ↗"
        }
    }
    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    Circle().fill(N.red).frame(width: 6, height: 6)
                        .phaseAnimator([1.0, 0.3]) { v, p in v.opacity(p) } animation: { _ in .easeInOut(duration: 0.7) }
                    Text(title).font(N.mono(10.5, .semibold)).tracking(1)
                }
                Text(detail)
                    .font(N.mono(8.5)).tracking(1).foregroundStyle(N.dim)
                    .padding(.leading, 13)
            }
            Spacer(minLength: 0)
            InvertButton(button) {
                switch issue {
                case .noAccess: Model.requestAccessibility()
                case .noTrackpad: AppDelegate.restartTouches()
                case .unsupported: NSWorkspace.shared.open(URL(string: "https://github.com/jinyang-ai/nook/releases")!)
                }
            }
            .modifier(Beckon(on: issue == .noAccess && !m.askedAccess))
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(N.red.opacity(0.7), lineWidth: 1))
    }
}

/// Solid white capsule with black mono text. The one "do this" button style.
/// A red ring that pulses just outside a button: "this is the one to press".
/// It only fades, never moves or scales, so it always sits exactly on its button.
struct Beckon: ViewModifier {
    let on: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    func body(content: Content) -> some View {
        content.overlay {
            if on {
                Pill().inset(by: -3.5).stroke(N.red, lineWidth: 1.4)
                    .phaseAnimator([0.95, 0.15]) { v, p in v.opacity(still ? 0.95 : p) } animation: { _ in .easeInOut(duration: 0.75) }
                    .allowsHitTesting(false)
            }
        }
    }
}

struct InvertButton: View {
    let title: String
    let action: () -> Void
    init(_ title: String, action: @escaping () -> Void) { self.title = title; self.action = action }
    var body: some View {
        Button(action: action) {
            Text(title).font(N.mono(10, .semibold)).tracking(1)
                .foregroundStyle(N.paper)
                .padding(.horizontal, 11).frame(height: 24)
                .background(Capsule().fill(N.ink))
                .contentShape(Capsule())
        }
        .buttonStyle(Squish(scale: 0.9))
        .focusable(false)
    }
}

struct TextButton: View {
    let title: String
    let action: () -> Void
    @State private var hover = false
    init(_ title: String, action: @escaping () -> Void) { self.title = title; self.action = action }
    var body: some View {
        Button(action: action) {
            Text(title).font(N.mono(9.5, .medium)).tracking(1.2)
                .foregroundStyle(hover ? N.paper : N.dim)
                .padding(.horizontal, 8).frame(height: 22)
                .background(Capsule().fill(hover ? N.ink : Color.clear))
                .contentShape(Capsule())
        }
        .buttonStyle(Squish(scale: 0.92))
        .focusable(false)
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover = h } }
    }
}

// MARK: 01 Levels — dot-matrix dials

struct LevelsSection: View {
    @EnvironmentObject var m: Model
    var body: some View {
        HStack(spacing: 14) {
            Dial(title: "BRIGHTNESS", level: m.brightness, available: m.hasBrightness, shown: m.panelShown, radial: true) { v, editing in
                if let v { Brightness.set(Float(v), hud: false) }
                if !editing { Brightness.slideLevel = nil }
            }
            Dial(title: m.muted ? "MUTED" : "VOLUME", level: m.muted ? 0 : m.volume, available: m.hasVolume, shown: m.panelShown) { v, editing in
                if let v { Audio.apply(Float32(v), hud: false) }
                if !editing { Audio.end() }
            }
        }
    }
}

/// Round glyph matrix: the dim fill rises with the level, the number is lit on top.
/// Drag up or down anywhere on it to change the level.
struct Dial: View {
    let title: String
    let level: Double
    let available: Bool
    var shown = true
    var radial = false
    let onChange: (Double?, Bool) -> Void
    @State private var bootStart: Date? // set each time the panel opens: dots sweep in, number counts up
    @State private var start: Double?
    @State private var last = 0.0
    @State private var hover = false

    var body: some View {
        let active = start != nil
        VStack(spacing: 9) {
            ZStack {
                Circle().fill(N.well)
                Circle().strokeBorder(N.ink.opacity(active ? 0.5 : (hover ? 0.28 : 0.12)), lineWidth: 1)
                TimelineView(.animation(paused: bootStart == nil)) { ctx in
                    let p = bootProgress(ctx.date)
                    let shownLevel = available ? level * p : 0
                    DotMatrix(level: shownLevel, text: available ? "\(Int((shownLevel * 100).rounded()))" : "--",
                              glow: active, reveal: p, radial: radial && available)
                }
                .padding(9)
            }
            .frame(width: 147, height: 147)
            .scaleEffect(active ? 1.025 : 1)
            .animation(Theme.snappy, value: active)
            .animation(.easeOut(duration: 0.15), value: hover)
            .contentShape(Circle())
            .onHover { h in
                hover = h
                if h { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
            }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    guard available else { return }
                    if start == nil { start = level; last = level }
                    let new = min(1, max(0, start! - Double(v.translation.height) / 150))
                    Haptic.detents(from: last, to: new)
                    last = new
                    onChange(new, true)
                }
                .onEnded { _ in
                    guard available else { return }
                    start = nil
                    onChange(nil, false)
                })
            HStack {
                Text(title).foregroundStyle(N.dim).contentTransition(.opacity)
                Spacer()
                Text(hover || active ? "↕" : "[\(Int((level * 100).rounded()))]").foregroundStyle(N.faint)
                    .contentTransition(.numericText(value: level))
            }
            .font(N.mono(9.5, .medium)).tracking(1.1)
            .padding(.horizontal, 4)
            .animation(Theme.snappy, value: title)
        }
        .help(available ? "Drag up or down to change \(title.lowercased())" : "Not available on this Mac")
        .onChange(of: shown) { _, open in
            guard open else { return }
            bootStart = Date()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { bootStart = nil }
        }
    }

    /// 0→1 over 0.55s with an ease-out; 1 when not booting.
    func bootProgress(_ date: Date) -> Double {
        guard let b = bootStart else { return 1 }
        let t = min(1, max(0, date.timeIntervalSince(b) / 0.55))
        return 1 - pow(1 - t, 3)
    }
}

/// 4×7 dot font for digits.
enum DotFont {
    static let glyphs: [Character: [String]] = [
        "0": [".##.", "#..#", "#..#", "#..#", "#..#", "#..#", ".##."],
        "1": ["..#.", ".##.", "..#.", "..#.", "..#.", "..#.", ".###"],
        "2": [".##.", "#..#", "...#", "..#.", ".#..", "#...", "####"],
        "3": ["###.", "...#", "...#", ".##.", "...#", "...#", "###."],
        "4": ["#..#", "#..#", "#..#", "####", "...#", "...#", "...#"],
        "5": ["####", "#...", "###.", "...#", "...#", "#..#", ".##."],
        "6": [".##.", "#...", "#...", "###.", "#..#", "#..#", ".##."],
        "7": ["####", "...#", "..#.", "..#.", ".#..", ".#..", ".#.."],
        "8": [".##.", "#..#", "#..#", ".##.", "#..#", "#..#", ".##."],
        "9": [".##.", "#..#", "#..#", ".###", "...#", "...#", ".##."],
        "-": ["....", "....", "....", "####", "....", "....", "...."],
    ]
    /// Lit cells (col, row) and the text's width in cells.
    static func cells(_ s: String) -> (Set<Int>, Int) {
        var lit = Set<Int>()
        var x = 0
        let gap = s.count <= 2 ? 2 : 1 // roomier spacing when it fits
        for ch in s {
            guard let g = glyphs[ch] else { continue }
            for (r, row) in g.enumerated() {
                for (c, ch) in row.enumerated() where ch == "#" { lit.insert((x + c) * 100 + r) }
            }
            x += 4 + gap
        }
        return (lit, max(0, x - gap))
    }
}

struct DotMatrix: View {
    @Environment(\.colorScheme) private var scheme
    let level: Double
    let text: String
    var glow = false
    var reveal = 1.0 // 0…1: dots switch on in a rising sweep
    var radial = false // brightness: light spreads from the centre instead of a number
    static let n = 17

    var body: some View {
        let ink = scheme == .dark ? N.ink : Color(white: 0.07)
        return Canvas { ctx, size in
            if radial { drawRadial(&ctx, size, ink); return }
            let n = Self.n
            let p = size.width / CGFloat(n)
            let r = p * 0.34
            let (lit, w) = DotFont.cells(text)
            let ox = (n - w) / 2, oy = (n - 7) / 2
            let filled = Int((level * Double(n)).rounded())
            let c = CGFloat(n - 1) / 2, rmax = CGFloat(n) / 2 - 0.35
            var base = Path(), fill = Path(), digits = Path()
            for row in 0..<n {
                for col in 0..<n {
                    let dx = CGFloat(col) - c, dy = CGFloat(row) - c
                    if dx * dx + dy * dy > rmax * rmax { continue }
                    if reveal < 1 {
                        let order = (Double(n - 1 - row) + Double((col * 7 + row * 3) % 5) * 0.4) / Double(n + 2)
                        if order > reveal { continue }
                    }
                    let rect = CGRect(x: (CGFloat(col) + 0.5) * p - r, y: (CGFloat(row) + 0.5) * p - r, width: r * 2, height: r * 2)
                    let inBox = col >= ox - 1 && col <= ox + w && row >= oy - 1 && row <= oy + 7
                    if lit.contains((col - ox) * 100 + (row - oy)), col >= ox, row >= oy {
                        digits.addEllipse(in: rect.insetBy(dx: -0.5, dy: -0.5))
                    } else if inBox {
                        base.addEllipse(in: rect) // keep a dark window behind the number so it always reads
                    } else if n - 1 - row < filled {
                        fill.addEllipse(in: rect)
                    } else {
                        base.addEllipse(in: rect)
                    }
                }
            }
            ctx.fill(base, with: .color(ink.opacity(scheme == .dark ? 0.09 : 0.1)))
            ctx.fill(fill, with: .color(ink.opacity(0.34)))
            if glow {
                var g = ctx
                g.addFilter(.shadow(color: ink.opacity(scheme == .dark ? 0.8 : 0.3), radius: 4))
                g.fill(digits, with: .color(ink))
            } else {
                ctx.fill(digits, with: .color(ink))
            }
        }
        .aspectRatio(1, contentMode: .fit)
    }

    /// A pool of light: dots within radius `level` are lit, brightest at the core and with a crisp rim,
    /// so the lit area tracks the screen's actual brightness.
    func drawRadial(_ ctx: inout GraphicsContext, _ size: CGSize, _ ink: Color) {
        let n = Self.n
        let p = size.width / CGFloat(n)
        let r = p * 0.34
        let c = CGFloat(n - 1) / 2, rmax = CGFloat(n) / 2 - 0.35
        let lit = CGFloat(level).squareRoot() // lit *area* tracks brightness, so 25% looks like a quarter
        let dark = scheme == .dark
        var rim = Path()
        for row in 0..<n {
            for col in 0..<n {
                let dx = CGFloat(col) - c, dy = CGFloat(row) - c
                let dist = (dx * dx + dy * dy).squareRoot()
                if dist > rmax { continue }
                let d = dist / rmax // 0 at the core, 1 at the edge
                if reveal < 1, Double(d) > reveal * 1.15 { continue } // boot: light blooms outward
                let rect = CGRect(x: (CGFloat(col) + 0.5) * p - r, y: (CGFloat(row) + 0.5) * p - r, width: r * 2, height: r * 2)
                let dot = Path(ellipseIn: rect)
                let opacity: Double
                if level <= 0.001 {
                    opacity = d < 0.01 ? 0.35 : (dark ? 0.09 : 0.1) // off: just an ember at the core
                } else if d <= lit {
                    if lit - d < 1.1 / rmax { rim.addPath(Path(ellipseIn: rect.insetBy(dx: -0.4, dy: -0.4))); continue }
                    let t = Double(d / max(lit, 0.001)) // 0 core … 1 rim
                    opacity = 0.95 - 0.6 * pow(t, 0.7)  // bright core, softer toward the rim
                } else {
                    opacity = dark ? 0.09 : 0.1
                }
                ctx.fill(dot, with: .color(ink.opacity(opacity)))
            }
        }
        if glow {
            var g = ctx
            g.addFilter(.shadow(color: ink.opacity(dark ? 0.8 : 0.3), radius: 4))
            g.fill(rim, with: .color(ink))
        } else {
            ctx.fill(rim, with: .color(ink))
        }
    }
}

// MARK: 02 Trackpad map

extension Corner {
    var title: String {
        switch self {
        case .topLeft: "Top left"
        case .topRight: "Top right"
        case .bottomLeft: "Bottom left"
        case .bottomRight: "Bottom right"
        case .midLeft: "Middle left"
        case .midRight: "Middle right"
        }
    }
    var alignment: Alignment {
        switch self {
        case .topLeft: .topLeading
        case .topRight: .topTrailing
        case .bottomLeft: .bottomLeading
        case .bottomRight: .bottomTrailing
        case .midLeft: .leading
        case .midRight: .trailing
        }
    }
    var arrow: String {
        switch self {
        case .topLeft: "arrow.up.left"
        case .topRight: "arrow.up.right"
        case .bottomLeft: "arrow.down.left"
        case .bottomRight: "arrow.down.right"
        case .midLeft: "arrow.left"
        case .midRight: "arrow.right"
        }
    }
    var trailing: Bool { self == .topRight || self == .bottomRight || self == .midRight }
    /// "Top left corner", "Middle left edge".
    var place: String { title + (isMid ? " edge" : " corner") }
}

/// The trackpad, drawn in dots. Each label is a button: corners open the double-tap action list,
/// edges open the slide action list. The edge strips are drawn at the real edge width.
struct TrackpadMap: View {
    @EnvironmentObject var m: Model
    static let height: CGFloat = 150

    var body: some View {
        GeometryReader { g in
            let ew = max(18, g.size.width * m.config.edgeWidth)
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous).fill(N.ink.opacity(0.025))
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(N.ink.opacity(0.45), style: StrokeStyle(lineWidth: 1.8, lineCap: .round, dash: [0.01, 5.5]))
                HStack(spacing: 0) {
                    EdgeTag(edge: .left).frame(width: ew)
                    Spacer(minLength: 0)
                    EdgeTag(edge: .right).frame(width: ew)
                }
                .padding(6)
                // A middle spot that is set needs the row the hint sits in.
                let midSet = Corner.allCases.contains { $0.isMid && (m.config.corners[$0.rawValue] ?? "none") != "none" }
                VStack(spacing: 4) {
                    Text("DOUBLE-TAP A CORNER")
                    Text("SLIDE ALONG AN EDGE")
                }
                .font(N.mono(8.5)).tracking(1.1).foregroundStyle(N.faint)
                .opacity(midSet ? 0 : 1)
                .allowsHitTesting(false)
                // Two labels share a row: cap each at half of it so long names shrink instead of overlapping.
                let tagMax = max(60, (g.size.width - 2 * (ew + 6) - 6) / 2)
                ForEach(Corner.allCases, id: \.self) { c in
                    CornerTag(corner: c)
                        .frame(maxWidth: tagMax, alignment: c.trailing ? .trailing : .leading)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: c.alignment)
                        .padding(.horizontal, ew + 6)
                        .padding(.vertical, 11)
                }
            }
            .animation(Theme.snappy, value: m.config.edgeWidth)
        }
        .frame(height: Self.height)
    }
}

struct CornerTag: View {
    @EnvironmentObject var m: Model
    let corner: Corner
    @State private var hover = false
    @State private var taps = 0

    var body: some View {
        let current = m.config.corners[corner.rawValue] ?? "none"
        let info = Catalog.info(current, in: Catalog.corner)
        let flashing = m.flash == corner
        let off = current == "none"
        let bare = off && corner.isMid // a middle spot nobody has set: just a quiet plus
        Button { taps += 1; menu(current, info) } label: {
            HStack(spacing: 5) {
                if bare {
                    Image(systemName: "plus").font(.system(size: 8, weight: .bold)).opacity(0.75)
                } else {
                    if corner.trailing { label(info, off) }
                    Image(systemName: corner.arrow).font(.system(size: 7.5, weight: .bold)).opacity(0.6)
                    if !corner.trailing { label(info, off) }
                }
            }
            .foregroundStyle(hover || flashing ? N.paper : (off ? N.dim : N.ink))
            .padding(.horizontal, bare ? 0 : 9).frame(width: bare ? 24 : nil, height: 24)
            .background(Capsule().fill(flashing ? N.red : (hover ? N.ink : N.ink.opacity(0.07))))
            .overlay(Pill().inset(by: 0.5).stroke(N.ink.opacity(hover || flashing ? 0 : 0.14), lineWidth: 1))
            .scaleEffect(flashing ? 1.1 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.5), value: flashing)
            .animation(.easeOut(duration: 0.12), value: hover)
            .contentShape(Capsule())
        }
        .buttonStyle(Squish(scale: 0.9))
        .modifier(Beckon(on: m.customizeHint))
        .focusable(false)
        .onHover { hover = $0 }
        .help(bare ? "\(corner.place) · click to add a double-tap here."
                   : "\(corner.place) · double-tap runs “\(info.name)”. Click to change.")
    }

    func label(_ info: ActionInfo, _ off: Bool) -> some View {
        HStack(spacing: 4) {
            Text(off ? "NONE" : info.name.uppercased())
                .font(N.mono(9.5, .medium)).tracking(0.6).lineLimit(1).minimumScaleFactor(0.7)
                .contentTransition(.opacity)
            Image(systemName: "chevron.down").font(.system(size: 6.5, weight: .heavy)).opacity(0.55)
        }
    }

    func menu(_ current: String, _ info: ActionInfo) {
        var choices = Catalog.corner
        if !choices.contains(where: { $0.id == current }) { choices.insert(info, at: 0) }
        PopupMenu.show([PopItem(title: "\(corner.place) · double-tap")] + [.separator] + choices.map { a in
            PopItem(title: a.name, symbol: a.symbol, checked: a.id == current) {
                withAnimation(Theme.snappy) { m.update { $0.corners[corner.rawValue] = a.id }; m.customizeHint = false }
            }
        })
    }
}

struct EdgeTag: View {
    @EnvironmentObject var m: Model
    let edge: Edge
    @State private var hover = false

    var body: some View {
        let id = edge == .left ? m.config.leftEdge : m.config.rightEdge
        let info = Catalog.info(id, in: Catalog.edge)
        let off = id == "none"
        Button(action: { menu(id) }) {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(N.ink.opacity(hover ? 0.12 : (off ? 0 : 0.05)))
                .overlay {
                HStack(spacing: 5) {
                    Image(systemName: info.symbol).font(.system(size: 8, weight: .bold)).rotationEffect(.degrees(edge == .left ? 90 : -90))
                    Text(off ? "OFF" : info.name.uppercased()).font(N.mono(9, .medium)).tracking(1.2)
                }
                .foregroundStyle(hover ? N.ink : (off ? N.faint : N.dim))
                .fixedSize()
                .rotationEffect(.degrees(edge == .left ? -90 : 90))
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(Squish(scale: 0.97))
        .focusable(false)
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover = h } }
        .help("\(edge == .left ? "Left" : "Right") edge · slide one finger for \(info.name.lowercased()). Click to change.")
    }

    func menu(_ current: String) {
        PopupMenu.show([PopItem(title: "\(edge == .left ? "Left" : "Right") edge · slide")] + [.separator] + Catalog.edge.map { a in
            PopItem(title: a.name, symbol: a.symbol, checked: a.id == current) {
                withAnimation(Theme.snappy) {
                    m.update { if edge == .left { $0.leftEdge = a.id } else { $0.rightEdge = a.id } }
                }
            }
        })
    }
}

// MARK: 03 Settings

struct SettingsSection: View {
    @EnvironmentObject var m: Model
    var body: some View {
        VStack(spacing: 0) {
            row("APPEARANCE") {
                Segmented(options: [("system", "AUTO"), ("light", "LIGHT"), ("dark", "DARK")], selected: m.config.appearance) { v in
                    m.update { $0.appearance = v }
                    (NSApp.delegate as? AppDelegate)?.panel?.applyAppearance(animated: true)
                }
            }
            row("SLIDE SPEED") {
                DotSlider(value: m.config.sensitivity, range: 0.5...3, step: 0.25) { v in m.update { $0.sensitivity = v } }
                value(String(format: "%.2g×", m.config.sensitivity))
            }
            row("EDGE WIDTH") {
                DotSlider(value: m.config.edgeWidth, range: 0.06...0.22, step: 0.02) { v in m.update { $0.edgeWidth = v } }
                value("\(Int((m.config.edgeWidth * 100).rounded()))%")
            }
            row("HAPTICS") { DotSwitch(on: m.config.haptics) { m.update { $0.haptics.toggle() } } }
            row("OPEN AT LOGIN") { DotSwitch(on: m.login) { m.toggleLogin() } }
            row("WALKTHROUGH", last: true) { TextButton("REPLAY →") { Tutorial.shared.start() }.padding(.trailing, -8) }
        }
    }

    func row<C: View>(_ title: String, last: Bool = false, @ViewBuilder _ content: () -> C) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(title).font(N.mono(10.5, .medium)).tracking(1)
                Spacer()
                content()
            }
            .frame(height: 36)
            if !last { DottedRule() }
        }
    }

    func value(_ s: String) -> some View {
        Text(s).font(N.mono(10.5, .medium)).foregroundStyle(N.dim).frame(width: 36, alignment: .trailing)
            .contentTransition(.numericText())
    }
}

struct DottedRule: View {
    var body: some View {
        Line().stroke(N.ink.opacity(0.16), style: StrokeStyle(lineWidth: 1.2, lineCap: .round, dash: [0.01, 4]))
            .frame(height: 1)
    }
    struct Line: Shape {
        func path(in r: CGRect) -> Path { Path { $0.move(to: CGPoint(x: 1, y: r.midY)); $0.addLine(to: CGPoint(x: r.maxX - 1, y: r.midY)) } }
    }
}

/// A row of dots, one per step. Click or drag across it; each step clicks the trackpad.
struct DotSlider: View {
    let value: Double
    let range: ClosedRange<Double>
    let step: Double
    let onChange: (Double) -> Void
    @State private var hover = false
    @State private var dragging = false

    var count: Int { Int(((range.upperBound - range.lowerBound) / step).rounded()) + 1 }
    var index: Int { Int(((value - range.lowerBound) / step).rounded()) }

    var body: some View {
        let n = count, idx = index
        GeometryReader { g in
            let pitch = g.size.width / CGFloat(n)
            HStack(spacing: 0) {
                ForEach(0..<n, id: \.self) { i in
                    let on = i <= idx
                    let head = i == idx
                    Circle()
                        .fill(on ? N.ink : N.ink.opacity(0.18))
                        .frame(width: head ? (dragging ? 9 : 7) : (hover ? 5 : 4.5), height: head ? (dragging ? 9 : 7) : (hover ? 5 : 4.5))
                        .shadow(color: N.ink.opacity(head && dragging ? 0.7 : 0), radius: 4)
                        .frame(width: pitch, height: g.size.height)
                }
            }
            .animation(Theme.snappy, value: idx)
            .animation(Theme.snappy, value: dragging)
            .animation(.easeOut(duration: 0.12), value: hover)
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    dragging = true
                    let i = min(n - 1, max(0, Int(v.location.x / pitch)))
                    if i != idx {
                        Haptic.tick()
                        onChange(((range.lowerBound + Double(i) * step) * 1000).rounded() / 1000)
                    }
                }
                .onEnded { _ in dragging = false })
        }
        .frame(width: 140, height: 24)
    }
}

/// Pill switch: hollow when off, solid white with a black dot when on.
struct DotSwitch: View {
    let on: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) { EmptyView() }.buttonStyle(DotSwitchStyle(on: on))
    }
}

private struct DotSwitchStyle: ButtonStyle {
    let on: Bool
    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        HStack(spacing: 6) {
            Text(on ? "ON" : "OFF").font(N.mono(9.5, .semibold)).tracking(1).foregroundStyle(on ? N.ink : N.dim)
                .frame(width: 26, alignment: .trailing)
            ZStack(alignment: on ? .trailing : .leading) {
                Capsule().fill(on ? N.ink : Color.clear)
                Pill().inset(by: 0.5).stroke(N.ink.opacity(on ? 0 : 0.35), lineWidth: 1)
                Capsule().fill(on ? N.paper : N.ink.opacity(0.6))
                    .frame(width: pressed ? 15 : 10, height: 10)
                    .padding(4)
            }
            .frame(width: 38, height: 18)
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.65), value: on)
        .animation(Theme.snappy, value: pressed)
        .contentShape(Rectangle())
    }
}

/// Mono segmented control; the selected pill slides between options.
struct Segmented: View {
    let options: [(String, String)]
    let selected: String
    let onSelect: (String) -> Void
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.0) { id, label in
                let on = id == selected
                Button { if !on { Haptic.tick(); onSelect(id) } } label: {
                    Text(label).font(N.mono(9, .semibold)).tracking(1)
                        .foregroundStyle(on ? N.paper : N.dim)
                        .padding(.horizontal, 9).frame(height: 22)
                        .background {
                            if on { Capsule().fill(N.ink).matchedGeometryEffect(id: "pill", in: ns) }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(Squish(scale: 0.92))
        .focusable(false)
            }
        }
        .padding(2)
        .overlay(Pill().inset(by: 0.5).stroke(N.ink.opacity(0.18), lineWidth: 1))
        .animation(.spring(response: 0.3, dampingFraction: 0.75), value: selected)
    }
}

struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .popover
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

// MARK: - Mode change (a plain crossfade from the old look to the new)

/// Sits over the panel showing its old look while it fades out. Clicks pass through.
final class FadeVeil: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

enum ModeFade {
    private static var veil: FadeVeil?

    static func snapshot(_ view: NSView) -> NSImage? {
        guard view.bounds.width > 0, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        let img = NSImage(size: view.bounds.size)
        img.addRepresentation(rep)
        return img
    }

    static func run(over view: NSView, old: NSImage) {
        veil?.removeFromSuperview()
        let v = FadeVeil(frame: view.bounds)
        v.image = old
        v.imageScaling = .scaleAxesIndependently
        v.wantsLayer = true
        view.addSubview(v)
        veil = v
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.32
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            v.animator().alphaValue = 0
        }, completionHandler: {
            v.removeFromSuperview()
            if veil === v { veil = nil }
        })
    }
}

// MARK: - Panel window

final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

final class PanelController {
    let panel: KeyPanel
    let host: NSHostingView<AnyView>
    var monitors: [Any] = []
    var timer: Timer?
    private var closing: DispatchWorkItem?

    init() {
        panel = KeyPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true // native shadow, traced from the panel's rounded shape
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        host = NSHostingView(rootView: AnyView(PanelView().environmentObject(Model.shared)))
        panel.contentView = host
    }

    var isOpen: Bool { panel.isVisible && panel.alphaValue > 0.5 }

    /// Dark, light, or follow the system (default). Animated, the old look fades into the new.
    func applyAppearance(animated: Bool = false) {
        let a: NSAppearance? = switch Settings.config.appearance {
        case "dark": NSAppearance(named: .darkAqua)
        case "light": NSAppearance(named: .aqua)
        default: nil
        }
        let look = { self.panel.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) }
        let before = look()
        let old = animated && isOpen && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? ModeFade.snapshot(host) : nil
        panel.appearance = a
        panel.invalidateShadow()
        if let old, look() != before {
            ModeFade.run(over: host, old: old)
        }
    }

    func toggle(from button: NSStatusBarButton) { isOpen ? close() : open(from: button) }

    func open(from button: NSStatusBarButton) {
        closing?.cancel()
        Model.shared.refresh()
        applyAppearance()
        let size = host.fittingSize
        guard let bw = button.window else { return }
        let b = bw.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = bw.screen?.visibleFrame ?? NSScreen.main!.visibleFrame
        let x = (min(max(b.midX - size.width / 2, screen.minX + 8), screen.maxX - size.width - 8)).rounded()
        let frame = NSRect(x: x, y: (b.minY - size.height - 6).rounded(), width: size.width, height: size.height)
        panel.setFrame(frame.offsetBy(dx: 0, dy: 6), display: true)
        panel.alphaValue = 0
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.invalidateShadow()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
            panel.animator().alphaValue = 1
            panel.animator().setFrame(frame, display: true) // settles down 6pt as it fades in
        }
        DispatchQueue.main.async { withAnimation(Theme.spring) { Model.shared.panelShown = true } }

        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in self?.close() } as Any,
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                if e.keyCode == 53 { self?.close(); return nil }
                return e
            } as Any,
        ]
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in Model.shared.refresh() }
    }

    func close() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        timer?.invalidate(); timer = nil
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }
        let work = DispatchWorkItem { [weak self] in
            self?.panel.orderOut(nil)
            Model.shared.panelShown = false // resets the entrance animations for next time
            Model.shared.customizeHint = false
        }
        closing = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: work)
    }
}

// MARK: - HUD (a black tab that hangs from the notch)

final class HUDState: ObservableObject {
    @Published var symbol = "speaker.wave.2.fill"
    @Published var level: Double?
    @Published var text = ""
    @Published var visible = false
    @Published var bump = 0            // bumps when a level hits 0% or 100%
    @Published var stretch: CGFloat = 0 // 0…1 while a slide pushes past an end
    @Published var shows = 0           // replays the glyph animation for each message
    @Published var width: CGFloat = 240
    @Published var topInset: CGFloat = 32 // notch / menu bar height: the black area the tab grows out of
}

/// Flat top with small outward "ears" (like the notch), rounded bottom.
struct NotchShape: Shape {
    var ear: CGFloat = 8
    var radius: CGFloat = 16
    func path(in r: CGRect) -> Path {
        var p = Path()
        let w = r.width, h = r.height, e = ear, rad = min(radius, (h - e) / 2)
        p.move(to: CGPoint(x: 0, y: 0))
        p.addQuadCurve(to: CGPoint(x: e, y: e), control: CGPoint(x: e, y: 0))
        p.addLine(to: CGPoint(x: e, y: h - rad))
        p.addQuadCurve(to: CGPoint(x: e + rad, y: h), control: CGPoint(x: e, y: h))
        p.addLine(to: CGPoint(x: w - e - rad, y: h))
        p.addQuadCurve(to: CGPoint(x: w - e, y: h - rad), control: CGPoint(x: w - e, y: h))
        p.addLine(to: CGPoint(x: w - e, y: e))
        p.addQuadCurve(to: CGPoint(x: w, y: 0), control: CGPoint(x: w - e, y: 0))
        p.closeSubpath()
        return p
    }
}

struct HUDView: View {
    @ObservedObject var s: HUDState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    static let contentHeight: CGFloat = 30

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: s.topInset)
            HStack(spacing: 10) {
                if s.level == nil, let rows = DotGlyph.rows(for: s.symbol) {
                    DotGlyphView(rows: rows).id(s.shows)
                } else {
                    Image(systemName: s.symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                        .contentTransition(.symbolEffect(.replace))
                        .symbolEffect(.bounce, value: s.bump)
                        .frame(width: 16)
                }
                if let level = s.level {
                    // Dot row: one dot per 1/16th, lit up to the level.
                    HStack(spacing: 0) {
                        ForEach(0..<16, id: \.self) { i in
                            let on = (Double(i) + 0.5) / 16 <= level
                            Circle().fill(on ? Color.white : Color.white.opacity(0.16))
                                .frame(width: 4.5, height: 4.5)
                                .shadow(color: .white.opacity(on ? 0.5 + 0.4 * s.stretch : 0), radius: 2.5 + 3 * s.stretch)
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .animation(.easeOut(duration: 0.08), value: Int(level * 16))
                    Text("\(Int((level * 100).rounded()))")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.85))
                        .contentTransition(.numericText(value: level))
                        .animation(Theme.snappy, value: Int(level * 100))
                        .frame(width: 24, alignment: .trailing)
                } else {
                    Text(s.text.uppercased())
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .tracking(0.8)
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(1)
                        .id(s.text)
                        .transition(.opacity.combined(with: .offset(y: 3)))
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 22)
            .frame(height: Self.contentHeight)
            .padding(.bottom, 4)
            .opacity(s.visible ? 1 : 0)
            .animation(.easeOut(duration: 0.2).delay(s.visible ? 0.05 : 0), value: s.visible)
        }
        .frame(width: s.width)
        .background(NotchShape().fill(Color.black))
        // Rubber-band when a slide pushes past 0% or 100%.
        .scaleEffect(x: reduceMotion ? 1 : 1 + 0.05 * s.stretch, y: reduceMotion ? 1 : 1 + 0.14 * s.stretch, anchor: .top)
        .scaleEffect(x: s.visible || reduceMotion ? 1 : 0.82, y: s.visible || reduceMotion ? 1 : 0.35, anchor: .top) // Reduce Motion: fade only
        .opacity(s.visible ? 1 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .dark)
    }
}

extension HUD {
    /// 0…1: how far a slide is pushing past an end. 0 springs back.
    func stretch(_ x: Double) {
        if x == 0 {
            withAnimation(.spring(response: 0.4, dampingFraction: 0.45)) { state.stretch = 0 }
        } else {
            withAnimation(.interactiveSpring(response: 0.15, dampingFraction: 0.85)) { state.stretch = CGFloat(x) }
        }
    }
}

/// 9×7 dot icons for corner actions, shown in the notch.
enum DotGlyph {
    static func rows(for symbol: String) -> [String]? {
        if symbol.hasPrefix("speaker.slash") { return mute }
        if symbol.hasPrefix("speaker") { return sound }
        switch symbol {
        case "playpause.fill": return play
        case "forward.fill": return next
        case "backward.fill": return next.map { String($0.reversed()) }
        case "camera.viewfinder": return shot
        case "rectangle.3.group": return mission
        default: return nil
        }
    }
    static let mute = ["...#.....", "..##.....", "####.#.#.", "####..#..", "####.#.#.", "..##.....", "...#....."]
    static let sound = ["...#...#.", "..##.#..#", "####..#.#", "####..#.#", "####..#.#", "..##.#..#", "...#...#."]
    static let play = ["#.....#.#", "##....#.#", "###...#.#", "####..#.#", "###...#.#", "##....#.#", "#.....#.#"]
    static let next = ["#...#...#", "##..##..#", "###.###.#", "#########", "###.###.#", "##..##..#", "#...#...#"]
    static let shot = ["###...###", "#.......#", ".........", "....#....", ".........", "#.......#", "###...###"]
    static let mission = ["####.####", "#..#.#..#", "####.####", ".........", "..#####..", "..#...#..", "..#####.."]
}

/// Dots fly in from a scatter and snap into the icon.
struct DotGlyphView: View {
    let rows: [String]
    @State private var on = false
    static let pitch: CGFloat = 3

    var body: some View {
        let cells: [(Int, Int)] = rows.enumerated().flatMap { r, row in
            row.enumerated().compactMap { c, ch in ch == "#" ? (c, r) : nil }
        }
        let p = Self.pitch
        ZStack(alignment: .topLeading) {
            ForEach(cells.indices, id: \.self) { i in
                let (c, r) = cells[i]
                let sx = CGFloat((c * 7 + r * 13) % 11) / 11 - 0.5
                let sy = CGFloat((c * 5 + r * 3) % 9) / 9 - 0.5
                Circle().fill(Color.white)
                    .frame(width: 2.4, height: 2.4)
                    .scaleEffect(on ? 1 : 0.2)
                    .offset(x: CGFloat(c) * p + (on ? 0 : sx * 26), y: CGFloat(r) * p + (on ? 0 : sy * 18))
                    .opacity(on ? 1 : 0)
                    .animation(.spring(response: 0.36, dampingFraction: 0.62).delay(Double(i) * 0.007), value: on)
            }
        }
        .frame(width: 9 * p, height: 7 * p, alignment: .topLeading)
        .shadow(color: .white.opacity(0.35), radius: 2)
        .onAppear { on = true }
    }
}

/// A panel macOS won't push below the menu bar.
final class TopPanel: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

final class HUD {
    static let shared = HUD()
    let state = HUDState()
    let panel: TopPanel
    var hideWork: DispatchWorkItem?

    init() {
        panel = TopPanel(contentRect: NSRect(x: 0, y: 0, width: 240, height: 70), styleMask: [.borderless, .nonactivatingPanel],
                         backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .popUpMenu
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: HUDView(s: state))
    }

    /// Notch size on this screen, or the menu bar height and a default width without one.
    static func geometry(for screen: NSScreen) -> (width: CGFloat, top: CGFloat) {
        let top = screen.safeAreaInsets.top
        if top > 0, let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea {
            let notch = screen.frame.width - l.width - r.width
            return (max(notch, 200) + 16, top)
        }
        return (232, max(0, screen.frame.maxY - screen.visibleFrame.maxY))
    }

    /// `hold` is how long it stays; `quiet` refreshes a HUD already showing the same thing without replaying its entrance.
    func show(symbol: String, level: Double? = nil, text: String? = nil, hold: TimeInterval = 1.3, quiet: Bool = false) {
        // The open panel already shows levels; don't double up.
        if level != nil, (NSApp.delegate as? AppDelegate)?.panel?.isOpen == true { return }
        if let level, let old = state.level, (level >= 1 && old < 1) || (level <= 0 && old > 0) { state.bump += 1 }
        let same = quiet && state.visible && state.symbol == symbol && state.text == (text ?? "")
        if level == nil, !same { state.shows += 1 }
        withAnimation(Theme.snappy) {
            state.symbol = symbol
            state.level = level
            state.text = text ?? ""
        }

        let mouse = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main {
            let g = HUD.geometry(for: screen)
            state.width = g.width
            state.topInset = g.top
            let h = g.top + HUDView.contentHeight + 16 // headroom for the rubber-band stretch
            let frame = NSRect(x: screen.frame.midX - g.width / 2, y: screen.frame.maxY - h, width: g.width, height: h)
            if panel.frame != frame { panel.setFrame(frame, display: false) }
        }
        panel.orderFrontRegardless()
        if !state.visible { withAnimation(.spring(response: 0.32, dampingFraction: 0.72)) { state.visible = true } }

        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            withAnimation(.easeIn(duration: 0.18)) { self.state.visible = false }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                if !self.state.visible { self.panel.orderOut(nil); self.state.level = nil }
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + hold, execute: work)
    }
}
