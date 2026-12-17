import SwiftUI
import AppKit
import Combine
import CoreAudio
import AudioToolbox
import os
import ServiceManagement
import ApplicationServices

// MARK: - Tactile menus

/// What VoiceOver says for a menu row: a switch reads as a switch with On / Off (a button on macOS 13),
/// a segmented row says its current choice and is adjustable (VO-arrows pick the next one), and the
/// rest are buttons.
struct MenuRowAccessibility: ViewModifier {
    let item: TactileMenuItem
    let pick: (Int) -> Void

    func body(content: Content) -> some View {
        if let segments = item.segments {
            content
                .accessibilityValue(segments.indices.contains(item.selectedSegment) ? segments[item.selectedSegment] : "")
                .accessibilityAdjustableAction { direction in
                    let next = item.selectedSegment + (direction == .increment ? 1 : -1)
                    if next >= 0, next < segments.count { pick(next) }
                }
        } else if let on = item.toggle {
            if #available(macOS 14, *) {
                content.accessibilityAddTraits(.isToggle).accessibilityValue(on ? "On" : "Off")
            } else {
                content.accessibilityAddTraits(.isButton).accessibilityValue(on ? "On" : "Off")
            }
        } else {
            content.accessibilityAddTraits(.isButton)
        }
    }
}

/// Play / pause, next and previous as VoiceOver actions, for the menu's now-playing row: VoiceOver
/// users get playback control from the menu bar without reaching the dock.
struct PlaybackActions: ViewModifier {
    struct Actions {
        var playPauseName: String
        var playPause: @MainActor () -> Void
        var next: @MainActor () -> Void
        var previous: @MainActor () -> Void
    }
    let actions: Actions?

    func body(content: Content) -> some View {
        if let a = actions {
            content
                .accessibilityAction(named: a.playPauseName) { a.playPause() }
                .accessibilityAction(named: "Next track") { a.next() }
                .accessibilityAction(named: "Previous track") { a.previous() }
        } else {
            content
        }
    }
}

/// The neutral "sand" scale from the Tactile design system, in light and dark: 1–2 grounds, 3–5 fills,
/// 6–8 lines, 9–10 faint text, 11 secondary text, 12 strong text.
enum Ink {
    private static let light: [UInt32] = [0xfdfdfc, 0xf9f9f8, 0xf1f0ef, 0xe9e8e6, 0xe2e1de, 0xdad9d6,
                                          0xcfceca, 0xbcbbb5, 0x8d8d86, 0x82827c, 0x63635e, 0x21201c]
    private static let dark: [UInt32] = [0x111110, 0x191918, 0x222221, 0x2a2a28, 0x31312e, 0x3b3a37,
                                         0x494844, 0x62605b, 0x6f6d66, 0x7c7b74, 0xb5b3ad, 0xeeeeec]

    static func step(_ n: Int, dark isDark: Bool) -> Color { hex((isDark ? dark : light)[n - 1]) }

    static func hex(_ v: UInt32) -> Color {
        Color(.sRGB, red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255,
              blue: Double(v & 0xff) / 255)
    }

    /// Light-mode shadows are drawn in ink-12, never pure black; dark-mode drops are black.
    static func shadow(dark isDark: Bool) -> Color { isDark ? .black : hex(0x21201c) }
    static let switchOn = hex(0x30a46c)        // green-9
    static let switchOffDark = hex(0x343434)
}

extension Animation {
    /// The tactile curve: a strong ease-out, for anything the user caused.
    static func tactile(_ duration: Double) -> Animation { .timingCurve(0.23, 1, 0.32, 1, duration: duration) }

    /// CSS `ease`, which the animate skill gives hover and colour changes: gentler than the tactile
    /// curve, since nothing moves.
    static func colorEase(_ duration: Double) -> Animation { .timingCurve(0.25, 0.1, 0.25, 1, duration: duration) }

    /// The tactile spring, for things that travel: the segment pill and the switch knob. A little
    /// bounce (about .12) that never carries past the track's ends.
    static let tactileSpring = Animation.spring(response: 0.4, dampingFraction: 0.88)
}

