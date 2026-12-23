// First-run walkthrough: a small trackpad on screen that asks for each gesture in turn and moves on once
// the person has done it. Nothing is intercepted: every gesture does what it always does.
import Cocoa
import SwiftUI

/// Where the fingers are right now (0…1, y up). Its own object so only the finger dots redraw per frame.
final class Fingers: ObservableObject {
    @Published var points: [CGPoint] = []
}

final class Tutorial: ObservableObject {
    static let shared = Tutorial()
    static let screenshot = "keys:cmd+shift+4"
    /// Share of the trackpad's height a finger must travel each way: about half the edge.
    static let travelNeeded = 0.35

    enum Step: Equatable {
        case slide(Edge, String)    // an edge and what it controls
        case corner(Corner, String) // a corner (or the middle of an edge) and its action
        case pick(Corner)           // an empty spot: the person chooses what it does, so they know every spot can change
        case finale                 // the whole map, with the corners that were not practised
    }
    enum Zone { case idle, target, done, past }
    /// A slide step is three small asks in a row: touch the edge, slide down, slide back up.
    enum Phase { case touch, down, up }

    @Published var steps: [Step] = []
    @Published var index = 0
    @Published var done = false   // this step is complete; the next one is a moment away
    @Published var phase = Phase.touch
    @Published var travel = 0.0   // 0…1 of the slide this phase needs
    @Published var muteTaps = 0
    @Published var muted = false
    @Published var micMuted = false
    @Published var wrong = 0      // bumps when another zone was used: the target shakes
    let fingers = Fingers()
    let pickAnchor = MenuAnchor() // the + of the pick step: its list hangs from here
    @Published var pickingApp = false // "Open app…" was chosen there: the list of apps covers the pad
    private var panel: KeyPanel?
    private var stray = 0.0
    private var micAtStart = false

    var current: Step { steps.indices.contains(index) ? steps[index] : .finale }
    var isOpen: Bool { panel?.isVisible == true }
    var contentView: NSView? { panel?.contentView } // for snapshots

    /// The steps for this setup: both edges, then mute, screenshot and mute mic if a spot has them,
    /// then the empty spot to fill, then the map.
    static func plan(_ c: Config) -> [Step] {
        var s: [Step] = []
        if c.leftEdge != "none" { s.append(.slide(.left, c.leftEdge)) }
        if c.rightEdge != "none" { s.append(.slide(.right, c.rightEdge)) }
        let order: [Corner] = [.topRight, .bottomRight, .topLeft, .bottomLeft, .midRight, .midLeft]
        for action in ["mute", screenshot] {
            if let k = order.first(where: { c.corners[$0.rawValue] == action }) { s.append(.corner(k, action)) }
        }
        if let k = ([.midRight, .midLeft] + Corner.four).first(where: { c.corners[$0.rawValue] == "micMute" }) { s.append(.corner(k, "micMute")) }
        if let k = [Corner.midLeft, .midRight].first(where: { (c.corners[$0.rawValue] ?? "none") == "none" }) { s.append(.pick(k)) }
        s.append(.finale)
        return s
    }

    /// Spots that do something but had no step of their own: shown on the last screen.
    var rest: [Corner] {
        let cfg = Settings.config
        return Corner.allCases.filter { c in (cfg.corners[c.rawValue] ?? "none") != "none" && !steps.contains { Tutorial.step($0, isFor: c) } }
    }
    static func step(_ s: Step, isFor c: Corner) -> Bool {
        switch s {
        case .corner(c, _), .pick(c): true
        default: false
        }
    }
    func picking(_ c: Corner) -> Bool { current == .pick(c) }

    func zone(_ match: (Step) -> Bool) -> Zone {
        guard let i = steps.firstIndex(where: match) else { return .idle }
        if i < index { return .past }
        if i > index { return .idle }
        return done ? .done : .target
    }
    func zone(_ e: Edge) -> Zone { zone { if case .slide(e, _) = $0 { true } else { false } } }
    func zone(_ c: Corner) -> Zone { zone { Tutorial.step($0, isFor: c) } }

