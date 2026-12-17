import SwiftUI
import AppKit

// MARK: - Gesture guide window

/// How the trackpad gestures work, each with an isometric drawing of the fingers on a trackpad. Opened
/// from the menu (How gestures work), and once by itself: on a new install's first launch, or the first
/// time Gestures is switched on. The gestures can't be seen anywhere on screen, so this is where people
/// learn them. It looks like the About window: the same ground, type and spacing, no dividing lines.
struct GestureGuideView: View {
    @ObservedObject var state: GestureGuideState
    @Environment(\.colorScheme) private var scheme
    private var dark: Bool { scheme == .dark }

    static let width: CGFloat = 400

    var body: some View {
        VStack(spacing: 0) {
            Text("Trackpad gestures")
                .font(.system(size: 16, weight: .medium))
                .foregroundColor(Ink.step(12, dark: dark))
            Text("They work anywhere, in any app.")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(Ink.step(11, dark: dark))
                .padding(.top, 4)

            VStack(alignment: .leading, spacing: 8) {
                row(.tapAll, "Play or pause", "Tap with three fingers")
                row(.tapRight, "Next track", "Rest two fingers and tap a third on their right")
                row(.tapLeft, "Previous track", "Rest two fingers and tap a third on their left")
            }
            .padding(.top, 20)

            Text("On the open dock")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(Ink.step(12, dark: dark))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 24)
            VStack(alignment: .leading, spacing: 8) {
                row(.swipe, "Skip", "Swipe left or right with two fingers")
                row(.scroll, "Volume", "Scroll up or down with two fingers")
            }
            .padding(.top, 8)

            Text("With \u{201C}Tap to click\u{201D} on, the tapping finger of a skip also clicks what\u{2019}s under the pointer. Turn on \u{201C}Skip without clicking\u{201D} in the menu to stop that.")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(Ink.step(11, dark: dark))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 24)
        }
        .padding(.horizontal, 24)
        // Measured from the window's top edge (the content runs under the clear title bar), as in About.
        .padding(.top, 36)
        .padding(.bottom, 24)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(dark ? Ink.step(2, dark: true) : Ink.step(1, dark: false))
        .ignoresSafeArea()
    }

    private func row(_ kind: GestureDrawing.Kind, _ action: String, _ how: String) -> some View {
        HStack(alignment: .center, spacing: 16) {
            GestureDrawing(kind: kind, running: state.visible)
            VStack(alignment: .leading, spacing: 2) {
                Text(action)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(Ink.step(12, dark: dark))
                Text(how)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(Ink.step(11, dark: dark))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(action): \(how)")
    }
}

/// One gesture, drawn in isometric with the ported kernel (`Iso`): a trackpad slab in the neutral roles,
/// resting fingertips as grey pucks standing on it, and the fingertips doing the gesture in the accent.
///
/// Heights mean one thing throughout: hovering above the pad = about to tap, standing on it = touching.
/// A tap drops onto the pad and leaves a ring where it lands, then lifts back to hover; while it hovers,
/// a dashed ring on the pad marks where it will land. Swipes and scrolls slide along their world axis
/// over a dashed track. With Reduce Motion the fingers stand on the pad and the ring stays drawn.
///
/// The shapes are built once as Core Animation layers and the motion runs in Core Animation, so the
/// app does no work per frame (a SwiftUI Canvas redrawn on a timeline cost 15-20% CPU while open).
struct GestureDrawing: NSViewRepresentable {
    enum Kind { case tapAll, tapRight, tapLeft, swipe, scroll }
    let kind: Kind
    /// False while the window can't be seen (closed, minimised, covered): the motion stops.
    var running = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let width: CGFloat = 124
    static var height: CGFloat { CGFloat(IsoGestureView.frame.height) }

    func makeNSView(context: Context) -> IsoGestureView { IsoGestureView(kind: kind) }

    func updateNSView(_ view: IsoGestureView, context: Context) {
        view.reduceMotion = reduceMotion
        view.running = running
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: IsoGestureView, context: Context) -> CGSize? {
        CGSize(width: Self.width, height: Self.height)
    }
}

final class IsoGestureView: NSView {
    let kind: GestureDrawing.Kind
    var reduceMotion = false { didSet { if reduceMotion != oldValue { rebuild() } } }
    var running = true { didSet { if running != oldValue { layer?.speed = running ? 1 : 0 } } }

    /// The app icon's LED crimson (Radix crimson 9).
    static let accent = NSColor(srgbRed: 0xe9 / 255, green: 0x3d / 255, blue: 0x82 / 255, alpha: 1)

    // World units.
    static let pad = Iso.Box(x: 0, y: 0, z: 0, w: 124, d: 60, h: 5, r: 9)
    static let fingerR = 8.0, fingerH = 9.0, hover = 16.0, travel = 14.0
    static var surface: Double { pad.z + pad.h }
    static let midY = 30.0

    /// The frame, from every box at every place the fingers reach.
    static let frame: (scale: Double, origin: CGPoint, width: Double, height: Double) = {
        let r = fingerR
        let reach = Iso.Box(x: 26 - r, y: midY - r - travel, z: surface,
                            w: 98 - 26 + 2 * r, d: 2 * r + 2 * travel, h: fingerH + hover)
        return Iso.fit([pad, reach], width: Double(GestureDrawing.width), pad: 2)
    }()

    /// One loop, in seconds; the rows start at different points of it so they don't move in step.
    static let period: CFTimeInterval = 2.4

    init(kind: GestureDrawing.Kind) {
        self.kind = kind
        super.init(frame: NSRect(x: 0, y: 0, width: GestureDrawing.width, height: GestureDrawing.height))
        wantsLayer = true
    }

    /// The kernel's screen y runs down, as in a flipped view; AppKit sets the backing layer to match.
    override var isFlipped: Bool { true }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: GestureDrawing.width, height: GestureDrawing.height) }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); rebuild() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); rebuild() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); rebuild() }

    private var fingers: [(x: Double, active: Bool)] {
        switch kind {
        case .tapAll: return [(36, true), (62, true), (88, true)]
        case .tapRight: return [(26, false), (52, false), (98, true)]
        case .tapLeft: return [(26, true), (72, false), (98, false)]
        case .swipe, .scroll: return [(49, true), (75, true)]
        }
    }

    private var offset: CFTimeInterval {
        switch kind {
        case .tapAll: return 0
        case .tapRight: return 0.8
        case .tapLeft: return 1.6
        case .swipe: return 0.3
        case .scroll: return 1.4
        }
    }

    private var tapping: Bool { kind == .tapAll || kind == .tapRight || kind == .tapLeft }

    // MARK: Building the layers

    private func shape(_ path: Path, fill: NSColor? = nil, stroke: NSColor? = nil, dashed: Bool = false) -> CAShapeLayer {
        let l = CAShapeLayer()
        l.path = path.cgPath
        l.fillColor = fill?.cgColor
        l.strokeColor = stroke?.cgColor
        l.lineWidth = 1
        l.lineJoin = .round
        l.lineCap = .round
        if dashed { l.lineDashPattern = [2, 2.5] }
        l.contentsScale = window?.backingScaleFactor ?? 2
        return l
    }

    /// A solid's faces as layers, in paint order: left, right, edges, then the top filled and stroked.
    private func solid(_ f: Iso.Faces, _ roles: IsoColours) -> CALayer {
        let g = CALayer()
        g.frame = bounds
        g.addSublayer(shape(f.left, fill: roles.left))
        g.addSublayer(shape(f.right, fill: roles.right))
        g.addSublayer(shape(f.edges, stroke: roles.edge))
        g.addSublayer(shape(f.top, fill: roles.top, stroke: roles.edge))
        return g
    }

    private func rebuild() {
        guard let root = layer, window != nil else { return }
        root.sublayers?.forEach { $0.removeFromSuperlayer() }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let f = Self.frame
        let iso = Iso.Projection(scale: f.scale, origin: f.origin)
        let neutral = IsoColours.neutral(dark: dark)
        let accent = IsoColours.accent(Self.accent, dark: dark)
        let top = Self.surface, r = Self.fingerR, still = reduceMotion
        // Every animation shares one clock, started now and shifted by this row's offset.
        let begin = root.convertTime(CACurrentMediaTime(), from: nil) - offset

        root.addSublayer(solid(iso.slab(Self.pad), neutral))

        for finger in fingers where finger.active {
            switch kind {
            case .swipe:
                root.addSublayer(shape(iso.seg(iso.iso(finger.x - Self.travel - r, Self.midY, top),
                                               iso.iso(finger.x + Self.travel + r, Self.midY, top)),
                                       stroke: accent.etch, dashed: true))
            case .scroll:
                root.addSublayer(shape(iso.seg(iso.iso(finger.x, Self.midY - Self.travel - r, top),
                                               iso.iso(finger.x, Self.midY + Self.travel + r, top)),
                                       stroke: accent.etch, dashed: true))
            default:
                // The landing spot, dashed, while the finger hovers.
                let landing = shape(iso.ring(finger.x, Self.midY, top, r), stroke: accent.etch, dashed: true)
                // The ring a tap leaves, as a layer of its own centred on the spot so it can spread.
                let spot = iso.iso(finger.x, Self.midY, top)
                let ringPath = iso.ring(finger.x, Self.midY, top, r)
                    .applying(CGAffineTransform(translationX: -spot.x, y: -spot.y))
                let ring = shape(ringPath, stroke: accent.edge)
                ring.position = spot
                ring.bounds = .zero
                if still {
                    landing.opacity = 0
                    ring.transform = CATransform3DMakeScale(1.7, 1.7, 1)
                    ring.opacity = 0.6
                } else {
                    landing.add(keyframes("opacity", [1, 0, 0, 1, 1], [0, 0.18, 0.26, 0.56, 1],
                                          [.easeIn, .linear, .easeOut, .linear], begin), forKey: "o")
                    ring.opacity = 0
                    ring.add(keyframes("opacity", [0, 0, 0.9, 0, 0], [0, 0.179, 0.18, 0.66, 1],
                                       [.linear, .linear, .easeOut, .linear], begin), forKey: "o")
                    ring.add(keyframes("transform.scale", [1.15, 1.15, 2.4, 2.4], [0, 0.18, 0.66, 1],
                                       [.linear, .easeOut, .linear], begin), forKey: "s")
                }
                root.addSublayer(landing)
                root.addSublayer(ring)
            }
        }

        // The fingertips, back to front. A tapping one is drawn hovering and moved down onto the pad.
        for finger in fingers.sorted(by: { $0.x < $1.x }) {
            let hovering = tapping && finger.active && !still
            let z = top + (hovering ? Self.hover : 0)
            let puck = solid(iso.cylinder(x: finger.x, y: Self.midY, z: z, radius: r, h: Self.fingerH),
                             finger.active ? accent : neutral)
            if hovering {
                let drop = Double(iso.shift(0, 0, -Self.hover).height)
                puck.add(keyframes("transform.translation.y", [0, drop, drop, 0, 0], [0, 0.18, 0.26, 0.56, 1],
                                   [.easeIn, .linear, .easeOut, .linear], begin), forKey: "tap")
            } else if finger.active && !still && (kind == .swipe || kind == .scroll) {
                // Back and forth along the world axis, easing at each end (-cos over one loop).
                let samples = 48
                let one = kind == .swipe ? iso.shift(Self.travel, 0, 0) : iso.shift(0, Self.travel, 0)
                let ks = (0...samples).map { Double($0) / Double(samples) }
                let xs = ks.map { -cos(2 * .pi * $0) * Double(one.width) }
                let ys = ks.map { -cos(2 * .pi * $0) * Double(one.height) }
                puck.add(keyframes("transform.translation.x", xs, ks, nil, begin), forKey: "x")
                puck.add(keyframes("transform.translation.y", ys, ks, nil, begin), forKey: "y")
            }
            root.addSublayer(puck)
        }
        root.speed = running ? 1 : 0
    }

    private func keyframes(_ keyPath: String, _ values: [Double], _ times: [Double],
                           _ curves: [CAMediaTimingFunctionName]?, _ begin: CFTimeInterval) -> CAKeyframeAnimation {
        let a = CAKeyframeAnimation(keyPath: keyPath)
        a.values = values.map { NSNumber(value: $0) }
        a.keyTimes = times.map { NSNumber(value: $0) }
        if let curves { a.timingFunctions = curves.map { CAMediaTimingFunction(name: $0) } }
        a.duration = Self.period
        a.repeatCount = .infinity
        a.beginTime = begin
        a.isRemovedOnCompletion = false
        return a
    }
}