struct TactileMenuItem: Identifiable {
    /// Taken from the title, so a row keeps its identity when the menu is rebuilt (after a toggle or
    /// a segment change) and its switch knob or segment pill can animate instead of being replaced.
    /// The now-playing row is keyed on being that row instead, so a new song updates it in place.
    var id: UUID { Self.stableID(showsCover ? "\u{0}now-playing" : title) }
    var title: String
    var subtitle: String?
    var icon: String?
    /// The now-playing row: a small cover in place of the icon, and a taller row.
    var showsCover = false
    var cover: NSImage?
    var shortcut: String?
    /// A switch at the end of the row. Flipping it keeps the menu open.
    var toggle: Bool?
    /// Copy-style action: the icon turns into a tick on the click, then the menu closes.
    var confirms = false
    /// A segmented toggle at the end of the row (its options), the chosen one, and what a pick does.
    /// The row itself isn't clickable; only its options are, and picking one keeps the menu open.
    var segments: [String]?
    var selectedSegment = 0
    var onSegment: (@MainActor (Int) -> Void)?
    var enabled = true
    var action: @MainActor () -> Void = {}
    /// VoiceOver actions on the now-playing row (VO-Command-Space): play or pause, next, previous.
    var playback: PlaybackActions.Actions?

    static func stableID(_ s: String) -> UUID {
        // FNV-1a, twice with different seeds, filled into a UUID's 16 bytes.
        func fnv(_ seed: UInt64) -> UInt64 {
            var h = seed
            for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
            return h
        }
        let a = fnv(0xcbf29ce484222325), b = fnv(0x84222325cbf29ce4)
        var bytes = [UInt8](repeating: 0, count: 16)
        for i in 0..<8 { bytes[i] = UInt8(truncatingIfNeeded: a >> (8 * i)); bytes[8 + i] = UInt8(truncatingIfNeeded: b >> (8 * i)) }
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}

/// One option of a segmented row, as "<row id>#<index>".
func segmentKey(_ id: UUID, _ index: Int) -> String { "\(id.uuidString)#\(index)" }

enum TactileMenuEntry: Identifiable {
    case item(TactileMenuItem)
    case separator(UUID)

    static func divider() -> TactileMenuEntry { .separator(UUID()) }

    var id: UUID {
        switch self {
        case .item(let item): return item.id
        case .separator(let id): return id
        }
    }

    var item: TactileMenuItem? {
        if case .item(let item) = self { return item }
        return nil
    }
}

@MainActor
final class TactileMenuState: ObservableObject {
    @Published var entries: [TactileMenuEntry] = []
    /// Bumped each time the menu opens: its rows are then built fresh, so nothing that changed while
    /// it was closed (the song) animates as it opens. Only changes while it's open animate.
    @Published var opening = 0
    @Published var shown = false
    @Published var highlighted: UUID?
    /// True when the keyboard moved the highlight last; it then moves without a fade.
    @Published var highlightedByKeyboard = false
    @Published var pressed: UUID?
    @Published var confirmed: UUID?
    /// The segment under the pointer / being pressed (see `segmentKey`).
    @Published var hoveredSegment: String?
    @Published var pressedSegment: String?
    var anchor: UnitPoint = .top
    /// One physical pixel on the screen the menu opens on: 0.5pt on Retina, 1pt on a 1x display,
    /// where a 0.5pt line would be faded or dropped.
    var hairline: CGFloat = 0.5
    var width: CGFloat = 240
    /// Where each row is, in the menu window's top-left coordinates.
    var rowFrames: [UUID: CGRect] = [:]
    var segmentFrames: [String: CGRect] = [:]
}

struct MenuSegmentFramesKey: PreferenceKey {
    static var defaultValue: [String: CGRect] { [:] }
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

/// The tactile segmented toggle, sized for a menu row: a round well with a white raised pill behind
/// the chosen option that springs across (bounce .12, 0.4 s, so it never rides into the track's
/// ends). Options share one width, so the pill keeps its size as it moves.
struct TactileSegmented: View {
    let id: UUID
    let options: [String]
    let selected: Int
    let hovered: String?
    let pressed: String?
    let dark: Bool
    let hairline: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let font = NSFont.systemFont(ofSize: 12, weight: .medium)
    static let inset: CGFloat = 3
    static let gap: CGFloat = 2
    static let height: CGFloat = 22

