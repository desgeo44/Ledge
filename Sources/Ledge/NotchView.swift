import SwiftUI
import AppKit
import Combine
import CoreAudio
import AudioToolbox
import os
import ServiceManagement
import ApplicationServices

// MARK: - Shape

/// A notch-style shape: convex bottom corners, and concave ("inverted") top corners
/// that flare outward so the shape looks fused to the top edge of the screen.
/// Fades its content along with an animated shape: `progress` changes in the same transaction as the
/// shape (0 = tucked away, 1 = fully out), so SwiftUI animates it on the same curve or spring, frame for
/// frame. The content is invisible below `from`, fully there above `to`, and eases in between.
struct FadeWithShape: ViewModifier, @preconcurrency Animatable {
    var progress: CGFloat
    let from: CGFloat
    let to: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let t = min(max((progress - from) / (to - from), 0), 1)
        content.opacity(t * t * (3 - 2 * t))
    }
}

struct NotchShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat
    /// Retracting into the top edge: the outline narrows and flattens toward its top centre. Only the
    /// outline does this; the contents it clips stay their real size and are simply revealed or covered.
    var edgeScaleX: CGFloat = 1
    var edgeScaleY: CGFloat = 1

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(AnimatablePair(topRadius, bottomRadius), AnimatablePair(edgeScaleX, edgeScaleY)) }
        set {
            topRadius = newValue.first.first; bottomRadius = newValue.first.second
            edgeScaleX = newValue.second.first; edgeScaleY = newValue.second.second
        }
    }

    func path(in r: CGRect) -> Path {
        let p = outline(in: r)
        guard edgeScaleX != 1 || edgeScaleY != 1 else { return p }
        let t = CGAffineTransform(translationX: r.midX, y: r.minY)
            .scaledBy(x: edgeScaleX, y: edgeScaleY)
            .translatedBy(x: -r.midX, y: -r.minY)
        return p.applying(t)
    }

    private func outline(in r: CGRect) -> Path {
        let tr = max(0, min(topRadius, r.width / 4, r.height / 2))
        let br = max(0, min(bottomRadius, (r.width - 2 * tr) / 2, r.height - tr))

        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        // inverted top-right corner
        p.addQuadCurve(to: CGPoint(x: r.maxX - tr, y: r.minY + tr),
                       control: CGPoint(x: r.maxX - tr, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - tr, y: r.maxY - br))
        // bottom-right
        p.addQuadCurve(to: CGPoint(x: r.maxX - tr - br, y: r.maxY),
                       control: CGPoint(x: r.maxX - tr, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX + tr + br, y: r.maxY))
        // bottom-left
        p.addQuadCurve(to: CGPoint(x: r.minX + tr, y: r.maxY - br),
                       control: CGPoint(x: r.minX + tr, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX + tr, y: r.minY + tr))
        // inverted top-left corner
        p.addQuadCurve(to: CGPoint(x: r.minX, y: r.minY),
                       control: CGPoint(x: r.minX + tr, y: r.minY))
        p.closeSubpath()
        return p
    }
}

// MARK: - Small views

struct ArtworkView: View {
    let image: NSImage?
    let size: CGFloat
    let corner: CGFloat
    /// Paused look: slightly smaller and darker, like when the art is pressed.
    var dimmed = false
    /// Hover look (only the big cover uses it): lifted, slightly brighter, with a faint halo.
    var lifted = false
    var haloColor: Color = .clear
    var haloOpacity: Double = 0
    /// Thin white edge around the cover (only the big cover uses it).
    var showsHairline = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let image {
                // Keyed on the picture, so a new cover cross-fades in instead of cutting.
                Image(nsImage: image).resizable().scaledToFill()
                    .brightness(lifted && !dimmed ? hoverBrighten : 0)
                    .frame(width: size, height: size)
                    .id(ObjectIdentifier(image))
                    .transition(.coverSwap)
            } else {
                // Placeholder cover: soft glassy fill with a music note.
                ZStack {
                    LinearGradient(colors: [Color.white.opacity(0.16), Color.white.opacity(0.06)],
                                   startPoint: .top,
                                   endPoint: .bottom)
                    Image(systemName: "music.note")
                        .font(.system(size: size * 0.42, weight: .medium))
                        .foregroundColor(.white.opacity(0.85))
                        .shadow(color: Color.white.opacity(0.35), radius: size > 40 ? 6 : 2)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        // A hairline edge gives the big cover the same defined border whatever its artwork. It is
        // drawn just outside the art, on the dock's black, so bright cover edges can't swallow it.
        .background(
            RoundedRectangle(cornerRadius: corner + 0.25, style: .continuous)
                .stroke(Color.white.opacity(showsHairline ? hairlineStrength : 0), lineWidth: 0.5)
                .padding(-0.25)
        )
        .shadow(color: haloColor.opacity(lifted && !dimmed ? haloOpacity : 0), radius: 10)
        .scaleEffect((dimmed ? 0.96 : 1) * (lifted && !reduceMotion ? hoverLift : 1))
        .opacity(dimmed ? 0.78 : 1)
        .animation(.tactile(0.25), value: dimmed)
        // A soft spring with no bounce, so the lift settles like a macOS hover.
        .animation(.spring(response: 0.32, dampingFraction: 1), value: lifted)
    }
}


/// Equalizer bars. While music plays each bar follows one frequency band of the real audio (bass on
/// the left, treble on the right); without live audio they fall back to a simulated dance.
/// They settle when paused. `compact` is the quieter version used in the small bar.
///
/// The bars are four Core Animation layers moved directly each frame (see `BarsLayerView`), not
/// SwiftUI shapes: SwiftUI redrew and re-laid out the whole dock window every frame, which kept the
/// app at about 10% CPU while music played.
struct VisualizerView: View {
    let isPlaying: Bool
    var compact = false
    var palette: AlbumPalette = .neutral
    var levels: AudioLevels?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let m = BarMetrics(compact: compact, displayScale: displayScale)
        let count = CGFloat(BarsLayerView.barCount)
        BarsLayerRepresentable(isPlaying: isPlaying, compact: compact, palette: palette, levels: levels,
                               reduceMotion: reduceMotion, barWidth: m.barWidth, spacing: m.spacing)
            .frame(width: count * m.barWidth + (count - 1) * m.spacing, height: m.maxHeight)
            .opacity(isPlaying ? 1 : 0.4)
            .animation(.tactile(0.3), value: isPlaying)
            .accessibilityHidden(true)
    }
}

