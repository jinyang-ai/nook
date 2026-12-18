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

// MARK: - Panel (native controls, laid out like a macOS menu bar extra)

struct PanelView: View {
    @EnvironmentObject var m: Model
    var solidBackground = false // for snapshots
    static let shadowPad: CGFloat = 26
    static let width: CGFloat = 320

    enum Issue: Equatable { case noTrackpad, noAccess }
    var issue: Issue? { m.trackpads == 0 ? .noTrackpad : (!m.accessibility ? .noAccess : nil) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 10).appear(0, shown)
            if let issue {
                IssueBanner(issue: issue)
                    .padding(.horizontal, 12).padding(.bottom, 10)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            SectionDivider()
            PanelSection("Brightness & Volume") { LevelsSection() }.appear(1, shown)
            SectionDivider()
            PanelSection("Double-tap a corner") { CornersSection() }.appear(2, shown)
                .opacity(m.enabled ? 1 : 0.5)
            SectionDivider()
            PanelSection("Slide one finger along an edge") { EdgesSection() }.appear(3, shown)
                .opacity(m.enabled ? 1 : 0.5)
            SectionDivider()
            PanelSection("Options") { OptionsSection() }.appear(4, shown)
            SectionDivider()
            VStack(spacing: 0) {
                MenuRow(title: "Edit Config File…") { AppDelegate.editConfig() }
                MenuRow(title: "Quit Trackpad Corners") { NSApp.terminate(nil) }
            }
            .padding(5)
            .appear(5, shown)
        }
        .frame(width: Self.width)
        .background(background)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
        .shadow(color: .black.opacity(0.3), radius: 20, y: 10)
        .scaleEffect(shown ? 1 : 0.97, anchor: .top)
        .opacity(shown ? 1 : 0)
        .padding(Self.shadowPad)
        .animation(Theme.spring, value: issue)
        .animation(Theme.spring, value: m.enabled)
    }

    var shown: Bool { solidBackground || m.panelShown }

    @ViewBuilder var background: some View {
        if solidBackground { Color(nsColor: .windowBackgroundColor) } else { VisualEffect() }
    }

    var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Trackpad Corners").font(.system(size: 13, weight: .semibold))
                Text(m.enabled ? (m.trackpads > 1 ? "On · \(m.trackpads) trackpads" : "On") : "Paused")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .contentTransition(.opacity)
            }
            Spacer()
            Toggle("Gestures", isOn: Binding(get: { m.enabled }, set: { m.setEnabled($0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .help(m.enabled ? "Turn gestures off" : "Turn gestures on")
        }
    }
}

struct PanelSection<Content: View>: View {
    let title: String
    let content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            content
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SectionDivider: View {
    var body: some View { Divider().padding(.horizontal, 16) }
}

/// Shown only when something needs fixing, with the one button that fixes it.
struct IssueBanner: View {
    @EnvironmentObject var m: Model
    let issue: PanelView.Issue
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.system(size: 13))
                .symbolEffect(.pulse, options: .repeating)
            VStack(alignment: .leading, spacing: 2) {
                Text(issue == .noAccess ? "Accessibility access is off" : "No trackpad found")
                    .font(.system(size: 12, weight: .semibold))
                Text(issue == .noAccess
                     ? "Needed for media keys, lock and shortcuts. Turn on Trackpad Corners in the list."
                     : "Connect a trackpad. Gestures start automatically.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(issue == .noAccess ? "Open Accessibility Settings" : "Check Again") {
                    if issue == .noAccess { Model.openAccessibilitySettings() } else { AppDelegate.restartTouches() }
                }
                .controlSize(.small)
                .padding(.top, 4)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.orange.opacity(0.12)))
    }
}

// MARK: Levels

struct LevelsSection: View {
    @EnvironmentObject var m: Model
    var body: some View {
        VStack(spacing: 8) {
            LevelRow(icon: m.brightness < 0.4 ? "sun.min.fill" : "sun.max.fill", label: "Brightness",
                     value: m.brightness, available: m.hasBrightness) { v, editing in
                if let v { Brightness.set(Float(v), hud: false) }
                if !editing { Brightness.slideLevel = nil }
            }
            LevelRow(icon: Audio.symbol(Float(m.volume), muted: m.muted), label: "Volume",
                     value: m.muted ? 0 : m.volume, available: m.hasVolume) { v, editing in
                if let v { Audio.apply(Float32(v), hud: false) }
                if !editing { Audio.end() }
            }
        }
    }
}

