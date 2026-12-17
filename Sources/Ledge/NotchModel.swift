import SwiftUI
import AppKit
import Combine
import CoreAudio
import AudioToolbox
import os
import ServiceManagement
import ApplicationServices

// MARK: - Model

enum HoverItem: Hashable {
    case art, previous, playPause, next, bar, title
}

/// Where each control sits (in window coordinates), so hover can be worked out
/// directly from the mouse position instead of relying on per-view tracking.
struct ControlFramesKey: PreferenceKey {
    static var defaultValue: [HoverItem: CGRect] { [:] }
    static func reduce(value: inout [HoverItem: CGRect], nextValue: () -> [HoverItem: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

struct PlaybackProgress {
    var base: Double = 0
    var date = Date()
    var duration: Double = 0
}

/// How long the music has to stay paused before the bar tucks away into the notch (until you hover).
/// How long the dock waits after the music pauses before tucking away: 1 or 5 minutes (steps macOS's
/// own inactivity menus also use), or never.
enum HideDelay: Int, CaseIterable {
    case oneMinute = 60
    case fiveMinutes = 300
    case never = 0

    var label: String {
        switch self {
        case .oneMinute: return "1 min"
        case .fiveMinutes: return "5 min"
        case .never: return "Never"
        }
    }

    /// Used until a choice is made in the menu. A minute was too eager: a short pause (a call,
    /// someone talking to you) already hid it. Five minutes means you've really stopped listening.
    static let standard: HideDelay = .fiveMinutes
}

/// How the dock opens: by resting the pointer on the notch, or only when the notch is clicked.
enum OpenMode: Int, CaseIterable {
    case hover = 0
    case click = 1

    var label: String { self == .hover ? "Hover" : "Click" }
}

/// Which display shows the notch, by kind rather than by a particular monitor, so it keeps working as
/// displays come and go. MacBook: its own screen (the one with the notch). External: a separate monitor
/// (the main one, if it's external). Each falls back to the other when its kind isn't connected.
enum NotchDisplay: Int, CaseIterable {
    case macBook = 0
    case external = 1

    var label: String { self == .macBook ? "MacBook" : "External" }

    static var saved: NotchDisplay {
        (UserDefaults.standard.object(forKey: "notchDisplay") as? Int).flatMap(NotchDisplay.init(rawValue:)) ?? .macBook
    }
}

@MainActor
final class NotchModel: ObservableObject {
    @Published var track: Track?
    @Published var artwork: NSImage?
    /// What's drawn: the cover's colours, or the plain white scheme when album colours are off.
    @Published var palette = AlbumPalette.neutral
    /// The colours taken from the current cover, kept even while album colours are off.
    private var coverPalette = AlbumPalette.neutral
    /// On: the wash, glow and bars take the album's colours. Off: always the plain white scheme
    /// (the one used when there's no cover). Remembered.
    @Published private(set) var albumColors = UserDefaults.standard.object(forKey: "albumColors") as? Bool ?? true
    /// Hover or click to open the dock. Remembered.
    @Published private(set) var openMode = (UserDefaults.standard.object(forKey: "openMode") as? Int)
        .flatMap(OpenMode.init(rawValue:)) ?? .hover
    /// Click mode: the pointer is on the closed notch, so it grows a touch to show it can be clicked.
    @Published var notchHovered = false
    @Published var expanded = false {
        // The progress bar shows only in the open dock, so Spotify is checked more often while it's open.
        didSet { if expanded != oldValue { schedulePoll(refreshNow: expanded) } }
    }
    /// False while nothing of the notch can be seen ("Show notch" off, or an app is full screen). The
    /// equalizer bars and the audio analysis pause then, since no one sees them.
    @Published private(set) var notchVisible = true
    @Published var hidden = false
    /// After `hidden` (shrunk into the notch), the bar also retracts into the top edge of the screen.
    @Published var offscreen = false
    @Published var hovered: HoverItem?
    @Published var dragFraction: Double?
    /// Spotify's own volume (0...100), changed by scrolling on the dock.
    @Published var volume = 100
    /// While true the progress row shows the volume instead (for a moment after scrolling).
    @Published var showsVolume = false
    /// When the cursor entered the title; long titles scroll from here.
    var titleHoverStart = Date()
    /// Whether scrubbing is currently snapped to the very start (for a single haptic tick).
    var scrubSnapped = false
    @Published var progress = PlaybackProgress()
    @Published var notchSize: CGSize
    /// Not published on purpose: only read by the hover polling, never drawn.
    var controlFrames: [HoverItem: CGRect] = [:]
    /// Live audio levels for the equalizer bars.
    let meter = AudioMeter()
    /// On: the bars follow Spotify's actual audio. Off: they dance to a built-in animation and
    /// Ledge doesn't listen to the audio at all. Remembered between launches.
    @Published private(set) var liveEqualizer = UserDefaults.standard.object(forKey: "liveEqualizer") as? Bool ?? false
    /// Whether macOS lets Ledge hear other apps' audio. Checked every couple of seconds.
    @Published private(set) var audioAccess = AudioAccess.granted
    /// Whether Accessibility access is granted (for blocking tip-tap clicks). Checked every couple of seconds.
    @Published private(set) var accessibilityAccess = TipTapClickFilter.hasAccess
    /// Spotify is running but macOS won't let Ledge control it (see `Spotify.accessDenied`).
    @Published private(set) var spotifyAccessDenied = false

    /// Opens or closes the dock for VoiceOver, which can't hover. Set by the controller.
    var accessibilityOpen: (@MainActor (Bool) -> Void)?

    /// What VoiceOver says for the closed bar: the song and whether it's playing.
    var accessibilitySummary: String {
        guard let t = track else { return idleTitle }
        return "\(t.title), \(t.artist), \(t.isPlaying ? "playing" : "paused")"
    }

    /// What the dock and the menu say when no song is showing.
    var idleTitle: String { spotifyAccessDenied ? "No access to Spotify" : "Nothing playing" }
    var idleHint: String { spotifyAccessDenied ? "Allow Ledge to control Spotify" : "Open Spotify to start" }
    /// The bars follow the real audio only when the setting is on and macOS allows it.
    var liveEqualizerOn: Bool { liveEqualizer && audioAccess }
    /// Off: no notch or bar at all; playback is controlled with the trackpad gestures (and the menu bar
    /// icon stays for the settings). Remembered.
    @Published private(set) var showNotch = UserDefaults.standard.object(forKey: "showNotch") as? Bool ?? true
    /// Four-finger tap and tip-tap control Spotify from anywhere. Remembered.
    @Published private(set) var gestures = UserDefaults.standard.object(forKey: "gestures") as? Bool ?? true
    /// Drop the click macOS makes from a tip-tap's tapping finger (needs Accessibility access). Remembered.
    @Published private(set) var blockTipTapClicks = UserDefaults.standard.object(forKey: "blockTipTapClicks") as? Bool ?? false
    /// A quick grow-and-settle of the notch confirming a gesture.
    @Published var popping = false
    private var popTask: Task<Void, Never>?

    static let expandedBodyWidth: CGFloat = 380
    static let expandedTopRadius: CGFloat = 16
    static let expandedBottomRadius: CGFloat = 34
    static let shadowPadding: CGFloat = 26
    /// How long it stays paused before the bar disappears (until you hover the notch). Remembered.
    @Published private(set) var hideDelay = (UserDefaults.standard.object(forKey: "hideDelay") as? Int)
        .flatMap(HideDelay.init(rawValue:)) ?? HideDelay.standard

    // AppleScript runs off the main thread so it can never stall an animation.
    private let queue = DispatchQueue(label: "notch.spotify", qos: .userInitiated)
    private var refreshing = false
    private var lastArtworkURL: URL?
    private var timer: Timer?
    private var pausedSince: Date?
    private var offscreenTask: Task<Void, Never>?
    /// Ignore Spotify's reported volume briefly after scrolling, so a poll already on its way
    /// doesn't jump it back.
    private var volumeLockedUntil = Date.distantPast
    /// Just after a play/pause press, Spotify can still report the state from before it (a check
    /// already under way, or its own lag). Until then the press's state wins, so quick presses don't
    /// flip the icon, bars and cover back and forth.
    private var playLockedUntil = Date.distantPast
    private var pressedPlaying = false
    private var volumeRemainder = 0.0
    private var volumeSendTask: Task<Void, Never>?
    private var volumeHUDTask: Task<Void, Never>?

    /// The dock is on a display with a real notch (the MacBook's built-in screen). There the hidden bar
    /// just waits behind the notch; it only retracts into the top edge on displays without one.
    @Published var physicalNotch = false
    /// Tucking away, on every display: the bar shrinks into the notch on this spring (no bounce). On a
    /// display without a notch the same move also takes it up into the top edge, so both displays
    /// hide with one motion and one feel. (A separate timed curve for the edge, tried, made the
    /// external display feel like a different app.)
    static let hideSpring = Animation.spring(response: 0.5, dampingFraction: 0.95)
    /// Coming back, on every display: grows out of the notch (or down out of the edge) on this spring,
    /// slightly livelier than the hide.
    static let revealSpring = Animation.spring(response: 0.45, dampingFraction: 0.9)
    /// It was tucked into the top edge when the pointer brought it back; once the pointer leaves (and
    /// nothing started playing) it goes straight back into the edge instead of hiding in two steps.
    var returnsToEdge = false

    /// When the big dock's contents start fading in: 0.1 s in, when the dock is about halfway from bar
    /// to full height. Opening from the top edge uses the same spring, so the same delay.
    static let contentFadeDelay: Double = 0.1

    init(notchSize: CGSize) {
        self.notchSize = notchSize
    }

    // MARK: Geometry

    private var showsCompactContent: Bool { track != nil && !hidden }

    var notchHeight: CGFloat { notchSize.height + notchHeightAdjustment }
    /// The flared corners that join the shape to the top edge. Hidden in a real notch it has none (it is
    /// the notch's own size and sits behind it), but the Click-mode hover zoom brings them back so it never
    /// meets the edge square. On a display without a notch the hidden bar is visible, so it keeps them.
    var collapsedTopRadius: CGFloat { showsCompactContent || notchHovered || !physicalNotch ? 6 : 0 }
    var collapsedBodyWidth: CGFloat { notchSize.width + (showsCompactContent ? 68 : 0) }
    var expandedHeight: CGFloat { notchHeight + 118 }

    var topRadius: CGFloat { expanded ? Self.expandedTopRadius : collapsedTopRadius }
    var bottomRadius: CGFloat { expanded ? Self.expandedBottomRadius : 10 }

    /// The size of the black shape as currently drawn (including the flared top corners).
    var visibleSize: CGSize {
        expanded
            ? CGSize(width: Self.expandedBodyWidth + 2 * Self.expandedTopRadius, height: expandedHeight)
            : CGSize(width: collapsedBodyWidth + 2 * collapsedTopRadius, height: notchHeight)
    }

    /// The window never changes size or position. It is as big as the expanded shape plus
    /// room on the sides and bottom for the drop shadow.
    var panelSize: CGSize {
        CGSize(width: Self.expandedBodyWidth + 2 * Self.expandedTopRadius + 2 * Self.shadowPadding,
               height: expandedHeight + Self.shadowPadding)
    }

    // MARK: Playback position

    func position(at date: Date) -> Double {
        guard progress.duration > 0 else { return 0 }
        let advance = (track?.isPlaying == true) ? date.timeIntervalSince(progress.date) : 0
        return min(progress.duration, max(0, progress.base + advance))
    }

    func seek(toFraction f: Double) {
        guard progress.duration > 0 else { return }
        let target = f * progress.duration
        progress.base = target
        progress.date = Date()
        command("set player position to \(Int(target.rounded()))")
    }

    // MARK: Spotify state

    /// Shown under the Live equalizer switch until it can work: on an older macOS, or until audio access
    /// is granted.
    var liveEqualizerProblem: String? {
        guard #available(macOS 14.2, *) else { return "Needs macOS 14.2 or later" }
        return audioAccess ? nil : "Needs audio access"
    }

    /// Switching on without access asks for it; the switch shows as on once it's granted.
    func toggleLiveEqualizer() {
        guard audioAccess else {
            setLiveEqualizer(true)
            AudioAccess.request { [weak self] in self?.checkAccess() }
            return
        }
        setLiveEqualizer(!liveEqualizer)
    }

    /// Notices access being granted, or taken away in System Settings: a setting that loses its access
    /// switches off, so it doesn't come back on by itself later.
    func checkAccess() {
        let audio = AudioAccess.granted
        if audio != audioAccess {
            if audioAccess && !audio { setLiveEqualizer(false) }
            audioAccess = audio
            updateMeter()
        }
        let ax = TipTapClickFilter.hasAccess
        if ax != accessibilityAccess {
            if accessibilityAccess && !ax { setBlockTipTapClicks(false) }
            accessibilityAccess = ax
        }
    }

    func setAlbumColors(_ on: Bool) {
        albumColors = on
        UserDefaults.standard.set(on, forKey: "albumColors")
        withAnimation(.colorEase(0.25)) { palette = on ? coverPalette : .neutral }
    }

    /// Which display shows the notch. Remembered.
    @Published private(set) var notchDisplay = NotchDisplay.saved

    func setNotchDisplay(_ display: NotchDisplay) {
        guard display != notchDisplay else { return }
        notchDisplay = display
        UserDefaults.standard.set(display.rawValue, forKey: "notchDisplay")
        onNotchDisplayChange?()
    }
    /// Set by the controller, which moves the notch to the chosen display.
    var onNotchDisplayChange: (() -> Void)?

    func setOpenMode(_ mode: OpenMode) {
        openMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "openMode")
        onOpenModeChange?()
    }
    /// Set by the controller, which changes how the notch takes the pointer.
    var onOpenModeChange: (() -> Void)?

    func setHideDelay(_ delay: HideDelay) {
        hideDelay = delay
        UserDefaults.standard.set(delay.rawValue, forKey: "hideDelay")
        // Switched to Never (or a longer wait) while tucked away: come back out.
        if hidden || offscreen { revealFromIdle() }
        updateIdleState()
    }

    /// Listen to Spotify's audio only while it plays, the live equalizer is on and the bars can be seen.
    private func updateMeter(playing: Bool? = nil) {
        let isPlaying = playing ?? (track?.isPlaying == true)
        guard liveEqualizerOn && notchVisible else {
            meterStopTask?.cancel(); meterStopTask = nil
            meter.setActive(false)
            return
        }
        if isPlaying {
            meterStopTask?.cancel(); meterStopTask = nil
            meter.setActive(true)
        } else if meterStopTask == nil {
            // Paused: keep listening a few seconds before stopping. A restart has to find its level
            // again (the bars jump to a full block, then sit flat until sound arrives), so quick
            // pause-play presses would glitch the bars every time.
            meterStopTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard let self, !Task.isCancelled else { return }
                self.meterStopTask = nil
                if self.track?.isPlaying != true { self.meter.setActive(false) }
            }
        }
    }
    private var meterStopTask: Task<Void, Never>?

    func setNotchVisible(_ visible: Bool) {
        guard visible != notchVisible else { return }
        notchVisible = visible
        updateMeter()
    }

    func setShowNotch(_ on: Bool) {
        showNotch = on
        UserDefaults.standard.set(on, forKey: "showNotch")
        onShowNotchChange?()
    }
    var onShowNotchChange: (() -> Void)?

    func setGestures(_ on: Bool) {
        gestures = on
        UserDefaults.standard.set(on, forKey: "gestures")
        onGesturesChange?()
        if on { onGesturesTurnedOn?() }
    }
    var onGesturesChange: (() -> Void)?
    /// Switched on by hand: the first time, the gesture guide opens (set by the app delegate).
    var onGesturesTurnedOn: (() -> Void)?

    /// Switching on without access asks for it; the switch shows as on once it's granted.
    func toggleBlockTipTapClicks() {
        guard accessibilityAccess else {
            setBlockTipTapClicks(true)
            TipTapClickFilter.requestAccess()
            return
        }
        setBlockTipTapClicks(!blockTipTapClicks)
    }

    func setBlockTipTapClicks(_ on: Bool) {
        blockTipTapClicks = on
        UserDefaults.standard.set(on, forKey: "blockTipTapClicks")
        onGesturesChange?()
    }

    /// "Show notch" switched off: the bar leaves exactly as it does after the auto-hide wait (it shrinks,
    /// then, on a display without a notch, retracts into the top edge). Returns how long that takes.
    func tuckAwayForNotchOff() -> Duration {
        cancelOffscreen()
        popTask?.cancel()
        popping = false
        if !physicalNotch && !Motion.reduced {
            // The MacBook's shrink, and up into the top edge in the same move.
            withAnimation(NotchModel.hideSpring) {
                expanded = false
                notchHovered = false
                hidden = true
                offscreen = true
            }
            return .milliseconds(700)
        }
        withAnimation(Motion.reduced ? .tactile(0.2) : NotchModel.hideSpring) {
            expanded = false
            notchHovered = false
            hidden = true
        }
        guard !physicalNotch else { return .milliseconds(700) }
        offscreenTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(650))
            guard let self, !Task.isCancelled, !self.showNotch else { return }
            self.offscreenTask = nil
            withAnimation(Motion.or(NotchModel.hideSpring)) { self.offscreen = true }
        }
        return .milliseconds(1300)
    }

    /// The app is quitting (see `tuckAwayForQuit`).
    private(set) var quitting = false

    /// The first look at Spotify after launch hasn't happened yet.
    private var launched = false

    /// The app is opening: start tucked away (behind the notch, or inside the top edge on a display
    /// without one), without animating there. The first look at Spotify then brings it out, or not.
    func prepareForLaunch() {
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            hidden = true
            offscreen = !physicalNotch
        }
    }

    /// The app is quitting: tuck away the way every hide does (shrink into the notch, and on a display
    /// without one up into the top edge too), so it doesn't vanish with a cut. Returns false when
    /// nothing is showing, so there's nothing to wait for.
    func tuckAwayForQuit() -> Bool {
        // From here on nothing (Spotify's updates, the poll, the pointer, a gesture) may bring it back.
        quitting = true
        timer?.invalidate()
        cancelOffscreen()
        popTask?.cancel()
        let showing = expanded || !(physicalNotch ? hidden : offscreen)
        guard showing else { return false }
        withAnimation(Motion.reduced ? .tactile(0.2) : NotchModel.hideSpring) {
            expanded = false
            notchHovered = false
            popping = false
            hidden = true
            offscreen = !physicalNotch
        }
        return true
    }

    /// "Show notch" switched back on: start from where the auto-hide leaves it (without animating there),
    /// so it comes back out the way it does when the music starts again.
    func prepareForNotchOn() {
        cancelOffscreen()
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            hidden = true
            offscreen = !physicalNotch
        }
        // Then it stays out for the auto-hide wait, as after any other interaction.
        if pausedSince != nil { pausedSince = Date() }
    }

    /// The reverse of tucking away: on a display without a notch it comes out of the top edge in one
    /// move. Behind a real notch it grows out of it.
    func revealForNotchOn() {
        guard showNotch else { return }
        guard offscreen, !Motion.reduced else { revealFromIdle(); return }
        revealOutOfEdge()
    }

    /// Back from the top edge (displays without a notch), in one move: the MacBook's grow out of the
    /// notch on the same spring, coming down out of the edge as it goes.
    private func revealOutOfEdge() {
        cancelOffscreen()
        returnsToEdge = false
        withAnimation(NotchModel.revealSpring) {
            hidden = false
            offscreen = false
        }
    }

    /// A gesture landed: if the bar is tucked away it comes back (and, like any other interaction,
    /// stays until the auto-hide wait runs out again), then the notch pops.
    func gestureFeedback() {
        guard !quitting else { return }
        if hidden || offscreen {
            // Spotify is closed: nothing to bring back.
            guard track != nil else { return }
            // Tucked away: coming back is the feedback, so no pop on top of it.
            if pausedSince != nil { pausedSince = Date() }
            revealFromIdle()
            return
        }
        guard !Motion.reduced else { return }
        popTask?.cancel()
        popTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            // Gestures are used tens of times a day, so the pop stays small and quick: out on the
            // strong ease-out, back on a spring with a little bounce (about 0.15).
            withAnimation(.tactile(0.1)) { self.popping = true }
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { self.popping = false }
        }
    }

    func setLiveEqualizer(_ on: Bool) {
        liveEqualizer = on
        UserDefaults.standard.set(on, forKey: "liveEqualizer")
        updateMeter()
    }

    func start() {
        refresh()
        // Spotify announces play/pause/track changes, so updates are instant.
        DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.spotify.client.PlaybackStateChanged"),
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        schedulePoll(refreshNow: false)
    }

    /// A poll as a safety net (Spotify announces play, pause and track changes itself); it also drives
    /// the auto-hide check. Every 2 s while the dock is open (its progress bar and volume show), every
    /// 5 s otherwise, so Spotify isn't woken more than needed.
    private func schedulePoll(refreshNow: Bool) {
        timer?.invalidate()
        let t = Timer(timeInterval: expanded ? 2 : 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refresh()
                self?.updateIdleState()
            }
        }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        timer = t
        if refreshNow { refresh() }
    }

    func refresh() {
        guard !refreshing else { return }
        refreshing = true
        queue.async { [weak self] in
            let snap = Spotify.current()
            let denied = Spotify.accessDenied
            Task { @MainActor in
                guard let self else { return }
                self.refreshing = false
                if self.spotifyAccessDenied != denied { self.spotifyAccessDenied = denied }
                self.apply(snap)
            }
        }
    }

    private func apply(_ reported: Snapshot?) {
        // Quitting: the dock is on its way out; a late update from Spotify mustn't bring it back.
        guard !quitting else { return }
        let now = Date()
        var snap = reported
        if now < playLockedUntil, snap != nil { snap!.track.isPlaying = pressedPlaying }
        let t = snap?.track

        // Keep the progress bar in sync, but don't let small polling jitter move it.
        if let snap {
            let predicted = position(at: now)
            let old = track
            let changed = old?.title != snap.track.title
                || old?.artist != snap.track.artist
                || old?.isPlaying != snap.track.isPlaying
            if changed || abs(predicted - snap.position) > 1.0 || progress.duration != snap.duration {
                progress = PlaybackProgress(base: snap.position, date: now, duration: snap.duration)
            }
        } else if progress.duration != 0 {
            progress = PlaybackProgress()  // nothing loaded: back to the empty progress bar
        }

        if let snap, now >= volumeLockedUntil, snap.volume != volume { volume = snap.volume }

        // Listen to Spotify's audio only while it plays (and only if the live equalizer is on).
        updateMeter(playing: t?.isPlaying == true)

        // Idle tracking for the auto-hide (paused, or nothing playing at all).
        if t == nil || t?.isPlaying == false {
            if pausedSince == nil { pausedSince = now }
        } else {
            pausedSince = nil
            revealFromIdle()
        }

        if t != track {
            withAnimation(Motion.or(.spring(response: 0.4, dampingFraction: 0.9))) { track = t }
        }
        // The app just opened, tucked away (see `prepareForLaunch`): come out if there's a song, playing
        // or paused, the way it comes back when music starts. With Spotify closed it stays tucked away
        // until it's hovered or music plays.
        if !launched {
            launched = true
            if t != nil { revealFromIdle() }
        }
        if t?.artworkURL != lastArtworkURL {
            lastArtworkURL = t?.artworkURL
            loadArtwork(t?.artworkURL)
        }
        updateIdleState()
    }

    /// Step 1: after the idle delay, shrink into the notch. Step 2: shortly after, retract into the top edge.
    /// With Spotify closed there's nothing to show: on a display without a notch it goes into the top
    /// edge straight away, without waiting (behind a real notch it already sits out of sight).
    func updateIdleState() {
        guard let since = pausedSince, !expanded else { return }
        let nothingToShow = track == nil && !physicalNotch
        if !nothingToShow {
            guard hideDelay != .never,
                  Date().timeIntervalSince(since) >= TimeInterval(hideDelay.rawValue) else { return }
        }
        if !physicalNotch && !Motion.reduced {
            // No notch to hide behind: the MacBook's shrink, and up into the top edge in the same move.
            guard !offscreen, !notchHovered, offscreenTask == nil else { return }
            withAnimation(NotchModel.hideSpring) {
                hidden = true
                offscreen = true
            }
            return
        }
        if !hidden {
            withAnimation(Motion.reduced ? .tactile(0.2) : NotchModel.hideSpring) { hidden = true }
        }
        scheduleOffscreen()
    }

    private func scheduleOffscreen() {
        guard !physicalNotch, !offscreen, offscreenTask == nil else { return }
        offscreenTask = Task { [weak self] in
            // Wait for the shrink animation to finish before sliding away.
            try? await Task.sleep(for: .milliseconds(650))
            guard let self, !Task.isCancelled else { return }
            self.offscreenTask = nil
            guard self.hidden, !self.expanded, !self.notchHovered, self.pausedSince != nil else { return }
            withAnimation(Motion.or(NotchModel.hideSpring)) { self.offscreen = true }
        }
    }

    func cancelOffscreen() {
        offscreenTask?.cancel()
        offscreenTask = nil
    }

    /// Click mode, while tucked into the top edge: bring the small black shape back at once (it
    /// sits behind the notch, so this isn't seen) so the hover zoom has something to grow.
    func peekFromEdge() {
        cancelOffscreen()
        guard offscreen else { return }
        returnsToEdge = true
        // Going back in, played backwards.
        withAnimation(Motion.or(NotchModel.revealSpring)) { offscreen = false }
    }

    /// The pointer left after bringing it back from the top edge (Hover mode opens the dock; Click mode
    /// may have too): go straight back into the edge in one move, skipping the shrink step.
    /// True when leaving now should send it straight back into the top edge.
    var shouldReturnToEdge: Bool {
        returnsToEdge && !physicalNotch && pausedSince != nil && (hideDelay != .never || track == nil)
    }

    /// One move, on one curve: the dock closing (or the hover zoom undoing) and the retract into the
    /// edge all run together, so there's no hand-off from one animation to the next.
    func returnToEdge() {
        returnsToEdge = false
        guard pausedSince != nil, !physicalNotch, hideDelay != .never || track == nil else {
            updateIdleState(); return
        }
        cancelOffscreen()
        withAnimation(Motion.or(NotchModel.hideSpring)) {
            expanded = false
            notchHovered = false
            hidden = true
            offscreen = true
        }
    }

    /// The pointer left the notch: if it is still idle, tuck away again after the zoom settles.
    func tuckBackIfIdle() {
        // Brought back from the top edge: go straight back in, without shrinking and waiting first.
        if shouldReturnToEdge { returnToEdge(); return }
        returnsToEdge = false
        guard hidden, !expanded, pausedSince != nil else { return }
        scheduleOffscreen()
    }

    /// Playback resumed: come back from the hidden state.
    private func revealFromIdle() {
        guard !quitting else { return }
        // With the notch switched off it stays tucked away whatever plays.
        guard showNotch else { return }
        cancelOffscreen()
        returnsToEdge = false
        if offscreen && !Motion.reduced {
            revealOutOfEdge()
        } else if offscreen {
            withAnimation(.tactile(0.2)) {
                hidden = false
                offscreen = false
            }
        } else if hidden {
            withAnimation(Motion.reduced ? .tactile(0.2) : NotchModel.revealSpring) {
                hidden = false
                offscreen = false
            }
        }
    }

    /// Hover is worked out from the cursor position (see the controller), not from per-view tracking.
    func setHovered(_ item: HoverItem?) {
        if item == .title && hovered != .title { titleHoverStart = Date() }
        hovered = item
    }

    func togglePlayPause() {
        // Running but out of reach (access refused): it opens the setting that lets Ledge control it.
        if track == nil, spotifyAccessDenied { openSpotify(); return }
        // Spotify isn't running: the play button starts it and then starts the music.
        if !Spotify.isRunning {
            openSpotify()
            queue.async { [weak self] in
                Spotify.playOnceStarted()
                Task { @MainActor in self?.refresh() }
            }
            return
        }
        // Re-anchor the progress bar so it doesn't jump when the state flips.
        let now = Date()
        progress = PlaybackProgress(base: position(at: now), date: now, duration: progress.duration)
        let willPlay = !(track?.isPlaying ?? false)
        pausedSince = willPlay ? nil : now
        pressedPlaying = willPlay
        playLockedUntil = now.addingTimeInterval(1.2)
        withAnimation(.tactile(0.2)) { track?.isPlaying = willPlay }  // optimistic
        command("playpause")
    }

    func next() { command("next track") }
    func previous() { command("previous track") }

    func seek(by seconds: Double) {
        guard progress.duration > 0 else { return }
        seek(toFraction: min(1, max(0, (position(at: Date()) + seconds) / progress.duration)))
    }

    /// Scrolling on the dock changes Spotify's own volume (not the Mac's). `points` may be fractional;
    /// the rest carries over so slow trackpad scrolls still add up.
    func nudgeVolume(by points: Double) {
        guard track != nil else { return }
        volumeRemainder += points
        let whole = volumeRemainder.rounded(.towardZero)
        flashVolume()
        guard whole != 0 else { return }
        volumeRemainder -= whole
        let old = volume
        volume = min(100, max(0, volume + Int(whole)))
        guard volume != old else { return }
        if volume == 0 || volume == 100 { Haptics.tick(.levelChange) }
        volumeLockedUntil = Date().addingTimeInterval(1.5)
        // Send at most every 80 ms; the latest value wins.
        guard volumeSendTask == nil else { return }
        volumeSendTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            guard let self else { return }
            self.volumeSendTask = nil
            let level = self.volume
            self.queue.async { Spotify.send("set sound volume to \(level)") }
        }
    }

    /// Show the volume in the progress row for a moment.
    private func flashVolume() {
        if !showsVolume {
            withAnimation(.tactile(0.15)) { showsVolume = true }
        }
        volumeHUDTask?.cancel()
        volumeHUDTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1200))
            guard let self, !Task.isCancelled else { return }
            withAnimation(.tactile(0.2)) { self.showsVolume = false }
        }
    }

    func openSpotify() {
        // Access was refused: the switch is in Privacy & Security > Automation, under Ledge.
        if spotifyAccessDenied,
           let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(settings)
            return
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.spotify.client") else {
            // Not installed: take them to where they can get it.
            if let download = URL(string: "https://www.spotify.com/download/mac/") { NSWorkspace.shared.open(download) }
            return
        }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }


    private func command(_ c: String) {
        queue.async { [weak self] in
            Spotify.send(c)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(350))
                self?.refresh()
                // Check again once the press's lock has run out, so if Spotify didn't take it the
                // dock shows its real state straight away rather than at the next poll.
                try? await Task.sleep(for: .milliseconds(1000))
                self?.refresh()
            }
        }
    }

    private func loadArtwork(_ url: URL?) {
        guard let url else {
            artwork = nil
            coverPalette = .neutral
            palette = .neutral
            return
        }
        URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            guard let data, let image = NSImage(data: data) else {
                // Couldn't load it: show the placeholder rather than the previous song's cover.
                Task { @MainActor in
                    guard let self, self.lastArtworkURL == url else { return }
                    withAnimation(.colorEase(0.25)) {
                        self.artwork = nil
                        self.coverPalette = .neutral
                        self.palette = .neutral
                    }
                }
                return
            }
            let palette = AlbumPalette.make(image.analyzeAlbum())
            Task { @MainActor in
                guard let self, self.lastArtworkURL == url else { return }
                withAnimation(.colorEase(0.25)) {
                    self.artwork = image
                    self.coverPalette = palette
                    self.palette = self.albumColors ? palette : .neutral
                }
            }
        }.resume()
    }
}
