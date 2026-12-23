// Nook — the app wheel: a spot's double-tap opens a dial in the middle of the screen holding up to four apps.
import Cocoa
import SwiftUI

// MARK: - The stored action

/// Up to four apps on one spot, one per direction. In the config it is "wheel:" and the four slots in the order
/// up, right, down, left, with a bar between them: each slot is empty or the action that opens the app alone
/// ("app:" and its identifier, or "open:" and a path), so a wheel reads as
/// `wheel:app:com.apple.calculator|app:com.apple.Safari||open:/Applications/Some.app`.
/// A bar or a percent sign inside a path is written %7C and %25; nothing else is changed.
struct Wheel: Equatable {
    static let prefix = "wheel:"

    enum Slot: Int, CaseIterable {
        case up, right, down, left // clockwise from the top: the order they are stored, counted and shown in
        var name: String { ["up", "right", "down", "left"][rawValue] }
        init?(name: String) {
            guard let s = Slot.allCases.first(where: { $0.name == name.lowercased() }) else { return nil }
            self = s
        }
        /// Clockwise from straight up.
        var degrees: Double { Double(rawValue) * 90 }
        /// On screen, with up as +y.
        var unit: CGPoint { [CGPoint(x: 0, y: 1), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: -1), CGPoint(x: -1, y: 0)][rawValue] }
    }

    private(set) var apps: [String?] = [nil, nil, nil, nil]

    init() {}
    /// Anything that is not an app (a preset, a link, a shell command written in by hand) leaves its slot empty.
    init(_ apps: [String?]) {
        for (i, a) in apps.prefix(4).enumerated() { self.apps[i] = a.flatMap { AppRef.isApp($0) ? $0 : nil } }
    }
    /// Nil for every action that is not a wheel.
    init?(action: String) {
        guard action.hasPrefix(Wheel.prefix) else { return nil }
        let parts = action.dropFirst(Wheel.prefix.count).split(separator: "|", omittingEmptySubsequences: false)
        self.init(parts.map { Wheel.unescape(String($0)) })
    }

    var action: String { Wheel.prefix + apps.map { Wheel.escape($0 ?? "") }.joined(separator: "|") }

    subscript(_ s: Slot) -> String? {
        get { apps[s.rawValue] }
        set { apps[s.rawValue] = newValue.flatMap { AppRef.isApp($0) ? $0 : nil } }
    }

    /// The slots that hold an app, clockwise from up.
    var filled: [Slot] { Slot.allCases.filter { apps[$0.rawValue] != nil } }
    var isEmpty: Bool { filled.isEmpty }
    /// Where the dial points as it opens.
    var first: Slot? { filled.first }
    /// "02 / 04": the slot's place among the filled ones, and how many there are.
    func index(of s: Slot) -> String {
        let f = filled
        return String(format: "%02d / %02d", (f.firstIndex(of: s) ?? -1) + 1, f.count)
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "%", with: "%25").replacingOccurrences(of: "|", with: "%7C")
    }
    private static func unescape(_ s: String) -> String {
        var out = "", rest = Substring(s)
        while let i = rest.firstIndex(of: "%") {
            out += rest[..<i]
            let code = rest[i...].prefix(3).uppercased()
            if code == "%7C" || code == "%25" {
                out += code == "%7C" ? "|" : "%"
                rest = rest[rest.index(i, offsetBy: 3)...]
            } else { // a percent sign written in by hand stays one
                out += "%"
                rest = rest[rest.index(after: i)...]
            }
        }
        return out + rest
    }

    // The dial's measures, in points, from its centre. It is small on purpose: four logos in a ring, and out of the way.
    static let side: CGFloat = 152   // the disc
    static let ring: CGFloat = 67    // the ring of dots
    static let orbit: CGFloat = 40   // the apps
    static let icon: CGFloat = 30    // an app; the pointed one is `iconOn`
    static let iconOn: CGFloat = 36
    static let reach: CGFloat = 20   // how near an app the pointer has to be
    /// The room the pointed app's name has under the dial on its page in the panel.
    static let nameWidth: CGFloat = 180

    /// The slot whose app is under a point given from the dial's centre, up as +y. Nil between the apps.
    static func slot(at p: CGPoint) -> Slot? {
        Slot.allCases.first { hypot(p.x - $0.unit.x * orbit, p.y - $0.unit.y * orbit) <= reach }
    }

    /// The angle to turn to for `slot`, the short way round from `from`. The angle keeps counting past a full turn,
    /// so going from left to up moves a quarter on and not three quarters back.
    static func turn(_ from: Double, to slot: Slot) -> Double {
        var d = (slot.degrees - from).truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 }
        if d < -180 { d += 360 }
        return from + d
    }
}

// MARK: - What the dial does with each input

/// The dial's rules, without a window or a clock: the dial on screen, the dry run and the tests all ask this.
struct WheelSession {
    let wheel: Wheel
    private(set) var pointed: Wheel.Slot?
    private(set) var slid = false // a slide has pointed at an app: lifting the finger opens it
    /// An arrow key points first and opens a beat later, so the dial is seen to move.
    static let beat = 0.18