/// Every measurement of the equalizer bars, from one set: the open dock's. The small bar keeps the
/// same bars (width, gap, resting dot, quietest height) and only reaches less high: its loudest height
/// is scaled by `compactScale`. Six thin bars, like the system's own Now Playing.
struct BarMetrics {
    /// The small bar's playing range against the open dock's: loudest 14 pt instead of 16.
    static let compactScale: CGFloat = 0.875

    // The open dock's bars, in points.
    private static let width: CGFloat = 2
    private static let gap: CGFloat = 1.5
    private static let gap1x: CGFloat = 2    // on a 1x display half points can't land on whole pixels
    private static let rest: CGFloat = 3     // paused: a dot
    private static let low: CGFloat = 3      // playing, quietest: as low as the resting dot, both docks
    private static let high: CGFloat = 16    // playing, loudest

    let barWidth: CGFloat
    let spacing: CGFloat
    let restHeight: CGFloat
    let minHeight: CGFloat
    let maxHeight: CGFloat

    init(compact: Bool, displayScale: CGFloat) {
        let k = compact ? Self.compactScale : 1
        let px = max(displayScale, 1)
        // Widths and gaps land on whole pixels (at least one), so all six bars look the same width.
        func pixels(_ v: CGFloat) -> CGFloat { max(1, (v * px).rounded()) / px }
        barWidth = pixels(Self.width)
        spacing = pixels(px >= 2 ? Self.gap : Self.gap1x)
        restHeight = Self.rest
        minHeight = Self.low
        maxHeight = Self.high * k
    }
}

struct BarsLayerRepresentable: NSViewRepresentable {
    let isPlaying: Bool
    let compact: Bool
    let palette: AlbumPalette
    let levels: AudioLevels?
    let reduceMotion: Bool
    let barWidth: CGFloat
    let spacing: CGFloat

    func makeNSView(context: Context) -> BarsLayerView { BarsLayerView() }

    func updateNSView(_ view: BarsLayerView, context: Context) {
        view.update(isPlaying: isPlaying, compact: compact, palette: palette, levels: levels,
                    reduceMotion: reduceMotion, barWidth: barWidth, spacing: spacing)
    }
}

/// Six gradient capsules as layers, one per audio band. A timer moves them (30 fps in the small bar, 60 in the dock)
/// only while they're playing or easing down to rest; otherwise nothing runs at all.
@MainActor
final class BarsLayerView: NSView {
    static let barCount = audioBands.count
    /// Which band each bar shows, left to right. Not low to high: neighbouring bands rise and fall
    /// together, so side by side they'd move as a slope. Spread out, each bar moves on its own, like
    /// the system's Now Playing bars, with bass and treble kept off the outer edges.
    private static let bandForBar = [3, 1, 4, 0, 5, 2]
    // The simulated dance (no live audio): each bar on its own phase and speed so none move in step.
    private static let phases: [Double] = [0.0, 1.7, 3.1, 4.6, 2.4, 5.5]
    private static let speeds: [Double] = [6.2, 8.6, 7.4, 10.2, 9.1, 7.9]

