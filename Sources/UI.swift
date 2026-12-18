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
    @Published var touches: [Touch] = []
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

// MARK: - Panel

struct PanelView: View {
    @EnvironmentObject var m: Model
    var solidBackground = false // for rendering to an image
    static let shadowPad: CGFloat = 26
    static let radius: CGFloat = 26

    var body: some View {
        VStack(spacing: 12) {
            header.appear(0, shown)
            TrackpadView().appear(1, shown)
            SettingsGroup(rows: [
                AnyView(MenuRow(icon: "rectangle.lefthalf.inset.filled", title: "Left edge", edge: \.leftEdge)),
                AnyView(MenuRow(icon: "rectangle.righthalf.inset.filled", title: "Right edge", edge: \.rightEdge)),
            ]).appear(2, shown)
            SettingsGroup(rows: [
                AnyView(SliderRow(icon: "gauge.with.dots.needle.67percent", title: "Speed",
                                  value: m.config.sensitivity, range: 0.5...3, step: 0.25,
                                  label: String(format: "%.2g×", m.config.sensitivity)) { v in m.update { $0.sensitivity = v } }),
                AnyView(SliderRow(icon: "arrow.left.and.right", title: "Edge width",
                                  value: m.config.edgeWidth, range: 0.06...0.22, step: 0.01,
                                  label: "\(Int((m.config.edgeWidth * 100).rounded()))%") { v in m.update { $0.edgeWidth = v } }),
            ]).appear(3, shown)
            SettingsGroup(rows: [
                AnyView(ToggleRow(icon: "waveform", title: "Haptics", on: m.config.haptics) { m.update { $0.haptics.toggle() } }),
                AnyView(ToggleRow(icon: "power.circle", title: "Open at login", on: m.login) { m.toggleLogin() }),
            ]).appear(4, shown)
        }
        .padding(14)
        .frame(width: TrackpadView.size.width + 28)
        .background(background)
        .clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
            .strokeBorder(LinearGradient(colors: [.white.opacity(0.2), .white.opacity(0.05)], startPoint: .top, endPoint: .bottom)))
        .shadow(color: .black.opacity(0.5), radius: 24, y: 12)
        .scaleEffect(shown ? 1 : 0.94, anchor: .top)
        .opacity(shown ? 1 : 0)
        .blur(radius: shown ? 0 : 3)
        .padding(Self.shadowPad)
        .environment(\.colorScheme, .dark)
    }

    var shown: Bool { solidBackground || m.panelShown }

    @ViewBuilder var background: some View {
        if solidBackground {
            Color(red: 0.085, green: 0.085, blue: 0.095)
        } else {
            ZStack {
                VisualEffect()
                Color.black.opacity(0.42)
            }
        }
    }

    var header: some View {
        HStack(spacing: 10) {
            AppGlyph(flash: m.flashCount)
            VStack(alignment: .leading, spacing: 1) {
                Text("Trackpad Corners").font(.system(size: 13, weight: .semibold))
                StatusLine()
            }
            Spacer()
            Switch(on: m.enabled) { m.setEnabled(!m.enabled) }
                .help(m.enabled ? "Pause gestures" : "Resume gestures")
            IconButton("ellipsis") {
                PopupMenu.show([
                    PopItem(title: "Edit config file…", symbol: "doc.text") { AppDelegate.editConfig() },
                    PopItem(title: "Reload config file", symbol: "arrow.clockwise") { AppDelegate.reloadConfig() },
                    PopItem(title: "Restart touch listener", symbol: "hand.tap") { AppDelegate.restartTouches() },
                    PopItem(title: "Accessibility settings…", symbol: "lock.shield") { Model.openAccessibilitySettings() },
                    .separator,
                    PopItem(title: m.trackpads == 1 ? "Listening on 1 trackpad" : "Listening on \(m.trackpads) trackpads"),
                    .separator,
                    PopItem(title: "Quit Trackpad Corners", symbol: "power") { NSApp.terminate(nil) },
                ])
            }
        }
    }
}