    private var optionWidth: CGFloat {
        let widest = options.map { ($0 as NSString).size(withAttributes: [.font: Self.font]).width }.max() ?? 0
        return ceil(widest) + 12
    }

    /// The pill: raised like a button, borrowed from the menu surface.
    private func pill(width: CGFloat, ink: Color) -> some View {
        Capsule()
            .fill(dark ? Ink.step(4, dark: true) : Color.white)
            .overlay(Capsule().strokeBorder(Ink.step(7, dark: true).opacity(dark ? 1 : 0), lineWidth: hairline))
            .background(Capsule().inset(by: -1).fill(ink.opacity(dark ? 0 : 0.08)))
            .shadow(color: ink.opacity(dark ? 0.5 : 0.12), radius: 1, y: 1)
            .frame(width: width, height: Self.height)
    }

    var body: some View {
        let w = optionWidth
        let ink = Ink.shadow(dark: dark)
        ZStack(alignment: .leading) {
            if reduceMotion {
                // With Reduce Motion the pill doesn't travel: it fades out at the old option and in at the new.
                HStack(spacing: Self.gap) {
                    ForEach(options.indices, id: \.self) { i in
                        pill(width: w, ink: ink)
                            .opacity(i == selected ? 1 : 0)
                            .animation(.tactile(0.15), value: selected)
                    }
                }
            } else {
                pill(width: w, ink: ink)
                    .offset(x: CGFloat(selected) * (w + Self.gap))
                    .animation(.tactileSpring, value: selected)
            }
            HStack(spacing: Self.gap) {
                ForEach(Array(options.enumerated()), id: \.offset) { i, option in
                    let key = segmentKey(id, i)
                    let strong = i == selected || hovered == key
                    Text(option)
                        .font(Font(Self.font))
                        .foregroundColor(Ink.step(strong ? 12 : 11, dark: dark))
                        .frame(width: w, height: Self.height)
                        .scaleEffect(pressed == key && i != selected && !reduceMotion ? 0.97 : 1)
                        .animation(.tactile(0.15), value: strong)
                        .animation(.tactile(0.15), value: pressed == key)
                        .background(GeometryReader { g in
                            Color.clear.preference(key: MenuSegmentFramesKey.self, value: [key: g.frame(in: .named("menu"))])
                        })
                }
            }
        }
        .padding(Self.inset)
        .background(Capsule().fill(Ink.step(3, dark: dark)))
        .accessibilityElement(children: .ignore)
        .accessibilityValue(options.indices.contains(selected) ? options[selected] : "")
    }
}

struct MenuRowFramesKey: PreferenceKey {
    static var defaultValue: [UUID: CGRect] { [:] }
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

/// A small switch: white knob with the control's ring and drop, green when on.
struct TactileSwitch: View {
    let isOn: Bool
    let dark: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule()
                .fill(isOn ? Ink.switchOn : (dark ? Ink.switchOffDark : Ink.step(7, dark: false)))
                // With Reduce Motion the knob jumps, but the track still fades to its new colour.
                .animation(reduceMotion ? .tactile(0.15) : .tactileSpring, value: isOn)
            Circle()
                .fill(Color.white)
                .overlay(Circle().strokeBorder(Ink.shadow(dark: dark).opacity(dark ? 0.35 : 0.08), lineWidth: 0.5))
                .shadow(color: Ink.shadow(dark: dark).opacity(dark ? 0.5 : 0.12), radius: 1, y: 1)
                .frame(width: 12, height: 12)
                .padding(3)
        }
        .frame(width: 30, height: 18)
        // The knob springs across and the track turns green on the same spring, so they arrive together.
        .animation(reduceMotion ? nil : .tactileSpring, value: isOn)
        .accessibilityHidden(true)
    }
}

/// The menu itself: a raised overlay (white with a fine ring and a crisp drop in light; one step up
/// with a 0.5pt outline and a black drop in dark), 32pt rows that each fade their own hover fill in
/// place and squeeze slightly when pressed.
struct TactileMenuView: View {
    @ObservedObject var state: TactileMenuState
    let activate: @MainActor (TactileMenuItem) -> Void
    var pickSegment: @MainActor (TactileMenuItem, Int) -> Void = { _, _ in }
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var dark: Bool { scheme == .dark }
    private static let padding: CGFloat = 5