/// Icon, native slider, percentage. Clicks the trackpad at every 10%.
struct LevelRow: View {
    let icon: String
    let label: String
    let value: Double
    var available = true
    let onChange: (Double?, Bool) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 18)
            Slider(value: Binding(get: { value }, set: { new in
                Haptic.detents(from: value, to: new)
                onChange(new, true)
            }), in: 0...1, onEditingChanged: { editing in if !editing { onChange(nil, false) } })
            .controlSize(.small)
            .disabled(!available)
            .accessibilityLabel(label)
            Text(available ? "\(Int((value * 100).rounded()))%" : "–")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .trailing)
                .contentTransition(.numericText(value: value))
                .animation(Theme.snappy, value: Int(value * 100))
        }
        .help(available ? label : "\(label) can't be changed on this Mac")
    }
}

// MARK: Corners (like System Settings › Hot Corners)

struct CornersSection: View {
    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) { CornerPicker(corner: .topLeft); CornerPicker(corner: .topRight) }
            TrackpadDiagram().frame(maxWidth: .infinity)
            HStack(spacing: 8) { CornerPicker(corner: .bottomLeft); CornerPicker(corner: .bottomRight) }
        }
    }
}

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
}

struct CornerPicker: View {
    @EnvironmentObject var m: Model
    let corner: Corner
    var body: some View {
        let current = m.config.corners[corner.rawValue] ?? "none"
        var choices = Catalog.corner
        let info = Catalog.info(current, in: Catalog.corner)
        if !choices.contains(where: { $0.id == current }) { choices.insert(info, at: 0) }
        return Picker(corner.title, selection: Binding(get: { current }, set: { id in
            m.update { $0.corners[corner.rawValue] = id }
        })) {
            ForEach(choices) { a in
                if a.id == "none" { Divider() }
                Label(a.name, systemImage: a.symbol).tag(a.id)
            }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .frame(maxWidth: .infinity)
        .help("\(corner.title) corner: double-tap to run")
    }
}

/// A small trackpad: corner marks light up when that corner fires; the shaded strips are the edge zones.
struct TrackpadDiagram: View {
    @EnvironmentObject var m: Model
    static let size = CGSize(width: 150, height: 94)

    var body: some View {
        let W = Self.size.width
        let ew = max(10, W * m.config.edgeWidth)
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.05))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.18)))
            HStack(spacing: 0) {
                edgeZone(m.config.leftEdge, width: ew)
                Spacer(minLength: 0)
                edgeZone(m.config.rightEdge, width: ew)
            }
            .padding(4)
            ForEach(Corner.allCases, id: \.self) { c in
                CornerMark(corner: c, lit: m.flash == c)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: c.alignment)
                    .padding(5)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .animation(Theme.snappy, value: m.config.edgeWidth)
        .accessibilityHidden(true)
    }

    @ViewBuilder func edgeZone(_ fn: String, width: CGFloat) -> some View {
        let info = Catalog.info(fn, in: Catalog.edge)
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Color.primary.opacity(fn == "none" ? 0 : 0.08))
            .overlay(Image(systemName: info.symbol)
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(.secondary)
                .opacity(fn == "none" ? 0 : 1)
                .contentTransition(.symbolEffect(.replace)))
            .frame(width: width)
    }
}

struct CornerMark: View {
    let corner: Corner
    let lit: Bool
    var body: some View {
        CornerBracket(corner: corner)
            .stroke(lit ? Color.accentColor : Color.primary.opacity(0.45), style: StrokeStyle(lineWidth: lit ? 2.5 : 1.5, lineCap: .round))
            .frame(width: 16, height: 16)
            .background(
                Circle().fill(Color.accentColor.opacity(lit ? 0.35 : 0))
                    .frame(width: 30, height: 30)
                    .blur(radius: 6)
                    .offset(x: corner == .topLeft || corner == .bottomLeft ? -2 : 2,
                            y: corner == .topLeft || corner == .topRight ? -2 : 2)
            )
            .scaleEffect(lit ? 1.25 : 1, anchor: corner.unitPoint)
            .animation(.spring(response: 0.25, dampingFraction: 0.55), value: lit)
    }
}