    private let bars: [CAGradientLayer] = (0..<barCount).map { _ in CAGradientLayer() }
    private var isPlaying = false
    private var compact = false
    private var levels: AudioLevels?
    private var reduceMotion = false
    private var barWidth: CGFloat = 2
    private var spacing: CGFloat = 1.5
    private var colors: [CGColor] = []
    /// 0 = resting dots, 1 = moving bars. Eases between the two when playback starts or stops.
    private var play: Double = 0
    private var playFrom: Double = 0
    private var playChangedAt: CFTimeInterval = 0
    /// The live levels as drawn: each bar glides toward its band's level instead of jumping to it.
    private var smoothed: [Double] = Array(repeating: 0, count: barCount)
    private var lastDraw: CFTimeInterval = 0
    /// Drives the frames: the display's own refresh where available (macOS 14+), else a timer.
    private var ticker: AnyObject?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        for bar in bars {
            bar.startPoint = CGPoint(x: 0.5, y: 0)   // flipped below, so 0 is the top
            bar.endPoint = CGPoint(x: 0.5, y: 1)
            bar.masksToBounds = true
            layer?.addSublayer(bar)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        bars.forEach { $0.contentsScale = scale }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateTimer()
        draw(at: CACurrentMediaTime())
    }

    override func layout() {
        super.layout()
        draw(at: CACurrentMediaTime())
    }

    func update(isPlaying: Bool, compact: Bool, palette: AlbumPalette, levels: AudioLevels?,
                reduceMotion: Bool, barWidth: CGFloat, spacing: CGFloat) {
        self.compact = compact
        self.levels = levels
        self.reduceMotion = reduceMotion
        self.barWidth = barWidth
        self.spacing = spacing

        let newColors = [palette.barTop, palette.barMid, palette.barBottom].map { NSColor($0).cgColor }
        if newColors != colors {
            let first = colors.isEmpty
            colors = newColors
            // A new album's colours cross-fade, like the cover and the wash.
            CATransaction.begin()
            CATransaction.setDisableActions(first)
            CATransaction.setAnimationDuration(0.25)
            bars.forEach { $0.colors = newColors }
            CATransaction.commit()
        }

        if isPlaying != self.isPlaying {
            self.isPlaying = isPlaying
            playFrom = play
            playChangedAt = CACurrentMediaTime()
        }
        updateTimer()
        draw(at: CACurrentMediaTime())
    }

    /// Whether the bars still need to move: playing (unless Reduce motion holds them still), or
    /// still easing toward their resting or playing shape.
    private var needsFrames: Bool {
        let settling = play != (isPlaying ? 1 : 0)
        return window != nil && ((isPlaying && !reduceMotion) || settling)
    }

    /// The small bar is fine at 30 fps; the dock follows the screen, up to 120 Hz on ProMotion displays.
    private var frameRate: Float { compact ? 30 : 120 }
    private var tickerRate: Float = 0

    private func updateTimer() {
        guard needsFrames else { stopTicker(); return }
        if ticker != nil, tickerRate == frameRate { return }
        stopTicker()
        tickerRate = frameRate
        if #available(macOS 14.0, *) {
            // Synced to the display this view is on, so frames land exactly when the screen refreshes.
            let link = displayLink(target: self, selector: #selector(tick))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: compact ? 30 : 60, maximum: frameRate,
                                                            preferred: frameRate)
            link.add(to: .main, forMode: .common)
            ticker = link
        } else {
            let t = Timer(timeInterval: 1.0 / Double(compact ? 30 : 60), repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            RunLoop.main.add(t, forMode: .common)
            ticker = t
        }
    }

    @objc private func tick() {
        draw(at: CACurrentMediaTime())
        if !needsFrames { stopTicker() }
    }

    private func stopTicker() {
        if #available(macOS 14.0, *), let link = ticker as? CADisplayLink { link.invalidate() }
        (ticker as? Timer)?.invalidate()
        ticker = nil
    }

    private func draw(at now: CFTimeInterval) {
        // Ease toward playing / resting over 0.3 s (ease-out).
        let target: Double = isPlaying ? 1 : 0
        let p = min(1, max(0, (now - playChangedAt) / 0.3))
        let eased = 1 - pow(1 - p, 3)
        play = p >= 1 ? target : playFrom + (target - playFrom) * eased

        let m = BarMetrics(compact: compact, displayScale: window?.backingScaleFactor ?? 2)
        let restHeight = m.restHeight
        let minHeight = m.minHeight
        let amplitude = m.maxHeight - m.minHeight
        let live: [Float]? = reduceMotion ? [0.5, 0.8, 0.95, 0.7, 0.5, 0.35] : levels?.liveBands()
        let t = Date().timeIntervalSinceReferenceDate
        // Smoothing for the live levels: rises catch up in about 0.035 s, falls glide over about 0.08 s,
        // so the bars swell and settle like the system's instead of flickering with every audio buffer.
        let dt = min(0.1, max(0, now - lastDraw))
        lastDraw = now
        let rise = 1 - exp(-dt / 0.035)
        let fall = 1 - exp(-dt / 0.08)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in bars.enumerated() {
            let wave: Double
            if let live {
                let target = Double(live[Self.bandForBar[i]])
                smoothed[i] += (target - smoothed[i]) * (target > smoothed[i] ? rise : fall)
                wave = smoothed[i]
            } else {
                let a = sin(t * Self.speeds[i] + Self.phases[i])
                let b = sin(t * Self.speeds[i] * 0.53 + Self.phases[i] * 2)
                wave = (a + b) / 4 + 0.5
            }
            let moving = minHeight + amplitude * CGFloat(wave)
            let h = restHeight + (moving - restHeight) * CGFloat(play)
            bar.frame = CGRect(x: CGFloat(i) * (barWidth + spacing), y: (bounds.height - h) / 2,
                               width: barWidth, height: h)
            bar.cornerRadius = barWidth / 2
        }
        CATransaction.commit()
    }
}

