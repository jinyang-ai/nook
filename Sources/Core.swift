// Nook — menu bar app: corner double-taps + edge slides on the trackpad.
import Cocoa
import CoreAudio
import AudioToolbox
import ServiceManagement
import IOKit
import SwiftUI

let debugMode = CommandLine.arguments.contains("--debug")
func dlog(_ s: @autoclosure () -> String) {
    if debugMode { FileHandle.standardError.write((s() + "\n").data(using: .utf8)!) }
}
func now() -> Double { ProcessInfo.processInfo.systemUptime }

/// Gesture-level log at ~/Library/Logs/Nook.log (no per-frame data).
enum Log {
    static let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Nook.log")
    static let queue = DispatchQueue(label: "log")
    static let fmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; return f }()
    static var muted = false // tests
    static func write(_ s: String) {
        if muted { return }
        let line = "\(fmt.string(from: Date())) \(s)\n"
        dlog(s)
        queue.async {
            if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close() }
            else { try? line.data(using: .utf8)!.write(to: url) }
        }
    }
}

// MARK: - Private frameworks (loaded at runtime)

typealias MTContactCallback = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32

enum MT {
    static let handle = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW)
    static func sym<T>(_ name: String, _: T.Type) -> T? {
        guard let h = handle, let p = dlsym(h, name) else { return nil }
        return unsafeBitCast(p, to: T.self)
    }
    static let createList = sym("MTDeviceCreateList", (@convention(c) () -> Unmanaged<CFArray>?).self)
    static let register = sym("MTRegisterContactFrameCallback", (@convention(c) (UnsafeMutableRawPointer?, MTContactCallback?) -> Void).self)
    static let unregister = sym("MTUnregisterContactFrameCallback", (@convention(c) (UnsafeMutableRawPointer?, MTContactCallback?) -> Void).self)
    static let start = sym("MTDeviceStart", (@convention(c) (UnsafeMutableRawPointer?, Int32) -> Void).self)
    static let stop = sym("MTDeviceStop", (@convention(c) (UnsafeMutableRawPointer?) -> Void).self)
    static let familyID = sym("MTDeviceGetFamilyID", (@convention(c) (UnsafeMutableRawPointer?, UnsafeMutablePointer<Int32>) -> Int32).self)
    static let deviceID = sym("MTDeviceGetDeviceID", (@convention(c) (UnsafeMutableRawPointer?, UnsafeMutablePointer<UInt64>) -> Int32).self)
    static let isBuiltIn = sym("MTDeviceIsBuiltIn", (@convention(c) (UnsafeMutableRawPointer?) -> Bool).self)
    static let actuatorCreate = sym("MTActuatorCreateFromDeviceID", (@convention(c) (UInt64) -> Unmanaged<CFTypeRef>?).self)
    static let actuatorOpen = sym("MTActuatorOpen", (@convention(c) (CFTypeRef) -> Int32).self)
    static let actuatorClose = sym("MTActuatorClose", (@convention(c) (CFTypeRef) -> Int32).self)
    static let actuate = sym("MTActuatorActuate", (@convention(c) (CFTypeRef, Int32, UInt32, Float, Float) -> Int32).self)
}

/// Direct line to the trackpad's haptic motor. Much stronger than NSHapticFeedbackManager,
/// and it fires even when the finger has just lifted. Falls back to the public API if unavailable.
enum Actuator {
    private static var ref: CFTypeRef?
    private static var tried = false

    /// Built-in trackpad first, then any other.
    private static func open() -> CFTypeRef? {
        if let r = ref { return r }
        if tried { return nil }
        tried = true
        guard let list = MT.createList?()?.takeRetainedValue(), let getID = MT.deviceID,
              let create = MT.actuatorCreate, let openFn = MT.actuatorOpen else { return nil }
        var devices: [UnsafeMutableRawPointer] = []
        for i in 0..<CFArrayGetCount(list) {
            if let d = CFArrayGetValueAtIndex(list, i) { devices.append(UnsafeMutableRawPointer(mutating: d)) }
        }
        devices.sort { (MT.isBuiltIn?($0) ?? false) && !(MT.isBuiltIn?($1) ?? false) }
        for d in devices {
            var id: UInt64 = 0
            guard getID(d, &id) == 0, let a = create(id)?.takeRetainedValue() else { continue }
            let rc = openFn(a)
            Log.write("haptics: actuator for device \(id) open=\(rc)")
            if rc == 0 { ref = a; return a }
        }
        return nil
    }

    /// Returns false when the motor can't be reached, so the caller can fall back.
    @discardableResult static func fire(_ id: Int32, _ intensity: Float) -> Bool {
        guard let a = open(), let act = MT.actuate else { return false }
        return act(a, id, 0, 0, intensity) == 0
    }

    /// After a trackpad connects or disconnects.
    static func reset() {
        if let a = ref { _ = MT.actuatorClose?(a) }
        ref = nil
        tried = false
    }
}

enum DS {
    static let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)
    static func sym<T>(_ name: String, _: T.Type) -> T? {
        guard let h = handle, let p = dlsym(h, name) else { return nil }
        return unsafeBitCast(p, to: T.self)
    }
    static let get = sym("DisplayServicesGetBrightness", (@convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32).self)
    static let set = sym("DisplayServicesSetBrightness", (@convention(c) (UInt32, Float) -> Int32).self)
    static let changed = sym("DisplayServicesBrightnessChanged", (@convention(c) (UInt32, Double) -> Int32).self)
}

// MARK: - Config

/// The double-tap spots: the four corners, plus the middle of each side edge (off until someone sets one).
enum Corner: String, CaseIterable {
    case topLeft, topRight, bottomLeft, bottomRight, midLeft, midRight
    static let four: [Corner] = [.topLeft, .topRight, .bottomLeft, .bottomRight]
    var isMid: Bool { self == .midLeft || self == .midRight }
}
enum Edge { case left, right }

struct Config: Codable {
    var corners: [String: String] = [
        "topLeft": "playPause",
        "topRight": "mute",
        "bottomLeft": "lock",
        "bottomRight": "keys:cmd+shift+4",
        "midLeft": "none",
        "midRight": "micMute",
    ]
    var leftEdge = "brightness"
    var rightEdge = "volume"
    var sensitivity = 1.2          // level change per full trackpad height
    var cornerSize = 0.14          // fraction of width that counts as a corner
    var edgeWidth = 0.12           // fraction of width that counts as an edge strip
    var doubleTapWindow = 0.4      // seconds between the two taps
    var swallowCornerClicks = true // with tap-to-click on, don't click on corner taps
    var typingGuard = 0.8          // seconds after a key press during which edges/corners ignore new touches
    var maxContactSize = 0.0       // reject contacts with a larger area (0 = off; overlaps fingers, so unused)
    var maxContactLength = 13.0    // reject contacts whose long axis exceeds this: fingers 7–12.6, wrists 13.4+
    var haptics = true             // trackpad clicks at 10% detents and when a corner fires
    var openAtLogin = true         // remembered so the login item survives moving or renaming the app
    var appearance = "system"      // panel look: "system", "light" or "dark"
    var welcomed = false           // first-run welcome shown and dismissed
    var checkForUpdates = true     // ask GitHub if a newer release exists: at launch, daily, and when back online
    var autoUpdate = true          // install a newer release by itself; off = only show a link in the panel