    var body: some View {
        VStack(spacing: 2) {
            ForEach(state.entries) { entry in
                switch entry {
                case .item(let item):
                    row(item)
                case .separator:
                    // Edge to edge, with the same space above and below as at the sides.
                    Rectangle()
                        .fill(Ink.step(6, dark: dark))
                        .frame(height: state.hairline)
                        .padding(.horizontal, -Self.padding)
                        .padding(.vertical, Self.padding - 2)
                }
            }
        }
        .id(state.opening)
        .padding(Self.padding)
        .frame(width: state.width)
        // Row positions are measured here, before the open animation's scale, so a click mid-animation
        // still lands on the row under the pointer.
        .coordinateSpace(name: "menu")
        .background(surface)
        // Opens from where it was called: 97% to full size with a fade, 150 ms in, 120 ms out.
        .scaleEffect(state.shown || reduceMotion ? 1 : 0.97, anchor: state.anchor)
        .opacity(state.shown ? 1 : 0)
        .animation(.tactile(state.shown ? 0.15 : 0.12), value: state.shown)
        .padding(TactileMenu.shadowRoom)
        .onPreferenceChange(MenuRowFramesKey.self) { state.rowFrames = $0 }
        .onPreferenceChange(MenuSegmentFramesKey.self) { state.segmentFrames = $0 }
    }

    private var surface: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let ink = Ink.shadow(dark: dark)
        return shape
            .fill(dark ? Ink.step(2, dark: true) : Color.white)
            .overlay(shape.strokeBorder(Ink.step(7, dark: true).opacity(dark ? 1 : 0), lineWidth: state.hairline))
            .background(shape.inset(by: -1).fill(ink.opacity(dark ? 0 : 0.08)))   // light: 1pt ring
            .shadow(color: ink.opacity(dark ? 0.5 : 0.12), radius: 1, y: 1)       // crisp 1pt drop
            .shadow(color: ink.opacity(dark ? 0.5 : 0.16), radius: 3, y: 4)       // one short drop
    }

    private func row(_ item: TactileMenuItem) -> some View {
        // A segmented row isn't a button itself: only its options react.
        let hot = item.enabled && item.segments == nil && state.highlighted == item.id
        let down = item.enabled && state.pressed == item.id
        // The menu is the local ground (white ≈ ink-1 in light, ink-2 in dark): hover is one step
        // above it, pressed two.
        let ground = dark ? 2 : 1
        let fill = down ? Ink.step(ground + 2, dark: dark) : (hot ? Ink.step(ground + 1, dark: dark) : .clear)

        return HStack(spacing: 8) {
            if item.showsCover {
                // A new song's cover cross-fades in, the same way as the dock's.
                ZStack {
                    cover(item.cover)
                        .id(item.cover.map { ObjectIdentifier($0) })
                        .transition(.coverSwap)
                }
            } else if let icon = item.icon {
                Image(systemName: state.confirmed == item.id ? "checkmark" : icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(Ink.step(hot ? 11 : 9, dark: dark))
                    .frame(width: 16)
            }
            VStack(alignment: .leading, spacing: 0) {
                // The song's title and artist swap the way the dock's do (old out fast, new in with a
                // light blur, never overlapping). Other rows' text never changes, so they're left as is.
                TextSwap(text: item.title) {
                    Text($0)
                        .font(.system(size: 13, weight: .medium))
                        .tracking(-0.13)
                        .foregroundColor(Ink.step(hot || item.showsCover ? 12 : 11, dark: dark))
                }
                if let subtitle = item.subtitle {
                    TextSwap(text: subtitle) {
                        Text($0)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(Ink.step(10, dark: dark))
                    }
                }
            }
            .lineLimit(1)
            .truncationMode(.tail)
            Spacer(minLength: 8)
            if let on = item.toggle {
                TactileSwitch(isOn: on, dark: dark)
            }
            if let segments = item.segments {
                TactileSegmented(id: item.id, options: segments, selected: item.selectedSegment,
                                 hovered: state.hoveredSegment, pressed: state.pressedSegment,
                                 dark: dark, hairline: state.hairline)
            }
            if let shortcut = item.shortcut {
                Text(shortcut)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(Ink.step(9, dark: dark))
            }
        }
        .padding(.leading, 8)
        // The segmented toggle sits as far from the row's right edge as from its top and bottom.
        .padding(.trailing, item.segments != nil ? (item.subtitle != nil ? 6 : 4) : 8)
        .frame(height: item.showsCover ? 44 : (item.subtitle != nil ? 40 : (item.segments != nil ? 36 : 32)))
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(fill))
        .scaleEffect(down && !reduceMotion ? 0.99 : 1)
        .opacity(item.enabled ? 1 : 0.6)
        .animation(state.highlightedByKeyboard ? nil : .tactile(0.15), value: hot)
        .animation(.tactile(0.15), value: down)
        .animation(.tactile(0.15), value: state.confirmed)
        .background(GeometryReader { g in
            Color.clear.preference(key: MenuRowFramesKey.self, value: [item.id: g.frame(in: .named("menu"))])
        })
        .accessibilityElement(children: .combine)
        .modifier(MenuRowAccessibility(item: item, pick: { pickSegment(item, $0) }))
        .accessibilityAction { activate(item) }
        .modifier(PlaybackActions(actions: item.playback))
    }

