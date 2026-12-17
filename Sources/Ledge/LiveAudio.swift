import SwiftUI
import AppKit
import Combine
import CoreAudio
import AudioToolbox
import os
import ServiceManagement
import ApplicationServices

// MARK: - Live audio (Core Audio process tap)

/// Bar heights (0...1, low to high frequencies), written by the audio thread and read by the bars.
final class AudioLevels: Sendable {
    struct Reading: Sendable {
        var bands: [Float] = Array(repeating: 0, count: audioBands.count)
        /// When the last block of audio arrived (uptime, nanoseconds).
        var updated: UInt64 = 0
        /// Whether any non-silent audio has arrived since the tap started. Without permission the tap
        /// only delivers silence, so this staying false means the bars should keep the simulated dance.
        var heardSound = false
    }

    private let state = OSAllocatedUnfairLock(initialState: Reading())

    func write(_ reading: Reading) { state.withLock { $0 = reading } }
    func reset() { state.withLock { $0 = Reading() } }

    /// The latest bar heights, or nil when no live audio is coming in.
    func liveBands() -> [Float]? {
        let r = state.withLock { $0 }
        let now = DispatchTime.now().uptimeNanoseconds
        guard r.heardSound, now >= r.updated, now - r.updated < 500_000_000 else { return nil }
        return r.bands
    }

    /// Whether audio blocks (even silent ones) are still arriving from the tap.
    func isReceiving() -> Bool {
        let updated = state.withLock { $0.updated }
        let now = DispatchTime.now().uptimeNanoseconds
        return now >= updated && now - updated < 1_000_000_000
    }
}

/// Splits the audio into one frequency band per bar (band-pass filters) and turns each band's
/// loudness into a bar height. Each band has its own auto gain, so the treble bar moves as much as
/// the bass bar and quiet songs fill the bars as well as loud ones. Only used on the audio thread.
final class BandAnalyzer: @unchecked Sendable {
    /// A band-pass biquad (RBJ cookbook, 0 dB peak gain).
    private struct BandPass {
        var b0: Float, a1: Float, a2: Float
        var x1: Float = 0, x2: Float = 0, y1: Float = 0, y2: Float = 0

        init(low: Double, high: Double, sampleRate: Double) {
            let center = min((low * high).squareRoot(), sampleRate * 0.45)
            let q = center / (high - low)
            let w0 = 2 * Double.pi * center / sampleRate
            let alpha = sin(w0) / (2 * q)
            let a0 = 1 + alpha
            b0 = Float(alpha / a0)
            a1 = Float(-2 * cos(w0) / a0)
            a2 = Float((1 - alpha) / a0)
        }

        mutating func run(_ x: Float) -> Float {
            // b1 is 0 and b2 is -b0 for a band-pass.
            let y = b0 * (x - x2) - a1 * y1 - a2 * y2
            x2 = x1; x1 = x; y2 = y1; y1 = y
            return y
        }
    }

    private let levels: AudioLevels
    private let sampleRate: Float
    private var filters: [BandPass]
    private var energy: [Float]
    private var peakDb: [Float]
    private var shown: [Float]
    private var heardSound = false
    /// The mono mix of one audio block, kept between blocks so it isn't reallocated each time.
    private var mono: [Float] = []

    init(sampleRate: Double, levels: AudioLevels) {
        self.levels = levels
        self.sampleRate = Float(sampleRate)
        filters = audioBands.map { BandPass(low: $0.low, high: $0.high, sampleRate: sampleRate) }
        energy = Array(repeating: 0, count: audioBands.count)
        peakDb = Array(repeating: -60, count: audioBands.count)
        shown = Array(repeating: 0, count: audioBands.count)
    }

    func process(_ buffers: UnsafeMutableAudioBufferListPointer) {
        // The tap delivers 32-bit float samples; mix every channel down to mono.
        var channels = 0
        var frames = Int.max
        for b in buffers where b.mData != nil {
            let ch = max(1, Int(b.mNumberChannels))
            channels += ch
            frames = min(frames, Int(b.mDataByteSize) / (MemoryLayout<Float>.size * ch))
        }
        guard channels > 0, frames > 0, frames != .max else { return }
        let scale = 1 / Float(channels)

        // Mix down to mono first, then run each band's filter over the whole block with the filter in
        // a local variable. (Filtering sample by sample through the class's arrays paid Swift's
        // access checks on every sample of every band: most of this thread's time.)
        if mono.count < frames { mono = Array(repeating: 0, count: frames) }
        var anySound = false
        mono.withUnsafeMutableBufferPointer { out in
            for f in 0..<frames { out[f] = 0 }
            for b in buffers {
                guard let data = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
                let ch = max(1, Int(b.mNumberChannels))
                for f in 0..<frames {
                    var s: Float = 0
                    for c in 0..<ch { s += data[f * ch + c] }
                    out[f] += s
                }
            }
            for f in 0..<frames {
                out[f] *= scale
                if out[f] != 0 { anySound = true }
            }
        }
        if anySound { heardSound = true }
        mono.withUnsafeBufferPointer { input in
            for i in filters.indices {
                var filter = filters[i]
                var sum: Float = 0
                for f in 0..<frames {
                    let y = filter.run(input[f])
                    sum += y * y
                }
                filters[i] = filter
                energy[i] += sum
            }
        }

        let dt = Float(frames) / sampleRate
        for i in filters.indices {
            let rms = (energy[i] / Float(frames)).squareRoot()
            energy[i] = 0
            let db = 20 * log10(max(rms, 1e-7))
            // Auto gain: follow the band's recent peak, falling slowly after loud parts.
            peakDb[i] = max(db, max(-60, peakDb[i] - audioPeakFall * dt))
            var target = min(1, max(0, (db - peakDb[i] + audioRangeDb) / audioRangeDb))
            target = db < -70 ? 0 : pow(target, audioContrast)
            // Rise instantly, fall at a steady pace, like a real level meter.
            shown[i] = target >= shown[i] ? target : max(target, shown[i] - audioRelease * dt)
        }

        levels.write(.init(bands: shown,
                           updated: DispatchTime.now().uptimeNanoseconds,
                           heardSound: heardSound))
    }
}