    // MARK: Window

    func start() {
        if isOpen { panel?.orderFrontRegardless(); return }
        let delegate = NSApp.delegate as? AppDelegate
        guard Model.dryRun || Model.shared.trackpads > 0 else {
            // Nothing to practise on: say so, and leave the menu bar panel as the way in.
            HUD.shared.show(symbol: "exclamationmark.triangle", text: "No trackpad found")
            if !Model.shared.welcomed, delegate?.panel?.isOpen == false { delegate?.togglePanel() }
            return
        }
        if delegate?.panel?.isOpen == true { delegate?.panel?.close() }
        if !Model.dryRun {
            Model.shared.refresh()
            if !TouchListener.shared.enabled { Model.shared.setEnabled(true) }
            Analytics.track("walkthrough_started", ["replay": Settings.config.welcomed])
        }
        steps = Tutorial.plan(Settings.config)
        if !Model.dryRun, Mic.defaultInput() == nil { steps.removeAll { if case .corner(_, "micMute") = $0 { true } else { false } } }
        index = 0; done = false; phase = .touch; travel = 0; muteTaps = 0; stray = 0; pickingApp = false
        muted = Model.shared.muted
        micMuted = Model.dryRun ? false : Mic.muted
        micAtStart = micMuted
        fingers.points = []
        Shared.tutorial = true

        let p = KeyPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .floating
        p.isMovableByWindowBackground = true // in the way? drag it aside
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.appearance = switch Model.shared.config.appearance {
        case "dark": NSAppearance(named: .darkAqua)
        case "light": NSAppearance(named: .aqua)
        default: nil
        }
        let host = NSHostingView(rootView: TutorialView().environmentObject(self).environmentObject(Model.shared))
        p.contentView = host
        let size = host.fittingSize
        let mouse = NSEvent.mouseLocation
        let screen = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main)?.visibleFrame ?? .zero
        p.setFrame(NSRect(x: (screen.midX - size.width / 2).rounded(), y: (screen.midY - size.height / 2).rounded(),
                          width: size.width, height: size.height), display: true)
        p.alphaValue = 0
        p.orderFrontRegardless()
        p.invalidateShadow()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.25
            p.animator().alphaValue = 1
        }
        panel = p
        Log.write("walkthrough started (\(steps.count) steps)")
        offerPick()
    }

    /// Done or Skip. Either way setup is over. After Done the menu bar panel opens, pointing at its corner labels:
    /// this is where Nook lives, and where every corner and edge can be changed.
    func finish(skipped: Bool) {
        guard Shared.tutorial else { return }
        Shared.tutorial = false
        if pickingApp { pickingApp = false; ListKeys.clear() } // the list of apps goes with the window, and gives the keys back
        Log.write("walkthrough \(skipped ? "skipped" : "finished") at step \(index + 1) of \(steps.count)")
        if !Model.dryRun { Analytics.track("walkthrough_finished", ["skipped": skipped, "step": index + 1, "steps": steps.count]) }
        // Left halfway through the mute mic step: the microphone goes back to how it was.
        if !Model.dryRun, Mic.muted != micAtStart { Mic.setMuted(micAtStart); StatusIcon.refresh() }
        let first = !Model.shared.welcomed
        Model.shared.finishWelcome()
        let p = panel
        panel = nil
        fingers.points = []
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.16
            p?.animator().alphaValue = 0
        }, completionHandler: { p?.orderOut(nil) })
        if !skipped {
            Model.shared.customizeHint = true
            if let d = NSApp.delegate as? AppDelegate, d.panel?.isOpen == false {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    Model.shared.customizeHint = true
                    if let button = d.status.button { d.panel?.open(from: button) }
                }
            }
        } else if first, !Model.dryRun {
            HUD.shared.show(symbol: "menubar.arrow.up.rectangle", text: "Nook is in your menu bar")
        }
    }

    // MARK: Gestures (main thread; the engine reports here while the walkthrough is up)

    /// Every touch frame: draws the fingers, and notices the first touch on the edge a slide step asks for.
    func touches(_ points: [CGPoint]) {
        fingers.points = points
        guard Shared.tutorial, !done, phase == .touch, case .slide(let edge, _) = current else { return }
        let w = Settings.config.edgeWidth
        if points.contains(where: { edge == .left ? $0.x <= w : $0.x >= 1 - w }) {
            withAnimation(Theme.spring) { phase = .down }
        }
    }

    /// An edge slide moved by `d` of the trackpad's height (up is positive).
    func slid(_ edge: Edge, travel d: Double) {
        guard Shared.tutorial, !done else { return }
        guard case .slide(let want, _) = current, want == edge else {
            stray += abs(d)
            if stray > 0.12 { stray = 0; wrong += 1 }
            return
        }
        if phase == .touch { withAnimation(Theme.spring) { phase = .down } }
        let toward = phase == .down ? -d : d // only movement in the direction asked for counts
        guard toward > 0 else { return }
        travel = min(1, travel + toward / Tutorial.travelNeeded) // unanimated: it tracks the finger
        guard travel >= 1 else { return }
        if phase == .down {
            withAnimation(Theme.spring) { phase = .up; travel = 0 }
        } else {
            complete()
        }
    }

    /// A corner was double-tapped (and its action ran, as always).
    func tapped(_ c: Corner, _ action: String) {
        guard Shared.tutorial, !done else { return }
        guard case .corner(let want, let a) = current, want == c else {
            if current != .finale { wrong += 1 }
            return
        }
        if a == "mute" || a == "micMute" {
            withAnimation(Theme.spring) {
                if a == "mute" { muted.toggle() } else { micMuted.toggle() }
                muteTaps += 1
            }
            if muteTaps >= 2 { complete() } // twice, so the sound or the microphone ends up as it was
        } else {
            complete()
        }
    }

    private func complete() {
        withAnimation(Theme.spring) { done = true }
        let i = index
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { [weak self] in
            guard let self, Shared.tutorial, self.index == i else { return }
            self.advance()
        }
    }

    private func advance() {
        withAnimation(Theme.spring) {
            index += 1
            done = false
            phase = .touch
            travel = 0
            muteTaps = 0
            stray = 0
        }
        offerPick()
    }

    // MARK: The empty spot

    /// On the pick step the list opens by itself, once the line under the pad has typed itself.
    private func offerPick() {
        guard !Model.dryRun, case .pick = current else { return }
        let i = index
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, Shared.tutorial, self.index == i, !self.done, !self.pickingApp else { return }
            self.openPick()
        }
    }

    /// The list of actions for the empty spot, hanging from its +.
    func openPick() {
        guard Shared.tutorial, !done, case .pick(let c) = current else { return }
        Log.write("walkthrough: opening the \(c.rawValue) list")
        NSApp.activate(ignoringOtherApps: true)
        let presets = Catalog.corner.filter { $0.id != "none" }.map { a in
            PopItem(title: a.name, symbol: a.symbol) { [weak self] in self?.pick(c, a.id) }
        }
        // Any app on this Mac: the same list the panel has, in this window.
        let app = PopItem(title: "Open app…", symbol: "arrow.up.forward.app") { [weak self] in
            guard let self, Shared.tutorial, !self.done, self.picking(c) else { return }
            self.panel?.makeKeyAndOrderFront(nil) // the search takes typing
            withAnimation(Theme.snappy) { self.pickingApp = true }
        }
        PopupMenu.show([PopItem(title: "\(c.place) · double-tap")] + [.separator] + presets + [app], under: pickAnchor.view)
    }

    func pick(_ c: Corner, _ id: String) {
        guard Shared.tutorial, !done, picking(c) else { return }
        Log.write("walkthrough: \(c.rawValue) set to \(Analytics.kind(id))")
        withAnimation(Theme.spring) { pickingApp = false; Model.shared.update { $0.corners[c.rawValue] = id } }
        complete()
    }

    /// Debug (--walkthrough-pick): go straight to the empty spot's step.
    func jumpToPick() {
        guard let i = steps.firstIndex(where: { if case .pick = $0 { true } else { false } }) else { return }
        index = i
        offerPick()
    }

    /// Not now: the spot stays empty and the walkthrough moves on.
    func later() {
        guard Shared.tutorial, !done, case .pick = current else { return }
        pickingApp = false
        advance()
    }
}

