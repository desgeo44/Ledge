import json
import os
S = os.environ.get('WORK', '.') + '/'   # folder with fit5_params.json and palette_rgb.json
P = json.load(open(S + 'fit5_params.json'))
pal = json.load(open(S + 'palette_rgb.json'))
W, p, tL, k, g, c0, c1, al = P
path = os.path.join(os.path.dirname(__file__), '../../Sources/Ledge/AlbumColours.swift')
s = open(path).read()


def rep(o, n):
    global s
    assert s.count(o) == 1, o[:70]
    s = s.replace(o, n)


# constants
a = s.index("/// Colours follow Spotify's own lyrics screen")
b = s.index('let barGreyBottom: Double = 0.62\n') + len('let barGreyBottom: Double = 0.62\n')
s = s[:a] + '''/// Colours follow Spotify's own lyrics screen, fitted to it on 62 real covers (see `analyzeAlbum`).
/// The wash is the Spotify colour the cover matches. The bars run, top to bottom, from Spotify's lyric
/// colour for it, through the cover's own colour (kept visible on black, see `barLightnessRange`), to
/// that cover colour darkened.
/// `barTopLightness`: lightness of the top of the bars (Spotify's lyric text sits at 0.85).
/// `barGreyMiddle`: lightness of the middle of the bars on grey covers.
/// `barBottomLightness`: lightness of the bottom of the bars (twice the wash's `ambientLightness`).
let barTopLightness: Double = 0.85
let barGreyMiddle: Double = 0.72
let barBottomLightness: Double = 0.56
''' + s[b:]

# make()
a = s.index('    /// `accent`: the colour `analyzeAlbum` picked.')
b = s.index('        return AlbumPalette(ambient: ambient, ambientGain: ambientGain, glow: glow, glowGain: glowGain,')
s = s[:a] + '''    /// Builds every colour from what `analyzeAlbum` found: the Spotify colour (wash, glow, top of the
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

        // Bars, top: Spotify's lyric colour (its background's hue and strength, as light as text).
        let barTop = OK.color(L: barTopLightness, C: min(spot.C, OK.maxChroma(L: barTopLightness, h: spot.h)), h: spot.h)
        // Middle: the cover's own colour, moved into its hue's range so it shows on black. Bottom: that
        // colour darkened. A grey cover gets greys.
        let barMid: Color, barBottom: Color
        if let c = album.cover {
            let fitted = fitBar(L: c.L, C: c.C, h: c.h, range: barLightnessRange(hue: c.h))
            barMid = OK.color(L: fitted.L, C: fitted.C, h: c.h)
            barBottom = OK.color(L: barBottomLightness, C: min(fitted.C, OK.maxChroma(L: barBottomLightness, h: c.h)), h: c.h)
        } else {
            barMid = OK.color(L: barGreyMiddle, C: 0, h: 0)
            barBottom = OK.color(L: barBottomLightness, C: 0, h: 0)
        }

''' + s[b:]

# analyzer
a = s.index("    /// Picks the cover's colour the way Spotify's lyrics screen does")
end = '''        return (accent, all.L / all.n)
    }
}'''
b = s.index(end) + len(end)
palsw = ',\n        '.join(', '.join('(%d, %d, %d)' % tuple(c) for c in pal[i:i + 6]) for i in range(0, len(pal), 6))
code = '''    /// Picks the cover's colours the way Spotify's lyrics screen does, fitted to it on 62 real covers.
    ///
    /// Pixels with some colour are grouped into 24 hue families of 15°, each read together with its two
    /// neighbours. Each family scores by how rich it is, how much of the cover it covers, how dark it is
    /// and a weight for its hue (Spotify favours reds, greens and blues and passes over most yellows and
    /// skin tones). If no family scores high enough the cover counts as grey. The winner is then matched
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
        for i in 0..<24 where families[i].n > 0 {
            var w: Sum = (0, 0, 0, 0, 0)
            for j in -1...1 {
                let f = families[(i + j + 24) % 24]
                w.n += f.n; w.L += f.L; w.a += f.a; w.b += f.b; w.C += f.C
            }
            let area = w.n / all.n
            guard area >= 0.003 else { continue }
            let h = atan2(w.b, w.a)
            let chroma = w.C / w.n, light = w.L / w.n
            let score = pow(chroma, fit.richness) * pow(area, fit.area)
                * exp(-fit.darkness * (light - fit.idealLightness) * (light - fit.idealLightness)) * Self.hueWeight(h)
            if best == nil || score > best!.score { best = (score, light, chroma, h) }
        }
        guard let pick = best, pick.score >= fit.greyBelow else {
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
    private static let colourFit = (richness: @AL, area: @P, idealLightness: @TL, darkness: @K,
                                    greyBelow: @G, mutedBelow: @C0, fullAbove: @C1)
    /// Weight of each hue, every 30° from 0° (OKLCH hue), blended in between.
    private static let hueWeights: [Double] = [@W]
    private static func hueWeight(_ h: Double) -> Double {
        var d = h * 180 / .pi
        d = d.truncatingRemainder(dividingBy: 360); if d < 0 { d += 360 }
        let x = d / 30, i = Int(x) % 12, t = x - Double(Int(x))
        return hueWeights[i] * (1 - t) + hueWeights[(i + 1) % 12] * t
    }

    /// The lyrics backgrounds Spotify showed for those 62 covers (sRGB, 0-255), with their position in
    /// OKLab for matching.
    private static let spotifyColours: [(colour: NSColor, a: Double, b: Double)] = [
        @PAL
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
}'''
for key, val in (('@AL', '%.3f' % al), ('@P', '%.3f' % p), ('@TL', '%.3f' % tL), ('@K', '%.3f' % k),
                 ('@G', '%.4f' % g), ('@C0', '%.4f' % c0), ('@C1', '%.4f' % c1),
                 ('@W', ', '.join('%.3f' % w for w in W)), ('@PAL', palsw)):
    code = code.replace(key, val)
s = s[:a] + code + s[b:]
rep('''            let analysis = image.analyzeAlbum()
            let palette = AlbumPalette.make(accent: analysis.accent, coverLightness: analysis.lightness)''',
    '''            let palette = AlbumPalette.make(image.analyzeAlbum())''')
open(path, 'w').write(s)
print('ok')