    enum Input: Equatable {
        case arrow(Wheel.Slot), confirm, cancel   // keys: an arrow, Return or Space, Esc
        case hover(Wheel.Slot), click(Wheel.Slot?) // the pointer over an app, a click on one (nil: on the disc, between them)
        case slide(Wheel.Slot), lift              // a finger travelling that way, and coming off
    }
    enum Step: Equatable {
        case nothing
        case point(Wheel.Slot)
        case open(Wheel.Slot, after: Double) // point there, then open its app
        case close
    }

    init(_ wheel: Wheel) { self.wheel = wheel; pointed = wheel.first }

    /// The key codes the dial takes for itself. Any other key goes on to the app in front.
    static func input(key: Int64) -> Input? {
        switch key {
        case 126: .arrow(.up)
        case 124: .arrow(.right)
        case 125: .arrow(.down)
        case 123: .arrow(.left)
        case 36, 76, 49: .confirm // Return, Enter, Space
        case 53: .cancel
        default: nil
        }
    }

    mutating func take(_ input: Input) -> Step {
        switch input {
        case .arrow(let s):
            guard wheel[s] != nil else { return .nothing } // an empty slot: the key is taken and does nothing
            pointed = s
            return .open(s, after: WheelSession.beat)
        case .confirm:
            return pointed.map { .open($0, after: 0) } ?? .nothing
        case .cancel:
            return .close
        case .hover(let s):
            guard wheel[s] != nil, s != pointed else { return .nothing }
            pointed = s
            return .point(s)
        case .click(let s):
            guard let s, wheel[s] != nil else { return .nothing }
            pointed = s
            return .open(s, after: 0)
        case .slide(let s):
            guard wheel[s] != nil else { return .nothing }
            slid = true
            guard s != pointed else { return .nothing }
            pointed = s
            return .point(s)
        case .lift:
            guard slid, let p = pointed else { return .nothing }
            return .open(p, after: 0)
        }
    }
}

// MARK: - Slide to pick (its own piece: see WheelSlide.enabled)

/// Which way one finger is travelling across the trackpad, for picking from the dial without the keys.
/// It works like a small joystick: the finger's start is the middle, and the direction is the way it has gone from
/// there once it is clearly along one axis. The middle follows the finger on a short leash, so turning round or
/// turning a corner changes the direction after about a centimetre, wherever on the pad the finger has got to.
struct SlidePick {
    static let aspect: Float = 1.5   // the pad is about half as wide again as it is tall: both axes in pad heights
    static let engage: Float = 0.12  // travel before a slide counts: about a centimetre
    static let leash: Float = 0.12   // the furthest the middle trails behind the finger
    static let again: Float = 0.07   // once sliding, the travel from the middle a change of direction needs
    static let lead: Float = 1.4     // one axis has to beat the other by this much: a diagonal is not a direction

    private var ox: Float, oy: Float
    private(set) var direction: Wheel.Slot?

    init(x: Float, y: Float) { ox = x; oy = y }

    /// The finger is now at (x, y), 0…1 across and up the pad. Returns the direction so far; nil until it is clear.
    mutating func move(x: Float, y: Float) -> Wheel.Slot? {
        var dx = (x - ox) * SlidePick.aspect, dy = y - oy
        let d = hypot(dx, dy)
        if d > SlidePick.leash {
            let k = (d - SlidePick.leash) / d
            ox += (x - ox) * k; oy += (y - oy) * k
            dx *= 1 - k; dy *= 1 - k
        }
        guard hypot(dx, dy) >= (direction == nil ? SlidePick.engage : SlidePick.again) - 0.0001 else { return direction }
        let ax = abs(dx), ay = abs(dy)
        if ax >= ay * SlidePick.lead { direction = dx > 0 ? .right : .left }
        else if ay >= ax * SlidePick.lead { direction = dy > 0 ? .up : .down }
        return direction
    }
}

/// Feeds the dial from the raw touches, on the touch thread. A finger that goes down within `window` of the dial
/// opening and travels is a slide: it points live, and lifting opens the pointed app. A finger that goes down later
/// is ordinary pointer use and is left alone. While a slide is on, the pointer is held where it was, the same way an
/// edge slide holds it.
enum WheelSlide {
    /// Off: the dial is picked with the keys and the pointer only, and touches are never looked at.
    static let enabled = true
    static let window = 1.2

    /// Holds the pointer still (a point) and lets it go (nil). Tests swap it, so they never touch the real pointer.
    nonisolated(unsafe) static var pin: (CGPoint?) -> Void = { p in
        if let p { Shared.sliding = true; EventTap.pin(at: p) } else { Shared.sliding = false; EventTap.unpin() }
    }

