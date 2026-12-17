import SwiftUI
import AppKit
import Combine
import CoreAudio
import AudioToolbox
import os
import ServiceManagement
import ApplicationServices

// MARK: - Trackpad gestures (anywhere on screen)

enum TrackpadGesture: Sendable { case playPause, next, previous }

/// Wherever the pointer is: a three-finger tap plays / pauses, and a tip-tap skips (rest two fingers,
/// tap a third to their right for the next track or to their left for the previous one). macOS uses
/// neither by default (a three-finger tap only if "Look up" is set to it), unlike three- and
/// four-finger swipes, which switch spaces.
///
/// macOS has no public way to see touches meant for other apps, so this reads the trackpad through
/// Apple's private MultitouchSupport framework (as BetterTouchTool and similar apps do). It only
/// listens: the touches still reach macOS and the app in front. Needs no permission. If a future
/// macOS changes the framework, the gestures simply stop working; nothing else is affected.
final class TrackpadGestures: @unchecked Sendable {
    private typealias Device = UnsafeMutableRawPointer
    private typealias FrameCallback = @convention(c) (Device?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32
    private typealias CreateList = @convention(c) () -> Unmanaged<CFArray>?
    private typealias Register = @convention(c) (Device, FrameCallback) -> Void
    private typealias Start = @convention(c) (Device, Int32) -> Int32
    private typealias Stop = @convention(c) (Device) -> Int32

    /// Called on the main thread.
    var onGesture: (@MainActor (TrackpadGesture) -> Void)?

    private let lock = NSLock()
    private var devices: [Device] = []
    private var deviceList: CFArray?
    private let api: (create: CreateList, register: Register, unregister: Register, start: Start, stop: Stop)?

    /// The callback is a plain C function, so it finds this object through a global.
    nonisolated(unsafe) private(set) static var current: TrackpadGestures?

    init() {
        let path = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
        if let h = dlopen(path, RTLD_NOW),
           let c = dlsym(h, "MTDeviceCreateList"), let r = dlsym(h, "MTRegisterContactFrameCallback"),
           let u = dlsym(h, "MTUnregisterContactFrameCallback"),
           let s = dlsym(h, "MTDeviceStart"), let t = dlsym(h, "MTDeviceStop") {
            api = (unsafeBitCast(c, to: CreateList.self), unsafeBitCast(r, to: Register.self),
                   unsafeBitCast(u, to: Register.self), unsafeBitCast(s, to: Start.self),
                   unsafeBitCast(t, to: Stop.self))
        } else {
            api = nil
        }
        Self.current = self
    }

    var isAvailable: Bool { api != nil }

    /// True when at least one trackpad (built-in or Magic Trackpad) is being listened to.
    var hasTrackpad: Bool { lock.withLock { !devices.isEmpty } }

    /// Starts (or restarts, after sleep or a trackpad being connected) listening to every trackpad.
    func start() {
        stop()
        guard let api, let list = api.create()?.takeRetainedValue() else { return }
        var started: [Device] = []
        for i in 0..<CFArrayGetCount(list) {
            guard let raw = CFArrayGetValueAtIndex(list, i) else { continue }
            let device = UnsafeMutableRawPointer(mutating: raw)
            api.register(device, Self.frame)
            _ = api.start(device, 0)
            started.append(device)
        }
        lock.withLock {
            deviceList = list   // keeps the devices alive
            devices = started
            reset()
        }
    }

    func stop() {
        guard let api else { return }
        let old = lock.withLock { () -> [Device] in
            let d = devices
            devices = []
            return d
        }
        for device in old {
            api.unregister(device, Self.frame)
            _ = api.stop(device)
        }
        lock.withLock { deviceList = nil }
    }

    // MARK: Recognising the gestures

    private struct Finger {
        var down: Double
        var start: CGPoint
        var pos: CGPoint
        var moved: CGFloat = 0
        /// Most fingers on the trackpad at once while this one was down.
        var crowd: Int
        /// For a tip-tap: the two fingers already resting when this one landed, and where they were.
        var rests: [Int32: CGPoint] = [:]
        /// Landed beside two fingers that were already resting: likely a tip-tap.
        var tipTapCandidate = false
    }

    // For the click filter: a likely tip-tap finger is down, or one lifted a moment ago.
    private var candidatesDown = 0
    private var candidateLiftedAt = -Double.infinity

    /// True while macOS might be turning a tip-tap's tapping finger into a click (Tap to click), so the
    /// click filter can drop it. Called from the event tap.
    var isTipTapping: Bool {
        lock.withLock {
            candidatesDown > 0 || ProcessInfo.processInfo.systemUptime - candidateLiftedAt < 0.3
        }
    }

    private var fingers: [Int32: Finger] = [:]
    // A "session" runs from the first finger down to the last finger up.
    private var sessionStart = 0.0
    private var sessionMax = 0
    private var threeLanded: Double?
    /// How far any finger slid during the session.
    private var sessionMoved: CGFloat = 0
    private var tapFired = false

    private func reset() {
        fingers = [:]
        sessionMax = 0
        threeLanded = nil
        sessionMoved = 0
        tapFired = false
        candidatesDown = 0
    }

    // The MTTouch struct: identifier at byte 16, state at 20, normalised position (0...1) at 32 / 36.
    private static let touchSize = 96

    private static let frame: FrameCallback = { _, touches, count, time, _ in
        guard let me = TrackpadGestures.current else { return 0 }
        var points: [Int32: CGPoint] = [:]
        if let touches, count > 0 {
            for i in 0..<Int(count) {
                let t = touches + i * touchSize
                let state = t.load(fromByteOffset: 20, as: Int32.self)
                // 3 = touching down, 4 = touching, 5 = lifting.
                guard (3...5).contains(state) else { continue }
                let id = t.load(fromByteOffset: 16, as: Int32.self)
                let x = t.load(fromByteOffset: 32, as: Float.self)
                let y = t.load(fromByteOffset: 36, as: Float.self)
                points[id] = CGPoint(x: CGFloat(x), y: CGFloat(y))
            }
        }
        if let gesture = me.lock.withLock({ me.handle(points, at: time) }) {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { TrackpadGestures.current?.onGesture?(gesture) }
            }
        }
        return 0
    }