    private func cover(_ image: NSImage?) -> some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        return Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    Ink.step(3, dark: dark)
                    Image(systemName: "music.note")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(Ink.step(9, dark: dark))
                }
            }
        }
        .frame(width: 30, height: 30)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Ink.shadow(dark: dark).opacity(dark ? 0 : 0.08), lineWidth: state.hairline))
        .overlay(shape.strokeBorder(Color.white.opacity(dark ? 0.12 : 0), lineWidth: state.hairline))
    }
}

final class TactileMenuPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Shows a tactile menu in its own borderless panel, from the menu bar icon or at the pointer, and
/// handles hover, press-and-release, the keyboard (arrows, Return, Escape, ⌘Q) and closing.
@MainActor
final class TactileMenu {
    static let shadowRoom: CGFloat = 14

    private let state = TactileMenuState()
    private let panel: TactileMenuPanel
    private let host: NSHostingView<TactileMenuView>
    private var build: (() -> [TactileMenuEntry])?
    private var onClose: (() -> Void)?
    private var monitors: [Any] = []
    private var spaceObserver: Any?
    private var hoverTimer: Timer?
    private var lastMouse = NSPoint.zero
    private var orderOutTask: Task<Void, Never>?
    /// Clicks in this window don't close the menu (the menu bar icon opens and closes it itself).
    weak var ignoredWindow: NSWindow?

    var isOpen: Bool { state.shown }

    /// Rebuilds the open menu's rows from their source, so what they show (the song, its cover) stays
    /// current while the menu is open. Does nothing when it's closed: it's built fresh on open.
    func refresh() {
        guard isOpen, let build else { return }
        state.entries = build()
    }
    /// When the menu last closed, so the click that closed it doesn't also reopen it.
    private(set) var lastClosed = Date.distantPast