    /// How the dial hears of it, on the main thread. Tests swap it to hear at once.
    nonisolated(unsafe) static var onMain: (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var seen: [Int: Set<Int32>] = [:] // the fingers down in each trackpad's last frame
    nonisolated(unsafe) private static var run: (device: Int, finger: Int32, pick: SlidePick, anchor: CGPoint?, pinned: Bool)?

    static func frame(_ touches: [Touch], device: Int, at t: Double) {
        guard enabled else { return }
        lock.lock()
        let tell = read(touches, device: device, at: t)
        lock.unlock()
        if let tell { onMain(tell) } // once the lock is free: the dial may close and call release()
    }

    /// One frame of touches. Returns what the dial should be told, if anything. Lock held.
    private static func read(_ touches: [Touch], device: Int, at t: Double) -> (() -> Void)? {
        let before = seen[device] ?? []
        seen[device] = Set(touches.map(\.id))
        guard let dial = Shared.dial else { drop(); return nil }
        if var r = run {
            guard r.device == device else { return nil }
            if touches.count == 1, touches[0].id == r.finger {
                let was = r.pick.direction
                let dir = r.pick.move(x: touches[0].x, y: touches[0].y)
                if was == nil, dir != nil, let a = r.anchor { pin(a); r.pinned = true }
                run = r
                if let dir, dir != was { return { WheelDial.shared.slide(dir) } }
                return nil
            }
            // Off the pad: the slide is done. A second finger: it was never a slide, and nothing opens.
            let slid = r.pick.direction != nil
            drop()
            return touches.isEmpty && slid ? { WheelDial.shared.slideLifted() } : nil
        }
        // One finger, new in this frame, soon enough after the dial opened.
        if touches.count == 1, let tc = touches.first, !before.contains(tc.id), t >= dial.at, t - dial.at <= window {
            run = (device, tc.id, SlidePick(x: tc.x, y: tc.y), CGEvent(source: nil)?.location, false)
        }
        return nil
    }

    private static func drop() { // lock held
        guard let r = run else { return }
        run = nil
        if r.pinned { pin(nil) }
    }

    /// The dial has gone, whatever the finger is doing: the pointer is let go at once.
    static func release() { lock.lock(); drop(); lock.unlock() }
}

// MARK: - Dot-matrix capitals

/// A 5×7 dot font for the pointed app's name on the wheel's page. No font file: the letters are spelled out here, and a
/// character that is not (another script, a rare sign) is drawn small with the system font and read back as dots.
enum DotCaps {
    static let glyphs: [Character: [String]] = [
        "A": [".###.", "#...#", "#...#", "#####", "#...#", "#...#", "#...#"],
        "B": ["####.", "#...#", "#...#", "####.", "#...#", "#...#", "####."],
        "C": [".###.", "#...#", "#....", "#....", "#....", "#...#", ".###."],
        "D": ["####.", "#...#", "#...#", "#...#", "#...#", "#...#", "####."],
        "E": ["#####", "#....", "#....", "####.", "#....", "#....", "#####"],
        "F": ["#####", "#....", "#....", "####.", "#....", "#....", "#...."],
        "G": [".###.", "#...#", "#....", "#.###", "#...#", "#...#", ".###."],
        "H": ["#...#", "#...#", "#...#", "#####", "#...#", "#...#", "#...#"],
        "I": ["###", ".#.", ".#.", ".#.", ".#.", ".#.", "###"],
        "J": ["..###", "...#.", "...#.", "...#.", "...#.", "#..#.", ".##.."],
        "K": ["#...#", "#..#.", "#.#..", "##...", "#.#..", "#..#.", "#...#"],
        "L": ["#....", "#....", "#....", "#....", "#....", "#....", "#####"],
        "M": ["#...#", "##.##", "#.#.#", "#.#.#", "#...#", "#...#", "#...#"],
        "N": ["#...#", "#...#", "##..#", "#.#.#", "#..##", "#...#", "#...#"],
        "O": [".###.", "#...#", "#...#", "#...#", "#...#", "#...#", ".###."],
        "P": ["####.", "#...#", "#...#", "####.", "#....", "#....", "#...."],
        "Q": [".###.", "#...#", "#...#", "#...#", "#.#.#", "#..#.", ".##.#"],
        "R": ["####.", "#...#", "#...#", "####.", "#.#..", "#..#.", "#...#"],
        "S": [".####", "#....", "#....", ".###.", "....#", "....#", "####."],
        "T": ["#####", "..#..", "..#..", "..#..", "..#..", "..#..", "..#.."],
        "U": ["#...#", "#...#", "#...#", "#...#", "#...#", "#...#", ".###."],
        "V": ["#...#", "#...#", "#...#", "#...#", "#...#", ".#.#.", "..#.."],
        "W": ["#...#", "#...#", "#...#", "#.#.#", "#.#.#", "##.##", "#...#"],
        "X": ["#...#", "#...#", ".#.#.", "..#..", ".#.#.", "#...#", "#...#"],
        "Y": ["#...#", "#...#", ".#.#.", "..#..", "..#..", "..#..", "..#.."],
        "Z": ["#####", "....#", "...#.", "..#..", ".#...", "#....", "#####"],
        "0": [".###.", "#...#", "#..##", "#.#.#", "##..#", "#...#", ".###."],
        "1": [".#.", "##.", ".#.", ".#.", ".#.", ".#.", "###"],
        "2": [".###.", "#...#", "....#", "...#.", "..#..", ".#...", "#####"],
        "3": ["####.", "....#", "....#", ".###.", "....#", "....#", "####."],
        "4": ["...#.", "..##.", ".#.#.", "#..#.", "#####", "...#.", "...#."],
        "5": ["#####", "#....", "####.", "....#", "....#", "#...#", ".###."],
        "6": [".###.", "#....", "#....", "####.", "#...#", "#...#", ".###."],
        "7": ["#####", "....#", "...#.", "..#..", ".#...", ".#...", ".#..."],
        "8": [".###.", "#...#", "#...#", ".###.", "#...#", "#...#", ".###."],
        "9": [".###.", "#...#", "#...#", ".####", "....#", "....#", ".###."],
        " ": ["..", "..", "..", "..", "..", "..", ".."],
        ".": [".", ".", ".", ".", ".", ".", "#"],
        ",": ["..", "..", "..", "..", "..", ".#", "#."],
        "-": ["...", "...", "...", "###", "...", "...", "..."],
        "+": ["...", "...", ".#.", "###", ".#.", "...", "..."],
        "&": [".##..", "#..#.", "#.#..", ".#...", "#.#.#", "#..#.", ".##.#"],
        "'": ["#", "#", ".", ".", ".", ".", "."],
        ":": [".", "#", ".", ".", ".", "#", "."],
        "/": ["..#", "..#", ".#.", ".#.", ".#.", "#..", "#.."],
        "!": ["#", "#", "#", "#", "#", ".", "#"],
        "(": [".#", "#.", "#.", "#.", "#.", "#.", ".#"],
        ")": ["#.", ".#", ".#", ".#", ".#", ".#", "#."],
        "…": [".....", ".....", ".....", ".....", ".....", ".....", "#.#.#"],
    ]
    nonisolated(unsafe) private static var drawn: [Character: [String]] = [:] // main thread