/// Rounded group of rows with hairline separators, like a modern settings list.
struct SettingsGroup: View {
    let rows: [AnyView]
    var body: some View {
        VStack(spacing: 0) {
            ForEach(rows.indices, id: \.self) { i in
                rows[i]
                if i < rows.count - 1 {
                    Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1).padding(.leading, 38)
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.045)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.06)))
    }
}

/// Tiny trackpad mark; a dot hops into a corner whenever a corner fires.
struct AppGlyph: View {
    let flash: Int
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom))
            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                .strokeBorder(Color.white.opacity(0.9), lineWidth: 1.4)
                .frame(width: 17, height: 12)
            Circle().fill(Color.white).frame(width: 3.5, height: 3.5)
                .offset(x: flash % 2 == 0 ? -4.5 : 4.5, y: flash % 4 < 2 ? -2.5 : 2.5)
                .animation(.spring(response: 0.35, dampingFraction: 0.55), value: flash)
        }
        .frame(width: 30, height: 30)
        .scaleEffect(1)
        .phaseAnimator([1.0, 1.12, 1.0], trigger: flash) { v, s in v.scaleEffect(s) } animation: { _ in Theme.snappy }
    }
}

struct StatusLine: View {
    @EnvironmentObject var m: Model
    var body: some View {
        let warn = m.trackpads == 0 || !m.accessibility
        let text = m.trackpads == 0 ? "No trackpad found" : !m.accessibility ? "Allow Accessibility" : !m.enabled ? "Paused" : "Ready"
        Button { if !m.accessibility { Model.openAccessibilitySettings() } } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(warn ? Theme.warn : Color.white.opacity(m.enabled ? 0.85 : 0.3))
                    .frame(width: 5, height: 5)
                    .phaseAnimator(warn ? [1.0, 0.3] : [1.0]) { v, p in v.opacity(p) } animation: { _ in .easeInOut(duration: 0.8) }
                Text(text)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(warn ? Theme.warn : Color.secondary)
                    .contentTransition(.opacity)
                if warn && m.trackpads > 0 {
                    Image(systemName: "arrow.up.right").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.warn)
                }
            }
            .animation(Theme.snappy, value: text)
            .contentShape(Rectangle())
        }
        .buttonStyle(Squish())
        .disabled(!warn)
    }
}

struct IconButton: View {
    let name: String
    let action: () -> Void
    @State private var taps = 0
    init(_ name: String, action: @escaping () -> Void) { self.name = name; self.action = action }
    var body: some View {
        Button { taps += 1; action() } label: {
            Image(systemName: name)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.secondary)
                .symbolEffect(.bounce, value: taps)
                .frame(width: 28, height: 28)
                .background(Circle().fill(Color.white.opacity(0.07)))
                .contentShape(Circle())
        }
        .buttonStyle(Squish(scale: 0.86))
    }
}

/// Monochrome switch: the knob stretches while pressed, then springs across.
struct Switch: View {
    let on: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) { EmptyView() }
            .buttonStyle(SwitchStyle(on: on))
    }
}

private struct SwitchStyle: ButtonStyle {
    let on: Bool
    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        ZStack(alignment: on ? .trailing : .leading) {
            Capsule().fill(on ? Color.white : Color.white.opacity(0.14))
            Capsule()
                .fill(on ? Color.black.opacity(0.85) : Color.white.opacity(0.9))
                .frame(width: pressed ? 19 : 14, height: 14)
                .padding(2)
                .shadow(color: .black.opacity(on ? 0 : 0.3), radius: 1.5, y: 0.5)
        }
        .frame(width: 32, height: 18)
        .animation(.spring(response: 0.28, dampingFraction: 0.68), value: on)
        .animation(Theme.snappy, value: pressed)
        .contentShape(Capsule())
    }
}

// MARK: Live trackpad