    /// Runs under the lock for every frame the trackpad reports.
    private func handle(_ points: [Int32: CGPoint], at time: Double) -> TrackpadGesture? {
        if fingers.isEmpty && !points.isEmpty { sessionStart = time }
        let n = points.count
        sessionMax = max(sessionMax, n)
        if n == 3, threeLanded == nil, sessionMax == 3 { threeLanded = time }

        // Fingers that just landed, and ones still down.
        for (id, p) in points {
            if var f = fingers[id] {
                f.moved = max(f.moved, hypot(p.x - f.start.x, p.y - f.start.y))
                sessionMoved = max(sessionMoved, f.moved)
                f.pos = p
                f.crowd = max(f.crowd, n)
                fingers[id] = f
            } else {
                var f = Finger(down: time, start: p, pos: p, crowd: n)
                if n == 3, fingers.count == 2 {
                    f.rests = fingers.mapValues(\.pos)
                    if fingers.values.allSatisfy({ time - $0.down > 0.15 }) {
                        f.tipTapCandidate = true
                        candidatesDown += 1
                    }
                }
                fingers[id] = f
            }
        }

        var result: TrackpadGesture?
        let lifted = fingers.filter { points[$0.key] == nil }
        if !lifted.isEmpty {
            // A three-finger tap: three fingers landed together, barely moved, and are lifting quickly.
            // It counts as the first finger comes up, while the others still touch, so the haptic is felt.
            if !tapFired, sessionMax == 3, let landed = threeLanded,
               landed - sessionStart < 0.12, time - landed < 0.3, sessionMoved < 0.03 {
                tapFired = true
                result = .playPause
            }
            for (id, f) in lifted {
                fingers[id] = nil
                if f.tipTapCandidate {
                    candidatesDown = max(0, candidatesDown - 1)
                    candidateLiftedAt = ProcessInfo.processInfo.systemUptime
                }
                if result == nil, !tapFired { result = tipTap(f, at: time) }
            }
        }
        if n == 0 { reset() }
        return result
    }