    init() {
        panel = TactileMenuPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.animationBehavior = .none
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 4)  // above the notch
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.acceptsMouseMovedEvents = true
        host = NSHostingView(rootView: TactileMenuView(state: state, activate: { _ in }))
        host.sizingOptions = []
        panel.contentView = host
        host.rootView = TactileMenuView(state: state, activate: { [weak self] in self?.activate($0) },
                                        pickSegment: { [weak self] in self?.pickSegment($0, $1) })
    }

    /// `topLeft` is where the menu's visible top-left corner goes, in screen coordinates. If there's
    /// no room below or to the right, it opens above or to the left instead.
    func show(width: CGFloat, at topLeft: NSPoint, on screen: NSScreen, anchor: UnitPoint,
              entries build: @escaping () -> [TactileMenuEntry], onClose: (() -> Void)? = nil) {
        if isOpen { close(animated: false) }
        orderOutTask?.cancel()
        self.build = build
        self.onClose = onClose
        state.opening += 1
        state.entries = build()
        state.width = width
        state.highlighted = nil
        state.highlightedByKeyboard = false
        state.pressed = nil
        state.confirmed = nil
        state.hoveredSegment = nil
        state.pressedSegment = nil
        state.shown = false
        state.hairline = 1 / max(screen.backingScaleFactor, 1)

        let room = Self.shadowRoom
        // Measured on its own: the panel's hosting view doesn't size itself (sizingOptions = []),
        // so its fittingSize is zero.
        let size = NSHostingController(rootView: TactileMenuView(state: state, activate: { _ in }))
            .sizeThatFits(in: NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
        let body = NSSize(width: size.width - 2 * room, height: size.height - 2 * room)
        let bounds = screen.visibleFrame.union(NSRect(x: screen.frame.minX, y: screen.visibleFrame.maxY,
                                                      width: screen.frame.width, height: 0))
        var origin = NSPoint(x: topLeft.x, y: topLeft.y - body.height)
        var anchorPoint = anchor
        if origin.y < bounds.minY + 4 {                       // no room below: open upwards
            origin.y = min(topLeft.y, bounds.maxY - body.height - 4)
            if anchor == .topLeading { anchorPoint = .bottomLeading }
        }
        origin.x = min(max(origin.x, bounds.minX + 4), bounds.maxX - body.width - 4)
        state.anchor = anchorPoint
        let px = max(screen.backingScaleFactor, 1)
        let frame = NSRect(x: origin.x - room, y: origin.y - room, width: size.width, height: size.height)
        panel.setFrame(NSRect(x: (frame.minX * px).rounded() / px, y: (frame.minY * px).rounded() / px,
                              width: (frame.width * px).rounded() / px, height: (frame.height * px).rounded() / px),
                       display: true)
        panel.orderFrontRegardless()
        panel.makeKey()
        lastMouse = NSEvent.mouseLocation
        installMonitors()
        DispatchQueue.main.async { [weak self] in self?.state.shown = true }
    }

    func close(animated: Bool = true) {
        guard isOpen || panel.isVisible else { return }
        if isOpen { lastClosed = Date() }
        removeMonitors()
        state.shown = false
        state.pressed = nil
        let callback = onClose
        onClose = nil
        orderOutTask?.cancel()
        if animated {
            orderOutTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(130))
                guard let self, !Task.isCancelled else { return }
                self.panel.orderOut(nil)
            }
        } else {
            panel.orderOut(nil)
        }
        callback?()
    }

    /// A segment was picked: the pill springs over, with the tab-switch sound and a trackpad tick
    /// (the same tick as a switch). The menu stays open.
    private func pickSegment(_ item: TactileMenuItem, _ index: Int) {
        guard item.enabled, index != item.selectedSegment else { return }
        UISound.play(.tabSwitch)
        Haptics.tick(.generic)
        item.onSegment?(index)
        if let build { state.entries = build() }
    }

    /// The segmented row and option under a point, if any.
    private func segment(at screenPoint: NSPoint) -> (item: TactileMenuItem, index: Int)? {
        let p = panel.convertPoint(fromScreen: screenPoint)
        let local = NSPoint(x: p.x - Self.shadowRoom, y: panel.frame.height - p.y - Self.shadowRoom)
        for item in state.entries.compactMap(\.item) {
            guard let count = item.segments?.count else { continue }
            for i in 0..<count where state.segmentFrames[segmentKey(item.id, i)]?.contains(local) == true {
                return (item, i)
            }
        }
        return nil
    }

    private func activate(_ item: TactileMenuItem) {
        guard item.enabled, item.segments == nil else { return }
        if let wasOn = item.toggle {
            UISound.play(wasOn ? .toggleOff : .toggleOn)
            Haptics.tick(.generic)
            item.action()
            if let build { state.entries = build() }   // show the setting as it really is now
        } else if item.confirms {
            UISound.play(.copy)
            state.confirmed = item.id                   // tick right away, then close
            item.action()
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(650))
                self?.close()
            }
        } else {
            UISound.play(.click)
            close()
            item.action()
        }
    }

    // MARK: Pointer and keyboard

    private func row(at screenPoint: NSPoint) -> TactileMenuItem? {
        let p = panel.convertPoint(fromScreen: screenPoint)
        let local = NSPoint(x: p.x - Self.shadowRoom, y: panel.frame.height - p.y - Self.shadowRoom)
        let items = state.entries.compactMap(\.item)
        return items.first { item in
            guard let frame = state.rowFrames[item.id] else { return false }
            return frame.contains(local)
        }
    }

    private func installMonitors() {
        removeMonitors()
        let local = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown, .keyDown]
        ) { [weak self] event in
            // Monitors run on the main thread. Only a Bool crosses back out (NSEvent isn't Sendable).
            nonisolated(unsafe) let e = event
            let consumed = MainActor.assumeIsolated { self?.handleLocal(e) ?? false }
            return consumed ? nil : event
        }
        let global = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        monitors = [local, global].compactMap { $0 }
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.close(animated: false) }
        }
        // Hover is read from the pointer position, like the dock's, so it never misses a row.
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollHover() }
        }
        RunLoop.main.add(t, forMode: .common)
        hoverTimer = t
    }

    private func removeMonitors() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
        spaceObserver = nil
        hoverTimer?.invalidate()
        hoverTimer = nil
    }

    private func pollHover() {
        let p = NSEvent.mouseLocation
        guard p != lastMouse else { return }   // leave a keyboard highlight alone until the pointer moves
        lastMouse = p
        let id = row(at: p).flatMap { $0.enabled ? $0.id : nil }
        if state.highlighted != id {
            state.highlightedByKeyboard = false
            state.highlighted = id
        }
        let seg = segment(at: p).map { segmentKey($0.item.id, $0.index) }
        if state.hoveredSegment != seg { state.hoveredSegment = seg }
        if let pressed = state.pressedSegment, pressed != seg { state.pressedSegment = nil }
        if let pressed = state.pressed, pressed != id { state.pressed = nil }
    }

    /// Returns true when the event was handled here and should go no further.
    private func handleLocal(_ event: NSEvent) -> Bool {
        switch event.type {
        case .keyDown:
            return handleKey(event)
        case .leftMouseDown where event.window === panel:
            if let hit = segment(at: NSEvent.mouseLocation) {
                state.pressedSegment = segmentKey(hit.item.id, hit.index)
            } else if let item = row(at: NSEvent.mouseLocation), item.enabled, item.segments == nil {
                state.pressed = item.id
            }
            return true
        case .leftMouseUp where event.window === panel:
            if let hit = segment(at: NSEvent.mouseLocation),
               state.pressedSegment == segmentKey(hit.item.id, hit.index) {
                state.pressedSegment = nil
                pickSegment(hit.item, hit.index)
            } else if let item = row(at: NSEvent.mouseLocation), item.id == state.pressed {
                state.pressed = nil
                activate(item)
            }
            state.pressed = nil
            state.pressedSegment = nil
            return true
        case .leftMouseDown, .rightMouseDown:
            if event.window !== panel, event.window !== ignoredWindow { close() }
            return false
        default:
            return false
        }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let enabled = state.entries.compactMap(\.item).filter(\.enabled)
        switch event.keyCode {
        case 53:  // Escape
            close()
        case 125, 126:  // down, up
            guard !enabled.isEmpty else { return true }
            let index = enabled.firstIndex { $0.id == state.highlighted }
            let next: Int
            if event.keyCode == 125 { next = index.map { min($0 + 1, enabled.count - 1) } ?? 0 }
            else { next = index.map { max($0 - 1, 0) } ?? enabled.count - 1 }
            state.highlightedByKeyboard = true
            state.highlighted = enabled[next].id
        case 123, 124:  // left, right: move the highlighted row's segment
            if let item = enabled.first(where: { $0.id == state.highlighted }), let count = item.segments?.count {
                let next = item.selectedSegment + (event.keyCode == 124 ? 1 : -1)
                if next >= 0, next < count { pickSegment(item, next) }
            }
        case 36, 76, 49:  // Return, Enter, Space
            if let item = enabled.first(where: { $0.id == state.highlighted }) {
                activate(item)
            }
        default:
            if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "q" {
                NSApp.terminate(nil)
                return true
            }
            return false
        }
        return true
    }
}