/// The hero: a to-scale trackpad. Corners are buttons, edges are draggable level strips,
/// and your fingers show up live while the panel is open.
struct TrackpadView: View {
    @EnvironmentObject var m: Model
    static let size = CGSize(width: 312, height: 196)
    @State private var hoverCorner: Corner?
    @State private var activeEdge: Edge?

    var body: some View {
        let W = Self.size.width, H = Self.size.height
        let ew = max(16, W * m.config.edgeWidth)
        ZStack {
            // Surface
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(LinearGradient(colors: [.white.opacity(0.09), .white.opacity(0.035)], startPoint: .top, endPoint: .bottom))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(LinearGradient(colors: [.white.opacity(0.18), .white.opacity(0.04)], startPoint: .top, endPoint: .bottom)))
                .shadow(color: .black.opacity(0.35), radius: 10, y: 4)

            // Corner zone revealed on hover
            if let c = hoverCorner {
                let zw = W * m.config.cornerSize, zh = H * min(0.45, m.config.cornerSize * 1.5)
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.white.opacity(0.06))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.18), style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
                    .frame(width: zw, height: zh)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: c.alignment)
                    .padding(4)
                    .transition(.opacity)
            }

            // Edge strips
            HStack(spacing: 0) {
                EdgeStrip(edge: .left, width: ew, active: $activeEdge)
                Spacer(minLength: 0)
                EdgeStrip(edge: .right, width: ew, active: $activeEdge)
            }
            .padding(6)

            Readout(edge: activeEdge)

            // Corner buttons
            ForEach(Corner.allCases, id: \.self) { c in
                CornerChip(corner: c, hover: Binding(get: { hoverCorner == c },
                                                    set: { h in withAnimation(Theme.snappy) { hoverCorner = h ? c : (hoverCorner == c ? nil : hoverCorner) } }))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: c.alignment)
                    .padding(.horizontal, ew + 14)
                    .padding(.vertical, 12)
            }

            MediaBar()
                .frame(maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 12)

            // Live fingers
            ForEach(m.touches, id: \.id) { t in
                let d = CGFloat(18 + min(1.5, Double(t.size)) * 8)
                Circle()
                    .fill(RadialGradient(colors: [.white, .white.opacity(0.75)], center: .center, startRadius: 0, endRadius: d / 2))
                    .frame(width: d, height: d)
                    .shadow(color: .white.opacity(0.6), radius: 10)
                    .position(x: CGFloat(t.x) * W, y: (1 - CGFloat(t.y)) * H)
                    .transition(.scale(scale: 0.2).combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
        .frame(width: W, height: H)
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: m.touches.map(\.id))
        .opacity(m.enabled ? 1 : 0.4)
        .animation(Theme.spring, value: m.enabled)
    }
}

extension Corner {
    var alignment: Alignment {
        switch self {
        case .topLeft: .topLeading
        case .topRight: .topTrailing
        case .bottomLeft: .bottomLeading
        case .bottomRight: .bottomTrailing
        }
    }
    var trailing: Bool { self == .topRight || self == .bottomRight }
    var title: String {
        switch self {
        case .topLeft: "Top left"
        case .topRight: "Top right"
        case .bottomLeft: "Bottom left"
        case .bottomRight: "Bottom right"
        }
    }
}

/// Big number in the middle of the pad: whichever level you touched last.
struct Readout: View {
    @EnvironmentObject var m: Model
    let edge: Edge?
    var body: some View {
        let vol = m.focus == .volume
        let level = vol ? (m.muted ? 0 : m.volume) : m.brightness
        let label = vol ? (m.muted ? "Muted" : "Volume") : "Brightness"
        let icon = vol ? Audio.symbol(Float(m.volume), muted: m.muted) : (m.brightness < 0.4 ? "sun.min.fill" : "sun.max.fill")
        VStack(spacing: 1) {
            Text("\(Int((level * 100).rounded()))")
                .font(.system(size: 42, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText(value: level))
                .animation(Theme.snappy, value: Int(level * 100))
            HStack(spacing: 4) {
                Image(systemName: icon).contentTransition(.symbolEffect(.replace))
                Text(label).contentTransition(.opacity)
            }
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.secondary)
            .animation(Theme.snappy, value: label)
        }
        .offset(y: -10)
        .scaleEffect(edge != nil ? 1.06 : 1)
        .animation(Theme.spring, value: edge != nil)
        .allowsHitTesting(false)
    }
}

