import SwiftUI
import AppKit
import Combine
import CoreAudio
import AudioToolbox
import os
import ServiceManagement
import ApplicationServices

// MARK: - App

// MARK: - App icon appearance

/// Which app icon Finder and the launcher show: the porcelain one, the graphite one, or whichever
/// matches the system's Light / Dark appearance.
enum IconAppearance: Int, CaseIterable {
    case automatic = 0, light = 1, dark = 2
    var label: String { ["Automatic", "Light", "Dark"][rawValue] }
}

/// Swaps the app's icon by giving the bundle a custom Finder icon (what "Get Info > paste icon" does).
/// The app's code and resources aren't touched, so its signature and permissions stay valid.
/// (An icon that macOS switches by itself would need Xcode's asset compiler, which isn't installed.)
@MainActor
final class IconSwitcher {
    static let shared = IconSwitcher()
    private static let key = "iconAppearance"

    private(set) var choice: IconAppearance =
        IconAppearance(rawValue: UserDefaults.standard.integer(forKey: key)) ?? .automatic

    let lightImage = Bundle.main.image(forResource: "AppIcon") ?? NSImage(named: NSImage.applicationIconName) ?? NSImage()
    let darkImage = Bundle.main.image(forResource: "AppIcon-Dark")

    private init() {
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main
        ) { _ in
            // The app's own appearance updates a moment after the notification arrives.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(400))
                IconSwitcher.shared.apply()
            }
        }
    }

    var systemIsDark: Bool { NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }

    /// The icon that should show right now.
    var showsDark: Bool {
        switch choice {
        case .automatic: return systemIsDark
        case .light: return false
        case .dark: return true
        }
    }

    var currentImage: NSImage { showsDark ? (darkImage ?? lightImage) : lightImage }

    func set(_ new: IconAppearance) {
        choice = new
        UserDefaults.standard.set(new.rawValue, forKey: Self.key)
        apply()
    }

    /// Sets the custom icon only when it needs to change, so the bundle isn't rewritten on every launch.
    func apply() {
        let path = Bundle.main.bundlePath
        let hasCustomIcon = FileManager.default.fileExists(atPath: path + "/Icon\r")
        let wantDark = showsDark && darkImage != nil
        guard wantDark != hasCustomIcon else { return }
        NSWorkspace.shared.setIcon(wantDark ? darkImage : nil, forFile: path, options: [])
        NSWorkspace.shared.noteFileSystemChanged(path)
    }
}

// MARK: - About window

@MainActor
final class AboutState: ObservableObject {
    @Published var choice: IconAppearance = IconSwitcher.shared.choice
    @Published var menuOpen = false
    @Published var hovered: IconAppearance?
    @Published var triggerHovered = false
    @Published var triggerPressed = false
    @Published var icon: NSImage = IconSwitcher.shared.currentImage

    func pick(_ option: IconAppearance) {
        closeMenu()
        guard option != choice else { return }
        UISound.play(.tabSwitch)
        Haptics.tick(.generic)
        choice = option
        IconSwitcher.shared.set(option)
        refreshIcon()
    }

    func refreshIcon() {
        withAnimation(.tactile(0.25)) { icon = IconSwitcher.shared.currentImage }
    }

    func toggleMenu() {
        UISound.play(.click)
        if menuOpen { closeMenu() } else {
            hovered = nil
            withAnimation(Motion.or(.tactile(0.15))) { menuOpen = true }
        }
    }

    func closeMenu() {
        guard menuOpen else { return }
        withAnimation(Motion.or(.tactile(0.12))) { menuOpen = false }
    }
}

/// The tactile dropdown: a white secondary button with a chevron that turns over while the menu is
/// open, and a crisp menu that grows from the trigger. The chosen row is two steps above the menu,
/// the row under the pointer one step, and there is no tick.
struct TactileDropdown: View {
    @ObservedObject var state: AboutState
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let height: CGFloat = 32
    static let width: CGFloat = 132
    static let menuWidth: CGFloat = 160

    private var dark: Bool { scheme == .dark }
    private var hairline: CGFloat { 1 / (NSScreen.main?.backingScaleFactor ?? 2) }

    var body: some View {
        let ink = Ink.shadow(dark: dark)
        return Button(action: state.toggleMenu) {
            HStack(spacing: 6) {
                Text(state.choice.label)
                    .font(.system(size: 13, weight: .medium))
                    .tracking(-0.13)
                    .foregroundColor(Ink.step(12, dark: dark))
                Spacer(minLength: 0)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(Ink.step(9, dark: dark))
                    .rotationEffect(.degrees(state.menuOpen ? 180 : 0))
                    .animation(reduceMotion ? nil : .tactile(0.15), value: state.menuOpen)
            }
            .padding(.leading, 12).padding(.trailing, 10)
            .frame(width: Self.width, height: Self.height)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(dark ? Ink.step(state.triggerHovered ? 5 : 4, dark: true) : Color.white)
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(dark ? Ink.step(7, dark: true) : ink.opacity(0.08), lineWidth: dark ? hairline : 1))
                    .shadow(color: ink.opacity(dark ? 0.5 : 0.12), radius: 1, y: 1)
            )
            .contentShape(Rectangle())
            .scaleEffect(state.triggerPressed && !reduceMotion ? 0.97 : 1)
            .animation(.tactile(0.15), value: state.triggerPressed)
        }
        .buttonStyle(PressReporter(pressed: { state.triggerPressed = $0 }))
        .onHover { state.triggerHovered = $0 }
        .accessibilityLabel("App icon")
        .accessibilityValue(state.choice.label)
    }
}