    /// A tip-tap: two fingers rest, and a third taps to their left (previous) or right (next). The two
    /// can stay down to tip-tap again. Two resting fingers make it hard to do by accident.
    private func tipTap(_ f: Finger, at time: Double) -> TrackpadGesture? {
        guard f.crowd == 3, f.rests.count == 2 else { return nil }
        var restXs: [CGFloat] = []
        for (id, at) in f.rests {
            guard let rest = fingers[id],
                  f.down - rest.down > 0.15,                                  // resting well before the tap
                  hypot(rest.pos.x - at.x, rest.pos.y - at.y) < 0.025         // and held still through it
            else { return nil }
            restXs.append(rest.pos.x)
        }
        guard time - f.down < 0.3, f.moved < 0.03 else { return nil }         // a quick tap, no slide
        if f.start.x < restXs.min()! - 0.05 { return .previous }
        if f.start.x > restXs.max()! + 0.05 { return .next }
        return nil                                                            // between them: nothing
    }

    /// True when macOS's "Look up" is set to a three-finger tap, which would clash.
    static var systemUsesThreeFingerTap: Bool {
        for domain in ["com.apple.AppleMultitouchTrackpad", "com.apple.driver.AppleBluetoothMultitouch.trackpad"] {
            if let v = CFPreferencesCopyAppValue("TrackpadThreeFingerTapGesture" as CFString,
                                                 domain as CFString) as? Int, v != 0 { return true }
        }
        return false
    }
}

/// The permission to hear other apps' audio (for the live equalizer). macOS has no public way to ask
/// whether it's granted, so this uses the private TCC calls Apple's own audio-capture sample code uses.
@MainActor
enum AudioAccess {
    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int32
    // The reply arrives after the prompt is answered, so macOS keeps the block: it must be @escaping,
    // or Swift stops the app the moment the call returns while macOS still holds it.
    private typealias Request = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void
    private static let service = "kTCCServiceAudioCapture" as CFString
    private static let tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)

    /// 0 granted, 1 denied, 2 not asked yet (or the check isn't available).
    private static var status: Int32 {
        guard let f = dlsym(tcc, "TCCAccessPreflight") else { return 2 }
        return unsafeBitCast(f, to: Preflight.self)(service, nil)
    }

    static var granted: Bool { status == 0 }

    /// Not asked yet: macOS's own prompt. Declined before: opens the setting, since macOS won't ask twice.
    static func request(_ done: @escaping @MainActor () -> Void) {
        if status == 2, let f = dlsym(tcc, "TCCAccessRequest") {
            unsafeBitCast(f, to: Request.self)(service, nil) { _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { done() } }
            }
        } else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// With "Tap to click" on, macOS also turns a tip-tap's tapping finger into a click on whatever is under
/// the pointer. This drops that one click (press and release). It needs the Accessibility permission;
/// without it everything else works and the tip-tap just clicks too.
@MainActor
final class TipTapClickFilter {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    nonisolated(unsafe) private static var port: CFMachPort?
    nonisolated(unsafe) private static var droppingUp = false

    static var hasAccess: Bool { AXIsProcessTrusted() }
    var isRunning: Bool { tap != nil }

    /// Runs the filter while gestures are on and access is granted. Cheap to call often.
    func update(enabled: Bool) {
        if enabled && Self.hasAccess { install() } else { remove() }
    }

    /// Asks for Accessibility access (macOS shows its prompt the first time) and opens the setting.
    static func requestAccess() {
        // kAXTrustedCheckOptionPrompt's value, spelled out (the constant isn't usable under Swift 6).
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private func install() {
        guard tap == nil else { return }
        let mask = (1 << CGEventType.leftMouseDown.rawValue) | (1 << CGEventType.leftMouseUp.rawValue)
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                           options: .defaultTap, eventsOfInterest: CGEventMask(mask),
                                           callback: Self.callback, userInfo: nil) else { return }
        let src = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        tap = port
        source = src
        Self.port = port
    }

    private func remove() {
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        CFMachPortInvalidate(tap)
        self.tap = nil
        source = nil
        Self.port = nil
        Self.droppingUp = false
    }

    private static let callback: CGEventTapCallBack = { _, type, event, _ in
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let port = TipTapClickFilter.port { CGEvent.tapEnable(tap: port, enable: true) }
        case .leftMouseDown:
            if TrackpadGestures.current?.isTipTapping == true {
                TipTapClickFilter.droppingUp = true
                return nil
            }
        case .leftMouseUp:
            if TipTapClickFilter.droppingUp {
                TipTapClickFilter.droppingUp = false
                return nil
            }
        default:
            break
        }
        return Unmanaged.passUnretained(event)
    }
}
