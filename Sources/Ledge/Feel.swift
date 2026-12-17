import SwiftUI
import AppKit
import Combine
import CoreAudio
import AudioToolbox
import os
import ServiceManagement
import ApplicationServices

// MARK: - Feel: haptics and reduced motion

/// Trackpad haptics, used only where nothing physical clicks: a swipe that skips a track, scrubbing
/// that snaps to the start, volume reaching its end. A real button click is already felt.
enum Haptics {
    @MainActor static func tick(_ pattern: NSHapticFeedbackManager.FeedbackPattern = .alignment) {
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }
}

/// The menu's sounds: the Tactile design palette (the sine sounds on 4hands.dev/tactile-design),
/// made here sample for sample. Each layer is a sine that starts at its gain and dies away
/// exponentially (time constant decay / 3), like the site's Web Audio envelope. Silent when
/// "Play user interface sound effects" is off in System Settings > Sound.
@MainActor
enum UISound {
    enum Kind { case click, toggleOn, toggleOff, copy, tabSwitch }

    /// One sine layer: pitch (Hz), decay and release (s), peak gain, start delay (s).
    private struct Layer { var frequency: Double; var decay: Double; var release: Double; var gain: Double; var delay = 0.0 }

    private static let recipes: [Kind: [Layer]] = [
        .click:     [Layer(frequency: 800, decay: 0.015, release: 0.005, gain: 0.10)],
        .toggleOn:  [Layer(frequency: 880, decay: 0.020, release: 0.006, gain: 0.08),
                     Layer(frequency: 1320, decay: 0.020, release: 0.006, gain: 0.07, delay: 0.03)],
        .toggleOff: [Layer(frequency: 1320, decay: 0.020, release: 0.006, gain: 0.08),
                     Layer(frequency: 880, decay: 0.020, release: 0.006, gain: 0.07, delay: 0.03)],
        .tabSwitch: [Layer(frequency: 1050, decay: 0.015, release: 0.005, gain: 0.07)],
        .copy:      [Layer(frequency: 1000, decay: 0.012, release: 0.004, gain: 0.08),
                     Layer(frequency: 1200, decay: 0.012, release: 0.004, gain: 0.07, delay: 0.035)]
    ]
    private static var cache: [Kind: Data] = [:]

    static func play(_ kind: Kind) {
        if let enabled = UserDefaults.standard.object(forKey: "com.apple.sound.uiaudio.enabled") as? Bool,
           !enabled { return }
        let data = cache[kind] ?? render(recipes[kind] ?? [])
        cache[kind] = data
        NSSound(data: data)?.play()
    }

    private static func render(_ layers: [Layer]) -> Data {
        let rate = 48_000.0
        let length = layers.map { $0.delay + $0.decay + $0.release }.max() ?? 0
        let count = Int(rate * length) + 1
        var mix = [Double](repeating: 0, count: count)
        for layer in layers {
            let start = Int(layer.delay * rate)
            let end = min(count, start + Int((layer.decay + layer.release) * rate))
            for i in start..<end {
                let t = Double(i - start) / rate
                mix[i] += layer.gain * exp(-t / (layer.decay / 3)) * sin(2 * .pi * layer.frequency * t)
            }
        }
        var data = Data()
        func put<T>(_ value: T) { withUnsafeBytes(of: value) { data.append(contentsOf: $0) } }
        let bytes = UInt32(count * 2)
        data.append(contentsOf: Array("RIFF".utf8)); put(UInt32(36 + bytes).littleEndian)
        data.append(contentsOf: Array("WAVEfmt ".utf8)); put(UInt32(16).littleEndian)
        put(UInt16(1).littleEndian); put(UInt16(1).littleEndian)
        put(UInt32(48_000).littleEndian); put(UInt32(96_000).littleEndian)
        put(UInt16(2).littleEndian); put(UInt16(16).littleEndian)
        data.append(contentsOf: Array("data".utf8)); put(bytes.littleEndian)
        for v in mix { put(Int16(max(-1, min(1, v)) * 32_767).littleEndian) }
        return data
    }
}

/// The system "Reduce motion" setting. With it on, things fade instead of moving.
enum Motion {
    @MainActor static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// The animation to use, or none at all when motion is reduced.
    @MainActor static func or(_ animation: Animation) -> Animation? { reduced ? nil : animation }
}
