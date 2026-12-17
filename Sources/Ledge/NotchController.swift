import SwiftUI
import AppKit
import Combine
import CoreAudio
import AudioToolbox
import os
import ServiceManagement
import ApplicationServices

// MARK: - Panel + controller

final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    // Allow the window to sit over the menu bar area.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor
final class NotchController {
    private static let openAnimation = Animation.spring(response: 0.42, dampingFraction: 0.8)
    private static let closeAnimation = Animation.spring(response: 0.36, dampingFraction: 0.92)

    private var screen: NSScreen
    let model: NotchModel
    private let panel: NotchPanel
    private let menu: TactileMenu
    private var monitors: [Any] = []
    private var collapseTask: Task<Void, Never>?
    private var openTask: Task<Void, Never>?
    /// Set when a click on the notch closed the dock; hover doesn't reopen it until the pointer
    /// has left the notch.
    private var closedByNotchClick = false
    /// Opened by VoiceOver: stays open with the pointer elsewhere, until VoiceOver closes it (Escape,
    /// or the Close player action) or the pointer comes onto the dock and leaves again.
    private var openedByAccessibility = false
    /// Hidden while an app is full screen on the notch's display (as macOS hides the menu bar).
    private var fullScreenHidden = false
    private var fullScreenTimer: Timer?

    private enum ScrollAxis { case horizontal, vertical }
    private var scrollAxis: ScrollAxis?
    private let trackpad = TrackpadGestures()
    private let clickFilter = TipTapClickFilter()
    private var swipeTravel: CGFloat = 0
    private var swipeDone = false