/// A vertical level strip sized like the real edge zone. Drag to set the level.
struct EdgeStrip: View {
    @EnvironmentObject var m: Model
    let edge: Edge
    let width: CGFloat
    @Binding var active: Edge?
    @State private var hover = false
    @State private var lastLevel = 0.0

    var fn: String { edge == .left ? m.config.leftEdge : m.config.rightEdge }
    var level: Double {
        switch fn {
        case "volume": m.muted ? 0 : m.volume
        case "brightness": m.brightness
        default: 0
        }
    }
    var icon: String {
        switch fn {
        case "volume": Audio.symbol(Float(m.volume), muted: m.muted)
        case "brightness": m.brightness < 0.4 ? "sun.min.fill" : "sun.max.fill"
        default: "circle.dashed"
        }
    }

    var body: some View {
        let dragging = active == edge
        let off = fn == "none"
        GeometryReader { g in
            ZStack(alignment: .bottom) {
                Capsule().fill(Color.white.opacity(off ? 0 : (hover || dragging ? 0.1 : 0.06)))
                if off {
                    Capsule().strokeBorder(Color.white.opacity(0.15), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                } else {
                    Capsule()
                        .fill(Theme.fill)
                        .frame(height: max(width, g.size.height * level))
                        .opacity(level <= 0 ? 0.25 : 1)
                        .shadow(color: .white.opacity(dragging ? 0.35 : 0), radius: 8)
                        .animation(dragging ? .interactiveSpring(response: 0.12, dampingFraction: 0.9) : Theme.spring, value: level)
                }
                Image(systemName: icon)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(off ? Color.white.opacity(0.3) : Color.black.opacity(0.65))
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.bounce, value: level >= 1 || level <= 0)
                    .padding(.bottom, (width - 10) / 2)
            }
            .contentShape(Rectangle())
            .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    guard !off else { return }
                    if active != edge { withAnimation(Theme.snappy) { active = edge }; lastLevel = level }
                    let new = min(1, max(0, 1 - Double(v.location.y / g.size.height)))
                    Haptic.detents(from: lastLevel, to: new)
                    lastLevel = new
                    set(new, done: false)
                }
                .onEnded { _ in
                    guard !off else { return }
                    withAnimation(Theme.spring) { active = nil }
                    set(level, done: true)
                })
        }
        .frame(width: width)
        .scaleEffect(x: dragging ? 1.25 : (hover ? 1.08 : 1), y: 1, anchor: edge == .left ? .leading : .trailing)
        .animation(Theme.snappy, value: hover)
        .animation(Theme.snappy, value: dragging)
        .help(off ? "This edge is off" : "Drag to change \(fn)")
    }

    func set(_ v: Double, done: Bool) {
        switch fn {
        case "volume": if done { Audio.end() } else { Audio.apply(Float32(v), hud: false) }
        case "brightness": if done { Brightness.slideLevel = nil } else { Brightness.set(Float(v), hud: false) }
        default: break
        }
    }
}

/// Round corner button showing the action's icon; widens on hover to name it.
struct CornerChip: View {
    @EnvironmentObject var m: Model
    let corner: Corner
    @Binding var hover: Bool
    @State private var pulse = 0
    @State private var taps = 0