    init() {}
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        let def = Config()
        // A spot added in a later version takes its default in a setup saved before it existed; one set to "none" stays off.
        corners = def.corners.merging(try c.decodeIfPresent([String: String].self, forKey: .corners) ?? [:]) { _, saved in saved }
        leftEdge = try c.decodeIfPresent(String.self, forKey: .leftEdge) ?? def.leftEdge
        rightEdge = try c.decodeIfPresent(String.self, forKey: .rightEdge) ?? def.rightEdge
        sensitivity = try c.decodeIfPresent(Double.self, forKey: .sensitivity) ?? def.sensitivity
        cornerSize = try c.decodeIfPresent(Double.self, forKey: .cornerSize) ?? def.cornerSize
        edgeWidth = try c.decodeIfPresent(Double.self, forKey: .edgeWidth) ?? def.edgeWidth
        doubleTapWindow = try c.decodeIfPresent(Double.self, forKey: .doubleTapWindow) ?? def.doubleTapWindow
        swallowCornerClicks = try c.decodeIfPresent(Bool.self, forKey: .swallowCornerClicks) ?? def.swallowCornerClicks
        typingGuard = try c.decodeIfPresent(Double.self, forKey: .typingGuard) ?? def.typingGuard
        maxContactSize = try c.decodeIfPresent(Double.self, forKey: .maxContactSize) ?? def.maxContactSize
        maxContactLength = try c.decodeIfPresent(Double.self, forKey: .maxContactLength) ?? def.maxContactLength
        haptics = try c.decodeIfPresent(Bool.self, forKey: .haptics) ?? def.haptics
        openAtLogin = try c.decodeIfPresent(Bool.self, forKey: .openAtLogin) ?? def.openAtLogin
        appearance = try c.decodeIfPresent(String.self, forKey: .appearance) ?? def.appearance
        welcomed = try c.decodeIfPresent(Bool.self, forKey: .welcomed) ?? true // existing installs have been through setup
        checkForUpdates = try c.decodeIfPresent(Bool.self, forKey: .checkForUpdates) ?? def.checkForUpdates
        autoUpdate = try c.decodeIfPresent(Bool.self, forKey: .autoUpdate) ?? def.autoUpdate
    }

    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/nook/config.json")
    /// Where the config lived before the app was called Nook.
    static let legacyDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/trackpad-corners")

    static func load() -> (Config, String?) {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        if !fm.fileExists(atPath: dir.path), fm.fileExists(atPath: legacyDir.path) {
            try? fm.moveItem(at: legacyDir, to: dir)
        }
        if let data = try? Data(contentsOf: url) {
            do { return (try JSONDecoder().decode(Config.self, from: data), nil) }
            catch { return (Config(), "Config error: \(error.localizedDescription) — using defaults") }
        }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? enc.encode(Config()).write(to: url)
        return (Config(), nil)
    }
}

enum Settings {
    private static let lock = NSLock()
    private static var current = Config.load().0
    static var config: Config { lock.lock(); defer { lock.unlock() }; return current }
    @discardableResult static func reload() -> String? {
        let (c, err) = Config.load()
        lock.lock(); current = c; lock.unlock()
        return err
    }
    /// Change the config from the menu and save it to disk.
    static func update(_ change: (inout Config) -> Void) {
        lock.lock()
        change(&current)
        let c = current
        lock.unlock()
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? enc.encode(c).write(to: Config.url)
    }
}

// State shared between the touch thread and the event tap (main thread).
enum Shared {
    private static let lock = NSLock()
    private static var _sliding = false
    private static var _lastCornerTap = 0.0
    private static var _panelOpen = false
    static var panelOpen: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _panelOpen }
        set { lock.lock(); _panelOpen = newValue; lock.unlock() }
    }
    private static var _tutorial = false
    /// True while the walkthrough is on screen: gestures are reported to it as well as running.
    static var tutorial: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _tutorial }
        set { lock.lock(); _tutorial = newValue; lock.unlock() }
    }
    private static var _lastKey = -100.0
    static var lastKey: Double {
        get { lock.lock(); defer { lock.unlock() }; return _lastKey }
        set { lock.lock(); _lastKey = newValue; lock.unlock() }
    }
    static var sliding: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _sliding }
        set { lock.lock(); _sliding = newValue; lock.unlock() }
    }
    static var lastCornerTap: Double {
        get { lock.lock(); defer { lock.unlock() }; return _lastCornerTap }
        set { lock.lock(); _lastCornerTap = newValue; lock.unlock() }
    }
    private static var _dial: (spot: Corner?, at: Double)?
    /// Set while an app wheel's dial is on screen: the spot that opened it, and when. Every other gesture waits until it is gone.
    static var dial: (spot: Corner?, at: Double)? {
        get { lock.lock(); defer { lock.unlock() }; return _dial }
        set { lock.lock(); _dial = newValue; lock.unlock() }
    }
}

// MARK: - Gesture engine (one per trackpad)

// Position normalized 0...1 (y = 0 at the bottom); size = contact area, major = long axis (both raw units).
struct Touch { let id: Int32; let x: Float; let y: Float; var size: Float = 0; var major: Float = 0 }

final class Engine {
    var clock: () -> Double = now // swapped in tests
    struct Track {
        let startX: Float, startY: Float, startT: Double
        var maxMove: Float = 0
        var corner: Corner?
        var edge: Edge?
        let anchor: CGPoint?
        var maxSize: Float = 0
        var maxMajor: Float = 0
        var blocked: String? // why this touch can't trigger anything
        var slid = false
    }
    var tracks: [Int32: Track] = [:]
    var peakFingers = 0
    var slide: (edge: Edge, id: Int32, lastY: Float)?
    var slidThisSequence = false
    var lastTap: (corner: Corner, t: Double)?

    static func tooBig(_ tr: Track, _ c: Config) -> Bool {
        (c.maxContactSize > 0 && Double(tr.maxSize) > c.maxContactSize)
            || (c.maxContactLength > 0 && Double(tr.maxMajor) > c.maxContactLength)
    }

    static let midHalf: Float = 0.16 // half the height of a middle spot, as a fraction of the pad
    func cornerOf(_ x: Float, _ y: Float, _ c: Config) -> Corner? {
        let cx = Float(c.cornerSize), cy = Float(min(0.45, c.cornerSize * 1.5)) // pad is wider than tall
        let left = x < cx, right = x > 1 - cx, bottom = y < cy, top = y > 1 - cy
        let mid = abs(y - 0.5) < Engine.midHalf // the middle of a side edge: clear of both corners
        let corner: Corner? = switch (left, right, top, bottom) {
        case (true, _, true, _): .topLeft
        case (_, true, true, _): .topRight
        case (true, _, _, true): .bottomLeft
        case (_, true, _, true): .bottomRight
        case (true, _, _, _) where mid: .midLeft
        case (_, true, _, _) where mid: .midRight
        default: nil
        }
        // A corner set to off is plain trackpad: no haptics, no flash, no swallowed click.
        guard let corner, (c.corners[corner.rawValue] ?? "none") != "none" else { return nil }
        return corner
    }

    func edgeOf(_ x: Float, _ c: Config) -> Edge? {
        let w = Float(c.edgeWidth)
        if x < w, c.leftEdge != "none" { return .left }
        if x > 1 - w, c.rightEdge != "none" { return .right }
        return nil
    }