    /// The seven rows of a character.
    static func rows(_ ch: Character) -> [String] {
        if let g = glyphs[ch] { return g }
        if let g = drawn[ch] { return g }
        let g = raster(ch)
        drawn[ch] = g
        return g
    }

    /// A character the font does not spell out: drawn with the system's mono font seven dots tall and read back.
    private static func raster(_ ch: Character) -> [String] {
        let blank = Array(repeating: "...", count: 7)
        let base = NSFont.monospacedSystemFont(ofSize: 10, weight: .bold)
        let font = NSFont.monospacedSystemFont(ofSize: 10 * 7 / max(base.capHeight, 1), weight: .bold) // capitals seven high
        let str = NSAttributedString(string: String(ch), attributes: [.font: font, .foregroundColor: NSColor.white])
        let w = min(max(Int(str.size().width.rounded(.up)), 3), 9), h = 7
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return blank }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        str.draw(at: CGPoint(x: 0, y: font.descender)) // the baseline on the bottom row
        NSGraphicsContext.restoreGraphicsState()
        guard let data = ctx.data else { return blank }
        let px = data.bindMemory(to: UInt8.self, capacity: w * h)
        var grid = (0..<h).map { r in (0..<w).map { c in px[r * w + c] > 96 } } // the first row in memory is the top one
        // Empty columns either side go: the gap between letters is added when the word is set.
        while let first = grid.first, !first.isEmpty, grid.allSatisfy({ !$0[0] }) { grid = grid.map { Array($0.dropFirst()) } }
        while let first = grid.first, !first.isEmpty, grid.allSatisfy({ !$0[$0.count - 1] }) { grid = grid.map { Array($0.dropLast()) } }
        guard let first = grid.first, !first.isEmpty else { return blank }
        return grid.map { String($0.map { $0 ? "#" : "." }) }
    }

    /// A name as it is written in dots: capitals, accents dropped (seven dots leave no room for them).
    static func caps(_ s: String) -> String {
        s.folding(options: .diacriticInsensitive, locale: nil).uppercased().trimmingCharacters(in: .whitespaces)
    }

    /// The lit dots (column, row) of a word, one empty column between letters, and how many columns it takes.
    static func cells(_ chars: [Character]) -> (dots: [(Int, Int)], cols: Int) {
        var dots: [(Int, Int)] = [], x = 0
        for ch in chars {
            let g = rows(ch)
            for (r, row) in g.enumerated() { for (c, cell) in row.enumerated() where cell == "#" { dots.append((x + c, r)) } }
            x += (g.first?.count ?? 0) + 1
        }
        return (dots, max(0, x - 1))
    }

    struct Fit { let dots: [(Int, Int)], cols: Int, pitch: CGFloat, text: String }
    /// Sets `name` within `width` points: the dots three points apart when it fits, closer when it does not, down
    /// to two; a name too long even then is cut and ends in an ellipsis.
    static func fit(_ name: String, width: CGFloat) -> Fit {
        let big: CGFloat = 3, small: CGFloat = 2
        var chars = Array(caps(name))
        var set = cells(chars)
        if CGFloat(set.cols) * small > width {
            while chars.count > 1 {
                chars.removeLast()
                while chars.last == " " { chars.removeLast() }
                set = cells(chars + ["…"])
                if CGFloat(set.cols) * small <= width { break }
            }
            chars.append("…")
        }
        // In quarter points, so the dots keep to the screen's own grid.
        let pitch = max(small, min(big, (width / CGFloat(max(set.cols, 1)) * 4).rounded(.down) / 4))
        return Fit(dots: set.dots, cols: set.cols, pitch: pitch, text: String(chars))
    }
}

/// A word in dots.
struct DotText: View {
    let text: String
    let width: CGFloat
    let color: Color
    var body: some View {
        let fit = DotCaps.fit(text, width: width)
        Canvas { ctx, _ in
            let p = fit.pitch, d = p * 0.74
            var path = Path()
            for (c, r) in fit.dots {
                path.addEllipse(in: CGRect(x: CGFloat(c) * p + (p - d) / 2, y: CGFloat(r) * p + (p - d) / 2, width: d, height: d))
            }
            ctx.fill(path, with: .color(color))
        }
        .frame(width: CGFloat(fit.cols) * fit.pitch, height: 7 * fit.pitch)
    }
}

// MARK: - The dial, drawn

