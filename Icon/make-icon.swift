// Draws Ledge's app icon and writes AppIcon.icns (and AppIcon-preview.png) next to this script, in Icon/.
// Run: swift Icon/make-icon.swift   (build.sh does this when Icon/AppIcon.icns is missing)
//
// The look: a black, machined volume knob sitting in a shallow well in a matte porcelain tile. Around
// it, a 300° ring of bar LEDs (open at the bottom) lights up to the pointer, pink at the quiet end
// deepening to crimson at the pointer. Follows the macOS icon grid: a 1024 canvas with an
// 824-point rounded-square body.
import AppKit
let S: CGFloat = 1024
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
func c(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xff)/255, green: CGFloat((hex >> 8) & 0xff)/255, blue: CGFloat(hex & 0xff)/255, alpha: a) }
func grad(_ cs: [CGColor], _ l: [CGFloat]) -> CGGradient { CGGradient(colorsSpace: rgb, colors: cs as CFArray, locations: l)! }
func lin(_ x: CGContext, _ cs: [CGColor], _ l: [CGFloat], _ a: CGPoint, _ b: CGPoint) {
    x.drawLinearGradient(grad(cs, l), start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]) }
func rad(_ x: CGContext, _ cs: [CGColor], _ l: [CGFloat], _ p: CGPoint, _ r: CGFloat, sy: CGFloat = 1) {
    x.saveGState(); x.translateBy(x: p.x, y: p.y); x.scaleBy(x: 1, y: sy)
    x.drawRadialGradient(grad(cs, l), startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: r, options: [.drawsAfterEndLocation]); x.restoreGState() }
func rr(_ r: CGRect, _ rd: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: rd, cornerHeight: rd, transform: nil) }
func circle(_ r: CGFloat, _ cx: CGFloat = 512, _ cy: CGFloat = dialY) -> CGPath { CGPath(ellipseIn: CGRect(x: cx - r, y: cy - r, width: 2*r, height: 2*r), transform: nil) }
func clip(_ x: CGContext, _ p: CGPath, _ f: () -> Void) { x.saveGState(); x.addPath(p); x.clip(); f(); x.restoreGState() }
func ringPath(_ outer: CGFloat, _ inner: CGFloat, _ cx: CGFloat = 512, _ cy: CGFloat = dialY) -> CGPath {
    let p = CGMutablePath(); p.addPath(circle(outer, cx, cy)); p.addPath(circle(inner, cx, cy)); return p }
/// Shadow cast inward from the rim of a hole: what makes a shape read as sunk into the surface.
func innerShadow(_ x: CGContext, _ p: CGPath, dy: CGFloat, blur: CGFloat, _ col: CGColor) {
    clip(x, p) {
        let r = CGMutablePath(); r.addRect(p.boundingBoxOfPath.insetBy(dx: -200, dy: -200)); r.addPath(p)
        x.addPath(r); x.setShadow(offset: CGSize(width: 0, height: dy), blur: blur, color: col)
        x.setFillColor(c(0)); x.fillPath(using: .evenOdd) } }
/// Fine grain, so the porcelain reads as a real, matte surface rather than a flat fill.
func grain(_ x: CGContext, _ alpha: CGFloat, seed: UInt64) {
    var s = seed
    func rnd() -> CGFloat { s = s &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(s >> 33) / CGFloat(1 << 31) }
    for _ in 0..<60000 {
        let px = 100 + rnd() * 824, py = 100 + rnd() * 824
        x.setFillColor(rnd() > 0.5 ? c(0xffffff, alpha) : c(0x000000, alpha * 0.8))
        x.fill(CGRect(x: px, y: py, width: 1.6, height: 1.6)) } }

// The current icon's blues, deep to bright.
// The scale itself carries the gradient, quiet to loud: the original icon's light sky blue deepening to
// its navy. Turning up lights more of it, so the colour always means the same volume.
let album: [(CGFloat, UInt32)] = [(0, 0x8cc4ff), (0.25, 0x5c9bf5), (0.55, 0x2f63e0), (1, 0x16309a)]
/// Optional two-colour scale for exploring palettes: PALETTE=rrggbb,rrggbb. Blended through OKLCh, so the
/// colours stay saturated all the way between the two ends instead of going grey in the middle.
let palettePair: (UInt32, UInt32)? = {
    // Default: pink to crimson. Override with PALETTE=rrggbb,rrggbb to try others.
    guard let v = ProcessInfo.processInfo.environment["PALETTE"] else { return (0xec4899, 0xdc143c) }
    let p = v.split(separator: ",").map { UInt32($0, radix: 16)! }; return (p[0], p[1]) }()