    func frame(_ touches: [Touch], cfg: Config) {
        let t = clock()
        let ids = Set(touches.map(\.id))
        peakFingers = max(peakFingers, touches.count)

        // Lifts
        for (id, tr) in tracks where !ids.contains(id) {
            tracks[id] = nil
            if slide?.id == id { endSlide() }
            if tr.blocked != nil || tr.edge != nil || tr.corner != nil {
                // Calibration data for wrist rejection: one line per edge/corner contact.
                Log.write(String(format: "contact %@ size=%.2f major=%.2f dur=%.2f move=%.3f slid=%d%@",
                                 tr.edge.map { $0 == .left ? "leftEdge" : "rightEdge" } ?? tr.corner?.rawValue ?? "zone",
                                 tr.maxSize, tr.maxMajor, t - tr.startT, tr.maxMove, tr.slid ? 1 : 0,
                                 tr.blocked.map { " blocked=" + $0 } ?? ""))
            }
            if let corner = tr.corner {
                let dur = t - tr.startT
                if !slidThisSequence, peakFingers == 1, dur < 0.3, tr.maxMove < 0.04 {
                    tapped(corner, t, cfg)
                } else {
                    Log.write(String(format: "corner touch ignored: %@ fingers=%d dur=%.2f move=%.3f slid=%d",
                                     corner.rawValue, peakFingers, dur, tr.maxMove, slidThisSequence ? 1 : 0))
                }
            }
        }

        // New touches and movement
        for tc in touches {
            if var tr = tracks[tc.id] {
                tr.maxMove = max(tr.maxMove, hypot(tc.x - tr.startX, tc.y - tr.startY))
                tr.maxSize = max(tr.maxSize, tc.size)
                tr.maxMajor = max(tr.maxMajor, tc.major)
                if tr.blocked == nil, Engine.tooBig(tr, cfg) { tr.blocked = "wrist" }
                if tr.blocked != nil { tr.edge = nil; tr.corner = nil }
                tracks[tc.id] = tr
            } else {
                // With an app wheel's dial on screen only its own spot still listens (a double-tap there closes it): no slides, no other spots.
                let dial = Shared.dial
                let edge = dial == nil ? edgeOf(tc.x, cfg) : nil
                var corner = cornerOf(tc.x, tc.y, cfg)
                if let dial, corner != dial.spot { corner = nil }
                var tr = Track(startX: tc.x, startY: tc.y, startT: t,
                               corner: corner, edge: edge,
                               anchor: edge != nil ? CGEvent(source: nil)?.location : nil,
                               maxSize: tc.size, maxMajor: tc.major)
                if (tr.edge != nil || tr.corner != nil), t - Shared.lastKey < cfg.typingGuard {
                    tr.blocked = "typing"
                } else if Engine.tooBig(tr, cfg) {
                    tr.blocked = "wrist"
                }
                if tr.blocked != nil { tr.edge = nil; tr.corner = nil }
                tracks[tc.id] = tr
                // Corner touch-down haptics: the finger is still on the glass, so these are felt.
                if let c = tr.corner, touches.count == 1 {
                    let second = lastTap.map { $0.corner == c && t - $0.t < cfg.doubleTapWindow } ?? false
                    // A middle spot shares its place with the slide: no click on the first touch, or every slide would start with one.
                    if second || !c.isMid { DispatchQueue.main.async { second ? Haptic.thunk() : Haptic.arm() } }
                }
            }
        }

        if touches.isEmpty {
            peakFingers = 0
            slidThisSequence = false
            if slide != nil { endSlide() }
            return
        }

        // Edge slide
        if let s = slide {
            guard touches.count == 1, let tc = touches.first, tc.id == s.id, tracks[tc.id]?.blocked == nil else { endSlide(); return }
            let smoothed = s.lastY + 0.3 * (tc.y - s.lastY) // low-pass: kills sensor jitter
            let d = smoothed - s.lastY
            slide?.lastY = smoothed
            if d != 0 { Actions.slide(s.edge, delta: Double(d) * cfg.sensitivity, cfg) }
        } else if touches.count == 1, peakFingers == 1, let tc = touches.first,
                  let tr = tracks[tc.id], let edge = tr.edge, Shared.dial == nil {
            let dy = tc.y - tr.startY, dx = tc.x - tr.startX
            if t - Shared.lastKey < cfg.typingGuard {
                tracks[tc.id]?.blocked = "typing"; tracks[tc.id]?.edge = nil
            } else if abs(dy) > 0.03, abs(dy) > 1.5 * abs(dx) {
                slide = (edge, tc.id, tc.y)
                tracks[tc.id]?.slid = true
                slidThisSequence = true
                Shared.sliding = true
                if let a = tr.anchor { EventTap.pin(at: a) }
                DispatchQueue.main.async { Haptic.grab() }
                Analytics.count("slide_" + Analytics.kind(edge == .left ? cfg.leftEdge : cfg.rightEdge))
                dlog("slide start \(edge)")
                Actions.slide(edge, delta: Double(dy) * cfg.sensitivity, cfg)
            }
        }
    }

    func endSlide() {
        slide = nil
        Shared.sliding = false
        EventTap.unpin()
        DispatchQueue.main.async { Audio.end(); Brightness.slideLevel = nil; Overscroll.reset() }
        dlog("slide end")
    }

    func tapped(_ c: Corner, _ t: Double, _ cfg: Config) {
        Shared.lastCornerTap = t
        Log.write("tap \(c.rawValue)")
        if let last = lastTap, last.corner == c, t - last.t < cfg.doubleTapWindow {
            lastTap = nil
            DispatchQueue.main.async { Model.shared.flashCorner(c) }
            Actions.corner(c, cfg)
        } else {
            lastTap = (c, t)
        }
    }
}

// MARK: - Touch listener

/// Restarts the touch listener when a trackpad is connected or removed (Magic Trackpad, wake, etc.).
enum DeviceWatcher {
    private static var port: IONotificationPortRef?
    private static var iterators: [io_iterator_t] = []
    private static var pending: DispatchWorkItem?
    private static var armed = false

    static func start() {
        guard port == nil, let p = IONotificationPortCreate(kIOMainPortDefault) else { return }
        port = p
        CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(p).takeUnretainedValue(), .defaultMode)
        let callback: IOServiceMatchingCallback = { _, iterator in
            DeviceWatcher.drain(iterator)
            DeviceWatcher.changed()
        }
        for type in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var it: io_iterator_t = 0
            if IOServiceAddMatchingNotification(p, type, IOServiceMatching("AppleMultitouchDevice"), callback, nil, &it) == KERN_SUCCESS {
                drain(it) // arms the notification; existing devices are already handled at launch
                iterators.append(it)
            }
        }
        armed = true
    }

    private static func drain(_ it: io_iterator_t) {
        while case let obj = IOIteratorNext(it), obj != 0 { IOObjectRelease(obj) }
    }

    private static func changed() {
        guard armed else { return }
        pending?.cancel()
        let work = DispatchWorkItem {
            let before = Model.shared.trackpads
            AppDelegate.restartTouches()
            let after = Model.shared.trackpads
            Log.write("trackpads changed: \(before) -> \(after)")
            if after > before { HUD.shared.show(symbol: "rectangle.and.hand.point.up.left.fill", text: "Trackpad connected") }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work) // let the device finish setting up
    }
}

let contactCallback: MTContactCallback = { device, touches, count, _, _ in
    var list: [Touch] = []
    if let touches, count > 0 {
        let base = UnsafeRawPointer(touches)
        for i in 0..<Int(count) {
            let b = base.advanced(by: i * 96) // sizeof(MTTouch)
            let state = b.loadUnaligned(fromByteOffset: 20, as: Int32.self)
            guard state == 3 || state == 4 else { continue } // MakeTouch / Touching
            list.append(Touch(id: b.loadUnaligned(fromByteOffset: 16, as: Int32.self),
                              x: b.loadUnaligned(fromByteOffset: 32, as: Float.self),
                              y: b.loadUnaligned(fromByteOffset: 36, as: Float.self),
                              size: b.loadUnaligned(fromByteOffset: 48, as: Float.self),
                              major: b.loadUnaligned(fromByteOffset: 60, as: Float.self)))
        }
    }
    if debugMode, !list.isEmpty {
        dlog(list.map { String(format: "#%d (%.2f, %.2f)", $0.id, $0.x, $0.y) }.joined(separator: "  "))
    }
    TouchListener.shared.handle(device: device, touches: list)
    return 0
}

final class TouchListener {
    static let shared = TouchListener()
    private let lock = NSLock()
    private var devices: [UnsafeMutableRawPointer] = []
    private var deviceList: CFArray?
    private var engines: [Int: Engine] = [:]
    private var _enabled = true
    var enabled: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _enabled }
        set { lock.lock(); _enabled = newValue; engines = [:]; lock.unlock(); Shared.sliding = false }
    }

    @discardableResult func start() -> Int {
        stop()
        guard let create = MT.createList, let reg = MT.register, let startFn = MT.start,
              let arr = create()?.takeRetainedValue() else { return 0 }
        deviceList = arr
        for i in 0..<CFArrayGetCount(arr) {
            guard let raw = CFArrayGetValueAtIndex(arr, i) else { continue }
            let dev = UnsafeMutableRawPointer(mutating: raw)
            var family: Int32 = 0
            _ = MT.familyID?(dev, &family)
            if family == 112 || family == 113 { continue } // Magic Mouse
            reg(dev, contactCallback)
            startFn(dev, 0)
            devices.append(dev)
            dlog("listening on device family \(family)")
        }
        return devices.count
    }

    func stop() {
        for d in devices { MT.unregister?(d, contactCallback); MT.stop?(d) }
        devices = []
        deviceList = nil
        lock.lock(); engines = [:]; lock.unlock()
        Shared.sliding = false
    }

    func handle(device: UnsafeMutableRawPointer?, touches: [Touch]) {
        lock.lock(); defer { lock.unlock() }
        guard _enabled else { return }
        let key = Int(bitPattern: device)
        let engine = engines[key] ?? Engine()
        engines[key] = engine
        engine.frame(touches, cfg: Settings.config)
        WheelSlide.frame(touches, device: key, at: now())
        if Shared.tutorial {
            let points = touches.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) }
            DispatchQueue.main.async { Tutorial.shared.touches(points) }
        }
    }
}

