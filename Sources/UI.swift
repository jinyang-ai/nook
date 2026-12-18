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
    /// Light click: slider detents, ends of a range.
    static func tick() { if enabled { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) } }
    /// Firmer: a corner action fired.
    static func thunk() { if enabled { NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now) } }

    /// Ticks when a level crosses a 10% detent or hits either end.
    static func detents(from old: Double, to new: Double) {
        guard old != new else { return }
        if (new <= 0 && old > 0) || (new >= 1 && old < 1) { tick(); return }
        if Int((old * 10).rounded(.down)) != Int((new * 10).rounded(.down)) { tick() }
    }
}

// MARK: - Action catalog

struct ActionInfo: Identifiable { let id: String; let name: String; let symbol: String }

enum Catalog {
    static let corner: [ActionInfo] = [
        .init(id: "mute", name: "Mute sound", symbol: "speaker.slash.fill"),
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
    static func show(_ items: [PopItem]) {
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
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
}

// MARK: - Model (main thread)

final class Model: ObservableObject {
    static let shared = Model()
    enum Focus { case volume, brightness }

    @Published var config = Settings.config
    @Published var volume = 0.0
    @Published var muted = false
    @Published var brightness = 0.0
    @Published var focus = Focus.brightness
    @Published var accessibility = AXIsProcessTrusted()
    @Published var enabled = true
    @Published var editingCorners = false
    @Published var flash: Corner?
    @Published var flashCount = 0
    @Published var login = false
    @Published var trackpads = 0
    @Published var panelShown = false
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

    func flashCorner(_ c: Corner) {
        Haptic.thunk()
        flash = c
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
    }

    static func openAccessibilitySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
}

// MARK: - Interaction primitives

/// Press = squish, hover = gentle lift. Used by every control.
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
    static let bg = Color(red: 0.035, green: 0.035, blue: 0.04)
    static let red = Color(red: 0.87, green: 0.11, blue: 0.13)
    static let dim = Color.white.opacity(0.42)
    static let faint = Color.white.opacity(0.18)
    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

struct PanelView: View {
    @EnvironmentObject var m: Model
    var solidBackground = false // for snapshots
    static let shadowPad: CGFloat = 26
    static let width: CGFloat = 340

    enum Issue: Equatable { case noTrackpad, noAccess }
    var issue: Issue? { m.trackpads == 0 ? .noTrackpad : (!m.accessibility ? .noAccess : nil) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header.appear(0, shown)
            if let issue {
                IssueStrip(issue: issue).transition(.opacity.combined(with: .move(edge: .top)))
            }
            VStack(alignment: .leading, spacing: 10) {
                SectionHead(index: "01", title: "LEVELS", note: "DRAG ↕")
                LevelsSection()
            }.appear(1, shown)
            VStack(alignment: .leading, spacing: 10) {
                SectionHead(index: "02", title: "TRACKPAD", note: "CLICK A LABEL")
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
        .overlay(Crosshairs().allowsHitTesting(false))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.white.opacity(0.12)))
        .shadow(color: .black.opacity(0.55), radius: 24, y: 12)
        .scaleEffect(shown ? 1 : 0.96, anchor: .top)
        .opacity(shown ? 1 : 0)
        .padding(Self.shadowPad)
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
        .animation(Theme.spring, value: issue)
        .animation(Theme.spring, value: m.enabled)
    }

    var shown: Bool { solidBackground || m.panelShown }

    var background: some View {
        ZStack {
            N.bg
            if !solidBackground { VisualEffect().opacity(0.25) }
            DotGrid(pitch: 11, radius: 0.7, color: .white.opacity(0.07))
        }
    }

    var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Trackpad Corners").font(.system(size: 21, weight: .regular, design: .serif))
                Text("DOUBLE-TAP · SLIDE").font(N.mono(9.5)).tracking(1.2).foregroundStyle(N.dim)
            }
            Spacer()
            PowerChip(on: m.enabled) { m.setEnabled(!m.enabled) }
        }
    }

    var footer: some View {
        HStack(spacing: 6) {
            TextButton("EDIT CONFIG ↗") { AppDelegate.editConfig() }
            TextButton("QUIT") { NSApp.terminate(nil) }
            Spacer()
            CreditLink()
        }
    }
}

