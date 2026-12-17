import SwiftUI
import AppKit
import Combine
import CoreAudio
import AudioToolbox
import os
import ServiceManagement
import ApplicationServices

// MARK: - Spotify bridge (AppleScript)

struct Track: Equatable {
    var title = ""
    var artist = ""
    var album = ""
    /// Spotify's id for the track, such as "spotify:track:6rqhFgbbKwnb9MLmUQDhG6".
    var id = ""
    var artworkURL: URL?
    var isPlaying = false
}

struct Snapshot {
    var track: Track
    var position: Double   // seconds
    var duration: Double   // seconds
    var volume = 100       // Spotify's own volume, 0...100
}

enum Spotify {
    static var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: "com.spotify.client").isEmpty
    }

    /// Compiled scripts, kept so the status poll isn't compiled again every 2 seconds. Only used on
    /// the model's serial AppleScript queue.
    nonisolated(unsafe) private static var compiled: [String: NSAppleScript] = [:]

    /// macOS refused to let Ledge control Spotify: "Don't Allow" was clicked on the first prompt, or
    /// the switch is off in System Settings > Privacy & Security > Automation. macOS doesn't ask again,
    /// so the app says so and links there. Only used on the model's serial AppleScript queue.
    nonisolated(unsafe) static var accessDenied = false

    private static func run(_ source: String) -> String? {
        var error: NSDictionary?
        let script: NSAppleScript?
        if let cached = compiled[source] {
            script = cached
        } else {
            script = NSAppleScript(source: source)
            // Only the fixed status script is worth keeping; commands vary (volume, position).
            if source.hasPrefix("tell application \"Spotify\"\n"), let script, script.compileAndReturnError(nil) {
                compiled[source] = script
            }
        }
        let result = script?.executeAndReturnError(&error)
        if let number = error?[NSAppleScript.errorNumber] as? Int {
            // -1743: not permitted. -1744: it would need to ask, and can't right now.
            if number == -1743 || number == -1744 { accessDenied = true }
        } else if result != nil {
            accessDenied = false
        }
        return result?.stringValue
    }

    private static func number(_ s: String) -> Double {
        // Some locales return "12,5" instead of "12.5".
        Double(s.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)) ?? 0
    }

    /// Returns nil when Spotify isn't running or has nothing loaded.
    static func current() -> Snapshot? {
        guard isRunning else { return nil }
        let script = """
        tell application "Spotify"
            if player state is stopped then return "stopped"
            set s to (player state as text)
            return s & "\\n" & (name of current track) & "\\n" & (artist of current track) & "\\n" & (artwork url of current track) & "\\n" & (player position as text) & "\\n" & ((duration of current track) as text) & "\\n" & (sound volume as text) & "\\n" & (id of current track) & "\\n" & (album of current track)
        end tell
        """
        guard let out = run(script), out != "stopped" else { return nil }
        let parts = out.components(separatedBy: "\n")
        guard parts.count >= 6 else { return nil }
        // Local files report "missing value" (or nothing) instead of a web link for the cover.
        let art = URL(string: parts[3])
        let track = Track(
            title: parts[1],
            artist: parts[2],
            album: parts.count > 8 ? parts[8] : "",
            id: parts.count > 7 ? parts[7] : "",
            artworkURL: art?.scheme?.lowercased().hasPrefix("http") == true ? art : nil,
            isPlaying: parts[0] == "playing"
        )
        return Snapshot(track: track,
                        position: number(parts[4]),
                        duration: number(parts[5]) / 1000,
                        volume: parts.count > 6 ? Int(number(parts[6]).rounded()) : 100)
    }

    /// command: "playpause", "next track", "previous track", "set player position to 42"
    static func send(_ command: String) {
        guard isRunning else { return }
        _ = run("tell application \"Spotify\" to \(command)")
    }

    /// "playing", "paused" or "stopped"; nil while Spotify isn't running or isn't answering yet.
    static func playerState() -> String? {
        guard isRunning else { return nil }
        return run("tell application \"Spotify\" to return (player state as text)")
    }

    /// For play pressed while Spotify was closed: once it has started, play whatever it opened with
    /// (its last song). Spotify ignores commands for a few seconds after launching while still
    /// reporting "paused", so this keeps asking until it's actually playing, for up to 20 seconds.
    /// Runs on the model's AppleScript queue; blocks it while waiting.
    static func playOnceStarted() {
        let deadline = Date().addingTimeInterval(20)
        var lastSent = Date.distantPast
        while Date() < deadline {
            switch playerState() {
            case "playing"?:
                return
            case "paused"?, "stopped"?:
                // Give each play a moment to take before sending another.
                if Date().timeIntervalSince(lastSent) > 1.5 {
                    send("play")
                    lastSent = Date()
                }
            default:
                break   // not running or not answering yet
            }
            Thread.sleep(forTimeInterval: 0.4)
        }
    }
}