/// The ring of sixty dots. The pointed direction lights eleven of them, and a red dot stands in for the one right
/// at that direction. `aim` and `reveal` are animated, so the arc travels round and the ring fills in as it opens.
struct WheelRing: View, Animatable {
    var aim: Double     // degrees clockwise from straight up
    var lit: Double     // 0 when nothing is pointed at
    var reveal: Double  // 0…1: the dots switch on clockwise from the top
    let ink: Color

    var animatableData: AnimatablePair<Double, AnimatablePair<Double, Double>> {
        get { AnimatablePair(aim, AnimatablePair(lit, reveal)) }
        set { aim = newValue.first; lit = newValue.second.first; reveal = newValue.second.second }
    }

    var body: some View {
        Canvas { ctx, size in
            let k = size.width / Wheel.side, c = CGPoint(x: size.width / 2, y: size.height / 2), r = Wheel.ring * k
            func at(_ deg: Double) -> CGPoint {
                let a = deg * .pi / 180
                return CGPoint(x: c.x + r * CGFloat(sin(a)), y: c.y - r * CGFloat(cos(a)))
            }
            func dot(_ p: CGPoint, _ d: CGFloat) -> Path { Path(ellipseIn: CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d)) }
            var dim = Path(), bright = Path()
            for i in 0..<60 where reveal >= 1 || Double(i) / 60 < reveal {
                let deg = Double(i) * 6
                var off = abs((deg - aim).truncatingRemainder(dividingBy: 360))
                if off > 180 { off = 360 - off }
                if lit > 0.5, off < 3 { continue } // the red dot stands here
                if lit > 0.5, off <= 30.5 { bright.addPath(dot(at(deg), 3 * k)) } else { dim.addPath(dot(at(deg), 2.5 * k)) }
            }
            ctx.fill(dim, with: .color(ink.opacity(0.2)))
            ctx.fill(bright, with: .color(ink))
            var turn = aim.truncatingRemainder(dividingBy: 360)
            if turn < 0 { turn += 360 }
            if lit > 0.5, reveal >= 1 || turn / 360 <= reveal { ctx.fill(dot(at(aim), 7 * k), with: .color(N.red)) }
        }
    }
}

/// The dial: a small disc, its ring and the four apps, and nothing else. The pointed app is in colour and a little
/// larger; the others are grey. On screen it is always dark, like the notch; in the panel it takes the panel's
/// colours, is drawn larger (`scale`) so it can be worked on, and an empty slot asks for an app.
struct WheelFace: View {
    @Environment(\.colorScheme) private var scheme
    let wheel: Wheel
    var pointed: Wheel.Slot?
    var aim: Double
    var shown = true      // false as it opens: the ring fills in and the apps grow into place
    var still = false     // Reduce Motion: it just appears
    var onScreen = true
    var scale: CGFloat = 1
    var editing = false   // in the panel: an empty slot is a dashed circle with a plus
    var hot: Wheel.Slot?  // in the panel: the slot under the pointer

    var ink: Color { onScreen || scheme == .dark ? .white : Color(white: 0.07) }

    var body: some View {
        ZStack {
            Circle().fill(onScreen ? Color(red: 11 / 255, green: 11 / 255, blue: 11 / 255) : N.well)
            Circle().strokeBorder(onScreen ? Color.white.opacity(0.14) : N.ink.opacity(0.12), lineWidth: 1)
            WheelRing(aim: aim, lit: pointed == nil ? 0 : 1, reveal: shown ? 1 : 0, ink: ink)
            ForEach(Wheel.Slot.allCases, id: \.self) { s in
                slot(s).offset(x: s.unit.x * Wheel.orbit * scale, y: -s.unit.y * Wheel.orbit * scale)
            }
        }
        .frame(width: Wheel.side * scale, height: Wheel.side * scale)
    }

    @ViewBuilder func slot(_ s: Wheel.Slot) -> some View {
        let on = s == pointed, side = (on ? Wheel.iconOn : Wheel.icon) * scale
        Group {
            if let action = wheel[s] {
                if let icon = AppRef.icon(for: action, px: 128), let grey = AppRef.icon(for: action, px: 128, grey: true) {
                    // Every app but the pointed one steps back: grey and dim. The grey is its own picture, so it
                    // looks the same in a snapshot as on screen.
                    ZStack {
                        Image(nsImage: grey).resizable().interpolation(.high).opacity(on ? 0 : 0.6)
                        Image(nsImage: icon).resizable().interpolation(.high).opacity(on ? 1 : 0)
                    }
                } else {
                    // The app has gone from this Mac: the same dashed mark a spot wears.
                    Image(systemName: "questionmark.app.dashed").resizable().scaledToFit()
                        .fontWeight(.light).padding(side * 0.13).foregroundStyle(ink.opacity(on ? 0.9 : 0.45))
                }
            } else if editing {
                VStack(spacing: 3) {
                    ZStack {
                        Circle().strokeBorder(ink.opacity(hot == s ? 0.95 : 0.4), style: StrokeStyle(lineWidth: 1.2, lineCap: .round, dash: [2.5, 3.6]))
                        Image(systemName: "plus").font(.system(size: 10, weight: .bold)).foregroundStyle(ink.opacity(hot == s ? 1 : 0.7))
                    }
                    .frame(width: 34, height: 34)
                    Text("ADD APP").font(N.mono(7.5, .medium)).tracking(0.8).foregroundStyle(ink.opacity(hot == s ? 0.95 : 0.45)).fixedSize()
                }
            }
        }
        .frame(width: side, height: side)
        .scaleEffect(shown ? 1 : 0.5).opacity(shown ? 1 : 0)
        .animation(still ? nil : .spring(response: 0.32, dampingFraction: 0.68).delay(0.04 + 0.03 * Double(s.rawValue)), value: shown)
    }
}