// MARK: - Actions

enum Actions {
    /// Tests set this to record gestures instead of running them.
    nonisolated(unsafe) static var sink: ((String) -> Void)?

    static func slide(_ edge: Edge, delta: Double, _ cfg: Config) {
        if Shared.tutorial {
            let travel = delta / max(cfg.sensitivity, 0.01) // share of the trackpad's height, up is positive
            DispatchQueue.main.async { Tutorial.shared.slid(edge, travel: travel) }
        }
        if let sink { sink("slide \(edge == .left ? "left" : "right")"); return }
        let kind = edge == .left ? cfg.leftEdge : cfg.rightEdge
        DispatchQueue.main.async {
            switch kind {
            case "volume": Audio.nudge(delta)
            case "brightness": Brightness.nudge(delta)
            default: break
            }
        }
    }

    static func corner(_ c: Corner, _ cfg: Config) {
        if Shared.tutorial {
            let action = cfg.corners[c.rawValue] ?? "none"
            DispatchQueue.main.async { Tutorial.shared.tapped(c, action) }
        }
        if let sink { sink("corner \(c.rawValue)"); return }
        let action = cfg.corners[c.rawValue] ?? "none"
        Log.write("double tap \(c.rawValue) -> \(Analytics.kind(action)) (accessibility: \(AXIsProcessTrusted()))")
        DispatchQueue.main.async { run(action, from: c) }
    }

    static let needsAccessibility: Set<String> = ["playPause", "next", "previous", "lock"]

    /// The app a spot opens, by the name Finder shows. Nil for anything else (a link, a file, a preset).
    static func appName(_ action: String) -> String? { AppRef.find(action)?.name }

    /// Dry runs and tests set this to hear which app would be opened, instead of opening it.
    nonisolated(unsafe) static var opener: ((String) -> Void)?

    /// Opens the app, or brings it forward when it is already open. It never hides it and says nothing in the notch,
    /// unless the app is gone. For an app picked from a wheel: the dial has already shown which one.
    static func open(app action: String) {
        if let opener { opener(action); return }
        guard let app = AppRef.find(action) else { return }
        guard let url = app.url else {
            HUD.shared.show(symbol: "questionmark.app", text: "Can't find \(app.name)")
            return
        }
        NSWorkspace.shared.openApplication(at: url, configuration: .init()) // already open: comes to the front
    }

    static func run(_ a: String, from spot: Corner? = nil) {
        if let wheel = Wheel(action: a) {
            let dial = WheelDial.shared
            if dial.isUp { dial.close("double-tap"); return } // the same double-tap puts it away
            // With tap-to-click on and corner clicks let through, the first tap of that double-tap is a click outside
            // the dial and has just closed it: this is still the closing double-tap, not a new one.
            if now() - dial.clickClosedAt < 0.7 { return }
            // The dial takes the arrow keys away from the app in front, and only the event tap can do that.
            guard EventTap.tap != nil else {
                HUD.shared.show(symbol: "lock.trianglebadge.exclamationmark", text: "Allow Accessibility to use this")
                return
            }
            Analytics.count("corner_" + Analytics.kind(a))
            dial.open(wheel, from: spot)
            return
        }
        if !a.isEmpty, a != "none" { Analytics.count("corner_" + Analytics.kind(a)) }
        if (needsAccessibility.contains(a) || a.hasPrefix("keys:")) && !AXIsProcessTrusted() {
            HUD.shared.show(symbol: "lock.trianglebadge.exclamationmark", text: "Allow Accessibility to use this")
            return
        }
        switch a {
        case "none", "": break
        case "mute": Audio.toggleMute()
        case "micMute": Mic.toggle()
        case "playPause": MediaKey.post(16); HUD.shared.show(symbol: "playpause.fill", text: "Play / Pause")
        case "next": MediaKey.post(17); HUD.shared.show(symbol: "forward.fill", text: "Next")
        case "previous": MediaKey.post(18); HUD.shared.show(symbol: "backward.fill", text: "Previous")
        case "lock": Keys.press("ctrl+cmd+q")
        case "keys:cmd+shift+4": HUD.shared.show(symbol: "camera.viewfinder", text: "Screenshot"); Keys.press("cmd+shift+4")
        case "missionControl":
            HUD.shared.show(symbol: "rectangle.3.group", text: "Mission Control")
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Mission Control.app"),
                                               configuration: .init())
        default:
            if a.hasPrefix("keys:") {
                HUD.shared.show(symbol: "command", text: String(a.dropFirst(5)))
                Keys.press(String(a.dropFirst(5)))
            } else if a.hasPrefix("shell:") {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/bin/zsh")
                p.arguments = ["-lc", String(a.dropFirst(6))]
                try? p.run()
            } else if let app = AppRef.find(a) {
                guard let url = app.url else {
                    HUD.shared.show(symbol: "questionmark.app", text: "Can't find \(app.name)")
                    return
                }
                let icon = AppRef.icon(url.path)
                // One spot shows and hides: with the app already in front and a window up, the same double-tap puts it away.
                if let front = NSWorkspace.shared.frontmostApplication, AppRef.same(front, url), AppRef.hasWindow(front) {
                    HUD.shared.show(symbol: "arrow.up.forward.app", text: "Hid \(app.name)", icon: icon, faded: true)
                    front.hide()
                } else {
                    HUD.shared.show(symbol: "arrow.up.forward.app", text: app.name, icon: icon)
                    NSWorkspace.shared.openApplication(at: url, configuration: .init()) // already open: comes to the front
                }
            } else if a.hasPrefix("open:") {
                let target = String(a.dropFirst(5))
                let url = target.contains("://") ? URL(string: target) : URL(fileURLWithPath: (target as NSString).expandingTildeInPath)
                if let url { NSWorkspace.shared.open(url) }
            } else {
                HUD.shared.show(symbol: "questionmark.circle", text: "Unknown action: \(a)")
            }
        }
    }
}

/// An app a spot opens. It is remembered as "app:" and its bundle identifier, so it is still found after it is
/// moved or renamed; an app without one, and a path written into the config by hand, stay "open:" and a path.
enum AppRef {
    struct Found { let url: URL?; let name: String }
    private static var cache: [String: (Found, Date)] = [:] // main thread: the panel asks on every redraw
    private static let icons = NSCache<NSString, NSImage>()