// MARK: - View

extension Edge {
    var side: String { self == .left ? "left" : "right" }
}

extension Tutorial {
    /// An action as it reads inside a sentence: lower case, but an app keeps its own name.
    static func say(_ action: String) -> String {
        Actions.appName(action).map { "open \($0)" } ?? Catalog.info(action, in: Catalog.corner).name.lowercased()
    }
}

/// One line, and the pad under it. The line is on top so a list that drops down from the pad never covers it.
struct TutorialView: View {
    @EnvironmentObject var t: Tutorial
    @EnvironmentObject var m: Model
    static let width: CGFloat = 430

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Typed(text: line)
                    .font(.system(size: 18, weight: .regular, design: .serif))
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if t.current != .finale {
                    HStack(spacing: 5) {
                        ForEach(t.steps.indices, id: \.self) { i in
                            Circle().fill(i == t.index ? N.red : (i < t.index ? N.ink : N.faint)).frame(width: 5, height: 5)
                        }
                    }
                }
                if t.current == .finale {
                    InvertButton("DONE →") { t.finish(skipped: false) }
                } else if case .pick = t.current {
                    if !t.done { TextButton("LATER") { t.later() }.padding(.trailing, -8) }
                } else {
                    TextButton("SKIP") { t.finish(skipped: true) }.padding(.trailing, -8)
                }
            }
            .frame(height: 26)
            .padding(.horizontal, 8)
            TutorialPad().frame(height: 236)
        }
        .padding(12)
        .frame(width: Self.width)
        .background(N.paper)
        .overlay {
            if t.pickingApp, case .pick(let c) = t.current {
                AppList(corner: c, compact: true, onPick: { t.pick(c, $0) }, onBack: { withAnimation(Theme.snappy) { t.pickingApp = false } })
                    .background(N.paper).transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(N.ink.opacity(0.12), lineWidth: 1))
        .foregroundStyle(N.ink)
        .focusEffectDisabled()
    }

    /// The one thing to do next.
    var line: String {
        switch t.current {
        case .slide(let e, let kind):
            if t.done { return "That's \(Catalog.info(kind, in: Catalog.edge).name.lowercased())." }
            switch t.phase {
            case .touch: return "Touch the \(e.side) edge of your trackpad."
            case .down: return "Nice. Now slide down."
            case .up: return "Now slide back up."
            }
        case .corner(_, "mute"):
            if t.done { return "That's mute." }
            if t.muteTaps == 0 { return "Double-tap this corner." }
            return t.muted ? "Muted. Double-tap again." : "Sound's on. Double-tap again."
        case .corner(let c, "micMute"):
            if t.done { return "That's mute mic." }
            if t.muteTaps == 0 { return c.isMid ? "Double-tap the middle of this edge." : "Double-tap this corner." }
            return t.micMuted ? "Mic's off. Double-tap again." : "Mic's on. Double-tap again."
        case .corner(let c, let action):
            if t.done { return "That's \(Catalog.info(action, in: Catalog.corner).name.lowercased())." }
            return c.isMid ? "Double-tap the middle of this edge." : "Double-tap this corner."
        case .pick(let c):
            if t.done { return "Yours now: \(Tutorial.say(m.config.corners[c.rawValue] ?? "none"))." }
            return "This spot is yours. Pick what it does."
        case .finale:
            let cfg = Settings.config
            let names = t.rest.map { Tutorial.say(cfg.corners[$0.rawValue] ?? "none") }
            switch names.count {
            case 0: return "That's everything."
            case 1: return "\(names[0].prefix(1).uppercased() + names[0].dropFirst()) is here too."
            default:
                let list = names.dropLast().joined(separator: ", ") + " and " + names.last!
                return "\(list.prefix(1).uppercased() + list.dropFirst()) are here too."
            }
        }
    }
}