    init(menu: TactileMenu) {
        self.menu = menu
        let screen = NotchController.targetScreen()
        self.screen = screen
        model = NotchModel(notchSize: NotchController.notchSize(for: screen))
        model.physicalNotch = screen.safeAreaInsets.top > 0

        panel = NotchPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.animationBehavior = .none
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.acceptsMouseMovedEvents = true
        panel.isMovable = false
        panel.title = "Ledge"   // not shown; VoiceOver names the window by it
        // Small bar = click-through, so the menu bar underneath keeps working.
        panel.ignoresMouseEvents = true

        let host = NSHostingView(rootView: NotchView(model: model))
        host.sizingOptions = []  // the window size is ours alone to decide
        panel.contentView = host

        positionPanel()
        model.prepareForLaunch()
        if model.showNotch { panel.orderFrontRegardless() } else { model.setNotchVisible(false) }

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.screensChanged()
                // macOS can announce the change while it's still rearranging (turning mirroring off,
                // say), so look once more when it has settled, and move if it picked the wrong screen.
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(1))
                    guard let self else { return }
                    let target = Self.targetScreen(self.model.notchDisplay)
                    if Self.displayID(target) != Self.displayID(self.screen) || target.frame != self.screen.frame {
                        self.screensChanged()
                    }
                }
            }
        }

        // Event monitors are always called on the main thread.
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.mouseMoved() }
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved, handler: { [weak self] e in
            MainActor.assumeIsolated { self?.mouseMoved() }
            return e
        }) { monitors.append(m) }
        // Scrolling on the open dock: skip tracks / volume.
        if let m = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] e in
            nonisolated(unsafe) let event = e
            let handled = MainActor.assumeIsolated { () -> Bool in
                self?.handleScroll(event) ?? false
            }
            return handled ? nil : e
        }) { monitors.append(m) }

        // Click mode: a click on the closed notch opens the dock. In either mode, a click on the
        // physical notch closes the open dock again (the notch is where it came from).
        if let m = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown, handler: { [weak self] e in
            nonisolated(unsafe) let event = e
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, event.window === self.panel else { return false }
                if self.model.expanded {
                    guard self.model.physicalNotch,
                          self.physicalNotchRect.contains(NSEvent.mouseLocation) else { return false }
                    self.closedByNotchClick = true
                    self.setExpanded(false)
                    return true
                }
                guard self.model.openMode == .click else { return false }
                self.setExpanded(true)
                return true
            }
            return handled ? nil : e
        }) { monitors.append(m) }
        model.accessibilityOpen = { [weak self] open in
            guard let self else { return }
            if open {
                guard !self.fullScreenHidden, self.model.showNotch else { return }
                self.setExpanded(true)
                self.openedByAccessibility = true
            } else {
                self.setExpanded(false)
            }
        }
        model.onNotchDisplayChange = { [weak self] in
            // The menu stays open, like every segment pick, and the notch moves across behind it.
            self?.moveToChosenDisplay()
        }
        model.onOpenModeChange = { [weak self] in
            MainActor.assumeIsolated { self?.openModeChanged() }
        }

        // Full-screen apps: check when spaces or apps change, and every couple of seconds.
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkFullScreenSoon() }
            }
        }
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.updateFullScreen()
                self.model.checkAccess()
                // Starts the tip-tap click filter once Accessibility access is granted (or stops it if revoked).
                self.clickFilter.update(enabled: self.model.gestures && self.model.blockTipTapClicks)
            }
        }
        RunLoop.main.add(t, forMode: .common)
        fullScreenTimer = t

        // Trackpad gestures, from anywhere on screen.
        trackpad.onGesture = { [weak self] gesture in self?.handleGesture(gesture) }
        model.onGesturesChange = { [weak self] in
            MainActor.assumeIsolated { self?.updateGestureListening() }
        }
        model.onShowNotchChange = { [weak self] in
            MainActor.assumeIsolated { self?.showNotchChanged() }
        }
        // Trackpads stop reporting across sleep; listen again on wake.
        center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateGestureListening() }
        }
        updateGestureListening()

        model.start()
    }

    /// Quitting: the dock tucks away first. Returns whether there's an animation to wait for.
    func tuckAwayForQuit() -> Bool {
        panel.ignoresMouseEvents = true
        stopHoverPolling()
        stopClickHoverWatch()
        let moves = model.tuckAwayForQuit()
        return moves && model.showNotch && model.notchVisible && panel.isVisible
    }

    /// The last step of quitting, once it's tucked away: take the window off screen, so nothing can
    /// draw it again while the app closes.
    func removeForQuit() {
        panel.orderOut(nil)
    }

    // MARK: Screen selection

    /// Prefer the display that actually has a notch (the MacBook's built-in screen).
    /// The display chosen in the menu (Show on). MacBook: the screen with the notch, or a built-in screen
    /// without one. External: the main display if it's a separate monitor, otherwise the first separate
    /// monitor. Either falls back to the main display (`screens[0]`, the one with the menu bar;
    /// `NSScreen.main` is the one with the key window, which moves around), as with the lid closed, or
    /// with mirroring, where macOS reports the mirrored pair as one screen.
    static func targetScreen(_ choice: NotchDisplay = .saved) -> NSScreen {
        let screens = NSScreen.screens
        guard let primary = screens.first else { return NSScreen.main ?? NSScreen() }
        switch choice {
        case .external:
            return screens.first(where: { !isBuiltIn($0) }) ?? primary
        case .macBook:
            return screens.first(where: { $0.safeAreaInsets.top > 0 })
                ?? screens.first(where: { isBuiltIn($0) })
                ?? primary
        }
    }

    static func displayID(_ screen: NSScreen) -> CGDirectDisplayID? {
        screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    private static func isBuiltIn(_ screen: NSScreen) -> Bool {
        guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        else { return false }
        return CGDisplayIsBuiltin(id) != 0
    }

    /// The MacBook's notch cutout, in screen coordinates (from the top edge down to the menu bar's
    /// height, between the two areas beside it). Reaches 1pt above the screen so the top row counts.
    private var physicalNotchRect: NSRect {
        let size = model.notchSize
        return NSRect(x: screen.frame.midX - size.width / 2, y: screen.frame.maxY - size.height,
                      width: size.width, height: size.height + 1)
    }

    static func notchSize(for screen: NSScreen) -> CGSize {
        let inset = screen.safeAreaInsets.top
        if inset > 0, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            return CGSize(width: right.minX - left.maxX, height: inset)
        }
        // No notch: use the menu bar height so the bar doesn't poke into content.
        let bar = screen.frame.maxY - screen.visibleFrame.maxY
        return CGSize(width: 190, height: bar > 0 ? bar : 24)
    }

    private func positionPanel() {
        let size = model.panelSize
        let frame = NSRect(x: screen.frame.midX - size.width / 2,
                           y: screen.frame.maxY - size.height,
                           width: size.width,
                           height: size.height)
        panel.setFrame(frame, display: true)
    }

    private func screensChanged() {
        screen = NotchController.targetScreen(model.notchDisplay)
        model.notchSize = NotchController.notchSize(for: screen)
        model.physicalNotch = screen.safeAreaInsets.top > 0
        if model.physicalNotch && model.offscreen {
            // Moved to a notched display: there it waits behind the notch instead of in the edge.
            model.cancelOffscreen()
            model.offscreen = false
        }
        stopHoverPolling()
        model.expanded = false
        model.hovered = nil
        panel.ignoresMouseEvents = true
        positionPanel()
        updateFullScreen()
        updateGestureListening()
    }

    // MARK: Full-screen apps

    private func checkFullScreenSoon() {
        updateFullScreen()
        // A space switch animates; look again once it has settled.
        for delay in [400, 1200] {
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(delay))
                self?.updateFullScreen()
            }
        }
    }

    private func updateFullScreen() {
        // With the notch off there's nothing to hide, so the window list isn't read at all.
        guard model.showNotch else { return }
        let hide = Self.isFullScreen(on: screen)
        guard hide != fullScreenHidden else { return }
        fullScreenHidden = hide
        model.setNotchVisible(!hide)
        if hide {
            collapseTask?.cancel()
            collapseTask = nil
            menu.close(animated: false)
            if model.expanded {
                stopHoverPolling()
                model.expanded = false
                model.hovered = nil
                panel.ignoresMouseEvents = true
            }
            panel.orderOut(nil)
        } else if model.showNotch {
            panel.orderFrontRegardless()
        }
    }

    // MARK: Trackpad gestures

    var gesturesSupported: Bool { trackpad.isAvailable }
    var hasTrackpad: Bool { trackpad.hasTrackpad }

    private func updateGestureListening() {
        if model.gestures { trackpad.start() } else { trackpad.stop() }
        clickFilter.update(enabled: model.gestures && model.blockTipTapClicks)
    }


    private func handleGesture(_ gesture: TrackpadGesture) {
        guard model.gestures else { return }
        switch gesture {
        case .playPause: model.togglePlayPause()
        case .next: model.next()
        case .previous: model.previous()
        }
        Haptics.tick(.generic)
        if model.showNotch && !fullScreenHidden { model.gestureFeedback() }
    }

    private var notchToggleTask: Task<Void, Never>?

    /// "Show notch" off: the bar tucks away the way it does after the auto-hide wait, then the window goes;
    /// the gestures and the menu bar icon remain. Back on: it comes back out the same way it reappears.
    private func showNotchChanged() {
        notchToggleTask?.cancel()
        if model.showNotch {
            comeOut()
            return
        }
        let duration = tuckAway()
        notchToggleTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard let self, !Task.isCancelled, !self.model.showNotch else { return }
            self.panel.orderOut(nil)
            self.model.setNotchVisible(false)
        }
    }

    /// The bar comes out on its display the way it does when Show notch is switched on.
    private func comeOut() {
        fullScreenHidden = Self.isFullScreen(on: screen)
        model.setNotchVisible(!fullScreenHidden)
        model.prepareForNotchOn()
        guard !fullScreenHidden else { model.revealForNotchOn(); return }
        panel.orderFrontRegardless()
        notchToggleTask = Task { [weak self] in
            // Let the tucked-away state draw first, so the reveal animates from it.
            try? await Task.sleep(for: .milliseconds(30))
            guard let self, !Task.isCancelled else { return }
            self.model.revealForNotchOn()
        }
    }

    /// The bar leaves the way it does when Show notch is switched off. Returns how long that takes.
    private func tuckAway() -> Duration {
        collapseTask?.cancel()
        collapseTask = nil
        if model.expanded { stopHoverPolling() }
        model.hovered = nil
        panel.ignoresMouseEvents = true
        return model.tuckAwayForNotchOff()
    }

    /// Show on changed in the menu: the bar leaves this display as when Show notch is switched off, the
    /// window moves, and it comes out on the other one as when it's switched back on. Not showing (off,
    /// or hidden by a full-screen app): it just moves.
    private func moveToChosenDisplay() {
        let target = Self.targetScreen(model.notchDisplay)
        guard Self.displayID(target) != Self.displayID(screen) else { return }
        guard model.showNotch, model.notchVisible, panel.isVisible else { screensChanged(); return }
        notchToggleTask?.cancel()
        let duration = tuckAway()
        notchToggleTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard let self, !Task.isCancelled, self.model.showNotch else { return }
            self.screensChanged()
            self.comeOut()
        }
    }

    /// True when another app fills this display and the menu bar is hidden, which is what a
    /// full-screen space looks like. Uses only window positions, which need no permission.
    static func isFullScreen(on screen: NSScreen) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return false }
        // Window positions use a top-left origin at the main display.
        let mainHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let s = CGRect(x: screen.frame.minX, y: mainHeight - screen.frame.maxY,
                       width: screen.frame.width, height: screen.frame.height)
        let menuLevel = Int(CGWindowLevelForKey(.mainMenuWindow))
        let me = getpid()
        var menuBarShown = false
        var filled = false
        for w in list {
            guard let dict = w[kCGWindowBounds as String] as! CFDictionary?,
                  let b = CGRect(dictionaryRepresentation: dict) else { continue }
            let layer = w[kCGWindowLayer as String] as? Int ?? 0
            let pid = w[kCGWindowOwnerPID as String] as? pid_t ?? 0
            let spansWidth = abs(b.minX - s.minX) < 1 && b.width >= s.width - 1
            // The menu bar is a thin strip along the top. Other windows share its level and can cover the
            // whole display (macOS's screenshot / recording overlay lingers that way), so check the height.
            if layer == menuLevel, spansWidth, abs(b.minY - s.minY) < 1, b.height < 80 { menuBarShown = true }
            // Full-screen windows on notched displays start just below the notch.
            if layer == 0, pid != me, spansWidth, abs(b.maxY - s.maxY) < 1,
               b.minY - s.minY <= screen.safeAreaInsets.top + 1 { filled = true }
        }
        return filled && !menuBarShown
    }

    // MARK: Gestures

    private func dockRect(pad: CGFloat) -> NSRect {
        let size = model.visibleSize
        return NSRect(x: screen.frame.midX - size.width / 2 - pad,
                      y: screen.frame.maxY - size.height - pad,
                      width: size.width + 2 * pad,
                      height: size.height + pad + 40)
    }

    /// Two-finger swipe left / right skips to the next / previous track (once per swipe, with a haptic
    /// tick); scrolling up / down changes Spotify's volume. The glide after lifting the fingers is ignored.
    private func handleScroll(_ e: NSEvent) -> Bool {
        guard model.expanded, model.track != nil,
              dockRect(pad: 0).contains(NSEvent.mouseLocation) else { return false }
        if !e.momentumPhase.isEmpty { return true }
        let precise = e.hasPreciseScrollingDeltas
        if e.phase.contains(.began) || (e.phase.isEmpty && !precise) {
            scrollAxis = nil
            swipeTravel = 0
            swipeDone = false
        }
        // How the fingers moved: positive is right / down, whatever the scroll direction setting.
        let inverted = e.isDirectionInvertedFromDevice
        let right = inverted ? e.scrollingDeltaX : -e.scrollingDeltaX
        let down = inverted ? e.scrollingDeltaY : -e.scrollingDeltaY
        if scrollAxis == nil {
            if abs(right) > abs(down) * 1.4, abs(right) > 1 { scrollAxis = .horizontal }
            else if abs(down) >= abs(right), abs(down) > 0.5 { scrollAxis = .vertical }
        }
        switch scrollAxis {
        case .horizontal:
            guard precise else { break }   // trackpad swipes only
            swipeTravel += right
            if !swipeDone, abs(swipeTravel) > 70 {
                swipeDone = true
                Haptics.tick(.generic)
                if swipeTravel < 0 { model.next() } else { model.previous() }
                model.gestureFeedback()
            }
        case .vertical:
            // Fingers up = louder. Trackpads send many small steps, mouse wheels a few big ones.
            model.nudgeVolume(by: Double(-down) * (precise ? 0.35 : 4))
        case nil:
            break
        }
        if e.phase.contains(.ended) || e.phase.contains(.cancelled) { scrollAxis = nil }
        return true
    }

    // MARK: Hover handling

    private func mouseMoved() {
        guard !model.quitting else { return }
        guard !fullScreenHidden, model.showNotch else { return }
        let p = NSEvent.mouseLocation
        // Extends above the top edge so the very top row of pixels counts.
        let rect = dockRect(pad: model.expanded ? 14 : 4)

        if rect.contains(p) {
            openedByAccessibility = false
            collapseTask?.cancel()
            collapseTask = nil
            // Just closed with a click on the notch: leave it alone until the pointer leaves the notch.
            // No reopening on hover, and in click mode no grow-and-tick inviting another click.
            if closedByNotchClick && !model.expanded { return }
            if model.openMode == .click {
                // Click mode: the notch grows a touch and takes the click (instead of letting it
                // through to the menu bar) while the pointer is on it.
                if !model.expanded && !model.notchHovered {
                    panel.ignoresMouseEvents = false
                    startClickHoverWatch()
                    model.peekFromEdge()
                    hoverTick()
                    withAnimation(Motion.or(.spring(response: 0.3, dampingFraction: 0.85))) { model.notchHovered = true }
                }
                return
            }
            // Opens once the pointer rests on the notch for a moment, not when it only passes
            // through on its way to a menu bar item.
            if !model.expanded && openTask == nil {
                openTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(openDelay))
                    guard let self, !Task.isCancelled else { return }
                    self.openTask = nil
                    guard !self.fullScreenHidden,
                          self.dockRect(pad: 4).contains(NSEvent.mouseLocation) else { return }
                    self.hoverTick()
                    self.setExpanded(true)
                }
            }
        } else if !model.expanded {
            closedByNotchClick = false
            openTask?.cancel()
            openTask = nil
            if model.notchHovered {
                stopClickHoverWatch()
                panel.ignoresMouseEvents = true
                if model.shouldReturnToEdge {
                    model.returnToEdge()   // undoes the zoom as part of the same move
                } else {
                    withAnimation(Motion.or(.spring(response: 0.3, dampingFraction: 0.9))) { model.notchHovered = false }
                    model.tuckBackIfIdle()
                }
            }
        } else if model.expanded && collapseTask == nil && !openedByAccessibility {
            // Small grace period so grazing the edge doesn't flicker.
            collapseTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(150))
                guard let self, !Task.isCancelled else { return }
                self.collapseTask = nil
                self.setExpanded(false)
            }
        }
    }

    /// While the closed notch takes clicks, the pointer is over this app's window, where move events
    /// aren't guaranteed to arrive. A light check makes sure the notch lets clicks through again as
    /// soon as the pointer leaves.
    private var clickHoverTimer: Timer?

    private func startClickHoverWatch() {
        clickHoverTimer?.invalidate()
        let t = Timer(timeInterval: 1.0 / 20.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.mouseMoved() }
        }
        RunLoop.main.add(t, forMode: .common)
        clickHoverTimer = t
    }

    private func stopClickHoverWatch() {
        clickHoverTimer?.invalidate()
        clickHoverTimer = nil
    }

    /// A light trackpad tick when the notch answers the pointer: the zoom in Click mode, the dock
    /// opening in Hover mode. Closing the dock with a click on the notch has none. At most one every 0.4 s, so brushing the edge doesn't buzz.
    private var lastHoverTick = Date.distantPast

    private func hoverTick() {
        guard !model.quitting else { return }
        guard Date().timeIntervalSince(lastHoverTick) > 0.4 else { return }
        lastHoverTick = Date()
        Haptics.tick(.alignment)
    }

    private func openModeChanged() {
        stopClickHoverWatch()
        openTask?.cancel()
        openTask = nil
        model.notchHovered = false
        model.tuckBackIfIdle()
        panel.ignoresMouseEvents = !model.expanded
    }

    // MARK: Button hover (polled from the mouse position while the big dock is open)

    private var hoverTimer: Timer?

    private func startHoverPolling() {
        hoverTimer?.invalidate()
        lastHoverPoint = nil
        // 30 times a second: hover only changes a colour or lifts the cover, so a 33 ms step can't be
        // seen, and the dock wakes the processor half as often while it's open.
        let t = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollButtonHover() }
        }
        t.tolerance = 0.005
        RunLoop.main.add(t, forMode: .common)
        hoverTimer = t
    }

    /// Where the pointer and the controls were at the last check, so a pointer at rest costs nothing.
    private var lastHoverPoint: NSPoint?
    private var lastHoverFrames: [HoverItem: CGRect] = [:]

    private func stopHoverPolling() {
        hoverTimer?.invalidate()
        hoverTimer = nil
    }

    /// Hover for the buttons, the cover and the progress bar is worked out from the cursor position
    /// about 30 times a second. macOS tracking areas can miss the cursor when the dock opens or
    /// closes underneath it, which made the cover need a second hover.
    private func pollButtonHover() {
        guard model.expanded else { return }
        let p = NSEvent.mouseLocation
        // Nothing moved (neither the pointer nor the controls, which do while the dock opens): the
        // hover can't have changed.
        if p == lastHoverPoint, model.controlFrames == lastHoverFrames { return }
        lastHoverPoint = p
        lastHoverFrames = model.controlFrames
        let pf = panel.frame
        let items: [HoverItem] = [.previous, .playPause, .next, .art, .bar, .title]

        var found: HoverItem?
        for item in items {
            guard let r = model.controlFrames[item] else { continue }
            // Window coordinates have a top-left origin; screen coordinates a bottom-left one.
            let rect = NSRect(x: pf.minX + r.minX, y: pf.maxY - r.maxY, width: r.width, height: r.height)
            if rect.contains(p) { found = item; break }
        }

        if model.hovered != found { model.setHovered(found) }
    }

    private func setExpanded(_ expanded: Bool) {
        guard !model.quitting else { return }
        guard model.expanded != expanded else { return }
        if !expanded { openedByAccessibility = false }
        if expanded { closedByNotchClick = false }
        panel.ignoresMouseEvents = !expanded
        if expanded {
            model.refresh()
            startHoverPolling()
        } else {
            stopHoverPolling()
            model.hovered = nil  // the click-through panel won't send "mouse exited"
        }
        if expanded {
            stopClickHoverWatch()
            model.notchHovered = false
            model.cancelOffscreen()
        }
        // Coming back from the top edge: the dock comes out of the edge and opens in one move, on the
        // same spring as a normal open, so it opens at the same speed whether or not it was tucked away.
        let fromEdge = expanded && model.offscreen
        if fromEdge { model.returnsToEdge = true }
        // With Reduce motion on, the dock changes size quickly instead of springing.
        let animation = Motion.reduced ? Animation.tactile(0.12)
            : (expanded ? NotchController.openAnimation : NotchController.closeAnimation)
        if fromEdge {
            withAnimation(animation) {
                model.offscreen = false
                model.expanded = true
            }
        } else if !expanded && model.shouldReturnToEdge {
            // Opened from the top edge and nothing started playing: close straight back into the edge,
            // in one move on one curve, rather than closing to the small bar first.
            model.returnToEdge()
        } else {
            withAnimation(animation) {
                model.expanded = expanded
            }
        }
        if !expanded && !model.offscreen {
            // If it has been paused long enough, tuck away once the collapse animation is done.
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, !self.model.expanded else { return }
                self.model.updateIdleState()
            }
        }
    }
}
