import SwiftUI
import AppKit
import Combine
import CoreAudio
import AudioToolbox
import os
import ServiceManagement
import ApplicationServices

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let menu = TactileMenu()
    private var controller: NotchController?
    private var statusItem: NSStatusItem?
    private var menuFollowsSong: AnyCancellable?
    private let log = Logger(subsystem: "app.ledge.Ledge", category: "app")

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A new install (nothing set yet) gets the gesture guide once, after it has settled in.
        let firstLaunch = UserDefaults.standard.object(forKey: "gestures") == nil
            && !UserDefaults.standard.bool(forKey: "migratedFromSpotNotch")
        controller = NotchController(menu: menu)
        controller?.model.onGesturesTurnedOn = { [weak self] in self?.guide.showOnce() }
        if firstLaunch, controller?.model.gestures == true {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1.5))
                self?.guide.showOnce()
            }
        }
        // The menu's top row is the current song: when the song or its cover changes while the menu
        // is open, update it there and then (and the settings, when access to Spotify changes).
        if let model = controller?.model {
            menuFollowsSong = model.$track.map { _ in () }
                .merge(with: model.$artwork.map { _ in () })
                // Access to Spotify granted or taken away: the settings dim or come back.
                .merge(with: model.$spotifyAccessDenied.removeDuplicates().map { _ in () })
                .receive(on: RunLoop.main)
                .sink { [weak self] in self?.menu.refresh() }
        }
        IconSwitcher.shared.apply()   // also starts following the system's Light / Dark change

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = MenuBarIcon.image()
            button.target = self
            button.action = #selector(toggleMenu)
            // Opens on press, like a native menu.
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }
        statusItem = item
        item.fadeInIcon()
    }

    /// Quitting: the menu bar icon fades out first, then the app goes.
    private var quitting = false
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !quitting else { return .terminateNow }
        quitting = true
        // The dock tucks away (about 0.6 s on its spring) while the menu bar icon fades out; the app
        // goes once both are done.
        let dockMoves = controller?.tuckAwayForQuit() ?? false
        statusItem?.fadeOutIcon {}
        DispatchQueue.main.asyncAfter(deadline: .now() + (dockMoves ? 0.6 : 0.16)) { [weak self] in
            self?.controller?.removeForQuit()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    @objc private func toggleMenu() {
        guard let button = statusItem?.button, let window = button.window, let screen = window.screen else { return }
        if menu.isOpen { menu.close(); return }
        // The same press may already have closed it (as a click outside the menu): leave it closed.
        if Date().timeIntervalSince(menu.lastClosed) < 0.3 { return }
        menu.ignoredWindow = window
        let frame = window.convertToScreen(button.convert(button.bounds, to: nil))
        button.highlight(true)
        menu.show(width: 280, at: NSPoint(x: frame.minX, y: frame.minY - 4), on: screen, anchor: .top,
                  entries: { [weak self] in self?.statusMenuEntries() ?? [] },
                  onClose: { [weak button] in button?.highlight(false) })
    }

    /// How to do the gestures, or why they can't work here.
    private var gesturesSubtitle: String {
        guard let controller else { return "" }
        if !controller.gesturesSupported { return "Not supported on this Mac" }
        if controller.model.gestures && !controller.hasTrackpad { return "No trackpad found" }
        if TrackpadGestures.systemUsesThreeFingerTap { return "3-finger tap is set to Look up" }
        return ""
    }

    /// Show on: only while more than one display is connected, since with one there's no choice.
    private func displayEntries(_ model: NotchModel) -> [TactileMenuEntry] {
        guard NSScreen.screens.count > 1 else { return [] }
        return [.item(TactileMenuItem(title: "Show on",
                                      segments: NotchDisplay.allCases.map(\.label),
                                      selectedSegment: NotchDisplay.allCases.firstIndex(of: model.notchDisplay) ?? 0,
                                      onSegment: { model.setNotchDisplay(NotchDisplay.allCases[$0]) },
                                      enabled: model.showNotch && !model.spotifyAccessDenied))]
    }

    private func statusMenuEntries() -> [TactileMenuEntry] {
        guard let model = controller?.model else { return [] }
        model.checkAccess()   // the menu always shows the current state
        let track = model.track
        // Without access to Spotify none of the music settings can do anything, so they're dimmed as when
        // the notch is off; the song row (which opens the setting to fix it) and the app rows stay.
        let reachable = !model.spotifyAccessDenied
        let notchOn = model.showNotch && reachable
        return [
            .item(TactileMenuItem(title: track?.title ?? model.idleTitle,
                                  subtitle: track?.artist ?? model.idleHint,
                                  showsCover: true, cover: track != nil ? model.artwork : nil,
                                  action: { model.openSpotify() },
                                  playback: .init(playPauseName: track?.isPlaying == true ? "Pause" : "Play",
                                                  playPause: { model.togglePlayPause() },
                                                  next: { model.next() },
                                                  previous: { model.previous() }))),
            // The notch: the master switch, then how it opens and hides, then how it looks.
            .divider(),
            .item(TactileMenuItem(title: "Show notch", toggle: model.showNotch, enabled: reachable,
                                  action: { model.setShowNotch(!model.showNotch) })),
        ] + displayEntries(model) + [
            .item(TactileMenuItem(title: "Open dock",
                                  segments: OpenMode.allCases.map(\.label),
                                  selectedSegment: OpenMode.allCases.firstIndex(of: model.openMode) ?? 0,
                                  onSegment: { model.setOpenMode(OpenMode.allCases[$0]) },
                                  enabled: notchOn)),
            .item(TactileMenuItem(title: "Auto-hide", subtitle: "While paused",
                                  segments: HideDelay.allCases.map(\.label),
                                  selectedSegment: HideDelay.allCases.firstIndex(of: model.hideDelay) ?? 0,
                                  onSegment: { model.setHideDelay(HideDelay.allCases[$0]) },
                                  enabled: notchOn)),
            .item(TactileMenuItem(title: "Album colors", toggle: model.albumColors,
                                  enabled: notchOn,
                                  action: { model.setAlbumColors(!model.albumColors) })),
            .item(TactileMenuItem(title: "Live equalizer", subtitle: model.liveEqualizerProblem,
                                  toggle: model.liveEqualizerOn, enabled: notchOn,
                                  action: { model.toggleLiveEqualizer() })),
            // Gestures: the master switch, then its option.
            .divider(),
            .item(TactileMenuItem(title: "Gestures", subtitle: gesturesSubtitle.isEmpty ? nil : gesturesSubtitle,
                                  toggle: model.gestures,
                                  enabled: reachable,
                                  action: { model.setGestures(!model.gestures) })),
            .item(TactileMenuItem(title: "Skip without clicking",
                                  subtitle: model.accessibilityAccess ? nil : "Needs Accessibility access",
                                  toggle: model.blockTipTapClicks && model.accessibilityAccess,
                                  enabled: model.gestures && reachable,
                                  action: { model.toggleBlockTipTapClicks() })),
            .item(TactileMenuItem(title: "How gestures work", enabled: reachable,
                                  action: { [weak self] in self?.guide.show() })),
            // The app itself.
            .divider(),
            .item(TactileMenuItem(title: "Launch at login", toggle: launchesAtLogin,
                                  action: { [weak self] in self?.toggleLaunchAtLogin() })),
            .item(TactileMenuItem(title: "About Ledge", action: { [weak self] in self?.showAbout() })),
            .divider(),
            .item(TactileMenuItem(title: "Quit Ledge", shortcut: "⌘Q", action: { NSApp.terminate(nil) }))
        ]
    }

    // MARK: Launch at login

    private var launchesAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    private func toggleLaunchAtLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled { try service.unregister() } else { try service.register() }
        } catch {
            log.error("Launch at login change failed: \(String(describing: error), privacy: .public)")
        }
        // macOS may ask the user to allow it in System Settings first.
        if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    // MARK: About

    private let about = AboutWindowController()
    private let guide = GestureGuideWindowController()

    private func showAbout() { about.show() }
}
