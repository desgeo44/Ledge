import SwiftUI
import AppKit
import Combine
import CoreAudio
import AudioToolbox
import os
import ServiceManagement
import ApplicationServices

/// The menu bar icon: the app icon's volume knob as a one-colour template glyph. A knob outline with
/// its pointer, inside a 300° arc of LED dots (open at the bottom, like the app icon). Dots up to the
/// pointer are lit; the rest are drawn faint. macOS tints it black or white to suit the menu bar.
enum MenuBarIcon {
    static func image() -> NSImage {
        let size = NSSize(width: 20, height: 20)
        let image = NSImage(size: size, flipped: true) { _ in
            // Centred by what's drawn, like the system's own menu bar icons, and the same on every
            // display. The dot ring reaches 9.25 pt above the centre but only 8.14 pt below it (it's
            // open at the bottom), so the centre sits 0.55 pt low to put the drawing in the middle.
            let c = CGPoint(x: 10, y: 10.55)
            let dots = 11, lit = 7                                     // pointer two thirds of the way up
            let sweep = CGFloat.pi * 300 / 180
            let start = CGFloat.pi / 2 + (2 * .pi - sweep) / 2         // y runs down, so π/2 is the bottom
            func angle(_ i: Int) -> CGFloat { start + CGFloat(i) / CGFloat(dots - 1) * sweep }

            for i in 0..<dots {
                let a = angle(i), r: CGFloat = 8.3, d: CGFloat = 1.9
                let p = CGPoint(x: c.x + r * cos(a), y: c.y + r * sin(a))
                NSColor.black.withAlphaComponent(i <= lit ? 1 : 0.35).setFill()
                NSBezierPath(ovalIn: NSRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d)).fill()
            }
            NSColor.black.set()
            let knob = NSBezierPath(ovalIn: NSRect(x: c.x - 5.1, y: c.y - 5.1, width: 10.2, height: 10.2))
            knob.lineWidth = 1.55
            knob.stroke()
            let a = angle(lit)
            let pointer = NSBezierPath()
            pointer.move(to: CGPoint(x: c.x + 1.0 * cos(a), y: c.y + 1.0 * sin(a)))
            pointer.line(to: CGPoint(x: c.x + 3.85 * cos(a), y: c.y + 3.85 * sin(a)))
            pointer.lineWidth = 1.55
            pointer.lineCapStyle = .round
            pointer.stroke()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Ledge"
        return image
    }
}


// MARK: - Menu bar icon fade

extension NSStatusItem {
    /// The icon fades in when the app opens and out when it quits, instead of popping. Opacity only, so
    /// it's the same with Reduce Motion on. In on the strong ease-out; out a little faster, as exits
    /// should be. (The system adds and removes the slot itself; only the icon in it fades.)
    @MainActor func fadeInIcon() {
        guard let button else { return }
        button.alphaValue = 0
        // Next turn of the run loop, once the menu bar has placed the button.
        DispatchQueue.main.async {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
                button.animator().alphaValue = 1
            }
        }
    }

    @MainActor func fadeOutIcon(then done: @escaping @MainActor () -> Void) {
        guard let button else { done(); return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
            button.animator().alphaValue = 0
        }, completionHandler: {
            MainActor.assumeIsolated { done() }
        })
    }
}