    var body: some View {
        let current = m.config.corners[corner.rawValue] ?? "none"
        let info = Catalog.info(current, in: Catalog.corner)
        let flashing = m.flash == corner
        let none = current == "none"
        Button { taps += 1; menu(current, info) } label: {
            HStack(spacing: 6) {
                if corner.trailing, hover { name(info) }
                Image(systemName: info.symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.bounce, value: pulse)
                    .symbolEffect(.bounce, value: taps)
                if !corner.trailing, hover { name(info) }
            }
            .foregroundStyle(flashing ? Color.black : Color.white.opacity(none ? 0.35 : 0.92))
            .padding(.horizontal, hover ? 10 : 0)
            .frame(minWidth: 30, minHeight: 30)
            .background(Capsule().fill(flashing ? Color.white : Color.white.opacity(hover ? 0.16 : 0.08)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(none ? 0.12 : 0), style: StrokeStyle(lineWidth: 1, dash: [2.5, 2.5])))
            // Ripple when the real corner is double-tapped.
            .overlay(
                Capsule().strokeBorder(Color.white, lineWidth: 1.5)
                    .phaseAnimator([false, true], trigger: pulse) { v, p in
                        v.scaleEffect(p ? 1.9 : 1).opacity(p || pulse == 0 ? 0 : 0.9)
                    } animation: { p in p ? .easeOut(duration: 0.6) : nil }
                    .allowsHitTesting(false)
            )
            .scaleEffect(flashing ? 1.12 : 1)
            .animation(Theme.snappy, value: flashing)
            .contentShape(Capsule())
        }
        .buttonStyle(Squish(scale: 0.88))
        .onHover { hover = $0 }
        .onChange(of: m.flashCount) { _, _ in if m.flash == corner { pulse += 1 } }
        .help("\(corner.title): \(info.name)")
    }

    func name(_ info: ActionInfo) -> some View {
        Text(info.name)
            .font(.system(size: 11, weight: .semibold))
            .lineLimit(1)
            .fixedSize()
            .transition(.opacity.combined(with: .scale(scale: 0.8, anchor: corner.trailing ? .trailing : .leading)))
    }

    func menu(_ current: String, _ info: ActionInfo) {
        var choices = Catalog.corner
        if !choices.contains(where: { $0.id == current }) { choices.insert(info, at: 0) }
        PopupMenu.show([PopItem(title: "\(corner.title) · double-tap")] + [.separator] + choices.map { a in
            PopItem(title: a.name, symbol: a.symbol, checked: a.id == current) {
                withAnimation(Theme.snappy) { m.update { $0.corners[corner.rawValue] = a.id } }
            }
        })
    }
}

enum MediaKeyAction {
    static func run(_ id: String) {
        if !AXIsProcessTrusted() { Model.openAccessibilitySettings(); return }
        Actions.run(id)
    }
}

struct MediaBar: View {
    var body: some View {
        HStack(spacing: 2) {
            MediaButton("backward.fill") { MediaKeyAction.run("previous") }
            MediaButton("playpause.fill", big: true) { MediaKeyAction.run("playPause") }
            MediaButton("forward.fill") { MediaKeyAction.run("next") }
        }
        .padding(3)
        .background(Capsule().fill(Color.black.opacity(0.25)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.07)))
    }
}

struct MediaButton: View {
    let icon: String
    var big = false
    let action: () -> Void
    @State private var taps = 0
    @State private var hover = false
    init(_ icon: String, big: Bool = false, action: @escaping () -> Void) { self.icon = icon; self.big = big; self.action = action }
    var body: some View {
        Button { taps += 1; action() } label: {
            Image(systemName: icon)
                .font(.system(size: big ? 11 : 9, weight: .bold))
                .foregroundStyle(Color.white.opacity(hover ? 1 : 0.75))
                .symbolEffect(.bounce, value: taps)
                .frame(width: big ? 34 : 28, height: 24)
                .background(Capsule().fill(Color.white.opacity(hover ? 0.12 : (big ? 0.07 : 0))))
                .contentShape(Capsule())
        }
        .buttonStyle(Squish(scale: 0.84))
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover = h } }
    }
}

// MARK: Rows

struct RowLabel: View {
    let icon: String
    let title: String
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 18)
            Text(title).font(.system(size: 12, weight: .medium))
        }
    }
}

struct MenuRow: View {
    @EnvironmentObject var m: Model
    let icon: String
    let title: String
    let edge: WritableKeyPath<Config, String>
    @State private var hover = false
    @State private var taps = 0