    /// What to store for the app at `url`.
    static func action(for url: URL) -> String {
        // By identity only when the Mac resolves that identity back to this very copy. With two copies of one app
        // (a beta beside the release, an old one in Downloads) the identity could open the other: then the path is kept.
        if let id = Bundle(url: url)?.bundleIdentifier, !id.isEmpty,
           let known = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id), real(known.path) == real(url.path) {
            remember(name(atPath: url.path), for: id)
            return "app:" + id
        }
        return "open:" + url.path
    }

    /// A path with its links followed: Safari is reached through one, so the same app can go by two paths.
    static func real(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().path }

    /// The name Finder shows for the app at `path`.
    static func name(atPath path: String) -> String {
        let shown = FileManager.default.displayName(atPath: path)
        return shown.hasSuffix(".app") ? String(shown.dropLast(4)) : shown
    }

    /// Where the app is now and what it is called; nil when the action is not an app. A missing app keeps its last name.
    /// True for an action that opens an app, going by how it is written alone: nothing on disk is looked at.
    static func isApp(_ action: String) -> Bool {
        action.hasPrefix("app:") || (action.hasPrefix("open:") && action.hasSuffix(".app") && !action.contains("://"))
    }

    static func find(_ action: String) -> Found? {
        guard isApp(action) else { return nil }
        if let (hit, at) = cache[action], Date().timeIntervalSince(at) < 3 { return hit }
        let found: Found
        if action.hasPrefix("app:") {
            let id = String(action.dropFirst(4))
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                found = Found(url: url, name: name(atPath: url.path))
                remember(found.name, for: id)
            } else {
                let names = UserDefaults.standard.dictionary(forKey: "appNames") as? [String: String]
                found = Found(url: nil, name: names?[id] ?? id.split(separator: ".").last.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? id)
            }
        } else {
            let path = (String(action.dropFirst(5)) as NSString).expandingTildeInPath
            found = Found(url: FileManager.default.fileExists(atPath: path) ? URL(fileURLWithPath: path) : nil, name: name(atPath: path))
        }
        cache[action] = (found, Date())
        return found
    }

    private static func remember(_ name: String, for id: String) {
        var names = UserDefaults.standard.dictionary(forKey: "appNames") as? [String: String] ?? [:]
        guard names[id] != name else { return }
        names[id] = name
        UserDefaults.standard.set(names, forKey: "appNames")
    }

    /// `px` is the side it is drawn at: 64 does for a row in a list, the dial shows its apps larger. `grey` is the
    /// icon without its colour, for the apps on the dial that are not the one pointed at.
    static func icon(_ path: String, px: Int = 64, grey: Bool = false) -> NSImage {
        let key = (px == 64 && !grey ? path : "\(px)\(grey ? "g" : ""):" + path) as NSString
        if let i = icons.object(forKey: key) { return i }
        // The Mac hands back an icon in every size up to 1024. It is drawn once, small, so a list of them scrolls freely.
        let full = NSWorkspace.shared.icon(forFile: path)
        var small = full
        if let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: grey ? 2 : 4, hasAlpha: true,
                                      isPlanar: false, colorSpaceName: grey ? .deviceWhite : .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
           let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            ctx.imageInterpolation = .high
            full.draw(in: NSRect(x: 0, y: 0, width: px, height: px), from: .zero, operation: .copy, fraction: 1)
            NSGraphicsContext.restoreGraphicsState()
            small = NSImage(size: NSSize(width: px / 2, height: px / 2))
            small.addRepresentation(rep)
        }
        icons.setObject(small, forKey: key)
        return small
    }
    /// The icon for a spot's action, when it is an app that is still there.
    static func icon(for action: String, px: Int = 64, grey: Bool = false) -> NSImage? { find(action)?.url.map { icon($0.path, px: px, grey: grey) } }

    static func same(_ running: NSRunningApplication, _ url: URL) -> Bool {
        if let id = running.bundleIdentifier, let other = Bundle(url: url)?.bundleIdentifier { return id == other }
        return running.bundleURL?.standardizedFileURL == url.standardizedFileURL
    }
    /// An ordinary window of the app is on screen. Without one, the double-tap should open the app, not hide nothing.
    static func hasWindow(_ app: NSRunningApplication) -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.contains { ($0[kCGWindowOwnerPID as String] as? Int32) == app.processIdentifier && ($0[kCGWindowLayer as String] as? Int) == 0 }
    }
}

/// The microphone, muted for the whole Mac: every call app goes quiet at once (Meet, Zoom, Teams, FaceTime),
/// whichever window is in front. The call app's own mute button does not change, so the menu bar icon says it instead.
enum Mic {
    private static let system = AudioObjectID(kAudioObjectSystemObject)
    private static func addr(_ sel: AudioObjectPropertySelector, _ el: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioDevicePropertyScopeInput, mElement: el)
    }
    private static func settable(_ dev: AudioObjectID, _ a: inout AudioObjectPropertyAddress) -> Bool {
        guard AudioObjectHasProperty(dev, &a) else { return false }
        var can: DarwinBoolean = false
        return AudioObjectIsPropertySettable(dev, &a, &can) == noErr && can.boolValue
    }
    private static func read<T: BitwiseCopyable>(_ dev: AudioObjectID, _ a: inout AudioObjectPropertyAddress, _ initial: T) -> T? {
        var value = initial, size = UInt32(MemoryLayout<T>.size)
        guard AudioObjectHasProperty(dev, &a) else { return nil }
        return AudioObjectGetPropertyData(dev, &a, 0, nil, &size, &value) == noErr ? value : nil
    }

    static func defaultInput() -> AudioObjectID? {
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                           mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let id: AudioObjectID? = read(system, &a, AudioObjectID(0))
        return id == 0 ? nil : id
    }
    /// Every device that can record. A call app may be set to a microphone other than the Mac's default one.
    static func inputs() -> [AudioObjectID] {
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                           mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &a, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.filter { dev in
            var s = addr(kAudioDevicePropertyStreams); var n: UInt32 = 0
            return AudioObjectGetPropertyDataSize(dev, &s, 0, nil, &n) == noErr && n > 0
        }
    }
    private static func uid(_ dev: AudioObjectID) -> String {
        var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID,
                                           mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var cf: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let err = withUnsafeMutablePointer(to: &cf) { AudioObjectGetPropertyData(dev, &a, 0, nil, &size, $0) }
        return err == noErr ? (cf?.takeRetainedValue() as String? ?? "\(dev)") : "\(dev)"
    }
    /// Microphones without a mute switch are muted by their input level instead.
    private static func levels(_ dev: AudioObjectID) -> [AudioObjectPropertyElement] {
        [0, 1, 2].filter { var a = addr(kAudioDevicePropertyVolumeScalar, $0); return settable(dev, &a) }
    }

    static func isMuted(_ dev: AudioObjectID) -> Bool? {
        var m = addr(kAudioDevicePropertyMute)
        if let v: UInt32 = read(dev, &m, UInt32(0)) { return v != 0 }
        let els = levels(dev)
        guard !els.isEmpty else { return nil }
        return els.allSatisfy { var a = addr(kAudioDevicePropertyVolumeScalar, $0); return (read(dev, &a, Float32(1)) ?? 1) <= 0.001 }
    }
    @discardableResult private static func set(_ dev: AudioObjectID, muted: Bool) -> Bool {
        var m = addr(kAudioDevicePropertyMute)
        if settable(dev, &m) {
            var v: UInt32 = muted ? 1 : 0
            return AudioObjectSetPropertyData(dev, &m, 0, nil, UInt32(MemoryLayout<UInt32>.size), &v) == noErr
        }
        let els = levels(dev)
        guard !els.isEmpty else { return false }
        let key = "micLevel." + uid(dev) // kept on disk: the level to come back to survives a relaunch
        if muted {
            var a = addr(kAudioDevicePropertyVolumeScalar, els[0])
            if let now = read(dev, &a, Float32(0)), now > 0.001 { UserDefaults.standard.set(now, forKey: key) }
        }
        let target: Float32 = muted ? 0 : (UserDefaults.standard.object(forKey: key) as? Float ?? 0.7)
        var ok = false
        for el in els {
            var a = addr(kAudioDevicePropertyVolumeScalar, el); var v = target
            if AudioObjectSetPropertyData(dev, &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &v) == noErr { ok = true }
        }
        return ok
    }

    static var muted: Bool { defaultInput().flatMap { isMuted($0) } ?? false }

    /// False when the microphone in use cannot be muted; then nothing else is touched either.
    @discardableResult static func setMuted(_ on: Bool) -> Bool {
        guard let main = defaultInput(), set(main, muted: on) else { return false }
        for dev in inputs() where dev != main { set(dev, muted: on) }
        return true
    }

    static func toggle() {
        guard defaultInput() != nil else { HUD.shared.show(symbol: "mic.badge.xmark", text: "No microphone found"); return }
        let on = !muted
        if setMuted(on) {
            Log.write("mic \(on ? "muted" : "on")")
            HUD.shared.show(symbol: on ? "mic.slash.fill" : "mic.fill", text: on ? "Mic muted" : "Mic on")
        } else {
            HUD.shared.show(symbol: "mic.badge.xmark", text: "This mic can't be muted")
        }
        StatusIcon.refresh()
    }
}