/// The skill's shading roles as colours for layers.
struct IsoColours {
    var top: NSColor, left: NSColor, right: NSColor, edge: NSColor, etch: NSColor

    private static func surface(_ dark: Bool) -> NSColor {
        NSColor(dark ? Ink.step(2, dark: true) : Ink.step(1, dark: false)).usingColorSpace(.sRGB)!
    }

    static func neutral(dark: Bool) -> IsoColours {
        let s = surface(dark), ink = NSColor(Ink.step(12, dark: dark)).usingColorSpace(.sRGB)!
        func mix(_ t: CGFloat) -> NSColor { s.blended(withFraction: t, of: ink) ?? s }
        return dark
            ? IsoColours(top: mix(0.14), left: mix(0.09), right: mix(0.05), edge: mix(0.42), etch: mix(0.24))
            : IsoColours(top: mix(0), left: mix(0.03), right: mix(0.07), edge: mix(0.32), etch: mix(0.16))
    }

    static func accent(_ a: NSColor, dark: Bool) -> IsoColours {
        let s = surface(dark), a = a.usingColorSpace(.sRGB)!
        func mix(_ t: CGFloat) -> NSColor { s.blended(withFraction: t, of: a) ?? a }
        return dark
            ? IsoColours(top: mix(0.34), left: mix(0.24), right: mix(0.16), edge: a, etch: mix(0.5))
            : IsoColours(top: mix(0.08), left: mix(0.16), right: mix(0.26), edge: a, etch: mix(0.5))
    }
}