    var body: some View {
        let info = Catalog.info(m.config[keyPath: edge], in: Catalog.edge)
        Button {
            taps += 1
            PopupMenu.show(Catalog.edge.map { a in
                PopItem(title: a.name, symbol: a.symbol, checked: a.id == info.id) {
                    withAnimation(Theme.snappy) { m.update { $0[keyPath: edge] = a.id } }
                }
            })
        } label: {
            HStack {
                RowLabel(icon: icon, title: title)
                Spacer()
                HStack(spacing: 5) {
                    Image(systemName: info.symbol).font(.system(size: 10, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace))
                        .symbolEffect(.bounce, value: taps)
                    Text(info.name).font(.system(size: 12, weight: .medium)).contentTransition(.opacity)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .bold)).opacity(0.6)
                }
                .foregroundStyle(hover ? Color.primary : Color.secondary)
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(Color.white.opacity(hover ? 0.04 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(Squish(scale: 0.98))
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover = h } }
        .animation(Theme.snappy, value: info.id)
    }
}

struct ToggleRow: View {
    let icon: String
    let title: String
    let on: Bool
    let action: () -> Void
    var body: some View {
        HStack {
            RowLabel(icon: icon, title: title)
            Spacer()
            Switch(on: on, action: action)
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
    }
}

/// Label, thin track with a knob that swells while held, value. Snaps to steps with a haptic tick.
struct SliderRow: View {
    let icon: String
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    let step: Double
    let label: String
    let onChange: (Double) -> Void
    @State private var dragging = false
    @State private var hover = false

    var body: some View {
        HStack(spacing: 12) {
            RowLabel(icon: icon, title: title).frame(width: 104, alignment: .leading)
            GeometryReader { g in
                let frac = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
                let knob: CGFloat = dragging ? 18 : (hover ? 15 : 13)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.12)).frame(height: dragging ? 6 : 4)
                    Capsule().fill(Color.white.opacity(0.9)).frame(width: max(0, g.size.width * frac), height: dragging ? 6 : 4)
                    Circle().fill(Color.white)
                        .frame(width: knob, height: knob)
                        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                        .offset(x: (g.size.width - knob) * frac)
                }
                .frame(maxHeight: .infinity)
                .animation(dragging ? .interactiveSpring(response: 0.15, dampingFraction: 0.8) : Theme.spring, value: frac)
                .animation(Theme.snappy, value: dragging)
                .animation(Theme.snappy, value: hover)
                .contentShape(Rectangle())
                .onHover { hover = $0 }
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        if !dragging { dragging = true }
                        let f = min(1, max(0, Double(v.location.x / g.size.width)))
                        let raw = range.lowerBound + f * (range.upperBound - range.lowerBound)
                        let snapped = ((raw / step).rounded() * step * 1000).rounded() / 1000
                        if abs(snapped - value) > step / 2 { Haptic.tick(); onChange(snapped) }
                    }
                    .onEnded { _ in dragging = false })
            }
            Text(label)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(dragging ? Color.primary : Color.secondary)
                .contentTransition(.numericText(value: value))
                .animation(Theme.snappy, value: value)
                .frame(width: 34, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .frame(height: 38)
    }
}

struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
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
        Shared.panelOpen = true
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
        Shared.panelOpen = false
        Model.shared.touches = []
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
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.14))
                            Capsule().fill(Color.white)
                                .frame(width: max(4, g.size.width * level))
                                .shadow(color: .white.opacity(0.45), radius: 4)
                        }
                    }
                    .frame(height: 4)
                    .animation(.interactiveSpring(response: 0.18, dampingFraction: 0.9), value: level)
                    Text("\(Int((level * 100).rounded()))")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.85))
                        .contentTransition(.numericText(value: level))
                        .animation(Theme.snappy, value: Int(level * 100))
                        .frame(width: 24, alignment: .trailing)
                } else {
                    Text(s.text)
                        .font(.system(size: 11, weight: .medium))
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