// MARK: - The dial on screen

final class WheelDialState: ObservableObject {
    @Published var wheel = Wheel()
    @Published var pointed: Wheel.Slot?
    @Published var aim = 0.0
    @Published var shown = false
    @Published var still = false
}

struct WheelDialView: View {
    @ObservedObject var s: WheelDialState
    var body: some View {
        WheelFace(wheel: s.wheel, pointed: s.pointed, aim: s.aim, shown: s.shown, still: s.still)
            .contentShape(Circle())
            .gesture(SpatialTapGesture().onEnded { tap in
                // From the centre, up as +y.
                WheelDial.shared.click(CGPoint(x: tap.location.x - Wheel.side / 2, y: Wheel.side / 2 - tap.location.y))
            })
            .environment(\.colorScheme, .dark)
    }
}

/// The dial's window and its hold on the keyboard. It sits in the middle of the screen the pointer is on, over
/// every Space and full-screen app, and never takes the focus: the app in front stays in front. The arrow keys,
/// Return, Space and Esc reach it through Nook's event tap, which keeps them from that app only while the dial is
/// up. Main thread only.
final class WheelDial {
    static let shared = WheelDial()
    /// Dry runs and tests: the same dial, with no window.
    nonisolated(unsafe) static var headless = false
    /// Snapshots, dry runs and tests: no tick from the trackpad.
    nonisolated(unsafe) static var quiet = false
    /// Snapshots: a click or an app switch made meanwhile by the person at this Mac does not close it.
    nonisolated(unsafe) static var posing = false
    /// How long it waits for a key, the pointer or a slide before it goes by itself.
    static let patience = 8.0
    /// How the dial waits (the beat before an arrow's app opens, its patience). Tests swap it for a list they run by hand.
    nonisolated(unsafe) static var after: (Double, DispatchWorkItem) -> Void = { s, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: work)
    }

    let state = WheelDialState()
    private(set) var session: WheelSession?
    private var panel: NSPanel?
    private var monitors: [Any] = []
    private var watcher: NSObjectProtocol?
    private var idle: DispatchWorkItem?, pending: DispatchWorkItem?
    private var taken = Set<Int64>() // keys whose press the dial took and whose release has not come yet
    private var openedAt = 0.0, round = 0
    /// When a click outside last closed it: see Actions.run.
    private(set) var clickClosedAt = -100.0
    /// Dry runs: every line the dial would write to the log.
    var trace: ((String) -> Void)?

    var isUp: Bool { session != nil }
    var pointed: Wheel.Slot? { session?.pointed }
    /// True while anything of the dial's is still listening. After it closes this has to be false.
    var held: Bool { !monitors.isEmpty || watcher != nil || Shared.dial != nil || idle != nil || pending != nil }
    var contentView: NSView? { panel?.contentView }

    private func note(_ s: String) { Log.write(s); trace?(s) } // the kind of thing only: never which apps

    /// `screen`: snapshots choose one. Otherwise it is the screen the pointer is on.
    func open(_ wheel: Wheel, from spot: Corner?, on screen: NSScreen? = nil) {
        if isUp { close("opened again") }
        guard let first = wheel.first else {
            HUD.shared.show(symbol: "circle.dashed", text: "Wheel is empty")
            return
        }
        session = WheelSession(wheel)
        openedAt = now()
        Shared.dial = (spot, openedAt)
        state.wheel = wheel
        state.pointed = first
        state.aim = first.degrees
        note("wheel open")
        show(on: screen)
        // A click anywhere else puts it away. Clicks on the dial itself come to its own view.
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in self?.clickedOutside() } as Any,
            NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] e in
                if let self, e.window !== self.panel { self.clickedOutside() }
                return e
            } as Any,
        ]
        // So does switching to another app (Cmd-Tab, the Dock): the dial belongs to the moment it was asked for.
        watcher = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.processIdentifier != ProcessInfo.processInfo.processIdentifier, !WheelDial.posing { self?.close("another app came forward") }
        }
        rest()
    }

    private func show(on screen: NSScreen?) {
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        state.still = still
        guard !WheelDial.headless else { state.shown = true; return }
        let p = panel ?? makePanel()
        panel = p
        let mouse = NSEvent.mouseLocation
        if let f = (screen ?? NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main)?.frame {
            p.setFrame(NSRect(x: (f.midX - Wheel.side / 2).rounded(), y: (f.midY - Wheel.side / 2).rounded(), width: Wheel.side, height: Wheel.side), display: false)
        }
        round += 1
        state.shown = still
        NSAnimationContext.runAnimationGroup { $0.duration = 0; p.animator().alphaValue = 1 }
        p.orderFrontRegardless()
        // The ring fills in clockwise and the apps grow into place. With Reduce Motion it is simply there.
        if !still { DispatchQueue.main.async { withAnimation(.linear(duration: 0.25)) { self.state.shown = true } } }
    }

    private func makePanel() -> NSPanel {
        let p = TopPanel(contentRect: NSRect(x: 0, y: 0, width: Wheel.side, height: Wheel.side), styleMask: [.borderless, .nonactivatingPanel],
                         backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .popUpMenu
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.contentView = FirstClickHost(rootView: WheelDialView(s: state))
        return p
    }

    /// Closes the dial and gives back everything it held, at once: the keys, the click monitors, the pointer.
    func close(_ why: String) {
        guard isUp else { return }
        session = nil
        pending?.cancel(); pending = nil
        idle?.cancel(); idle = nil
        Shared.dial = nil
        WheelSlide.release()
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        if let w = watcher { NSWorkspace.shared.notificationCenter.removeObserver(w) }
        watcher = nil
        note("wheel close (\(why))")
        guard let p = panel, p.isVisible else { return }
        let r = round
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            p.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            if self?.round == r, self?.isUp == false { p.orderOut(nil) }
        })
    }

    private func clickedOutside() {
        // The click macOS makes of the double-tap's own last tap can arrive just after the dial: not a click outside.
        guard isUp, now() - openedAt > 0.3, !WheelDial.posing else { return }
        clickClosedAt = now()
        close("click outside")
    }

    /// Starts the eight seconds again.
    private func rest() {
        idle?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.idle = nil; self?.close("left alone") }
        idle = work
        WheelDial.after(WheelDial.patience, work)
    }

    // MARK: Input

    /// From the event tap, for every key press on the Mac: true when the key is the dial's and must not reach the
    /// app in front. False the moment the dial is gone.
    func key(_ code: Int64, flags: CGEventFlags, repeating: Bool) -> Bool {
        // A key held down since the dial took its press keeps repeating after the dial has opened the app: still not typing.
        if repeating, taken.contains(code) { return true }
        if !repeating { taken.remove(code) }
        guard isUp, let input = WheelSession.input(key: code),
              flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty else { return false }
        taken.insert(code)
        if !repeating { feed(input) }
        return true
    }

    /// The release of a key whose press the dial took is taken too, even when the dial has closed in between.
    func keyUp(_ code: Int64) -> Bool { taken.remove(code) != nil }

    /// From the event tap: the pointer moved. Over an app, it points at it.
    func pointerMoved() {
        guard isUp, let f = panel?.frame else { return }
        let m = NSEvent.mouseLocation
        if let s = Wheel.slot(at: CGPoint(x: m.x - f.midX, y: m.y - f.midY)) { feed(.hover(s)) }
    }

    /// A click on the dial's window, from its centre with up as +y.
    func click(_ p: CGPoint) {
        guard isUp else { return }
        if hypot(p.x, p.y) > Wheel.side / 2 { close("click outside"); return }
        feed(.click(Wheel.slot(at: p)))
    }

    /// Slide to pick: the finger is travelling this way.
    func slide(_ s: Wheel.Slot) {
        guard let was = session else { return }
        feed(.slide(s))
        // Sliding toward the app already pointed at changes nothing on screen: the tick says the slide has it.
        if !was.slid, session?.slid == true, session?.pointed == was.pointed { tick() }
    }
    func slideLifted() { feed(.lift) }

    func feed(_ input: WheelSession.Input) {
        guard var s = session else { return }
        let was = s.pointed
        let step = s.take(input)
        session = s
        rest()
        switch step {
        case .nothing: break
        case .close: close("esc")
        case .point(let slot):
            pending?.cancel(); pending = nil // pointing elsewhere takes back an app about to open
            point(slot, from: was)
        case .open(let slot, let after):
            pending?.cancel(); pending = nil
            point(slot, from: was)
            let work = DispatchWorkItem { [weak self] in self?.launch(slot) }
            if after > 0 {
                pending = work
                WheelDial.after(after, work)
            } else {
                work.perform()
            }
        }
    }

    private func tick() { if !WheelDial.quiet, !WheelDial.headless { Haptic.tick() } }

    private func point(_ slot: Wheel.Slot, from was: Wheel.Slot?) {
        guard slot != was else { return }
        let aim = Wheel.turn(state.aim, to: slot)
        if state.still || WheelDial.headless {
            state.pointed = slot; state.aim = aim
        } else {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.78)) { state.pointed = slot; state.aim = aim }
        }
        tick()
    }

    private func launch(_ slot: Wheel.Slot) {
        guard let action = session?.wheel[slot] else { return }
        close("picked")
        Actions.open(app: action)
    }
}