enum Audio {
    static func device() -> AudioObjectID? {
        var id = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        let err = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        return err == noErr && id != 0 ? id : nil
    }
    static func address(_ sel: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    }
    static func get<T: BitwiseCopyable>(_ dev: AudioObjectID, _ sel: AudioObjectPropertySelector, _ initial: T) -> T? {
        var addr = address(sel), value = initial
        var size = UInt32(MemoryLayout<T>.size)
        guard AudioObjectHasProperty(dev, &addr) else { return nil }
        return AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &value) == noErr ? value : nil
    }
    @discardableResult static func set<T: BitwiseCopyable>(_ dev: AudioObjectID, _ sel: AudioObjectPropertySelector, _ v: T) -> Bool {
        var addr = address(sel), value = v
        guard AudioObjectHasProperty(dev, &addr) else { return false }
        return AudioObjectSetPropertyData(dev, &addr, 0, nil, UInt32(MemoryLayout<T>.size), &value) == noErr
    }
    static let volumeSel = kAudioHardwareServiceDeviceProperty_VirtualMainVolume

    static func symbol(_ v: Float, muted: Bool) -> String {
        if muted || v <= 0.001 { return "speaker.slash.fill" }
        return v < 0.34 ? "speaker.wave.1.fill" : v < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }

    static func current() -> (level: Float32, muted: Bool)? {
        guard let dev = device(), let v = get(dev, volumeSel, Float32(0)) else { return nil }
        return (v, (get(dev, kAudioDevicePropertyMute, UInt32(0)) ?? 0) != 0)
    }

    // While sliding/dragging we keep our own level and the UI follows it every frame, but the device
    // only gets ~20 updates a second: Bluetooth/AirPlay outputs lag and jump when flooded.
    static var slideLevel: Float32? { didSet { if slideLevel == nil { flush() } } }
    static var slideMuted = false
    static var lastWrite = 0.0
    static var lastWritten: Float32 = -1
    static var flushScheduled = false
    static let writeInterval = 0.05
    private static var pendingLevel: Float32?

    @discardableResult static func begin() -> Bool {
        if slideLevel != nil { return true }
        guard let c = current() else {
            HUD.shared.show(symbol: "speaker.slash", text: "This output has no volume control"); return false
        }
        slideLevel = c.level
        lastWritten = c.level
        slideMuted = c.muted
        return true
    }

    static func nudge(_ delta: Double) {
        guard begin(), let l = slideLevel else { return }
        if (l >= 1 && delta > 0) || (l <= 0 && delta < 0) { Overscroll.push(delta) } else { Overscroll.reset() }
        apply(Float32(Double(l) + delta), hud: true)
    }

    static func apply(_ level: Float32, hud: Bool) {
        guard begin() else { return }
        let nv = min(1, max(0, level))
        if hud, let old = slideLevel { Haptic.detents(from: Double(old), to: Double(nv)) }
        slideLevel = nv
        pendingLevel = nv
        if slideMuted, nv > 0, let dev = device() { set(dev, kAudioDevicePropertyMute, UInt32(0)); slideMuted = false }
        if hud { HUD.shared.show(symbol: symbol(nv, muted: slideMuted), level: slideMuted ? 0 : Double(nv)) }
        Model.shared.levelChanged(volume: Double(nv), muted: slideMuted)
        let wait = lastWrite + writeInterval - now()
        if wait <= 0 { flush() }
        else if !flushScheduled {
            flushScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { flush() }
        }
    }

    static func end() { slideLevel = nil }

    static func flush() {
        flushScheduled = false
        guard let l = pendingLevel, abs(l - lastWritten) > 0.002, let dev = device() else { return }
        set(dev, volumeSel, l)
        lastWritten = l
        lastWrite = now()
        pendingLevel = nil
    }

    static var volumeBeforeMute: Float32?

    static func toggleMute() {
        guard let dev = device() else { return }
        guard let m = get(dev, kAudioDevicePropertyMute, UInt32(0)) else {
            // Output without a mute switch (common for Bluetooth): mute by volume instead.
            let v = get(dev, volumeSel, Float32(0)) ?? 0
            let target: Float32
            if v > 0.001 { volumeBeforeMute = v; target = 0 } else { target = volumeBeforeMute ?? 0.4 }
            set(dev, volumeSel, target)
            HUD.shared.show(symbol: symbol(target, muted: false), text: target == 0 ? "Muted" : "Unmuted")
            Model.shared.levelChanged(volume: Double(target), muted: false)
            return
        }
        let newMuted: UInt32 = m == 0 ? 1 : 0
        set(dev, kAudioDevicePropertyMute, newMuted)
        let v = get(dev, volumeSel, Float32(0)) ?? 0
        HUD.shared.show(symbol: symbol(v, muted: newMuted == 1), text: newMuted == 1 ? "Muted" : "Unmuted")
        Model.shared.levelChanged(volume: Double(v), muted: newMuted == 1)
    }
}

enum Brightness {
    static func builtinDisplay() -> CGDirectDisplayID? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var n: UInt32 = 0
        CGGetOnlineDisplayList(16, &ids, &n)
        return ids.prefix(Int(n)).first { CGDisplayIsBuiltin($0) != 0 }
    }
    static var slideLevel: Float?

    static func current() -> Float? {
        guard let id = builtinDisplay(), let get = DS.get else { return nil }
        var b: Float = 0
        _ = get(id, &b)
        return b
    }

    private static var keyCarry = 0.0
    static func nudge(_ delta: Double) {
        guard let base = slideLevel ?? current() else {
            // No direct control (macOS changed it, or no built-in display): fall back to the brightness keys.
            guard builtinDisplay() != nil else {
                HUD.shared.show(symbol: "sun.max", text: "Built-in display not available"); return
            }
            keyCarry += delta
            while abs(keyCarry) >= 1.0 / 16 {
                MediaKey.post(keyCarry > 0 ? 2 : 3) // NX_KEYTYPE_BRIGHTNESS_UP / DOWN
                keyCarry -= keyCarry > 0 ? 1.0 / 16 : -1.0 / 16
            }
            return
        }
        if (base >= 1 && delta > 0) || (base <= 0 && delta < 0) { Overscroll.push(delta) } else { Overscroll.reset() }
        set(Float(Double(base) + delta), hud: true)
    }

    static func set(_ value: Float, hud: Bool) {
        guard let id = builtinDisplay(), let s = DS.set else { return }
        let nb = min(1, max(0, value))
        if hud, let old = slideLevel ?? current() { Haptic.detents(from: Double(old), to: Double(nb)) }
        slideLevel = nb
        _ = s(id, nb)
        _ = DS.changed?(id, Double(nb))
        if hud { HUD.shared.show(symbol: nb < 0.4 ? "sun.min.fill" : "sun.max.fill", level: Double(nb)) }
        Model.shared.levelChanged(brightness: Double(nb))
    }
}

enum MediaKey {
    // NX_KEYTYPE_*: 7 mute, 16 play, 17 next, 18 previous
    static func post(_ key: Int32) {
        for down in [true, false] {
            let state: Int32 = down ? 0xA : 0xB
            let ev = NSEvent.otherEvent(with: .systemDefined, location: .zero,
                                        modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state << 8)),
                                        timestamp: 0, windowNumber: 0, context: nil, subtype: 8,
                                        data1: Int((key << 16) | (state << 8)), data2: -1)
            ev?.cgEvent?.post(tap: .cghidEventTap)
        }
    }
}