/// With Reduce Motion on, the presses below keep their dimming and drop the squeeze, like the menu's.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !Motion.reduced ? 0.92 : 1)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(.tactile(0.15), value: configuration.isPressed)
    }
}

struct ArtworkPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !Motion.reduced ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.82 : 1)
            .animation(.tactile(0.15), value: configuration.isPressed)
    }
}

/// A song change swaps a line of text: the old line blurs slightly as it fades out, and the new one
/// fades in just behind it with a blur that clears as it lands. Nothing moves, so it uses the animate
/// skill's gentle `ease` (the strong ease-out did most of the fade in the first few frames, which
/// read as sharp). The new line starts only once the old one has gone, so the two never overlap:
/// even faint and blurred, an overlap showed for a frame or two as dark text on the light menu.
/// No movement, so it stays the same with Reduce Motion on.
///
/// The line is built from the string it's given, once per string, so the outgoing copy keeps the old
/// words while it fades. (A modifier wrapping the line can't promise that: its content is a live
/// reference, and in the menu the outgoing copy already showed the new words, squeezed to the old
/// width.) Used by the dock and the menu alike.
struct TextSwap<Line: View>: View {
    let text: String
    @ViewBuilder let line: (String) -> Line

    var body: some View {
        ZStack(alignment: .leading) {
            line(text)
                .id(text)
                .transition(.textSwap)
        }
    }
}

extension AnyTransition {
    /// See `TextSwap`: out in 0.14 s, then in over 0.26 s, both with a light blur, never overlapping.
    @MainActor static var textSwap: AnyTransition {
        .asymmetric(
            insertion: .modifier(active: BlurFade(blur: 3, opacity: 0), identity: BlurFade(blur: 0, opacity: 1))
                .animation(.colorEase(0.26).delay(0.14)),
            removal: .modifier(active: BlurFade(blur: 3, opacity: 0), identity: BlurFade(blur: 0, opacity: 1))
                .animation(.colorEase(0.14)))
    }

    /// A new song's cover replacing the old one: a true crossfade (pictures can overlap where text
    /// can't), with a light blur on both so they blend into one change instead of a double exposure.
    @MainActor static var coverSwap: AnyTransition {
        .modifier(active: BlurFade(blur: 3, opacity: 0), identity: BlurFade(blur: 0, opacity: 1))
            .animation(.colorEase(0.3))
    }
}

struct BlurFade: ViewModifier {
    let blur: CGFloat
    let opacity: Double
    func body(content: Content) -> some View { content.blur(radius: blur).opacity(opacity) }
}


@MainActor
final class MarqueeReturn: ObservableObject {
    /// The scroll position the hover ended at; nil when there's nothing to fade back from.
    @Published var leftAt: CGFloat?
    /// 0 = still showing where it stopped, 1 = back at the start.
    @Published var returned: Double = 1
}

/// One line of text. If it doesn't fit, its end fades out instead of being cut, and while `active`
/// (hovered) it scrolls slowly to show the rest, pausing at the start of each pass.
struct MarqueeText: View {
    let text: String
    let font: NSFont
    let color: Color
    var active = false
    /// When the hover began; each pass is timed from here.
    var start = Date()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let gap: CGFloat = 32
    private let speed = 28.0     // points per second
    private let pause = 0.9      // seconds held at the start of each pass
    private let fade: CGFloat = 22

    private var textWidth: CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    /// Where the text was when the hover ended, while it cross-fades back to the start. Jumping
    /// straight back read as a cut. (An object rather than @State: this toolchain can't load the
    /// SDK's @State macro plugin.)
    @StateObject private var back = MarqueeReturn()