func oklch(_ hex: UInt32) -> (Double, Double, Double) {
    func lin(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    let r = lin(Double((hex >> 16) & 0xff) / 255), g = lin(Double((hex >> 8) & 0xff) / 255), b = lin(Double(hex & 0xff) / 255)
    let l = cbrt(0.4122214708*r + 0.5363325363*g + 0.0514459929*b), m = cbrt(0.2119034982*r + 0.6806995451*g + 0.1073969566*b), s = cbrt(0.0883024619*r + 0.2817188376*g + 0.6299787005*b)
    let L = 0.2104542553*l + 0.7936177850*m - 0.0040720468*s, A = 1.9779984951*l - 2.4285922050*m + 0.4505937099*s, B = 0.0259040371*l + 0.7827717662*m - 0.8086757660*s
    return (L, hypot(A, B), atan2(B, A)) }
func fromOklch(_ L: Double, _ C: Double, _ h: Double) -> CGColor {
    let A = C * cos(h), B = C * sin(h)
    let l = pow(L + 0.3963377774*A + 0.2158037573*B, 3), m = pow(L - 0.1055613458*A - 0.0638541728*B, 3), s = pow(L - 0.0894841775*A - 1.2914855480*B, 3)
    func gam(_ v: Double) -> CGFloat { let x = max(0, min(1, v)); return CGFloat(x <= 0.0031308 ? 12.92 * x : 1.055 * pow(x, 1 / 2.4) - 0.055) }
    return CGColor(srgbRed: gam(4.0767416621*l - 3.3077115913*m + 0.2309699292*s), green: gam(-1.2684380046*l + 2.6097574011*m - 0.3413193965*s), blue: gam(-0.0041960863*l - 0.7034186147*m + 1.7076147010*s), alpha: 1) }
func albumAt(_ t: CGFloat) -> CGColor {
    if let (a, b) = palettePair {
        let p = oklch(a), q = oklch(b), f = Double(max(0, min(1, t)))
        var dh = q.2 - p.2; if dh > .pi { dh -= 2 * .pi } else if dh < -.pi { dh += 2 * .pi }
        return fromOklch(p.0 + (q.0 - p.0) * f, p.1 + (q.1 - p.1) * f, p.2 + dh * f) }
    var i = 0; while i < album.count - 2 && t > album[i + 1].0 { i += 1 }
    let (t0, a) = album[i], (t1, b) = album[i + 1]; let f = max(0, min(1, (t - t0) / (t1 - t0)))
    func ch(_ h: UInt32, _ s: UInt32) -> CGFloat { CGFloat((h >> s) & 0xff) / 255 }
    return CGColor(srgbRed: ch(a,16) + (ch(b,16) - ch(a,16)) * f, green: ch(a,8) + (ch(b,8) - ch(a,8)) * f, blue: ch(a,0) + (ch(b,0) - ch(a,0)) * f, alpha: 1) }

let env = ProcessInfo.processInfo.environment
/// How far round the scale goes, in degrees, centred on the top; the gap is at the bottom.
let sweepDeg = CGFloat(Double(env["SWEEP"] ?? "300")!)
/// The dial sits this much below the tile's centre, so the scale (open at the bottom) looks centred.
let dialY: CGFloat = 512 + CGFloat(Double(env["DY"] ?? "14")!)
let ticks = Int(env["TICKS"] ?? "21")!   // one LED every 15°
let cx: CGFloat = 512, cy: CGFloat = dialY
func mixWhite(_ col: CGColor, _ f: CGFloat) -> CGColor {
    let k = col.components!; return CGColor(srgbRed: k[0] + (1 - k[0]) * f, green: k[1] + (1 - k[1]) * f, blue: k[2] + (1 - k[2]) * f, alpha: 1) }
let sweep = sweepDeg / 180 * .pi
let startA = CGFloat.pi / 2 + (2 * .pi - sweep) / 2   // the left end of the gap, measured from 3 o'clock, y down
/// The pointer sits exactly on a tick: two thirds of the way up.
let levelTick = Int((Double(ticks - 1) * 0.66).rounded())
let level = CGFloat(levelTick) / CGFloat(ticks - 1)

/// APPEARANCE=dark draws the dark-mode variant: graphite ceramic instead of porcelain, smoked lenses
/// for the unlit LEDs. The knob and the lit LEDs are the same in both.
let dark = ProcessInfo.processInfo.environment["APPEARANCE"] == "dark"
func th(_ light: CGColor, _ darkColor: CGColor) -> CGColor { dark ? darkColor : light }

func render() -> CGImage {
    let x = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0, space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    x.translateBy(x: 0, y: S); x.scaleBy(x: 1, y: -1)
    let tile = rr(body, 185)

    // 1. Tile: matte porcelain with grain, lit from above.
    x.saveGState(); x.setShadow(offset: CGSize(width: 0, height: 12), blur: 26, color: c(0, 0.32))
    x.addPath(tile); x.setFillColor(th(c(0xefede8), c(0x1f1f22))); x.fillPath(); x.restoreGState()
    clip(x, tile) {
        lin(x, dark ? [c(0x2e2e33), c(0x202023), c(0x161618)] : [c(0xfdfcfa), c(0xf2f0eb), c(0xe3e0d8)], [0, 0.55, 1], CGPoint(x: 0, y: body.minY), CGPoint(x: 0, y: body.maxY))
        rad(x, [c(0xffffff, dark ? 0.07 : 0.6), c(0xffffff, 0)], [0, 1], CGPoint(x: 512, y: body.minY + 120), 520, sy: 0.6)
        grain(x, dark ? 0.03 : 0.035, seed: 7)

        // 2. Ticks: small slots cut into the porcelain. The lit ones hold a coloured inlay.
        let full = sweepDeg >= 360
        for i in 0..<ticks {
            let t = CGFloat(i) / CGFloat(full ? ticks : ticks - 1), a = startA + t * sweep
            // Bar LEDs, sized to stay visible at Finder and Dock sizes.
            let len: CGFloat = 40, w: CGFloat = 19, ringR: CGFloat = 343
            let r0 = ringR - len / 2, r1 = ringR + len / 2
            // the slot, in the tile's own coordinates
            let tr = CGAffineTransform(translationX: cx, y: cy).rotated(by: a)
            let slot = withUnsafePointer(to: tr) { CGPath(roundedRect: CGRect(x: r0, y: -w/2, width: r1 - r0, height: w), cornerWidth: w/2, cornerHeight: w/2, transform: $0) }
            let bb = slot.boundingBoxOfPath
            if i <= levelTick {
                // A lit LED: a solid, saturated lens whose light spills onto the porcelain around it.
                // The whole gradient runs across the lit LEDs, so both colours always show
                // (SPREAD=0 pins each colour to a fixed volume instead).
                let spread = ProcessInfo.processInfo.environment["SPREAD"] != "0"
                let col = albumAt(spread ? CGFloat(i) / CGFloat(max(levelTick, 1)) : t)
                x.saveGState(); x.setShadow(offset: .zero, blur: 30, color: col.copy(alpha: 0.42)!)
                x.addPath(slot); x.setFillColor(col); x.fillPath(); x.restoreGState()
                x.saveGState(); x.setShadow(offset: .zero, blur: 10, color: col.copy(alpha: 0.7)!)
                x.addPath(slot); x.setFillColor(col); x.fillPath(); x.restoreGState()
                clip(x, slot) {
                    x.setFillColor(col); x.fill(bb)
                    // domed lens: just a thin glint along the top, so the colour stays full strength
                    lin(x, [c(0xffffff, 0.18), c(0xffffff, 0)], [0, 0.3], CGPoint(x: 0, y: bb.minY), CGPoint(x: 0, y: bb.maxY))
                }
                // the lens sits in a thin recess
                innerShadow(x, slot, dy: 1.5, blur: 2, c(0x000000, 0.25))
            } else {
                // An unlit LED: a milky, frosted lens, a little cool, sitting in its recess.
                clip(x, slot) {
                    lin(x, dark ? [c(0x38393f), c(0x2b2c31)] : [c(0xdde1e8), c(0xc9ced8)], [0, 1], CGPoint(x: 0, y: bb.minY), CGPoint(x: 0, y: bb.maxY))
                    let core = withUnsafePointer(to: tr) { CGPath(roundedRect: CGRect(x: r0 + 8, y: -3.5, width: len - 16, height: 7), cornerWidth: 3.5, cornerHeight: 3.5, transform: $0) }
                    x.addPath(core); x.setFillColor(c(0xffffff, dark ? 0.05 : 0.35)); x.fillPath()
                    lin(x, [c(0xffffff, dark ? 0.14 : 0.5), c(0xffffff, 0)], [0, 0.55], CGPoint(x: 0, y: bb.minY), CGPoint(x: 0, y: bb.maxY))
                }
                innerShadow(x, slot, dy: 2.5, blur: 3, th(c(0x2a2a36, 0.5), c(0, 0.7)))
            }
            // lit lower lip of the cut
            x.saveGState(); x.addPath(slot); x.setLineWidth(1.5); x.setStrokeColor(c(0xffffff, dark ? 0.07 : 0.5)); x.translateBy(x: 0, y: 1.5); x.strokePath(); x.restoreGState()
        }

        // 3. The well the knob sits in: a shallow round recess with a soft inner shadow.
        let well = circle(278)
        clip(x, well) { lin(x, dark ? [c(0x121214), c(0x1b1b1e)] : [c(0xd8d4cb), c(0xe9e6df)], [0, 1], CGPoint(x: 0, y: cy - 278), CGPoint(x: 0, y: cy + 278)) }
        innerShadow(x, well, dy: 8, blur: 14, th(c(0x2a2216, 0.38), c(0, 0.75)))
        x.saveGState(); x.addPath(circle(279)); x.setLineWidth(2); x.setStrokeColor(c(0xffffff, dark ? 0.09 : 0.7)); x.translateBy(x: 0, y: 1.5); x.strokePath(); x.restoreGState()

        // 4. Knob shadows: a long soft one below and a tight contact shadow.
        x.saveGState(); x.setShadow(offset: CGSize(width: 0, height: 26), blur: 34, color: th(c(0x1a1208, 0.5), c(0, 0.75)))
        x.addPath(circle(252)); x.setFillColor(c(0x101012)); x.fillPath(); x.restoreGState()
        x.saveGState(); x.setShadow(offset: CGSize(width: 0, height: 4), blur: 5, color: c(0, 0.6))
        x.addPath(circle(252)); x.setFillColor(c(0x101012)); x.fillPath(); x.restoreGState()
    }

    // 5. Knurled skirt: the knob's ridged side, lit at the top, falling into shade at the bottom.
    let skirt = circle(252)
    clip(x, skirt) {
        lin(x, [c(0x3a3a40), c(0x18181b), c(0x0a0a0b)], [0, 0.5, 1], CGPoint(x: 0, y: cy - 252), CGPoint(x: 0, y: cy + 252))
        let ridges = 96
        for i in 0..<ridges {
            let a = CGFloat(i) / CGFloat(ridges) * 2 * .pi
            let lightness = 0.5 + 0.5 * -sin(a)       // ridges facing up catch more light
            x.saveGState(); x.translateBy(x: cx, y: cy); x.rotate(by: a)
            x.setFillColor(c(0xffffff, 0.04 + 0.12 * lightness)); x.fill(CGRect(x: 214, y: -2.2, width: 40, height: 4.4))
            x.setFillColor(c(0x000000, 0.35)); x.fill(CGRect(x: 214, y: 2.2, width: 40, height: 3))
            x.restoreGState() }
        // round the side: dark toward the outer edge
        rad(x, [c(0, 0), c(0, 0), c(0, 0.55)], [0, 0.86, 1], CGPoint(x: cx, y: cy), 252)
    }
    // outer rim highlight, top only
    x.saveGState(); x.addPath(circle(251)); x.setLineWidth(2.5); x.replacePathWithStrokedPath(); x.clip()
    lin(x, [c(0xffffff, 0.55), c(0xffffff, 0), c(0xffffff, 0)], [0, 0.4, 1], CGPoint(x: 0, y: cy - 252), CGPoint(x: 0, y: cy + 252)); x.restoreGState()

    // 6. Chamfer between side and top: a bright bevel at the top, dark at the bottom.
    clip(x, ringPath(216, 200)) {
        lin(x, [c(0x8a8a92), c(0x3a3a40), c(0x101012), c(0x2a2a30)], [0, 0.35, 0.8, 1], CGPoint(x: 0, y: cy - 216), CGPoint(x: 0, y: cy + 216)) }
    x.saveGState(); x.addPath(ringPath(216, 200)); x.clip(using: .evenOdd)
    lin(x, [c(0x9a9aa2), c(0x404046), c(0x111113), c(0x26262b)], [0, 0.35, 0.8, 1], CGPoint(x: 0, y: cy - 216), CGPoint(x: 0, y: cy + 216)); x.restoreGState()

    // 7. Top: machined, black anodised, with the fine circular brushing catching the light in two wedges.
    let cap = circle(200)
    clip(x, cap) {
        lin(x, [c(0x1a1a1d), c(0x232327), c(0x2c2c31)], [0, 0.5, 1], CGPoint(x: 0, y: cy - 200), CGPoint(x: 0, y: cy + 200))
        // Circular brushing catches the light in two opposite wedges (drawn as thin slices).
        let slices = 360
        for i in 0..<slices {
            let a0 = CGFloat(i) / CGFloat(slices) * 2 * .pi, a1 = CGFloat(i + 1) / CGFloat(slices) * 2 * .pi + 0.002
            func bump(_ centre: CGFloat, _ width: CGFloat) -> CGFloat {
                var d = abs(a0 - centre).truncatingRemainder(dividingBy: 2 * .pi); if d > .pi { d = 2 * .pi - d }
                return max(0, 1 - d / width) }
            let alpha = 0.17 * pow(bump(-.pi * 0.5 - 0.5, 0.75), 1.6) + 0.10 * pow(bump(.pi * 0.5 - 0.5, 0.75), 1.6)
            guard alpha > 0.002 else { continue }
            let w = CGMutablePath(); w.move(to: CGPoint(x: cx, y: cy))
            w.addArc(center: CGPoint(x: cx, y: cy), radius: 201, startAngle: a0, endAngle: a1, clockwise: false); w.closeSubpath()
            x.addPath(w); x.setFillColor(c(0xffffff, alpha)); x.fillPath() }
        // brushed rings
        var r: CGFloat = 6
        while r < 200 { x.addPath(circle(r)); x.setStrokeColor(c(0xffffff, r.truncatingRemainder(dividingBy: 6) < 3 ? 0.018 : 0.0)); x.setLineWidth(1); x.strokePath(); r += 3 }
        // very slightly dished: darker just inside the top edge
        innerShadow(x, cap, dy: 6, blur: 10, c(0, 0.6))
    }
    // 8. Pointer: a white inlay line cut into the top, at the level.
    let a = startA + CGFloat(levelTick) / CGFloat(sweepDeg >= 360 ? ticks : ticks - 1) * sweep
    let tr = CGAffineTransform(translationX: cx, y: cy).rotated(by: a)
    let ptr = withUnsafePointer(to: tr) { CGPath(roundedRect: CGRect(x: 118, y: -9, width: 64, height: 18), cornerWidth: 9, cornerHeight: 9, transform: $0) }
    x.addPath(ptr); x.setFillColor(c(0xf6f4ef)); x.fillPath()
    innerShadow(x, ptr, dy: 3, blur: 3, c(0, 0.35))

    // Tile edge: fine ring and the lit top lip.
    x.saveGState(); x.addPath(rr(body.insetBy(dx: 1.5, dy: 1.5), 183.5)); x.setLineWidth(3); x.setStrokeColor(c(0, dark ? 0.5 : 0.1)); x.strokePath(); x.restoreGState()
    x.saveGState(); x.addPath(rr(body.insetBy(dx: 4.5, dy: 4.5), 180.5)); x.setLineWidth(3); x.replacePathWithStrokedPath(); x.clip()
    lin(x, [c(0xffffff, dark ? 0.22 : 0.95), c(0xffffff, 0)], [0, 1], CGPoint(x: 0, y: body.minY), CGPoint(x: 0, y: body.minY + 180)); x.restoreGState()
    return x.makeImage()! }

func png(_ image: CGImage, size: Int) -> Data {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: rgb,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}

let master = render()
let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try png(master, size: base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try png(master, size: base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
let name = dark ? "AppIcon-Dark" : "AppIcon"
try png(master, size: 1024).write(to: dir.appendingPathComponent("\(name)-preview.png"))
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", dir.appendingPathComponent("\(name).icns").path]
try task.run()
task.waitUntilExit()
print(task.terminationStatus == 0 ? "Wrote \(name).icns" : "iconutil failed")