/// Reports press state without drawing anything, so the trigger can squeeze like the other controls.
struct PressReporter: ButtonStyle {
    var pressed: (Bool) -> Void
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.onChange(of: configuration.isPressed) { pressed($0) }
    }
}

struct TactileDropdownMenu: View {
    @ObservedObject var state: AboutState
    @Environment(\.colorScheme) private var scheme
    private var dark: Bool { scheme == .dark }
    private var hairline: CGFloat { 1 / (NSScreen.main?.backingScaleFactor ?? 2) }

    var body: some View {
        let ink = Ink.shadow(dark: dark)
        // Overlay surface: white in light, ink-2 in dark. Rows: hover = ground + 1, chosen = ground + 2.
        let hoverFill = dark ? Ink.step(3, dark: true) : Ink.step(2, dark: false)
        let chosenFill = dark ? Ink.step(4, dark: true) : Ink.step(3, dark: false)
        return VStack(spacing: 2) {
            ForEach(IconAppearance.allCases, id: \.self) { option in
                let chosen = option == state.choice
                let hovered = option == state.hovered
                Text(option.label)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(Ink.step(chosen || hovered ? 12 : 11, dark: dark))
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, minHeight: TactileDropdown.height, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(chosen ? chosenFill : hoverFill)
                            .opacity(chosen || hovered ? 1 : 0)
                            .animation(.tactile(0.15), value: hovered)
                    )
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside { state.hovered = option } else if state.hovered == option { state.hovered = nil }
                    }
                    .onTapGesture { state.pick(option) }
            }
        }
        .padding(4)
        .frame(width: TactileDropdown.menuWidth)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(dark ? Ink.step(2, dark: true) : Color.white)
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(dark ? Ink.step(7, dark: true) : ink.opacity(0.08), lineWidth: dark ? hairline : 1))
                .shadow(color: ink.opacity(dark ? 0.5 : 0.12), radius: 1, y: 1)
                .shadow(color: ink.opacity(dark ? 0.5 : 0.16), radius: 4, y: 4)
        )
    }
}

struct AboutView: View {
    @ObservedObject var state: AboutState
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var dark: Bool { scheme == .dark }
    @Environment(\.displayScale) private var displayScale
    /// One device pixel: 0.5 pt on Retina, 1 pt on a 1x display (where 0.5 pt can blur away to nothing).
    private var hairline: CGFloat { 1 / max(displayScale, 1) }

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }

    var body: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                Image(nsImage: state.icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 112, height: 112)
                    .id(ObjectIdentifier(state.icon))
                    .transition(.opacity)
                    // Measured from the window's top edge (the content runs under the clear title bar).
                    .padding(.top, 36)
                Text("Ledge")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(Ink.step(12, dark: dark))
                    .padding(.top, 12)
                Text("Version \(version)")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(Ink.step(10, dark: dark))
                    .padding(.top, 2)
                Text("Your music, hanging from the notch.")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(Ink.step(11, dark: dark))
                    .padding(.top, 12)

                Rectangle()
                    .fill(Ink.step(6, dark: dark))
                    .frame(height: hairline)
                    .padding(.top, 24)

                HStack {
                    Text("App icon")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(Ink.step(12, dark: dark))
                    Spacer()
                    TactileDropdown(state: state)
                }
                .padding(.vertical, 16)
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity, alignment: .top)
            // A press anywhere outside the menu closes it (the trigger's own button wins over this).
            .contentShape(Rectangle())
            .onTapGesture { state.closeMenu() }

            // The menu opens upward from the trigger, so it stays inside the window.
            if state.menuOpen {
                VStack { Spacer(); HStack { Spacer(); TactileDropdownMenu(state: state) } }
                    .padding(.trailing, 24)
                    .padding(.bottom, 16 + TactileDropdown.height + 6)
                    .transition(reduceMotion ? .opacity
                        : .scale(scale: 0.97, anchor: .bottomTrailing).combined(with: .opacity))
            }
        }
        .frame(width: AboutView.width)
        .fixedSize(horizontal: false, vertical: true)   // as tall as its content, no more
        // The background fills the whole window, title bar area included, so no strip of the window's
        // own colour shows at the bottom.
        .frame(maxHeight: .infinity, alignment: .top)
        .background(dark ? Ink.step(2, dark: true) : Ink.step(1, dark: false))
        .ignoresSafeArea()   // spacing is measured from the window's top edge, under the title bar
    }

    static let width: CGFloat = 320   // as ScrlFlip's About window
}

@MainActor
final class AboutWindowController {
    private var window: NSWindow?
    private let state = AboutState()
    private var keyMonitor: Any?

    func show() {
        state.choice = IconSwitcher.shared.choice
        state.refreshIcon()
        if window == nil {
            let host = NSHostingView(rootView: AboutView(state: state))
            // The window takes the content's own height.
            let size = NSSize(width: AboutView.width, height: host.fittingSize.height)
            // Keep that size: left to itself the hosting view would add the title bar's height again.
            host.sizingOptions = []
            let w = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                             styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.contentView = host
            window = w
            // Escape closes the menu first, then the window.
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                guard let self, e.window === self.window, e.keyCode == 53 else { return e }
                if self.state.menuOpen { self.state.closeMenu() } else { self.window?.close() }
                return nil
            }
        }
        // Placed on every open that isn't already showing, not once when it's made: `center()` on a new
        // window uses whatever screen and size it has at that moment, and the window is reused after.
        if let window, !window.isVisible { window.centreOnPointerScreen() }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