    var body: some View {
        // The hidden copy gives the line its height; the visible text is laid out at its full width.
        Text(text).font(Font(font)).lineLimit(1).hidden()
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .leading) {
                GeometryReader { geo in
                    let overflow = textWidth > geo.size.width + 0.5
                    let scrolling = overflow && active && !reduceMotion
                    ZStack(alignment: .leading) {
                        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !scrolling)) { ctx in
                            strip(offset: scrolling ? offset(at: ctx.date) : 0, width: geo.size.width,
                                  overflow: overflow, twoCopies: scrolling)
                        }
                        .opacity(scrolling || back.leftAt == nil ? 1 : back.returned)
                        .blur(radius: scrolling || back.leftAt == nil ? 0 : 2 * (1 - back.returned))
                        // The frozen pass fades out with a slight blur as the start fades back in: a
                        // cross-fade of the same words at two positions, which the blur keeps from
                        // reading as two overlapping lines.
                        if let leftAt = back.leftAt, !scrolling {
                            strip(offset: leftAt, width: geo.size.width, overflow: overflow, twoCopies: true)
                                .opacity(1 - back.returned)
                                .blur(radius: 2 * back.returned)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    .onChange(of: active) { isActive in
                        guard !isActive, overflow, !reduceMotion else { back.leftAt = nil; return }
                        let stopped = offset(at: Date())
                        guard stopped > 0.5 else { back.leftAt = nil; return }
                        back.leftAt = stopped
                        back.returned = 0
                        withAnimation(.tactile(0.3)) { back.returned = 1 }
                    }
                }
            }
    }

    /// The text at a scroll position, with its edges faded where it runs under them. The leading fade
    /// grows as the text moves off the start and shrinks again as the next copy arrives there, so the
    /// loop comes back to full strength smoothly instead of snapping.
    private func strip(offset: CGFloat, width: CGFloat, overflow: Bool, twoCopies: Bool) -> some View {
        let cycle = textWidth + gap
        return HStack(spacing: gap) {
            label
            if twoCopies { label.accessibilityHidden(true) }
        }
        .offset(x: -offset)
        .frame(width: width, alignment: .leading)
        .mask(edgeFade(width: width,
                       leading: max(0, min(fade, offset, cycle - offset)),
                       trailing: overflow ? fade : 0))
    }

    private var label: some View {
        Text(text).font(Font(font)).foregroundColor(color).lineLimit(1).fixedSize()
    }

    private func offset(at date: Date) -> CGFloat {
        let cycle = Double(textWidth + gap)
        let period = cycle / speed + pause
        let p = max(0, date.timeIntervalSince(start)).truncatingRemainder(dividingBy: period)
        return p < pause ? 0 : CGFloat((p - pause) * speed)
    }

    private func edgeFade(width: CGFloat, leading: CGFloat, trailing: CGFloat) -> some View {
        let w = max(width, 1)
        return LinearGradient(stops: [
            .init(color: leading > 0 ? .clear : .black, location: 0),
            .init(color: .black, location: leading / w),
            .init(color: .black, location: 1 - trailing / w),
            .init(color: trailing > 0 ? .clear : .black, location: 1)
        ], startPoint: .leading, endPoint: .trailing)
    }
}

func timeString(_ seconds: Double) -> String {
    let t = Int(max(0, seconds))
    return String(format: "%d:%02d", t / 60, t % 60)
}

/// Elapsed time, a seekable bar, and time remaining. For a moment after scrolling on the dock it
/// shows Spotify's volume instead.
struct ProgressBarView: View {
    @ObservedObject var model: NotchModel

    var body: some View {
        ZStack {
            progressRow
                .opacity(model.showsVolume ? 0 : 1)
            volumeRow
                .opacity(model.showsVolume ? 1 : 0)
                .accessibilityHidden(!model.showsVolume)
        }
    }

    private var volumeRow: some View {
        HStack(spacing: 8) {
            // Sized so it fills its column about as much as the time and the percentage fill theirs,
            // which keeps the gap to the bar the same on both sides.
            Image(systemName: model.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.system(size: 12, weight: .regular))
                .frame(width: 30, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.2))
                    Capsule().fill(Color.white.opacity(0.85))
                        .frame(width: geo.size.width * CGFloat(model.volume) / 100)
                }
                .frame(height: 4)
                .frame(maxHeight: .infinity)
            }
            .frame(height: 14)
            Text("\(model.volume)%")
                .frame(width: 34, alignment: .trailing)
        }
        .font(.system(size: 10, weight: .medium).monospacedDigit())
        .foregroundColor(.white.opacity(0.55))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Spotify volume")
        .accessibilityValue("\(model.volume) percent")
    }

    /// Scrubbing within the first 2% snaps to the very start, with one haptic tick.
    private func scrubFraction(_ x: CGFloat, width: CGFloat) -> Double {
        let f = min(1, max(0, Double(x / max(width, 1))))
        if f < 0.02 {
            if !model.scrubSnapped { model.scrubSnapped = true; Haptics.tick() }
            return 0
        }
        model.scrubSnapped = false
        return f
    }

    private var progressRow: some View {
        let hasTrack = model.track != nil
        let active = hasTrack && (model.hovered == .bar || model.dragFraction != nil)
        let ticking = model.track?.isPlaying == true && model.expanded

        return TimelineView(.animation(minimumInterval: 0.2, paused: !ticking)) { ctx in
            let duration = hasTrack ? max(model.progress.duration, 1) : 1
            let pos = hasTrack ? (model.dragFraction.map { $0 * duration } ?? model.position(at: ctx.date)) : 0
            let fraction = min(1, max(0, pos / duration))

            HStack(spacing: 8) {
                // With nothing playing there's no time to show, only placeholders.
                Text(hasTrack ? timeString(pos) : "–:––")
                    .frame(width: 30, alignment: .leading)
                    .accessibilityHidden(true)

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.2))
                        Capsule()
                            .fill(Color.white.opacity(active ? 1 : 0.85))
                            .frame(width: max(0, geo.size.width * fraction))
                    }
                    .frame(height: active ? 6 : 4)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { v in
                                model.dragFraction = scrubFraction(v.location.x, width: geo.size.width)
                            }
                            .onEnded { v in
                                model.seek(toFraction: scrubFraction(v.location.x, width: geo.size.width))
                                model.dragFraction = nil
                                model.scrubSnapped = false
                            },
                        including: hasTrack ? .all : .none
                    )
                }
                .frame(height: 14)
                // VoiceOver: a real slider ("Playback position, 1:30 of 3:40, slider"); VO-arrows skip
                // 10 seconds.
                .accessibilityRepresentation {
                    Slider(value: Binding(get: { fraction },
                                          set: { model.seek(toFraction: $0) }),
                           in: 0...1, step: min(1, 10 / duration))   // a step over the range traps
                        .accessibilityLabel("Playback position")
                        .accessibilityValue(hasTrack ? "\(timeString(pos)) of \(timeString(duration))" : "Nothing playing")
                        .disabled(!hasTrack)
                }
                // Report where the bar is; hover is worked out from the cursor position.
                .background(
                    GeometryReader { g in
                        Color.clear.preference(key: ControlFramesKey.self,
                                               value: [HoverItem.bar: g.frame(in: .global)])
                    }
                )

                Text(hasTrack ? "-" + timeString(duration - pos) : "–:––")
                    .frame(width: 34, alignment: .trailing)
                    .accessibilityHidden(true)
            }
            .font(.system(size: 10, weight: .medium).monospacedDigit())
            .foregroundColor(.white.opacity(0.55))
            .animation(.tactile(0.15), value: active)
        }
    }
}