/// Quiet maker's mark in the footer; brightens on hover and opens the GitHub profile.
struct CreditLink: View {
    @State private var hover = false
    var body: some View {
        Button { NSWorkspace.shared.open(URL(string: "https://github.com/jinyang-ai")!) } label: {
            HStack(spacing: 3) {
                Text("BUILT BY JINYANG-AI")
                Image(systemName: "arrow.up.right").font(.system(size: 6.5, weight: .bold))
                    .opacity(hover ? 1 : 0)
                    .offset(x: hover ? 0 : -3)
            }
            .font(N.mono(8.5)).tracking(1)
            .foregroundStyle(hover ? Color.white.opacity(0.8) : Color.white.opacity(0.22))
            .animation(.easeOut(duration: 0.15), value: hover)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
            let pts = [CGPoint(x: 9, y: 9), CGPoint(x: g.size.width - 9, y: 9),
                       CGPoint(x: 9, y: g.size.height - 9), CGPoint(x: g.size.width - 9, y: g.size.height - 9)]
            Path { p in
                for c in pts {
                    p.move(to: CGPoint(x: c.x - 3.5, y: c.y)); p.addLine(to: CGPoint(x: c.x + 3.5, y: c.y))
                    p.move(to: CGPoint(x: c.x, y: c.y - 3.5)); p.addLine(to: CGPoint(x: c.x, y: c.y + 3.5))
                }
            }
            .stroke(Color.white.opacity(0.28), lineWidth: 0.8)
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
            Rectangle().fill(Color.white.opacity(0.1)).frame(height: 1)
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
            .foregroundStyle(hover ? Color.black : Color.white)
            .padding(.horizontal, 12).frame(height: 28)
            .background(Capsule().fill(hover ? Color.white : Color.white.opacity(0.08)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.18)))
            .animation(Theme.snappy, value: on)
            .animation(.easeOut(duration: 0.12), value: hover)
            .contentShape(Capsule())
        }
        .buttonStyle(Squish(scale: 0.92))
        .onHover { hover = $0 }
        .help(on ? "Gestures are on. Click to pause." : "Gestures are paused. Click to turn on.")
    }
}

struct IssueStrip: View {
    let issue: PanelView.Issue
    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(N.red).frame(width: 7, height: 7)
                .phaseAnimator([1.0, 0.3]) { v, p in v.opacity(p) } animation: { _ in .easeInOut(duration: 0.7) }
            VStack(alignment: .leading, spacing: 2) {
                Text(issue == .noAccess ? "ACCESSIBILITY IS OFF" : "NO TRACKPAD FOUND").font(N.mono(10.5, .semibold)).tracking(1)
                Text(issue == .noAccess ? "Needed for media keys, lock and shortcuts." : "Connect one. Gestures start on their own.")
                    .font(.system(size: 11)).foregroundStyle(N.dim)
            }
            Spacer(minLength: 0)
            InvertButton(issue == .noAccess ? "ALLOW →" : "RETRY") {
                if issue == .noAccess { Model.openAccessibilitySettings() } else { AppDelegate.restartTouches() }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(N.red.opacity(0.7), lineWidth: 1))
    }
}

/// Solid white capsule with black mono text. The one "do this" button style.
struct InvertButton: View {
    let title: String
    let action: () -> Void
    init(_ title: String, action: @escaping () -> Void) { self.title = title; self.action = action }
    var body: some View {
        Button(action: action) {
            Text(title).font(N.mono(10, .semibold)).tracking(1)
                .foregroundStyle(.black)
                .padding(.horizontal, 11).frame(height: 24)
                .background(Capsule().fill(Color.white))
                .contentShape(Capsule())
        }
        .buttonStyle(Squish(scale: 0.9))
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
                .foregroundStyle(hover ? Color.black : N.dim)
                .padding(.horizontal, 8).frame(height: 22)
                .background(Capsule().fill(hover ? Color.white : Color.clear))
                .contentShape(Capsule())
        }
        .buttonStyle(Squish(scale: 0.92))
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover = h } }
    }
}

// MARK: 01 Levels — dot-matrix dials