// MARK: - Setting it up, in the panel

extension Model {
    /// Opens the wheel's page for a spot. A spot that opens one app starts its wheel with that app on top; nothing
    /// is saved until a slot is changed.
    func startWheel(_ c: Corner) {
        let current = config.corners[c.rawValue] ?? "none"
        wheelOrigin = current
        wheelDraft = Wheel(action: current) ?? Wheel([AppRef.isApp(current) ? current : nil])
        wheelSlot = nil
        wheeling = c
    }

    /// Fills a slot, or empties it with nil, and saves at once. An app already on the wheel moves to the new slot.
    /// With every slot empty the spot is what it was before its wheel was started; a wheel that was emptied is nothing.
    func setWheel(_ slot: Wheel.Slot, _ action: String?) {
        guard let c = wheeling else { return }
        var w = wheelDraft
        if let action { for s in Wheel.Slot.allCases where s != slot && w[s] == action { w[s] = nil } }
        w[slot] = action
        wheelDraft = w
        let saved = w.isEmpty ? (Wheel(action: wheelOrigin) == nil ? wheelOrigin : "none") : w.action
        update { $0.corners[c.rawValue] = saved }
        customizeHint = false
    }
}

/// The wheel's page, over the panel like the list of apps: the same dial in the panel's colours, drawn half as
/// large again so its slots can be clicked. A click on a slot opens the list of apps for it; a filled slot has a
/// small × that empties it. The pointed app's name is written under it, since the dial itself is only logos.
struct WheelPage: View {
    @EnvironmentObject var m: Model
    let corner: Corner
    @State private var hot: Wheel.Slot?
    @State private var aim = 0.0
    static let scale: CGFloat = 1.5

