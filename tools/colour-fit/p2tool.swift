import AppKit
// Run from the folder holding the screenshots (s1.png, s2.png, …); writes bg.txt, match.txt and cov/ there.
let dir = FileManager.default.currentDirectoryPath + "/"
func bitmap(_ img: CGImage, _ w: Int, _ h: Int, crop: CGRect? = nil) -> [UInt8] {
    var px = [UInt8](repeating: 0, count: w * h * 4)
    let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    let src = crop.map { img.cropping(to: $0)! } ?? img
    ctx.draw(src, in: CGRect(x: 0, y: 0, width: w, height: h))
    return px
}
func cg(_ path: String) -> CGImage? {
    guard let s = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(s, 0, nil)
}
func thumb(_ px: [UInt8]) -> [Double] { stride(from: 0, to: px.count, by: 4).flatMap { [Double(px[$0]), Double(px[$0+1]), Double(px[$0+2])] } }
// 1. screenshots: background mode colour and cover thumb
var shots: [(Int, [Double])] = []
var bgOut = ""
let n = Int(CommandLine.arguments[1])!
for i in 1...n {
    guard let img = cg(dir + "s\(i).png") else { continue }
    // background: most common colour in the left margin (x 20-400, y 300-900)
    let reg = bitmap(img, 380, 600, crop: CGRect(x: 20, y: 300, width: 380, height: 600))
    var count: [Int: Int] = [:]
    for p in stride(from: 0, to: reg.count, by: 4) { count[Int(reg[p]) << 16 | Int(reg[p+1]) << 8 | Int(reg[p+2]), default: 0] += 1 }
    let top = count.max { $0.value < $1.value }!
    bgOut += "\(i) \(top.key >> 16) \((top.key >> 8) & 255) \(top.key & 255) \(String(format: "%.3f", Double(top.value) / 228000))\n"
    let cov = bitmap(img, 16, 16, crop: CGRect(x: 18, y: 1010, width: 52, height: 52))
    shots.append((i, thumb(cov)))
    let full = bitmap(img, 52, 52, crop: CGRect(x: 18, y: 1010, width: 52, height: 52))
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 52, pixelsHigh: 52, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 208, bitsPerPixel: 32)!
    memcpy(rep.bitmapData!, full, full.count)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: dir + "cov/\(i).png"))
}
try! bgOut.write(toFile: dir + "bg.txt", atomically: true, encoding: .utf8)
// 2. Spotify cache: every square image ≥ 300px
let root = NSHomeDirectory() + "/Library/Caches/com.spotify.client/Data"
var cache: [(String, [Double])] = []
for case let f as String in FileManager.default.enumerator(atPath: root)! where f.hasSuffix(".file") {
    let p = root + "/" + f
    guard let img = cg(p), img.width == img.height, img.width >= 300 else { continue }
    cache.append((p, thumb(bitmap(img, 16, 16))))
}
print("cache images:", cache.count)
var out = ""
for (i, t) in shots {
    let ranked = cache.map { c -> (Double, String) in
        (zip(t, c.1).reduce(0) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) } / Double(t.count)).squareRoot().isNaN ? (999, c.0) :
        ((zip(t, c.1).reduce(0) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) } / Double(t.count)).squareRoot(), c.0) }.sorted { $0.0 < $1.0 }
    out += "\(i) \(String(format: "%.1f %.1f", ranked[0].0, ranked.count > 1 ? ranked[1].0 : 999)) \(ranked[0].1)\n"
}
try! out.write(toFile: dir + "match.txt", atomically: true, encoding: .utf8)