/// Text that types itself out whenever it changes, so the eye goes to the new instruction.
/// The letters still to come are laid out but clear, so nothing shifts or rescales while it types.
struct Typed: View {
    let text: String
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var count = 0
    @State private var typing = ""

    var body: some View {
        let n = still ? text.count : (typing == text ? min(count, text.count) : 0)
        let chars = Array(text)
        let done = String(chars.prefix(max(0, n - 1)))
        let head = n > 0 ? String(chars[n - 1]) : ""
        let rest = String(chars.dropFirst(n))
        return (Text(done) + Text(head).foregroundColor(n < chars.count ? N.red : N.ink) + Text(rest).foregroundColor(.clear))
            .task(id: text) {
                typing = text
                count = 0
                for i in 1...max(1, text.count) {
                    try? await Task.sleep(for: .milliseconds(i == 1 ? 120 : 22)) // a breath, then about 45 letters a second
                    if Task.isCancelled { return }
                    count = i
                }
            }
    }
}

/// The trackpad with the zones at their real sizes.
struct TutorialPad: View {
    @EnvironmentObject var t: Tutorial
    @EnvironmentObject var m: Model
    @Environment(\.accessibilityReduceMotion) var still
    static let inset: CGFloat = 8

    var body: some View {
        GeometryReader { g in
            let W = g.size.width, H = g.size.height, k = Self.inset
            let ew = max(34, W * m.config.edgeWidth)
            let cw = max(58, W * m.config.cornerSize), ch = max(52, H * min(0.45, m.config.cornerSize * 1.5))
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous).fill(N.ink.opacity(0.03))
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(N.ink.opacity(0.45), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [0.01, 6.5]))