    /// As the dial would open, pointing at its first app; the pointer over another app points at that one.
    var pointed: Wheel.Slot? {
        if let h = hot ?? m.wheelSeed, m.wheelDraft[h] != nil { return h }
        return m.wheelDraft.first
    }

    var body: some View {
        let w = m.wheelDraft, p = pointed, k = WheelPage.scale, orbit = Wheel.orbit * k
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("App wheel").font(.system(size: 24, weight: .regular, design: .serif))
                    Text("\(corner.place.uppercased()) · DOUBLE-TAP").font(N.mono(9.5)).tracking(1.2).foregroundStyle(N.dim)
                }
                Spacer()
                AppListBack { m.wheeling = nil }
            }
            SectionHead(index: "01", title: "FOUR SLOTS", note: "CLICK A SLOT")
            ZStack {
                WheelFace(wheel: w, pointed: p, aim: aim, onScreen: false, scale: k, editing: true, hot: hot)
                ForEach(Wheel.Slot.allCases, id: \.self) { s in
                    Button { m.wheelSlot = s; m.picking = corner } label: { Color.clear.frame(width: 60, height: 60).contentShape(Rectangle()) }
                        .buttonStyle(.plain).focusable(false)
                        .onHover { over in if over { hot = s } else if hot == s { hot = nil } }
                        .help(w[s] == nil ? "Add an app \(s.name)" : "Click to change the app \(s.name)")
                        .offset(x: s.unit.x * orbit, y: -s.unit.y * orbit)
                }
                if let p, w[p] != nil {
                    WheelClear { withAnimation(Theme.snappy) { m.setWheel(p, nil) } }
                        .offset(x: p.unit.x * orbit + Wheel.iconOn * k / 2 - 4, y: -p.unit.y * orbit - Wheel.iconOn * k / 2 + 4)
                        .onHover { over in if over { hot = p } }
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 6)
            // The dial is logos only: here, where it is set up, the pointed app is also named.
            VStack(spacing: 9) {
                if let p, let action = w[p] {
                    DotText(text: AppRef.find(action)?.name ?? "", width: Wheel.nameWidth, color: N.ink)
                    Text("\(p.name.uppercased()) · \(w.index(of: p))").font(N.mono(9.5, .medium)).tracking(1.2).foregroundStyle(N.dim)
                } else {
                    Text("UP TO FOUR APPS").font(N.mono(9.5, .medium)).tracking(1.2).foregroundStyle(N.dim)
                }
            }
            .frame(maxWidth: .infinity).frame(height: 44)
            .id(p)
            VStack(alignment: .leading, spacing: 5) {
                Text("DOUBLE-TAP THE SPOT: THE WHEEL OPENS")
                Text(WheelSlide.enabled ? "AN ARROW KEY, A SLIDE OR A CLICK PICKS" : "AN ARROW KEY OR A CLICK PICKS")
                Text("ESC CLOSES IT")
            }
            .font(N.mono(8.5)).tracking(1.1).foregroundStyle(N.dim)
            .padding(.top, 4)
        }
        .padding(.horizontal, 16).padding(.top, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { aim = p?.degrees ?? 0 }
        .onChange(of: p) { _, new in
            if let new { withAnimation(.spring(response: 0.24, dampingFraction: 0.78)) { aim = Wheel.turn(aim, to: new) } }
        }
        .animation(.spring(response: 0.24, dampingFraction: 0.78), value: p)
    }
}

/// The small × on a filled slot.
struct WheelClear: View {
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark").font(.system(size: 6.5, weight: .heavy))
                .foregroundStyle(hover ? N.paper : N.ink)
                .frame(width: 17, height: 17)
                .background(Circle().fill(hover ? N.ink : N.paper))
                .overlay(Circle().strokeBorder(N.ink.opacity(hover ? 0 : 0.3), lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(Squish(scale: 0.88)).focusable(false)
        .onHover { hover = $0 }
        .help("Empty this slot")
    }
}

/// A wheel on the trackpad map: its apps' icons in a row, up first, and no words.
struct WheelIcons: View {
    let wheel: Wheel
    var side: CGFloat = 13
    var body: some View {
        HStack(spacing: side >= 13 ? 3 : 2) {
            ForEach(wheel.filled, id: \.self) { s in
                if let icon = wheel[s].flatMap({ AppRef.icon(for: $0) }) {
                    Image(nsImage: icon).resizable().interpolation(.high).frame(width: side, height: side)
                } else {
                    Image(systemName: "questionmark.app.dashed").font(.system(size: side - 3, weight: .semibold)).opacity(0.7)
                        .frame(width: side, height: side)
                }
            }
        }
    }
}