// MARK: - Main view

struct NotchView: View {
    @ObservedObject var model: NotchModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The cover's glow colour: the album's hue at a fixed, balanced lightness.
    private var accent: Color { model.palette.glow }

    /// How far (in points) the button row is pulled down so the icons end as far above the
    /// cover's bottom edge as the title starts below its top edge. Tweak by eye if needed.
    private static let controlsBottomNudge: CGFloat = 3

    var body: some View {
        let visible = model.visibleSize

        // Both layouts are always laid out at their final size; only the clipping shape
        // animates. That keeps the animation cheap and smooth (no text re-layout per frame).
        let showAmbience = model.expanded && model.track != nil
        // Paused: the wash dims with the cover, so the whole dock reads as paused.
        let ambienceLevel = showAmbience ? (model.track?.isPlaying == true ? 1 : 0.6) : 0
        let edgeX: CGFloat = model.offscreen && !reduceMotion ? 0.55 : 1
        let edgeY: CGFloat = model.offscreen && !reduceMotion ? 0.01 : 1

        ZStack(alignment: .top) {
            // Colour wash centred on the cover, fixed at the big dock's size so only the
            // clip shape animates. It runs on below the dock's open height (see `ambience`).
            ambience
                .frame(width: NotchModel.expandedBodyWidth + 2 * NotchModel.expandedTopRadius,
                       height: model.expandedHeight + Self.overshootRoom)
                .opacity(ambienceLevel)
                .animation(.colorEase(0.3), value: ambienceLevel)

            collapsedContent
                .frame(width: model.collapsedBodyWidth, height: model.notchHeight)
                // VoiceOver: the closed bar is one button that says what's playing and opens the dock.
                .contentShape(Rectangle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Ledge")
                .accessibilityValue(model.accessibilitySummary)
                .accessibilityHint("Opens the player")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { model.accessibilityOpen?(true) }
                .accessibilityHidden(model.expanded)
                .opacity(model.expanded ? 0 : 1)
                .animation(model.expanded
                           ? .tactile(0.1)
                           : .tactile(0.2).delay(0.12),
                           value: model.expanded)

            expandedContent
                .frame(width: NotchModel.expandedBodyWidth, height: model.expandedHeight, alignment: .top)
                .opacity(model.expanded ? 1 : 0)
                .scaleEffect(model.expanded || reduceMotion ? 1 : 0.94, anchor: .top)
                .allowsHitTesting(model.expanded)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Player")
                .accessibilityHidden(!model.expanded)
                // VO-Escape (or Escape) closes the dock.
                .accessibilityAction(.escape) { model.accessibilityOpen?(false) }
                .accessibilityAction(named: "Close player") { model.accessibilityOpen?(false) }
                .animation(model.expanded
                           ? .tactile(0.26).delay(NotchModel.contentFadeDelay)
                           : .tactile(0.12),
                           value: model.expanded)
        }
        .frame(width: visible.width, height: visible.height, alignment: .top)
        .background(Color.black)
        // Inner hairline around the big dock. It is drawn 1pt wide and then clipped to the
        // shape, so only the inner half shows, and it fades out toward the top so it doesn't
        // draw a bright line along the screen's edge.
        .overlay(
            NotchShape(topRadius: model.topRadius, bottomRadius: model.bottomRadius,
                       edgeScaleX: edgeX, edgeScaleY: edgeY)
                .stroke(
                    LinearGradient(stops: [
                        .init(color: Color.white.opacity(0), location: 0),
                        .init(color: Color.white.opacity(hairlineStrength * 0.5), location: 0.4),
                        .init(color: Color.white.opacity(hairlineStrength), location: 1)
                    ], startPoint: .top, endPoint: .bottom),
                    lineWidth: 1
                )
                // Only the fade has its own timing: kept inside a mask, so the outline itself moves on
                // the dock's spring with the black shape (an .animation here would drive its shape too,
                // and it would shrink ahead of the dock). The mask has a fixed size, far bigger than the
                // dock, so the fade's timing has no size to animate: a mask that grew with the dock grew
                // on the fade's curve, without the spring's overshoot, and cut off the bottom line while
                // the dock bounced past its open height.
                .mask(
                    Color.black
                        .frame(width: 1200, height: 1200)
                        .opacity(model.expanded ? 1 : 0)
                        .animation(.tactile(0.25), value: model.expanded)
                )
        )
        .clipShape(NotchShape(topRadius: model.topRadius, bottomRadius: model.bottomRadius,
                              edgeScaleX: edgeX, edgeScaleY: edgeY))
        // Soft shadow only while the big dock is showing.
        .shadow(color: Color.black.opacity(model.expanded ? 0.55 : 0), radius: 12, x: 0, y: 6)
        // Idle (displays without a notch): after shrinking, it retracts into the top edge. The outline
        // narrows and flattens upward (edgeX / edgeY, above) and only fades at the very end, so it reads
        // as going back into the bezel. The contents aren't squashed with it: the outline just covers
        // or reveals them, the way the dock's normal open does. With Reduce Motion it only fades.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // Click mode: the closed notch grows a touch under the pointer, so it reads as clickable.
        .scaleEffect(model.notchHovered && !model.expanded && !reduceMotion ? notchHoverZoom : 1, anchor: .top)
        // A trackpad gesture landed: a quick grow and settle (smaller on the open dock).
        .scaleEffect(model.popping ? (model.expanded ? 1.02 : notchPopZoom) : 1, anchor: .top)
        // The last sliver fades as it goes into the edge (and first, coming out), tied to the same
        // movement, so it reads as going back into the bezel. Over the last 35%: the drawer curve's long,
        // soft finish would otherwise leave a thin line lingering at the edge.
        .mask(Color.black.modifier(FadeWithShape(progress: model.offscreen ? 0 : 1, from: 0, to: 0.35)))
        .ignoresSafeArea()
        .onPreferenceChange(ControlFramesKey.self) { model.controlFrames = $0 }
    }

    // MARK: Ambient wash behind the big dock

    /// How far the wash runs on below the dock's open height. The opening spring overshoots by about
    /// 2 pt; without this, the dock's black background showed as a dark line under the wash (with the
    /// hairline below it) until the dock settled back.
    private static let overshootRoom: CGFloat = 8

    private var ambience: some View {
        let h = model.expandedHeight
        let tone = model.palette.ambient
        let strength = ambientStrength * model.palette.ambientGain
        // Where the notch's bottom edge is, as a fraction of the dock's height.
        let top = model.notchHeight / h
        let span = 1 - top
        // The album colour glows up from the bottom across the whole width of the dock and fades
        // to pure black exactly at the notch's bottom line, so it never meets the physical notch
        // (a black cutout the dock can't draw on). Eased, so the fade has no visible start.
        return VStack(spacing: 0) {
            LinearGradient(
            stops: [
                .init(color: tone.opacity(0), location: 0),
                .init(color: tone.opacity(0), location: top),
                .init(color: tone.opacity(strength * 0.08), location: top + span * 0.2),
                .init(color: tone.opacity(strength * 0.3), location: top + span * 0.45),
                .init(color: tone.opacity(strength * 0.65), location: top + span * 0.72),
                .init(color: tone.opacity(strength), location: 1)
            ],
            startPoint: .top,
            endPoint: .bottom
            )
            .frame(height: h)
            // The overshoot strip: the wash's bottom colour, carried on.
            tone.opacity(strength).frame(height: Self.overshootRoom)
        }
    }

    // MARK: Small bar: art on the left of the notch, quiet equalizer on the right. No glow, no shadow.

    private var collapsedContent: some View {
        HStack {
            if let track = model.track {
                ArtworkView(image: model.artwork, size: 20, corner: 5, dimmed: !track.isPlaying)
                Spacer()
                VisualizerView(isPlaying: track.isPlaying && !model.expanded && model.notchVisible,
                               compact: true,
                               palette: model.palette,
                               levels: model.liveEqualizerOn ? model.meter.levels : nil)
            }
        }
        .padding(.horizontal, 8)
        // The contents fade in step with the shape, not on a clock of their own: each fade follows the
        // same animation as the outline, so the cover and bars fade exactly while its edge passes over
        // them (out as it closes in, in as it opens past them), whatever curve or spring it moves on.
        // Growing out of / shrinking into the notch: the wings pass over them between 25% and 80%.
        .modifier(FadeWithShape(progress: model.hidden ? 0 : 1, from: 0.25, to: 0.8))
        // Into / out of the top edge. Going in, the narrowing, flattening outline reaches them almost at
        // once and has passed them by 60% of the way, so they fade over that stretch. Coming out they
        // wait until the outline has opened past them (75%) and fade in over the soft finish, so the
        // edge never sweeps across them while they're showing.
        .modifier(FadeWithShape(progress: model.offscreen ? 0 : 1,
                                from: model.offscreen ? 0.4 : 0.75, to: model.offscreen ? 0.97 : 1))
    }

    // MARK: Big dock

    private var artHovered: Bool { model.hovered == .art }

    // Content sits below the physical notch. With nothing playing, the same layout is shown as a
    // paused player: placeholder cover, placeholder text and times, default white colour scheme.
    private var expandedContent: some View {
        let track = model.track
        let hasTrack = track != nil
        let playing = track?.isPlaying == true

        return VStack(spacing: 0) {
            Spacer().frame(height: model.notchHeight)
            HStack(alignment: .center, spacing: 16) {
                Button(action: model.openSpotify) {
                    ArtworkView(image: model.artwork,
                                size: 88,
                                corner: 14,
                                dimmed: !playing,
                                lifted: artHovered,
                                haloColor: accent,
                                haloOpacity: hoverHalo * model.palette.glowGain,
                                showsHairline: true)
                }
                .buttonStyle(ArtworkPressStyle())
                .accessibilityLabel("Open Spotify")
                // Report where the cover is; hover is worked out from the cursor position.
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: ControlFramesKey.self,
                                               value: [HoverItem.art: geo.frame(in: .global)])
                    }
                )

                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top, spacing: 8) {
                        // Long titles fade out at the end and scroll while hovered.
                        VStack(alignment: .leading, spacing: 2) {
                            TextSwap(text: track?.title ?? model.idleTitle) {
                                MarqueeText(text: $0,
                                            font: .systemFont(ofSize: 14, weight: .semibold),
                                            color: .white.opacity(hasTrack ? 1 : 0.7),
                                            active: model.hovered == .title,
                                            start: model.titleHoverStart)
                            }
                            TextSwap(text: track?.artist ?? model.idleHint) {
                                MarqueeText(text: $0,
                                            font: .systemFont(ofSize: 12),
                                            // 0.5 keeps the hint at 4.5:1 or better on the dock's black.
                                            color: .white.opacity(hasTrack ? 0.6 : 0.5),
                                            active: model.hovered == .title,
                                            start: model.titleHoverStart)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .background(
                            GeometryReader { geo in
                                Color.clear.preference(key: ControlFramesKey.self,
                                                       value: [HoverItem.title: geo.frame(in: .global)])
                            }
                        )
                        Spacer(minLength: 0)
                        VisualizerView(isPlaying: playing && model.expanded && model.notchVisible,
                                       palette: model.palette,
                                       levels: model.liveEqualizerOn ? model.meter.levels : nil)
                            .padding(.top, 2)
                    }

                    Spacer(minLength: 0)

                    // The extra top padding nudges the bar down so it sits visually
                    // centered between the artist name and the buttons.
                    ProgressBarView(model: model)
                        .padding(.top, 6)

                    Spacer(minLength: 0)

                    // Centered under the progress bar.
                    HStack(spacing: 8) {
                        controlButton("backward.fill", label: "Previous track", size: 16, item: .previous,
                                      enabled: hasTrack, action: model.previous)
                        controlButton(playing ? "pause.fill" : "play.fill", label: playing ? "Pause" : "Play",
                                      size: 22, item: .playPause, action: model.togglePlayPause)
                        controlButton("forward.fill", label: "Next track", size: 16, item: .next,
                                      enabled: hasTrack, action: model.next)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, -NotchView.controlsBottomNudge)
                }
                .frame(height: 88)
            }
            .padding(.horizontal, 22)
            .padding(.top, 6)
            Spacer(minLength: 0)
        }
    }

    private func controlButton(_ symbol: String, label: String, size: CGFloat, item: HoverItem,
                               enabled: Bool = true, action: @escaping () -> Void) -> some View {
        let hovered = enabled && model.hovered == item
        return Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size))
                .foregroundColor(.white.opacity(enabled ? (hovered ? 1 : 0.8) : 0.3))
                // The same soft white glow the cover has, fading in on hover.
                .shadow(color: Color.white.opacity(hovered ? 0.35 : 0), radius: 7)
                .frame(width: 36, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .disabled(!enabled)
        .accessibilityLabel(label)
        .background(
            GeometryReader { geo in
                Color.clear.preference(key: ControlFramesKey.self,
                                       value: [item: geo.frame(in: .global)])
            }
        )
        .animation(.colorEase(0.15), value: hovered)
    }
}