enum Keys {
    static let codes: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
        "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
        "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34,
        "p": 35, "return": 36, "enter": 36, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43,
        "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50, "delete": 51, "escape": 53, "esc": 53,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101,
        "f10": 109, "f11": 103, "f12": 111, "left": 123, "right": 124, "down": 125, "up": 126,
    ]
    static func press(_ combo: String) {
        var flags: CGEventFlags = []
        var key: CGKeyCode?
        for part in combo.lowercased().split(separator: "+").map(String.init) {
            switch part {
            case "cmd", "command": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "ctrl", "control": flags.insert(.maskControl)
            case "opt", "option", "alt": flags.insert(.maskAlternate)
            case "fn": flags.insert(.maskSecondaryFn)
            default: key = codes[part]
            }
        }
        guard let key else { HUD.shared.show(symbol: "keyboard", text: "Unknown key in \(combo)"); return }
        let src = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let ev = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: down)
            ev?.flags = flags
            ev?.post(tap: .cghidEventTap)
        }
    }
}

// MARK: - Event tap: freeze the cursor while sliding, eat tap-to-click in corners

enum EventTap {
    static var tap: CFMachPort?
    static var swallowUp = false
    /// Where the cursor is held during a slide.
    static var pinned: CGPoint?

    /// Freeze the cursor where the finger landed: undo the few pixels it moved before the slide engaged,
    /// detach it from the trackpad, and snap back on any move that still gets through.
    static func pin(at p: CGPoint) {
        DispatchQueue.main.async {
            pinned = p
            CGWarpMouseCursorPosition(p)
            CGAssociateMouseAndMouseCursorPosition(0)
            if let t = tap, !CGEvent.tapIsEnabled(tap: t) { CGEvent.tapEnable(tap: t, enable: true) }
        }
    }
    static func unpin() {
        DispatchQueue.main.async {
            guard pinned != nil else { return }
            pinned = nil
            CGAssociateMouseAndMouseCursorPosition(1)
        }
    }

    static func install() -> Bool {
        if tap != nil { return true }
        let types: [CGEventType] = [.mouseMoved, .leftMouseDragged, .leftMouseDown, .leftMouseUp, .keyDown, .keyUp]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let t = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: mask, callback: tapCallback, userInfo: nil) else { return false }
        tap = t
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, t, 0), .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        return true
    }
}

let tapCallback: CGEventTapCallBack = { _, type, event, _ in
    switch type {
    case .tapDisabledByTimeout, .tapDisabledByUserInput:
        Log.write("event tap was switched off by macOS (\(type == .tapDisabledByTimeout ? "timeout" : "user input")); re-enabled")
        if let t = EventTap.tap { CGEvent.tapEnable(tap: t, enable: true) }
    case .keyDown:
        Shared.lastKey = now()
        // While an app wheel's dial is up, the arrows, Return, Space and Esc are its own: the app in front never sees them.
        if WheelDial.shared.key(event.getIntegerValueField(.keyboardEventKeycode), flags: event.flags,
                                repeating: event.getIntegerValueField(.keyboardEventAutorepeat) != 0) { return nil }
    case .keyUp:
        if WheelDial.shared.keyUp(event.getIntegerValueField(.keyboardEventKeycode)) { return nil } // its press was taken: so is its release
    case .mouseMoved, .leftMouseDragged:
        if Shared.sliding {
            if let p = EventTap.pinned { CGWarpMouseCursorPosition(p) }
            return nil
        }
        if type == .mouseMoved { WheelDial.shared.pointerMoved() }
    case .leftMouseDown:
        if Settings.config.swallowCornerClicks, now() - Shared.lastCornerTap < 0.2 {
            EventTap.swallowUp = true
            return nil
        }
    case .leftMouseUp:
        if EventTap.swallowUp { EventTap.swallowUp = false; return nil }
    default: break
    }
    return Unmanaged.passUnretained(event)
}


// MARK: - Health check (private frameworks can change in any macOS update)

enum Health {
    /// Every private piece Nook leans on, checked once at launch and logged.
    static var touch: Bool { MT.createList != nil && MT.register != nil && MT.start != nil }
    static var brightness: Bool { DS.get != nil && DS.set != nil }
    static var motor: Bool { MT.actuatorCreate != nil && MT.actuate != nil }
    static func report() -> String {
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        return "health: touch=\(touch) brightness=\(brightness ? "direct" : "keys") haptics=\(motor ? "motor" : "system") macOS \(os)"
    }
}

// MARK: - Analytics

/// Anonymous product counts sent to PostHog: which version runs on which macOS, how far setup got, and how
/// often corners and edges are used. Each install is a random id. Touches, positions, custom shortcuts and
/// anything about the person or what is on screen never go out. Always on in a normal run; off under any
/// debug flag (tests, snapshots) and when NOOK_NO_ANALYTICS is set.
enum Analytics {
    private static let key = Bundle.main.object(forInfoDictionaryKey: "PostHogKey") as? String ?? ""
    private static let host = Bundle.main.object(forInfoDictionaryKey: "PostHogHost") as? String ?? ""
    static let enabled = !key.isEmpty
        && !CommandLine.arguments.dropFirst().contains { $0.hasPrefix("--") }
        && ProcessInfo.processInfo.environment["NOOK_NO_ANALYTICS"] == nil
    private static let queue = DispatchQueue(label: "analytics")
    private static let store = UserDefaults.standard
    private static var counts: [String: Int] = [:] // touched only on `queue`

    /// True on the launch that made the install id.
    private(set) static var firstRun = false
    static let installID: String = {
        if let id = store.string(forKey: "installID") { return id }
        let id = UUID().uuidString
        store.set(id, forKey: "installID")
        firstRun = true
        return id
    }()

    /// The name an action is reported under. A custom shortcut or shell command is "keys" or "shell", an app is "app", a wheel
    /// of apps is "wheel": what follows the colon (the keys, the command, which apps) never leaves the Mac, and neither does
    /// any name Nook does not ship.
    static func kind(_ action: String) -> String {
        let name = action.split(separator: ":", maxSplits: 1).first.map(String.init) ?? ""
        return ["mute", "micMute", "playPause", "next", "previous", "lock", "missionControl", "keys", "shell", "open", "app", "wheel",
                "volume", "brightness", "none"].contains(name) ? name : "other"
    }

    static func track(_ event: String, _ props: [String: Any] = [:]) {
        guard enabled, let url = URL(string: host + "/i/v0/e/") else { return }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        var p = props
        p["version"] = Updater.current
        p["macos"] = "\(os.majorVersion).\(os.minorVersion)"
        #if arch(arm64)
        p["arch"] = "arm64"
        #else
        p["arch"] = "x86_64"
        #endif
        p["$lib"] = "nook-mac"
        p["$process_person_profile"] = false // events only: no person profile is kept for an install
        let body: [String: Any] = ["api_key": key, "event": event, "distinct_id": installID, "properties": p,
                                   "timestamp": ISO8601DateFormatter().string(from: Date())]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 15
        req.httpBody = data
        URLSession.shared.dataTask(with: req) { _, resp, err in
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code != 200 { Log.write("analytics: \(event) not sent (\(err?.localizedDescription ?? "status \(code)"))") }
        }.resume()
    }

    /// Adds one to a running total. Totals leave once a day inside "daily_summary", never one event per touch.
    static func count(_ name: String) {
        guard enabled else { return }
        queue.async {
            if counts.isEmpty { counts = store.dictionary(forKey: "analyticsCounts") as? [String: Int] ?? [:] }
            counts[name, default: 0] += 1
            store.set(counts, forKey: "analyticsCounts")
            if !store.bool(forKey: "analyticsActivated") { // the last step of the setup funnel: the first real use
                store.set(true, forKey: "analyticsActivated")
                track("first_action", ["kind": name])
            }
        }
    }

