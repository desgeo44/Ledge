import SwiftUI
import AppKit
import Combine
import CoreAudio
import AudioToolbox
import os
import ServiceManagement
import ApplicationServices

// MARK: - Perceptual colour (OKLab)

/// Colour maths in OKLab / OKLCH, where "L" matches how bright a colour actually looks (unlike HSB
/// brightness). That lets the UI give every album the same perceived brightness while keeping its
/// hue and richness. This is the same idea as the "tone" in Material You's dynamic colour.
enum OK {
    static func toLinear(_ c: Double) -> Double {
        c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    static func toSRGB(_ c: Double) -> Double {
        c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055
    }

    /// sRGB (0...1) to OKLab.
    static func lab(r: Double, g: Double, b: Double) -> (L: Double, a: Double, b: Double) {
        let lr = toLinear(r), lg = toLinear(g), lb = toLinear(b)
        let l = cbrt(0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb)
        let m = cbrt(0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb)
        let s = cbrt(0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb)
        return (0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
    }

    /// Lightness, chroma (richness) and hue (radians) of a colour.
    static func lch(of color: NSColor) -> (L: Double, C: Double, h: Double) {
        let c = color.usingColorSpace(.sRGB) ?? color
        let v = lab(r: Double(c.redComponent), g: Double(c.greenComponent), b: Double(c.blueComponent))
        return (v.L, (v.a * v.a + v.b * v.b).squareRoot(), atan2(v.b, v.a))
    }

    static func lightness(of color: NSColor) -> Double { lch(of: color).L }

    /// OKLCH to a SwiftUI colour. If the colour is too rich to exist on screen at that lightness,
    /// the chroma is reduced until it fits (this keeps the hue instead of clipping it).
    static func color(L: Double, C: Double, h: Double) -> Color {
        func rgb(_ chroma: Double) -> (Double, Double, Double, Bool) {
            let a = chroma * cos(h), b = chroma * sin(h)
            let l_ = L + 0.3963377774 * a + 0.2158037573 * b
            let m_ = L - 0.1055613458 * a - 0.0638541728 * b
            let s_ = L - 0.0894841775 * a - 1.2914855480 * b
            let l = l_ * l_ * l_, m = m_ * m_ * m_, s = s_ * s_ * s_
            let r = 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s
            let g = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s
            let bl = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
            let eps = 0.0001
            let inside = r >= -eps && r <= 1 + eps && g >= -eps && g <= 1 + eps && bl >= -eps && bl <= 1 + eps
            return (r, g, bl, inside)
        }

        let top = rgb(max(0, C))
        var best = top
        if !top.3 {
            var lo = 0.0, hi = max(0, C)
            best = rgb(0)
            for _ in 0..<14 {
                let mid = (lo + hi) / 2
                let t = rgb(mid)
                if t.3 { lo = mid; best = t } else { hi = mid }
            }
        }

        func clamp(_ x: Double) -> Double { min(1, max(0, x)) }
        return Color(.sRGB,
                     red: toSRGB(clamp(best.0)),
                     green: toSRGB(clamp(best.1)),
                     blue: toSRGB(clamp(best.2)))
    }

    /// Whether an OKLCH colour can be shown on an sRGB screen as it is.
    static func inGamut(L: Double, C: Double, h: Double) -> Bool {
        let a = C * cos(h), b = C * sin(h)
        let l_ = L + 0.3963377774 * a + 0.2158037573 * b
        let m_ = L - 0.1055613458 * a - 0.0638541728 * b
        let s_ = L - 0.0894841775 * a - 1.2914855480 * b
        let l = l_ * l_ * l_, m = m_ * m_ * m_, s = s_ * s_ * s_
        let r = 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s
        let g = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s
        let bl = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
        let e = 0.0001
        return r >= -e && r <= 1 + e && g >= -e && g <= 1 + e && bl >= -e && bl <= 1 + e
    }

    /// The richest chroma a screen can show at this lightness and hue.
    static func maxChroma(L: Double, h: Double) -> Double {
        var lo = 0.0, hi = 0.4
        for _ in 0..<16 {
            let mid = (lo + hi) / 2
            if inGamut(L: L, C: mid, h: h) { lo = mid } else { hi = mid }
        }
        return lo
    }

    static func smoothstep(_ e0: Double, _ e1: Double, _ x: Double) -> Double {
        let t = min(1, max(0, (x - e0) / (e1 - e0)))
        return t * t * (3 - 2 * t)
    }
}

/// Colours and strengths for the ambient wash and the cover glow, derived from the album so every
/// cover lands at a similar perceived brightness, grey / black-and-white covers get a quieter
/// glow than colourful ones, and very bright covers don't blow out.
struct AlbumPalette {
    var ambient: Color = .clear
    var ambientGain: Double = 0
    var glow: Color = .white
    var glowGain: Double = 0.5
    /// Equalizer bar colours, top to bottom: a lighter glow, the glow, a slightly deeper glow.
    var barTop: Color = .white
    var barMid: Color = Color(white: 0.75)
    var barBottom: Color = Color(white: 0.45)

    /// Used when there is no cover: plain white scheme.
    static let neutral = AlbumPalette()

    /// Builds every colour from what `analyzeAlbum` found: the Spotify colour (wash, glow, top of the
    /// bars) and the cover's own colour (middle and bottom of the bars).
    static func make(_ album: AlbumColours) -> AlbumPalette {
        let spot = OK.lch(of: album.spotify)
        // 0 = grey (Spotify's grey for this cover), 1 = has a colour, even a dusty one.
        let colourful = OK.smoothstep(0.005, 0.025, spot.C)
        // Only very dark grey covers (black) are toned down; white, brown and colourful covers are unaffected.
        let darkGrey = (1 - OK.smoothstep(0.15, 0.45, album.lightness)) * (1 - colourful)
        let darkDamp = 1 - greyDarkDamp * darkGrey

        // The Spotify colour's strength, as a share of the strongest its hue can be at its lightness;
        // the wash and glow keep that share at their own lightnesses.
        let vivid = spot.C < 0.005 ? 0 : min(1, spot.C / max(0.001, OK.maxChroma(L: spot.L, h: spot.h)))
        func strongest(_ L: Double) -> Double { OK.maxChroma(L: L, h: spot.h) * vivid }

        // Wash: the Spotify colour, dark and faint; grey covers are lifted a little so they still show.
        let ambientL = ambientLightness + (1 - colourful) * ambientGreyLift
        let ambient = OK.color(L: ambientL, C: strongest(ambientL), h: spot.h)
        let ambientGain = (ambientGreyGain + (ambientColourGain - ambientGreyGain) * colourful) * darkDamp

        // Glow: same colour, lighter; bright covers are reduced a little (colourful ones a bit more).
        // Yellows: a faint yellow halo over the black dock reads olive, so theirs is lighter, creamier
        // and a little stronger. (Measured by their bar range's floor, which only yellows have this high,
        // so oranges and greens blend in gently and every other hue is unaffected.)
        let yellowness = OK.smoothstep(0.7, 0.82, barLightnessRange(hue: spot.h).lower) * colourful
        let glowL = glowLightness + (1 - colourful) * glowGreyLift + 0.2 * yellowness
        let glow = OK.color(L: glowL, C: min(strongest(glowL), 0.15) * (1 - 0.4 * yellowness), h: spot.h)
        let brightDamp = 1 - (0.2 + 0.15 * colourful) * OK.smoothstep(0.55, 0.9, album.lightness)
        let glowGain = (glowGreyGain + (glowColourGain - glowGreyGain) * colourful) * brightDamp * darkDamp * (1 + 0.5 * yellowness)

        // Bars: centred on the cover's own colour, moved into its hue's range so it shows on black. The
        // top is a step lighter in Spotify's lyric hue, as rich as that lightness allows; the bottom is
        // the cover colour a step darker. A grey cover gets greys.
        let barTop: Color, barMid: Color, barBottom: Color
        if let c = album.cover {
            let fitted = fitBar(L: c.L, C: c.C, h: c.h, range: barLightnessRange(hue: c.h))
            let topL = min(0.9, fitted.L + barGradientStep)
            let bottomL = max(barBottomFloor, fitted.L - barGradientStep)
            barTop = OK.color(L: topL, C: min(max(spot.C, fitted.C), OK.maxChroma(L: topL, h: spot.h)), h: spot.h)
            barMid = OK.color(L: fitted.L, C: fitted.C, h: c.h)
            barBottom = OK.color(L: bottomL, C: min(fitted.C, OK.maxChroma(L: bottomL, h: c.h)), h: c.h)
        } else {
            barTop = OK.color(L: barGreyMiddle + barGradientStep, C: 0, h: 0)
            barMid = OK.color(L: barGreyMiddle, C: 0, h: 0)
            barBottom = OK.color(L: max(barBottomFloor, barGreyMiddle - barGradientStep), C: 0, h: 0)
        }

        return AlbumPalette(ambient: ambient, ambientGain: ambientGain, glow: glow, glowGain: glowGain,
                            barTop: barTop, barMid: barMid, barBottom: barBottom)
    }

    /// How light the middle of the bars may be, by hue, so each colour family reads clearly on the black
    /// dock while staying itself. Blues and purples are rich while fairly dark, so they may sit lower
    /// (not too low: on their own blue wash they look dim); reds
    /// turn pink if lifted too far, so their range is lower; yellows turn olive when dark, so theirs is
    /// high. Between these points it blends smoothly. (Hue angles are OKLCH degrees.)
    static func barLightnessRange(hue: Double) -> (lower: Double, upper: Double) {
        let anchors: [(h: Double, lower: Double, upper: Double)] = [
            (25, 0.56, 0.70),    // red
            (55, 0.64, 0.80),    // orange
            (100, 0.82, 0.93),   // yellow
            (145, 0.66, 0.86),   // green
            (195, 0.60, 0.84),   // cyan
            (265, 0.60, 0.76),   // blue
            (305, 0.60, 0.78),   // purple
            (350, 0.58, 0.78),   // pink
        ]
        var d = hue * 180 / .pi
        d = d.truncatingRemainder(dividingBy: 360); if d < 0 { d += 360 }
        for i in anchors.indices {
            let a = anchors[i], b = anchors[(i + 1) % anchors.count]
            let span = (b.h - a.h + 360).truncatingRemainder(dividingBy: 360)
            let off = (d - a.h + 360).truncatingRemainder(dividingBy: 360)
            if off <= span {
                let t = span == 0 ? 0 : off / span
                let e = t * t * (3 - 2 * t)
                return (a.lower + (b.lower - a.lower) * e, a.upper + (b.upper - a.upper) * e)
            }
        }
        return (0.6, 0.8)
    }

    /// The bars' middle colour: the cover's lightness, kept inside its hue's range, and its chroma kept
    /// as it is (dark muted colours get a small lift so they still read as colour). If the screen can't show
    /// that chroma at that lightness, it moves to the lightness in range that keeps the most of it,
    /// rather than going pale.
    static func fitBar(L: Double, C: Double, h: Double,
                       range: (lower: Double, upper: Double)) -> (L: Double, C: Double) {
        let targetL = min(max(L, range.lower), range.upper)
        // Only dark, muted colours (browns, olives) get a little more richness; light soft ones (peach,
        // pastels) stay as soft as the cover.
        let lift = 1 + 0.35 * (1 - OK.smoothstep(0.06, 0.16, C)) * (1 - OK.smoothstep(0.45, 0.65, L))
        let targetC = min(C * lift, 0.32)
        var best = (L: targetL, C: min(targetC, OK.maxChroma(L: targetL, h: h)), score: -Double.infinity)
        var l = range.lower
        while l <= range.upper + 0.0001 {
            let c = min(targetC, OK.maxChroma(L: l, h: h))
            let score = c - 0.6 * abs(l - targetL)
            if score > best.score { best = (l, c, score) }
            l += 0.01
        }
        return (best.L, best.C)
    }
}

extension NSImage {
    /// Picks the cover's colours the way Spotify's lyrics screen does, fitted to it on 126 real covers.
    ///
    /// Pixels with some colour are grouped into 24 hue families of 15°, each read together with its two
    /// neighbours. Each family scores by how rich it is, how much of the cover it covers, how dark it is
    /// and a weight for its hue (Spotify favours reds, greens and blues and passes over most yellows and
    /// skin tones). The cover counts as grey only if no family scores high enough and little of it has
    /// colour at all. The winner is then matched
    /// to the nearest of the colours Spotify itself uses (`spotifyColours`): Spotify picks from a small
    /// fixed set, which is why its colours look so consistent.
    func analyzeAlbum() -> AlbumColours {
        let grey = AlbumColours(cover: nil, spotify: NSColor(srgbRed: 53 / 255, green: 53 / 255, blue: 53 / 255, alpha: 1), lightness: 0.5)
        let n = 112
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return grey }
        rep.size = NSSize(width: n, height: n)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        self.draw(in: NSRect(x: 0, y: 0, width: n, height: n), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()

        typealias Sum = (n: Double, L: Double, a: Double, b: Double, C: Double)
        var families = [Sum](repeating: (0, 0, 0, 0, 0), count: 24)
        var all = (n: 0.0, L: 0.0)
        for y in 0..<n {
            for x in 0..<n {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.alphaComponent > 0.2 else { continue }
                let v = OK.lab(r: Double(c.redComponent), g: Double(c.greenComponent), b: Double(c.blueComponent))
                all.n += 1; all.L += v.L
                let chroma = (v.a * v.a + v.b * v.b).squareRoot()
                guard chroma >= 0.03, v.L > 0.12, v.L < 0.97 else { continue }
                var degrees = atan2(v.b, v.a) * 180 / .pi
                if degrees < 0 { degrees += 360 }
                let i = min(23, Int(degrees / 15))
                families[i].n += 1; families[i].L += v.L; families[i].a += v.a; families[i].b += v.b
                families[i].C += chroma
            }
        }
        guard all.n > 0 else { return grey }
        let lightness = all.L / all.n

        let fit = Self.colourFit
        var best: (score: Double, L: Double, C: Double, h: Double)?
        // How much of the cover has colour (each family is counted in three windows, hence the third).
        var coloured = 0.0
        for i in 0..<24 where families[i].n > 0 {
            var w: Sum = (0, 0, 0, 0, 0)
            for j in -1...1 {
                let f = families[(i + j + 24) % 24]
                w.n += f.n; w.L += f.L; w.a += f.a; w.b += f.b; w.C += f.C
            }
            let area = w.n / all.n
            coloured += area / 3
            guard area >= 0.003 else { continue }
            let h = atan2(w.b, w.a)
            let chroma = w.C / w.n, light = w.L / w.n
            let score = pow(chroma, fit.richness) * pow(area, fit.area)
                * exp(-fit.darkness * (light - fit.idealLightness) * (light - fit.idealLightness)) * Self.hueWeight(h)
            if best == nil || score > best!.score { best = (score, light, chroma, h) }
        }
        guard let pick = best, pick.score >= fit.greyBelow || coloured >= fit.colouredShare else {
            return AlbumColours(cover: nil, spotify: grey.spotify, lightness: lightness)
        }

        // Spotify's background for it: Spotify's lightness, as strong as the colour is rich, then the
        // nearest colour Spotify actually uses.
        let strength = min(1, max(0, (pick.C - fit.mutedBelow) / fit.fullAbove))
        let target = OK.maxChroma(L: 0.32, h: pick.h) * strength
        let ta = target * cos(pick.h), tb = target * sin(pick.h)
        let nearest = Self.spotifyColours.min { x, y in
            hypot(x.a - ta, x.b - tb) < hypot(y.a - ta, y.b - tb)
        }!
        return AlbumColours(cover: (pick.L, pick.C, pick.h), spotify: nearest.colour, lightness: lightness)
    }

    /// The fitted values (see `analyzeAlbum`).
    private static let colourFit = (richness: 1.040, area: 0.164, idealLightness: 0.431, darkness: 7.593,
                                    greyBelow: 0.0301, colouredShare: 0.226, mutedBelow: 0.0220, fullAbove: 0.0738)
    /// Weight of each hue, every 30° from 0° (OKLCH hue), blended in between.
    private static let hueWeights: [Double] = [1.365, 0.717, 0.204, 0.159, 0.072, 0.976, 0.850, 1.320, 0.877, 1.500, 0.322, 0.892]
    private static func hueWeight(_ h: Double) -> Double {
        var d = h * 180 / .pi
        d = d.truncatingRemainder(dividingBy: 360); if d < 0 { d += 360 }
        let x = d / 30, i = Int(x) % 12, t = x - Double(Int(x))
        return hueWeights[i] * (1 - t) + hueWeights[(i + 1) % 12] * t
    }

    /// The lyrics backgrounds Spotify showed for those 126 covers (sRGB, 0-255), with their position in
    /// OKLab for matching.
    private static let spotifyColours: [(colour: NSColor, a: Double, b: Double)] = [
        (88, 36, 5), (100, 3, 10), (14, 46, 71), (53, 53, 53), (1, 59, 55), (98, 20, 16),
        (97, 0, 62), (64, 40, 48), (37, 60, 2), (82, 39, 48), (26, 30, 129), (97, 20, 37),
        (133, 17, 2), (83, 61, 0), (55, 49, 33), (16, 47, 101), (69, 50, 9), (0, 61, 41),
        (42, 55, 62), (90, 0, 96), (80, 32, 33), (80, 16, 33), (62, 50, 56), (20, 41, 114),
        (11, 56, 70), (29, 58, 58), (37, 53, 84), (82, 42, 1), (0, 52, 98), (15, 41, 129),
        (64, 24, 15), (100, 1, 40), (0, 37, 138), (1, 54, 90), (40, 54, 74), (39, 31, 152),
        (47, 55, 47), (5, 61, 4), (56, 24, 40), (56, 0, 0)
    ].map { (rgb: (Double, Double, Double)) in
        let colour = NSColor(srgbRed: rgb.0 / 255, green: rgb.1 / 255, blue: rgb.2 / 255, alpha: 1)
        let lab = OK.lab(r: rgb.0 / 255, g: rgb.1 / 255, b: rgb.2 / 255)
        return (colour, lab.a, lab.b)
    }
}

/// What `analyzeAlbum` found: the cover's own colour (nil for a grey cover), the Spotify colour it
/// matches and how light the cover is overall.
struct AlbumColours {
    var cover: (L: Double, C: Double, h: Double)?
    var spotify: NSColor
    var lightness: Double
}