/// Whether the guide window can be seen, so its drawings only animate while someone can see them.
@MainActor
final class GestureGuideState: ObservableObject {
    @Published var visible = false
}

@MainActor
final class GestureGuideWindowController {
    private var window: NSWindow?
    private var keyMonitor: Any?
    private let state = GestureGuideState()
    private var observers: [NSObjectProtocol] = []
    static let shownKey = "gestureGuideShown"

    /// Opens it once by itself, if it has never been shown.
    func showOnce() {
        guard !UserDefaults.standard.bool(forKey: Self.shownKey) else { return }
        show()
    }

    func show() {
        UserDefaults.standard.set(true, forKey: Self.shownKey)
        if window == nil {
            let host = NSHostingView(rootView: GestureGuideView(state: state))
            let size = NSSize(width: GestureGuideView.width, height: host.fittingSize.height)
            host.sizingOptions = []
            let w = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                             styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.title = "Trackpad gestures"   // not shown; VoiceOver and Mission Control name the window by it
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.contentView = host
            window = w
            // Visible = on screen and not fully covered; closing or minimising also ends it.
            let center = NotificationCenter.default
            observers.append(center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification,
                                                object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateVisible() }
            })
            observers.append(center.addObserver(forName: NSWindow.willCloseNotification,
                                                object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.state.visible = false }
            })
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                guard let self, e.window === self.window, e.keyCode == 53 else { return e }
                self.window?.close()
                return nil
            }
        }
        if let window, !window.isVisible { window.centreOnPointerScreen() }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        updateVisible()
    }

    private func updateVisible() {
        let visible = window.map { $0.isVisible && $0.occlusionState.contains(.visible) } ?? false
        if state.visible != visible { state.visible = visible }
    }
}

extension NSWindow {
    /// Centred on the display the pointer is on (the one whose menu bar was just clicked), a little above
    /// the middle the way macOS places its own windows, and kept inside the visible area. Called on every
    /// open rather than once when the window is made: `center()` on a new window uses whatever screen
    /// and size it has at that moment, and these windows are reused after.
    func centreOnPointerScreen() {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
                ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let area = screen.visibleFrame
        let size = frame.size
        var origin = NSPoint(x: area.midX - size.width / 2,
                             y: area.midY - size.height / 2 + area.height / 12)
        origin.x = min(max(origin.x, area.minX), area.maxX - size.width)
        origin.y = min(max(origin.y, area.minY), area.maxY - size.height)
        setFrameOrigin(NSPoint(x: origin.x.rounded(), y: origin.y.rounded()))
    }
}