extension Corner {
    var unitPoint: UnitPoint {
        switch self {
        case .topLeft: .topLeading
        case .topRight: .topTrailing
        case .bottomLeft: .bottomLeading
        case .bottomRight: .bottomTrailing
        }
    }
}

/// An L-shaped mark drawn into the given corner of its frame.
struct CornerBracket: Shape {
    let corner: Corner
    func path(in r: CGRect) -> Path {
        let rad: CGFloat = 5
        var p = Path()
        let left = corner == .topLeft || corner == .bottomLeft
        let top = corner == .topLeft || corner == .topRight
        let x = left ? r.minX : r.maxX, y = top ? r.minY : r.maxY
        let dx: CGFloat = left ? 1 : -1, dy: CGFloat = top ? 1 : -1
        p.move(to: CGPoint(x: x, y: y + dy * r.height))
        p.addLine(to: CGPoint(x: x, y: y + dy * rad))
        p.addQuadCurve(to: CGPoint(x: x + dx * rad, y: y), control: CGPoint(x: x, y: y))
        p.addLine(to: CGPoint(x: x + dx * r.width, y: y))
        return p
    }
}

// MARK: Edges and options

struct EdgesSection: View {
    @EnvironmentObject var m: Model
    var body: some View {
        VStack(spacing: 6) {
            edgeRow("Left edge", \.leftEdge)
            edgeRow("Right edge", \.rightEdge)
        }
    }

    func edgeRow(_ title: String, _ key: WritableKeyPath<Config, String>) -> some View {
        HStack {
            Text(title).font(.system(size: 13))
            Spacer()
            Picker(title, selection: Binding(get: { m.config[keyPath: key] }, set: { v in m.update { $0[keyPath: key] = v } })) {
                ForEach(Catalog.edge) { a in
                    if a.id == "none" { Divider() }
                    Label(a.name, systemImage: a.symbol).tag(a.id)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
        }
    }
}

struct OptionsSection: View {
    @EnvironmentObject var m: Model
    var body: some View {
        VStack(spacing: 8) {
            sliderRow("Slide speed", value: m.config.sensitivity, range: 0.5...3, step: 0.25,
                      text: String(format: "%.2g×", m.config.sensitivity)) { v in m.update { $0.sensitivity = v } }
            sliderRow("Edge width", value: m.config.edgeWidth, range: 0.06...0.22, step: 0.01,
                      text: "\(Int((m.config.edgeWidth * 100).rounded()))%") { v in m.update { $0.edgeWidth = v } }
            toggleRow("Haptic feedback", on: m.config.haptics) { v in m.update { $0.haptics = v } }
            toggleRow("Open at login", on: m.login) { _ in m.toggleLogin() }
        }
    }

    func sliderRow(_ title: String, value: Double, range: ClosedRange<Double>, step: Double, text: String,
                   set: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 13))
            Spacer()
            Slider(value: Binding(get: { value }, set: { raw in
                let v = ((raw / step).rounded() * step * 1000).rounded() / 1000
                if v != value { Haptic.tick(); set(v) }
            }), in: range)
            .controlSize(.small)
            .frame(width: 120)
            .accessibilityLabel(title)
            Text(text)
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .trailing)
        }
    }

    func toggleRow(_ title: String, on: Bool, set: @escaping (Bool) -> Void) -> some View {
        HStack {
            Text(title).font(.system(size: 13))
            Spacer()
            Toggle(title, isOn: Binding(get: { on }, set: set))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
    }
}

/// Plain text row that highlights on hover, like a menu item.
struct MenuRow: View {
    let title: String
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(hover ? Color.white : Color.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 11)
                .frame(height: 24)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hover ? Color.accentColor : Color.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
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