struct LevelsSection: View {
    @EnvironmentObject var m: Model
    var body: some View {
        HStack(spacing: 14) {
            Dial(title: "BRIGHTNESS", level: m.brightness, available: m.hasBrightness) { v, editing in
                if let v { Brightness.set(Float(v), hud: false) }
                if !editing { Brightness.slideLevel = nil }
            }
            Dial(title: m.muted ? "MUTED" : "VOLUME", level: m.muted ? 0 : m.volume, available: m.hasVolume) { v, editing in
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
    let onChange: (Double?, Bool) -> Void
    @State private var start: Double?
    @State private var last = 0.0
    @State private var hover = false

    var body: some View {
        let active = start != nil
        VStack(spacing: 9) {
            ZStack {
                Circle().fill(Color.black)
                Circle().strokeBorder(Color.white.opacity(active ? 0.5 : (hover ? 0.28 : 0.12)), lineWidth: 1)
                DotMatrix(level: available ? level : 0, text: available ? "\(Int((level * 100).rounded()))" : "--", glow: active)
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
    let level: Double
    let text: String
    var glow = false
    static let n = 17

    var body: some View {
        Canvas { ctx, size in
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
            ctx.fill(base, with: .color(.white.opacity(0.09)))
            ctx.fill(fill, with: .color(.white.opacity(0.34)))
            if glow {
                var g = ctx
                g.addFilter(.shadow(color: .white.opacity(0.8), radius: 4))
                g.fill(digits, with: .color(.white))
            } else {
                ctx.fill(digits, with: .color(.white))
            }
        }
        .aspectRatio(1, contentMode: .fit)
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
        }
    }
    var alignment: Alignment {
        switch self {
        case .topLeft: .topLeading
        case .topRight: .topTrailing
        case .bottomLeft: .bottomLeading
        case .bottomRight: .bottomTrailing
        }
    }
    var arrow: String {
        switch self {
        case .topLeft: "arrow.up.left"
        case .topRight: "arrow.up.right"
        case .bottomLeft: "arrow.down.left"
        case .bottomRight: "arrow.down.right"
        }
    }
    var trailing: Bool { self == .topRight || self == .bottomRight }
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
                RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(0.025))
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.45), style: StrokeStyle(lineWidth: 1.8, lineCap: .round, dash: [0.01, 5.5]))
                HStack(spacing: 0) {
                    EdgeTag(edge: .left).frame(width: ew)
                    Spacer(minLength: 0)
                    EdgeTag(edge: .right).frame(width: ew)
                }
                .padding(3)
                VStack(spacing: 4) {
                    Text("DOUBLE-TAP A CORNER")
                    Text("SLIDE ALONG AN EDGE")
                }
                .font(N.mono(8.5)).tracking(1.1).foregroundStyle(N.faint)
                .allowsHitTesting(false)
                ForEach(Corner.allCases, id: \.self) { c in
                    CornerTag(corner: c)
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
        Button { taps += 1; menu(current, info) } label: {
            HStack(spacing: 5) {
                if corner.trailing { label(info, off) }
                Image(systemName: corner.arrow).font(.system(size: 7.5, weight: .bold)).opacity(0.6)
                if !corner.trailing { label(info, off) }
            }
            .foregroundStyle(hover || flashing ? Color.black : (off ? N.dim : Color.white))
            .padding(.horizontal, 9).frame(height: 24)
            .background(Capsule().fill(flashing ? N.red : (hover ? Color.white : Color.white.opacity(0.07))))
            .overlay(Capsule().strokeBorder(Color.white.opacity(hover || flashing ? 0 : 0.14)))
            .scaleEffect(flashing ? 1.1 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.5), value: flashing)
            .animation(.easeOut(duration: 0.12), value: hover)
            .contentShape(Capsule())
        }
        .buttonStyle(Squish(scale: 0.9))
        .onHover { hover = $0 }
        .help("\(corner.title) corner · double-tap runs “\(info.name)”. Click to change.")
    }

    func label(_ info: ActionInfo, _ off: Bool) -> some View {
        HStack(spacing: 4) {
            Text(off ? "NONE" : info.name.uppercased())
                .font(N.mono(9.5, .medium)).tracking(0.6).lineLimit(1).fixedSize()
                .contentTransition(.opacity)
            Image(systemName: "chevron.down").font(.system(size: 6.5, weight: .heavy)).opacity(0.55)
        }
    }

    func menu(_ current: String, _ info: ActionInfo) {
        var choices = Catalog.corner
        if !choices.contains(where: { $0.id == current }) { choices.insert(info, at: 0) }
        PopupMenu.show([PopItem(title: "\(corner.title) corner · double-tap")] + [.separator] + choices.map { a in
            PopItem(title: a.name, symbol: a.symbol, checked: a.id == current) {
                withAnimation(Theme.snappy) { m.update { $0.corners[corner.rawValue] = a.id } }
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
                .fill(Color.white.opacity(hover ? 0.12 : (off ? 0 : 0.05)))
                .overlay {
                HStack(spacing: 5) {
                    Image(systemName: info.symbol).font(.system(size: 8, weight: .bold)).rotationEffect(.degrees(edge == .left ? 90 : -90))
                    Text(off ? "OFF" : info.name.uppercased()).font(N.mono(9, .medium)).tracking(1.2)
                    Image(systemName: "chevron.down").font(.system(size: 6, weight: .heavy)).opacity(0.55)
                }
                .foregroundStyle(hover ? Color.white : (off ? N.faint : N.dim))
                .fixedSize()
                .rotationEffect(.degrees(edge == .left ? -90 : 90))
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(Squish(scale: 0.97))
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
            row("SLIDE SPEED") {
                DotSlider(value: m.config.sensitivity, range: 0.5...3, step: 0.25) { v in m.update { $0.sensitivity = v } }
                value(String(format: "%.2g×", m.config.sensitivity))
            }
            row("EDGE WIDTH") {
                DotSlider(value: m.config.edgeWidth, range: 0.06...0.22, step: 0.02) { v in m.update { $0.edgeWidth = v } }
                value("\(Int((m.config.edgeWidth * 100).rounded()))%")
            }
            row("HAPTICS") { DotSwitch(on: m.config.haptics) { m.update { $0.haptics.toggle() } } }
            row("OPEN AT LOGIN", last: true) { DotSwitch(on: m.login) { m.toggleLogin() } }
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
        Line().stroke(Color.white.opacity(0.16), style: StrokeStyle(lineWidth: 1.2, lineCap: .round, dash: [0.01, 4]))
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
                        .fill(on ? Color.white : Color.white.opacity(0.18))
                        .frame(width: head ? (dragging ? 9 : 7) : (hover ? 5 : 4.5), height: head ? (dragging ? 9 : 7) : (hover ? 5 : 4.5))
                        .shadow(color: .white.opacity(head && dragging ? 0.7 : 0), radius: 4)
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
            Text(on ? "ON" : "OFF").font(N.mono(9.5, .semibold)).tracking(1).foregroundStyle(on ? Color.white : N.dim)
                .frame(width: 26, alignment: .trailing)
            ZStack(alignment: on ? .trailing : .leading) {
                Capsule().fill(on ? Color.white : Color.clear)
                Capsule().strokeBorder(Color.white.opacity(on ? 0 : 0.35), lineWidth: 1)
                Capsule().fill(on ? Color.black : Color.white.opacity(0.6))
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
        panel.hasShadow = false // drawn by SwiftUI so it animates with the panel
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        host = NSHostingView(rootView: AnyView(PanelView().environmentObject(Model.shared)))
        panel.contentView = host
    }

    var isOpen: Bool { panel.isVisible && Model.shared.panelShown }

    func toggle(from button: NSStatusBarButton) { isOpen ? close() : open(from: button) }

    func open(from button: NSStatusBarButton) {
        closing?.cancel()
        Model.shared.refresh()
        let size = host.fittingSize
        let pad = PanelView.shadowPad
        guard let bw = button.window else { return }
        let b = bw.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = bw.screen?.visibleFrame ?? NSScreen.main!.visibleFrame
        let x = min(max(b.midX - size.width / 2, screen.minX + 8 - pad), screen.maxX - size.width + pad - 8)
        panel.setFrame(NSRect(x: x, y: b.minY - size.height + pad - 6, width: size.width, height: size.height), display: true)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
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
        withAnimation(.easeIn(duration: 0.14)) {
            Model.shared.panelShown = false
            Model.shared.editingCorners = false
        }
        let work = DispatchWorkItem { [weak self] in self?.panel.orderOut(nil) }
        closing = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }
}

// MARK: - HUD (a black tab that hangs from the notch)

final class HUDState: ObservableObject {
    @Published var symbol = "speaker.wave.2.fill"
    @Published var level: Double?
    @Published var text = ""
    @Published var visible = false
    @Published var bump = 0            // bumps when a level hits 0% or 100%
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
    static let contentHeight: CGFloat = 30

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: s.topInset)
            HStack(spacing: 10) {
                Image(systemName: s.symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.bounce, value: s.bump)
                    .frame(width: 16)
                if let level = s.level {
                    // Dot row: one dot per 1/16th, lit up to the level.
                    HStack(spacing: 0) {
                        ForEach(0..<16, id: \.self) { i in
                            let on = (Double(i) + 0.5) / 16 <= level
                            Circle().fill(on ? Color.white : Color.white.opacity(0.16))
                                .frame(width: 4.5, height: 4.5)
                                .shadow(color: .white.opacity(on ? 0.5 : 0), radius: 2.5)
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
        .scaleEffect(x: s.visible ? 1 : 0.82, y: s.visible ? 1 : 0.35, anchor: .top)
        .opacity(s.visible ? 1 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .dark)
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

    func show(symbol: String, level: Double? = nil, text: String? = nil) {
        // The open panel already shows levels; don't double up.
        if level != nil, (NSApp.delegate as? AppDelegate)?.panel?.isOpen == true { return }
        if let level, let old = state.level, (level >= 1 && old < 1) || (level <= 0 && old > 0) { state.bump += 1 }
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
            let h = g.top + HUDView.contentHeight + 4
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3, execute: work)
    }
}