                ForEach([Edge.left, .right], id: \.self) { e in
                    edge(e, height: H - 2 * k)
                        .frame(width: ew, height: H - 2 * k)
                        .modifier(Shake(animatableData: t.zone(e) == .target ? CGFloat(t.wrong) : 0))
                        .position(x: e == .left ? k + ew / 2 : W - k - ew / 2, y: H / 2)
                }

                ForEach(Corner.four, id: \.self) { c in
                    let z = t.zone(c)
                    if z == .target || z == .done {
                        corner(z)
                            .frame(width: cw, height: ch)
                            .modifier(Shake(animatableData: z == .target ? CGFloat(t.wrong) : 0))
                            .position(x: c.trailing ? W - k - cw / 2 : k + cw / 2,
                                      y: c == .topLeft || c == .topRight ? k + ch / 2 : H - k - ch / 2)
                            .transition(.opacity.combined(with: .scale(scale: 0.8)))
                    }
                    if let p = pill(c) {
                        p.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: c.alignment)
                            .padding(.horizontal, k + max(ew, cw) + 8)
                            .padding(.vertical, k + (ch - 26) / 2)
                            .transition(.opacity)
                    }
                }

                // The middle of each side edge: a spot to double-tap, or the empty one to fill.
                let mh = max(60, H * CGFloat(Engine.midHalf) * 2)
                ForEach([Corner.midLeft, .midRight], id: \.self) { c in
                    let z = t.zone(c)
                    if !t.picking(c), z == .target || z == .done {
                        corner(z)
                            .frame(width: cw, height: mh)
                            .modifier(Shake(animatableData: z == .target ? CGFloat(t.wrong) : 0))
                            .position(x: c.trailing ? W - k - cw / 2 : k + cw / 2, y: H / 2)
                            .transition(.opacity.combined(with: .scale(scale: 0.8)))
                    }
                    if t.picking(c), !t.done {
                        let off: CGFloat = k + max(ew, cw) + 23
                        plusButton.position(x: c.trailing ? W - off : off, y: H / 2)
                            .transition(.opacity.combined(with: .scale(scale: 0.6)))
                    }
                    if let p = pill(c) {
                        p.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: c.alignment)
                            .padding(.horizontal, k + max(ew, cw) + 8)
                            .transition(.opacity)
                    }
                }

                centre

                if !t.done, case .slide(let e, _) = t.current, t.phase != .touch {
                    SlideCue(down: t.phase == .down, progress: t.travel)
                        .frame(width: 18, height: H * 0.5)
                        .position(x: e == .left ? k + ew + 18 : W - k - ew - 18, y: H / 2)
                        .transition(.opacity)
                }
                if !t.done, let at = guide(W: W, H: H, ew: ew, cw: cw, ch: ch) {
                    Guide(at: at.point, move: at.move, still: still).environmentObject(t.fingers)
                        .id("\(t.index) \(t.phase)")
                }
                FingerDots(size: g.size).environmentObject(t.fingers)
            }
            .animation(Theme.spring, value: t.wrong)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    /// The middle of the pad: the live dial for the level this step changes.
    @ViewBuilder var centre: some View {
        if let d = dial {
            VStack(spacing: 8) {
                ZStack {
                    Circle().fill(N.well)
                    Circle().strokeBorder(N.ink.opacity(t.done ? 0.12 : 0.4), lineWidth: 1)
                    // No animation on purpose: the dots follow the finger frame by frame.
                    DotMatrix(level: d.level, text: "\(Int((d.level * 100).rounded()))", glow: !t.done, radial: d.radial)
                        .padding(8)
                }
                .frame(width: 116, height: 116)
                Text("\(d.title) \(Int((d.level * 100).rounded()))").monospacedDigit()
                    .font(N.mono(9.5, .medium)).tracking(1.1).foregroundStyle(N.dim)
            }
            .transition(.opacity.combined(with: .scale(scale: 0.92)))
            .id(d.radial)
        } else if case .corner(let c, "micMute") = t.current {
            // The microphone, live: it turns red and slashed the moment the double-tap mutes it.
            VStack(spacing: 8) {
                ZStack {
                    Circle().fill(N.well)
                    Circle().strokeBorder(t.micMuted ? N.red : N.ink.opacity(t.done ? 0.12 : 0.4), lineWidth: t.micMuted ? 1.6 : 1)
                    Image(systemName: t.micMuted ? "mic.slash.fill" : "mic.fill")
                        .font(.system(size: 34, weight: .medium))
                        .foregroundStyle(t.micMuted ? N.red : N.ink)
                        .contentTransition(.symbolEffect(.replace))
                }
                .frame(width: 92, height: 92)
                Text(t.micMuted ? "MIC MUTED" : "MIC ON")
                    .font(N.mono(9.5, .medium)).tracking(1.1).foregroundStyle(t.micMuted ? N.red : N.dim)
            }
            .offset(x: c.isMid ? (c.trailing ? -36 : 36) : 0) // clear of the label beside a middle spot
            .transition(.opacity.combined(with: .scale(scale: 0.92)))
        }
    }

    /// The empty spot's +: opens the list of actions.
    var plusButton: some View {
        Button { t.openPick() } label: {
            Image(systemName: "plus").font(.system(size: 11, weight: .bold)).foregroundStyle(N.ink)
                .frame(width: 30, height: 30)
                .background(Circle().fill(N.ink.opacity(0.08)))
                .overlay {
                    Circle().strokeBorder(N.red, lineWidth: 1.6)
                        .phaseAnimator([1.0, 0.35]) { v, p in v.opacity(still ? 1 : p) } animation: { _ in .easeInOut(duration: 0.8) }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .background(MenuAnchorView(anchor: t.pickAnchor))
        .modifier(Shake(animatableData: CGFloat(t.wrong)))
    }

    var dial: (title: String, level: Double, radial: Bool)? {
        switch t.current {
        case .slide(_, "brightness"): ("BRIGHTNESS", m.brightness, true)
        case .slide(_, "volume"): (m.muted ? "MUTED" : "VOLUME", m.muted ? 0 : m.volume, false)
        case .corner(_, "mute"): (t.muted ? "MUTED" : "VOLUME", t.muted ? 0 : m.volume, false)
        default: nil
        }
    }

    /// Where the ghost finger shows the gesture for this step, and how it moves.
    func guide(W: CGFloat, H: CGFloat, ew: CGFloat, cw: CGFloat, ch: CGFloat) -> (point: CGPoint, move: Guide.Move)? {
        let k = Self.inset
        switch t.current {
        case .slide(let e, _):
            let x = e == .left ? k + ew / 2 : W - k - ew / 2
            switch t.phase {
            case .touch: return (CGPoint(x: x, y: H * 0.3), .press)
            case .down: return (CGPoint(x: x, y: H * 0.3), .slide(to: H * 0.72))
            case .up: return (CGPoint(x: x, y: H * 0.72), .slide(to: H * 0.3))
            }
        case .corner(let c, _):
            return (CGPoint(x: c.trailing ? W - k - cw / 2 : k + cw / 2,
                            y: c.isMid ? H / 2 : (c == .topLeft || c == .topRight ? k + ch / 2 : H - k - ch / 2)), .doubleTap)
        case .pick, .finale: return nil
        }
    }

    func level(_ kind: String) -> Double { kind == "brightness" ? m.brightness : (m.muted ? 0 : m.volume) }

    func edge(_ e: Edge, height: CGFloat) -> some View {
        let kind = e == .left ? m.config.leftEdge : m.config.rightEdge
        let info = Catalog.info(kind, in: Catalog.edge)
        let z = kind == "none" ? Tutorial.Zone.idle : (t.current == .finale ? .past : t.zone(e))
        let lit = z == .target || z == .done
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return ZStack(alignment: .bottom) {
            shape.fill(z == .target ? N.red.opacity(0.1) : N.ink.opacity(z == .idle ? 0.03 : 0.06))
            if lit {
                // The strip is its own meter: it fills to the real level as the finger moves.
                Rectangle().fill(z == .done ? N.ink.opacity(0.22) : N.red.opacity(0.6))
                    .frame(height: max(0, height * level(kind)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(shape)
        .overlay {
            // An overlay, so the sideways label cannot widen the strip past the real edge width.
            if z != .idle {
                HStack(spacing: 6) {
                    Image(systemName: z == .done ? "checkmark" : info.symbol).font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(e == .left ? 90 : -90))
                    Text(info.name.uppercased()).font(N.mono(9.5, .medium)).tracking(1.2)
                }
                .foregroundStyle(lit ? N.ink : N.dim)
                .fixedSize()
                .rotationEffect(.degrees(e == .left ? -90 : 90))
            }
        }
        .overlay {
            if z == .target {
                shape.strokeBorder(N.red, lineWidth: 1.6)
                    .phaseAnimator([1.0, 0.35]) { v, p in v.opacity(still ? 1 : p) } animation: { _ in .easeInOut(duration: 0.8) }
            }
        }
        .animation(Theme.spring, value: z == .done)
    }

    func corner(_ z: Tutorial.Zone) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return ZStack {
            shape.fill(z == .done ? N.red : N.red.opacity(0.14))
            if z == .done {
                Image(systemName: "checkmark").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                    .transition(.scale(scale: 0.3).combined(with: .opacity))
            } else {
                shape.strokeBorder(N.red, lineWidth: 1.6)
                    .phaseAnimator([1.0, 0.35]) { v, p in v.opacity(still ? 1 : p) } animation: { _ in .easeInOut(duration: 0.8) }
            }
        }
    }

    /// The corner's label: strong while it is the one to tap or new on the last screen, quiet once learned.
    func pill(_ c: Corner) -> AnyView? {
        let action = m.config.corners[c.rawValue] ?? "none"
        guard action != "none" else { return nil }
        let z = t.zone(c)
        let fresh = t.current == .finale && t.rest.contains(c)
        guard z != .idle || fresh else { return nil }
        let strong = z == .target || z == .done || fresh
        let app = AppRef.find(action), icon = app?.url.map { AppRef.icon($0.path) }
        let name = HStack(spacing: 4) {
            if let icon { Image(nsImage: icon).resizable().interpolation(.high).frame(width: 13, height: 13) }
            Text((app?.name ?? Catalog.info(action, in: Catalog.corner).name).uppercased())
        }
        return AnyView(HStack(spacing: 5) {
            if c.trailing { name }
            Image(systemName: c.arrow).font(.system(size: 8, weight: .bold)).opacity(0.6)
            if !c.trailing { name }
        }
        .font(N.mono(9.5, .medium)).tracking(0.6).lineLimit(1)
        .foregroundStyle(strong ? N.paper : N.dim)
        .padding(.horizontal, 9).frame(height: 24)
        .background(Capsule().fill(strong ? N.ink : N.ink.opacity(0.07))))
    }
}

/// A ghost finger that acts out the gesture until a real finger lands.
struct Guide: View {
    enum Move: Equatable { case press, doubleTap, slide(to: CGFloat) }
    @EnvironmentObject var fingers: Fingers
    let at: CGPoint
    let move: Move
    let still: Bool

    var dot: some View {
        Circle().fill(N.ink.opacity(0.14))
            .overlay(Circle().strokeBorder(N.ink.opacity(0.55), lineWidth: 1.2))
            .frame(width: 30, height: 30)
    }

    var body: some View {
        if fingers.points.isEmpty {
            Group {
                if still {
                    dot.position(at)
                } else {
                    switch move {
                    case .press:
                        // A ring that breathes out from where the finger should land.
                        ZStack {
                            Circle().strokeBorder(N.red, lineWidth: 1.5).frame(width: 30, height: 30)
                                .phaseAnimator([false, true]) { v, on in v.scaleEffect(on ? 1.8 : 1).opacity(on ? 0 : 0.9) }
                                    animation: { on in on ? .easeOut(duration: 1.1) : .linear(duration: 0.01) }
                            dot
                        }
                        .position(at)
                    case .slide(let to):
                        // One way only, then it starts over: the direction is the message.
                        dot.phaseAnimator([false, true]) { v, on in v.position(x: at.x, y: on ? to : at.y).opacity(on ? 0.25 : 1) }
                            animation: { on in on ? .easeInOut(duration: 1.0).delay(0.25) : .linear(duration: 0.01) }
                    case .doubleTap:
                        // Two quick presses, then a breath.
                        dot.phaseAnimator([0, 1, 2, 3, 4]) { v, p in v.scaleEffect(p == 1 || p == 3 ? 0.68 : 1) }
                            animation: { p in p == 0 ? .easeInOut(duration: 0.9) : .easeInOut(duration: 0.12) }
                            .position(at)
                    }
                }
            }
            .transition(.opacity)
            .allowsHitTesting(false)
        }
    }
}

/// Beside the edge while sliding: which way, and how far there is left to go.
struct SlideCue: View {
    let down: Bool
    let progress: Double

    var body: some View {
        GeometryReader { g in
            let h = g.size.height - 16
            VStack(spacing: 4) {
                if !down { arrow }
                ZStack(alignment: down ? .top : .bottom) {
                    Capsule().fill(N.ink.opacity(0.14))
                    Capsule().fill(N.red).frame(height: max(4, h * progress))
                }
                .frame(width: 4, height: h)
                if down { arrow }
            }
            .frame(maxWidth: .infinity)
        }
    }

    var arrow: some View {
        Image(systemName: down ? "chevron.down" : "chevron.up").font(.system(size: 9, weight: .bold))
            .foregroundStyle(N.red)
            .frame(height: 12)
    }
}

struct FingerDots: View {
    @EnvironmentObject var fingers: Fingers
    let size: CGSize
    var body: some View {
        ZStack {
            ForEach(fingers.points.indices, id: \.self) { i in
                let p = fingers.points[i]
                Circle().fill(N.ink.opacity(0.92))
                    .frame(width: 30, height: 30)
                    .shadow(color: N.ink.opacity(0.35), radius: 8)
                    .position(x: p.x * size.width, y: (1 - p.y) * size.height)
            }
        }
        .allowsHitTesting(false)
    }
}

/// A quick sideways shake: "not here".
struct Shake: GeometryEffect {
    var animatableData: CGFloat
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 5 * sin(animatableData * .pi * 4), y: 0))
    }
}
