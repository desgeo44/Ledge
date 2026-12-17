import SwiftUI
import AppKit
import Combine
import CoreAudio
import AudioToolbox
import os
import ServiceManagement
import ApplicationServices

/// Ledge used to be called SpotNotch. Its settings were kept under that app's identifier, so on the
/// first launch as Ledge they're copied over once. Runs before anything reads a setting.
enum SettingsMigration {
    static let oldDomain = "app.spotnotch.SpotNotch"
    static let keys = ["albumColors", "openMode", "liveEqualizer", "showNotch", "gestures",
                       "blockTipTapClicks", "hideDelay", "iconAppearance"]

    static func run() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "migratedFromSpotNotch") else { return }
        defaults.set(true, forKey: "migratedFromSpotNotch")
        guard let old = UserDefaults(suiteName: oldDomain) else { return }
        for key in keys where defaults.object(forKey: key) == nil {
            if let value = old.object(forKey: key) { defaults.set(value, forKey: key) }
        }
    }
}

SettingsMigration.run()
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