/// Small Core Audio property helpers.
enum CA {
    static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector,
                                   mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    static func read<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, as value: T) -> T? {
        var addr = address(selector)
        var size = UInt32(MemoryLayout<T>.size)
        var result = value
        let err = withUnsafeMutablePointer(to: &result) {
            AudioObjectGetPropertyData(object, &addr, 0, nil, &size, $0)
        }
        return err == noErr ? result : nil
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var ref: Unmanaged<CFString>?
        let err = withUnsafeMutablePointer(to: &ref) {
            AudioObjectGetPropertyData(object, &addr, 0, nil, &size, $0)
        }
        guard err == noErr, let ref else { return nil }
        return ref.takeRetainedValue() as String
    }

    static func objectList(_ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        var addr = address(selector)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    struct Failure: Error { let status: OSStatus }

    static func check(_ status: OSStatus) throws {
        if status != noErr { throw Failure(status: status) }
    }
}

/// A private tap on Spotify's audio output, wrapped in a private aggregate device so it can be read.
/// The tap doesn't change what you hear.
@available(macOS 14.2, *)
final class ProcessTap {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var deviceID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?

    func start(processes: [AudioObjectID], levels: AudioLevels, queue: DispatchQueue) throws {
        let description = CATapDescription(stereoMixdownOfProcesses: processes)
        description.uuid = UUID()
        description.isPrivate = true
        description.muteBehavior = .unmuted
        try CA.check(AudioHardwareCreateProcessTap(description, &tapID))

        var format = AudioStreamBasicDescription()
        format = CA.read(tapID, kAudioTapPropertyFormat, as: format) ?? format
        let sampleRate = format.mSampleRate > 0 ? format.mSampleRate : 48_000

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Ledge Tap",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: description.uuid.uuidString,
                kAudioSubTapDriftCompensationKey: true
            ]]
        ]
        try CA.check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &deviceID))

        let analyzer = BandAnalyzer(sampleRate: sampleRate, levels: levels)
        try CA.check(AudioDeviceCreateIOProcIDWithBlock(&procID, deviceID, queue) { _, input, _, _, _ in
            analyzer.process(UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)))
        })
        try CA.check(AudioDeviceStart(deviceID, procID))
    }

    func stop() {
        if deviceID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(deviceID, procID)
                AudioDeviceDestroyIOProcID(deviceID, procID)
            }
            AudioHardwareDestroyAggregateDevice(deviceID)
        }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        procID = nil
        deviceID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
    }
}

/// Runs the tap only while Spotify is playing (so the system's "recording audio" indicator isn't
/// on while paused), and rebuilds it if Spotify restarts or the audio stops arriving.
final class AudioMeter: @unchecked Sendable {
    private static let log = Logger(subsystem: "app.ledge.Ledge", category: "audio")
    let levels = AudioLevels()
    private let queue = DispatchQueue(label: "notch.audio.control")
    private let ioQueue = DispatchQueue(label: "notch.audio.io", qos: .userInteractive)
    // Only touched on `queue`.
    private var tap: AnyObject?
    private var tappedProcesses: [AudioObjectID] = []
    private var startedAt: UInt64 = 0

    func setActive(_ active: Bool) {
        queue.async { self.update(active: active) }
    }

    private func update(active: Bool) {
        guard #available(macOS 14.2, *) else { return }
        guard active else {
            stop()
            startedAt = 0  // resuming playback starts the tap right away
            return
        }

        let processes = Self.spotifyProcesses()
        let now = DispatchTime.now().uptimeNanoseconds
        let sinceStart = now - startedAt
        if tap != nil, processes == tappedProcesses {
            // Healthy, or too soon to judge. Otherwise (no audio blocks for 3 s) rebuild it below.
            let stalled = !levels.isReceiving() && sinceStart > 3_000_000_000
            if !stalled { return }
        }
        // Don't retry more than every 10 s if it keeps failing or stalling.
        if startedAt != 0, sinceStart < 10_000_000_000, processes == tappedProcesses { return }

        stop()
        guard !processes.isEmpty else { return }
        startedAt = now
        tappedProcesses = processes
        let newTap = ProcessTap()
        do {
            try newTap.start(processes: processes, levels: levels, queue: ioQueue)
            tap = newTap
            Self.log.info("Audio tap started on \(processes.count) Spotify process(es)")
        } catch {
            newTap.stop()
            Self.log.error("Audio tap failed: \(String(describing: error))")
        }
    }

    @available(macOS 14.2, *)
    private func stop() {
        (tap as? ProcessTap)?.stop()
        tap = nil
        levels.reset()
    }

    /// Core Audio's objects for Spotify and its helper processes.
    @available(macOS 14.2, *)
    private static func spotifyProcesses() -> [AudioObjectID] {
        CA.objectList(kAudioHardwarePropertyProcessObjectList)
            .filter { CA.string($0, kAudioProcessPropertyBundleID)?.hasPrefix("com.spotify.client") == true }
            .sorted()
    }
}