    /// Sends the day's totals and the current setup, at most once every 20 hours. Called at launch, on wake and
    /// by a daily timer, so one arrives on every day the app runs: that is the daily-active signal.
    static func daily() {
        guard enabled else { return }
        let cfg = Settings.config
        queue.async {
            let last = store.double(forKey: "analyticsSummaryAt"), t = Date().timeIntervalSince1970
            if last == 0 { store.set(t, forKey: "analyticsSummaryAt"); return } // the first day reports tomorrow
            guard t - last > 20 * 3600 else { return }
            let day = store.dictionary(forKey: "analyticsCounts") as? [String: Int] ?? [:]
            var p: [String: Any] = day
            p["actions"] = day.values.reduce(0, +) // corners fired plus slides started since the last summary
            p["active"] = !day.isEmpty
            for (corner, action) in cfg.corners { p["set_" + corner] = kind(action) }
            p["set_leftEdge"] = kind(cfg.leftEdge)
            p["set_rightEdge"] = kind(cfg.rightEdge)
            p["set_haptics"] = cfg.haptics
            p["set_appearance"] = cfg.appearance
            p["set_openAtLogin"] = cfg.openAtLogin
            counts = [:]
            store.removeObject(forKey: "analyticsCounts")
            store.set(t, forKey: "analyticsSummaryAt")
            track("daily_summary", p)
        }
    }
}

// MARK: - Update check

/// Features that are built but not out. Each is off on every Mac, shows nowhere in the app and is in no saved setup,
/// until it is switched on by hand on one Mac: `defaults write local.aj.trackpadcorners <name> -bool true`, then reopen Nook.
enum Flags {
    static func on(_ name: String, in d: UserDefaults = .standard) -> Bool { d.bool(forKey: name) }
    /// The app wheel: up to four apps on a spot, picked from a dial.
    static var appWheel: Bool { on("appWheel") }
}

/// Asks GitHub for the latest release: at launch, once a day, and whenever the Mac is back online or awake.
/// What each release changed that a person would notice, oldest first. A release with nothing to see
/// (fixes, counts, plumbing) has no line here and arrives without a word.
enum WhatsNew {
    struct Line: Equatable { let version: String, title: String, how: String }
    static let notes: [Line] = [
        Line(version: "1.8", title: "Any spot can open an app.", how: "CLICK A LABEL · OPEN APP"),
    ]
    /// The lines for a copy that last ran as `from` and is now `now`: newest first, three at most.
    static func since(_ from: String, upTo now: String) -> [Line] {
        Array(notes.filter { Updater.isNewer($0.version, than: from) && !Updater.isNewer($0.version, than: now) }.reversed().prefix(3))
    }
}

enum Updater {
    static let api = URL(string: "https://api.github.com/repos/jinyang-ai/nook/releases/latest")!

    // When GitHub last answered (wall clock, so sleep counts) and whether a check is in flight. Main thread only.
    private static var lastAnswer = 0.0, checking = false
    /// The least time between two checks made because the Mac came back. GitHub allows 60 calls an hour per network.
    static let rest = 1800.0
    static func due(now: Double, lastAnswer: Double, checking: Bool) -> Bool { !checking && now - lastAnswer >= rest }

    /// For the moments a Mac that was offline or asleep is back, so it does not wait up to a day for the update:
    /// checks now, unless GitHub answered within the last half hour or a check is already running.
    static func checkIfDue(_ why: String) {
        DispatchQueue.main.async {
            guard due(now: Date().timeIntervalSince1970, lastAnswer: lastAnswer, checking: checking) else { return }
            Log.write("update check: \(why)")
            check()
        }
    }
    static var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    /// "1.10" > "1.9"; ignores a leading "v".
    static func isNewer(_ a: String, than b: String) -> Bool {
        let p = { (s: String) in s.trimmingCharacters(in: CharacterSet(charactersIn: "vV")).split(separator: ".").map { Int($0) ?? 0 } }
        let x = p(a), y = p(b)
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    /// Asks GitHub for the latest release. A newer one is downloaded and swapped in by itself (`autoUpdate`);
    /// when that is off or cannot be done, the panel shows a link to the release instead.
    /// `done` is for the debug flag: it gets the outcome, and the app is then not relaunched.
    static func check(then done: ((String) -> Void)? = nil) {
        guard Settings.config.checkForUpdates else { done?("checkForUpdates is off"); return }
        let from = current
        checking = true
        var req = URLRequest(url: api)
        req.setValue("Nook", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 15
        URLSession.shared.dataTask(with: req) { data, _, _ in
            let answered = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["tag_name"] is String
            DispatchQueue.main.async { checking = false; if answered { lastAnswer = Date().timeIntervalSince1970 } }
            guard let data, let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = j["tag_name"] as? String, let page = (j["html_url"] as? String).flatMap(URL.init(string:)) else { done?("no release read"); return }
            guard isNewer(tag, than: from) else { done?("up to date (\(from))"); return }
            let v = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
            Log.write("update available: \(v)")
            let link = { DispatchQueue.main.async { Model.shared.update = Model.Update(version: v, url: page) } }
            let zip = (j["assets"] as? [[String: Any]])?.first { $0["name"] as? String == "Nook.zip" }
                .flatMap { $0["browser_download_url"] as? String }.flatMap(URL.init(string:))
            guard Settings.config.autoUpdate, let zip, zip.scheme == "https", zip.host == "github.com" else { link(); done?("link shown for \(v)"); return }
            URLSession.shared.downloadTask(with: zip) { file, resp, _ in
                var why: String? = "download failed"
                if let file, (resp as? HTTPURLResponse)?.statusCode == 200 { why = install(zip: file, expecting: v) }
                if let why { Log.write("auto-update to \(v) not done: \(why)"); link(); done?("not installed: \(why)"); return }
                Log.write("updated \(from) -> \(v), relaunching")
                if let done { done("installed \(v)") } else { relaunch(from: from) }
            }.resume()
        }.resume()
    }

    /// Swaps this copy of the app for the one in the zip. Returns why not, or nil when done.
    /// Only a newer build signed with the same certificate as this copy is taken, which also keeps the Accessibility grant.
    static func install(zip: URL, expecting version: String) -> String? {
        let fm = FileManager.default, here = Bundle.main.bundleURL
        guard here.pathExtension == "app", !here.path.contains("/AppTranslocation/") else { return "not run from an installed copy" }
        // A folder on the app's own volume, so the swap is a rename.
        guard let tmp = try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: here, create: true) else { return "no temporary folder" }
        defer { try? fm.removeItem(at: tmp) }
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", zip.path, tmp.path]
        guard (try? unzip.run()) != nil else { return "unzip did not start" }
        unzip.waitUntilExit()
        let new = tmp.appendingPathComponent("Nook.app")
        guard unzip.terminationStatus == 0, fm.fileExists(atPath: new.path) else { return "no Nook.app in the download" }
        guard let info = NSDictionary(contentsOf: new.appendingPathComponent("Contents/Info.plist")),
              let v = info["CFBundleShortVersionString"] as? String, v == version, isNewer(v, than: current) else { return "the download is not version \(version)" }
        if let why = signedLikeThis(new) { return why }
        do { _ = try fm.replaceItemAt(here, withItemAt: new) } catch { return "swap failed: \(error.localizedDescription)" }
        return nil
    }

    /// Nil when the app at `url` is intact and meets this copy's own designated requirement (same identifier, same certificate).
    /// A copy built without the certificate is known only by its own hash, so no download matches it and it keeps the link.
    static func signedLikeThis(_ url: URL) -> String? {
        var me: SecCode?, mine: SecStaticCode?, req: SecRequirement?, other: SecStaticCode?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me,
              SecCodeCopyStaticCode(me, [], &mine) == errSecSuccess, let mine,
              SecCodeCopyDesignatedRequirement(mine, [], &req) == errSecSuccess, let req else { return "this copy has no signature to compare with" }
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &other) == errSecSuccess, let other else { return "the download is not signed" }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        let status = SecStaticCodeCheckValidity(other, flags, req)
        return status == errSecSuccess ? nil : "the download is not signed like this copy (\(status))"
    }

    static var relaunching = false // an update is swapping copies: the next one carries on, so quit hooks stand down
    /// Starts the new copy once this one has quit. The next launch says which version it came from.
    static func relaunch(from: String) {
        UserDefaults.standard.set(from, forKey: "updatedFrom")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done; open \"$0\"", Bundle.main.bundlePath]
        try? p.run()
        relaunching = true
        DispatchQueue.main.async { NSApp.terminate(nil) }
    }
}
