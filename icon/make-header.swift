// Renders HexHound's wide header artwork (App Store) with CoreGraphics:
//   swift icon/make-header.swift <width> <height> <out.png> [notext]
// Night radar style like the icon: black, scope cyan #00e5ff, lime #a6ff3d. A hex coverage
// grid with a drive through it over faint mountain contours, the radar scope with its sweep
// and the nodes it found, and on the left the app icon with the name (unless "notext").
// Everything is drawn; no map data, no real places.
import AppKit
import CoreGraphics
import Foundation

let args = CommandLine.arguments
let W = CGFloat(Double(args[1])!), H = CGFloat(Double(args[2])!)
let out = args[3]
let withText = !(args.count > 4 && args[4] == "notext")
let iconPath = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../HexHound/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png").path

let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(W), height: Int(H), bitsPerComponent: 8, bytesPerRow: 0,
                    space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
ctx.translateBy(x: 0, y: H)
ctx.scaleBy(x: 1, y: -1)   // top-left coordinates

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: a)
}
let cyan: UInt32 = 0x00e5ff, lime: UInt32 = 0xa6ff3d, amber: UInt32 = 0xffb300, white: UInt32 = 0xffffff

/// A tiny deterministic random source, so the artwork is the same every run.
var seed: UInt64 = 0x48657848
func rnd() -> CGFloat { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(seed >> 33) / CGFloat(1 << 31) }

func hexPath(_ c: CGPoint, _ r: CGFloat) -> CGPath {
    let p = CGMutablePath()
    for i in 0..<6 {
        let a = CGFloat.pi / 180 * (60 * CGFloat(i) - 90)
        let pt = CGPoint(x: c.x + r * cos(a), y: c.y + r * sin(a))
        i == 0 ? p.move(to: pt) : p.addLine(to: pt)
    }
    p.closeSubpath()
    return p
}

func glow(_ color: UInt32, _ blur: CGFloat, _ draw: () -> Void) {
    ctx.saveGState(); ctx.setShadow(offset: .zero, blur: blur, color: rgb(color, 0.9)); draw(); ctx.restoreGState()
}

/// Size unit: the height of a 2.33:1 band, so taller formats keep the same proportions.
let U = min(H, W / 2.333)

// Layout: with text the radar sits right of centre, without it in the middle.
let radarC = CGPoint(x: withText ? W * 0.70 : W * 0.5, y: H * 0.5)
let radarR = U * 0.40

// Background: black with a cyan bloom behind the radar.
ctx.setFillColor(rgb(0x000000)); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
let bloom = CGGradient(colorsSpace: cs, colors: [rgb(cyan, 0.14), rgb(cyan, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(bloom, startCenter: radarC, startRadius: 0, endCenter: radarC, endRadius: radarR * 1.9, options: [])

// Terrain: contour lines around three made-up peaks.
let peaks: [(CGPoint, CGFloat)] = [(CGPoint(x: W * 0.62, y: H * 0.36), U * 0.55), (CGPoint(x: W * 0.86, y: H * 0.72), U * 0.45),
                                    (CGPoint(x: W * 0.30, y: H * 0.80), U * 0.40)]
for (pc, size) in peaks {
    for k in 1...9 {
        let base = size * CGFloat(k) / 9
        let p = CGMutablePath()
        for s in 0...180 {
            let t = CGFloat(s) / 180 * 2 * .pi
            let wob = 1 + 0.10 * sin(3 * t + CGFloat(k)) + 0.06 * sin(5 * t + pc.x / 97) + 0.04 * cos(7 * t + CGFloat(k) * 0.7)
            let pt = CGPoint(x: pc.x + base * 1.35 * wob * cos(t), y: pc.y + base * 0.8 * wob * sin(t))
            s == 0 ? p.move(to: pt) : p.addLine(to: pt)
        }
        ctx.addPath(p)
        ctx.setStrokeColor(rgb(cyan, 0.05 + 0.012 * CGFloat(9 - k)))
        ctx.setLineWidth(U * 0.0016)
        ctx.strokePath()
    }
}

// The hex grid over everything, and the drive's covered cells along a winding route.
let hr = U * 0.045
let dxh = sqrt(3) * hr, dyh = 1.5 * hr
var centres: [CGPoint] = []
var row = 0
var y = -hr
while y < H + hr {
    var x = (row % 2 == 0 ? 0 : dxh / 2) - dxh
    while x < W + dxh { centres.append(CGPoint(x: x, y: y)); x += dxh }
    y += dyh; row += 1
}
for c in centres {
    ctx.addPath(hexPath(c, hr * 0.96))
}
ctx.setStrokeColor(rgb(cyan, 0.07)); ctx.setLineWidth(U * 0.0012); ctx.strokePath()

/// The drive: a smooth curve across the picture, through the radar's centre.
func route(_ t: CGFloat) -> CGPoint {
    CGPoint(x: W * (-0.05 + 1.1 * t), y: radarC.y + U * (0.22 * sin(t * 5.2 + 0.6) + 0.08 * sin(t * 13)) * (1 - 0.8 * exp(-pow((t * W * 1.1 - W * 0.05 - radarC.x) / (W * 0.08), 2))))
}
var covered = Set<Int>()
for s in 0...2000 {
    let p = route(CGFloat(s) / 2000)
    if let i = centres.indices.min(by: { hypot(centres[$0].x - p.x, centres[$0].y - p.y) < hypot(centres[$1].x - p.x, centres[$1].y - p.y) }),
       hypot(centres[i].x - p.x, centres[i].y - p.y) < hr { covered.insert(i) }
}
for i in covered.sorted() {
    let c = centres[i]
    let near = 1 - min(1, hypot(c.x - radarC.x, c.y - radarC.y) / (W * 0.55))
    let fresh = rnd() < 0.16
    let col = fresh ? lime : cyan
    ctx.addPath(hexPath(c, hr * 0.92))
    ctx.setFillColor(rgb(col, (fresh ? 0.30 : 0.16) + 0.22 * near)); ctx.fillPath()
    ctx.addPath(hexPath(c, hr * 0.92))
    ctx.setStrokeColor(rgb(col, 0.35 + 0.4 * near)); ctx.setLineWidth(U * 0.0022); ctx.strokePath()
}

// The radar scope.
for f in [CGFloat(0.33), 0.66, 1.0] {
    let r = radarR * f
    ctx.addEllipse(in: CGRect(x: radarC.x - r, y: radarC.y - r, width: 2 * r, height: 2 * r))
}
ctx.setStrokeColor(rgb(cyan, 0.30)); ctx.setLineWidth(U * 0.003); ctx.strokePath()
ctx.move(to: CGPoint(x: radarC.x - radarR, y: radarC.y)); ctx.addLine(to: CGPoint(x: radarC.x + radarR, y: radarC.y))
ctx.move(to: CGPoint(x: radarC.x, y: radarC.y - radarR)); ctx.addLine(to: CGPoint(x: radarC.x, y: radarC.y + radarR))
ctx.setStrokeColor(rgb(cyan, 0.16)); ctx.setLineWidth(U * 0.002); ctx.strokePath()
// tick marks on the outer ring
for i in 0..<72 {
    let a = CGFloat(i) / 72 * 2 * .pi, l = radarR * (i % 6 == 0 ? 0.06 : 0.03)
    ctx.move(to: CGPoint(x: radarC.x + radarR * cos(a), y: radarC.y + radarR * sin(a)))
    ctx.addLine(to: CGPoint(x: radarC.x + (radarR - l) * cos(a), y: radarC.y + (radarR - l) * sin(a)))
}
ctx.setStrokeColor(rgb(cyan, 0.35)); ctx.setLineWidth(U * 0.0018); ctx.strokePath()

// The sweep.
let lead = -CGFloat.pi / 180 * 32, span = CGFloat.pi / 180 * 75
ctx.saveGState()
ctx.addEllipse(in: CGRect(x: radarC.x - radarR, y: radarC.y - radarR, width: 2 * radarR, height: 2 * radarR)); ctx.clip()
for i in 0..<90 {
    let a0 = lead - span * CGFloat(i + 1) / 90, a1 = lead - span * CGFloat(i) / 90
    let p = CGMutablePath(); p.move(to: radarC)
    p.addArc(center: radarC, radius: radarR, startAngle: a0, endAngle: a1, clockwise: false); p.closeSubpath()
    ctx.addPath(p); ctx.setFillColor(rgb(cyan, 0.38 * pow(1 - CGFloat(i) / 90, 1.7))); ctx.fillPath()
}
ctx.restoreGState()
glow(cyan, U * 0.02) {
    ctx.move(to: radarC); ctx.addLine(to: CGPoint(x: radarC.x + radarR * cos(lead), y: radarC.y + radarR * sin(lead)))
    ctx.setStrokeColor(rgb(cyan)); ctx.setLineWidth(U * 0.005); ctx.setLineCap(.round); ctx.strokePath()
}

// The nodes it heard: links to the centre, then the blips (signal colours, fresh rings).
let blips: [(CGFloat, CGFloat, UInt32, Bool)] = [   // angle (deg, 0 = east, clockwise), radius fraction, colour, fresh
    (-55, 0.55, lime, true), (-20, 0.83, cyan, false), (25, 0.40, lime, false), (70, 0.72, cyan, true),
    (120, 0.58, lime, false), (160, 0.86, amber, false), (205, 0.35, cyan, false), (245, 0.78, lime, false),
    (300, 0.92, amber, false), (-95, 0.25, cyan, false)]
func blipPoint(_ b: (CGFloat, CGFloat, UInt32, Bool)) -> CGPoint {
    let a = b.0 * .pi / 180
    return CGPoint(x: radarC.x + radarR * b.1 * cos(a), y: radarC.y + radarR * b.1 * sin(a))
}
for b in blips {
    ctx.move(to: radarC); ctx.addLine(to: blipPoint(b))
    ctx.setStrokeColor(rgb(b.2, 0.18)); ctx.setLineWidth(U * 0.0018)
    ctx.setLineDash(phase: 0, lengths: [U * 0.008, U * 0.008]); ctx.strokePath(); ctx.setLineDash(phase: 0, lengths: [])
}
for b in blips {
    let p = blipPoint(b), r = U * (b.3 ? 0.016 : 0.012)
    glow(b.2, U * 0.025) { ctx.setFillColor(rgb(b.2)); ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)) }
    if b.3 {
        let rr = r * 2.1
        ctx.addEllipse(in: CGRect(x: p.x - rr, y: p.y - rr, width: 2 * rr, height: 2 * rr))
        ctx.setStrokeColor(rgb(lime, 0.8)); ctx.setLineWidth(U * 0.0025); ctx.strokePath()
    }
}
// you, in the middle
glow(white, U * 0.02) {
    let r = U * 0.011
    ctx.setFillColor(rgb(white)); ctx.fillEllipse(in: CGRect(x: radarC.x - r, y: radarC.y - r, width: 2 * r, height: 2 * r))
}

// Darken the left edge a little behind the text, so it reads.
if withText {
    let shade = CGGradient(colorsSpace: cs, colors: [rgb(0x000000, 0.85), rgb(0x000000, 0)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(shade, start: CGPoint(x: 0, y: 0), end: CGPoint(x: W * 0.52, y: 0), options: [])

    // App icon, rounded.
    if let img = NSImage(contentsOfFile: iconPath)?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
        let s = U * 0.26
        let r = CGRect(x: W * 0.09, y: H * 0.5 - s * 1.05, width: s, height: s)
        glow(cyan, U * 0.04) {
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: s * 0.225, cornerHeight: s * 0.225, transform: nil))
            ctx.setFillColor(rgb(0x000000)); ctx.fillPath()
        }
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: s * 0.225, cornerHeight: s * 0.225, transform: nil)); ctx.clip()
        // CGContext draws images bottom-up; flip just for the image.
        ctx.translateBy(x: 0, y: r.minY * 2 + r.height); ctx.scaleBy(x: 1, y: -1)
        ctx.draw(img, in: r)
        ctx.restoreGState()
    }

    // Name and line.
    let ns = NSGraphicsContext(cgContext: ctx, flipped: true)
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = ns
    let titleFont = NSFont.monospacedSystemFont(ofSize: U * 0.15, weight: .heavy)
    let shadow = NSShadow(); shadow.shadowColor = NSColor(cgColor: rgb(cyan, 0.9)); shadow.shadowBlurRadius = U * 0.03
    let title = NSAttributedString(string: "HEXHOUND", attributes: [.font: titleFont, .foregroundColor: NSColor(cgColor: rgb(cyan))!, .shadow: shadow, .kern: U * 0.006])
    let x0 = W * 0.09 + U * 0.30
    title.draw(at: CGPoint(x: x0, y: H * 0.5 - U * 0.205))
    let sub = NSAttributedString(string: "Map your MeshCore coverage", attributes: [
        .font: NSFont.monospacedSystemFont(ofSize: U * 0.045, weight: .semibold), .foregroundColor: NSColor(white: 1, alpha: 0.82), .kern: U * 0.002])
    sub.draw(at: CGPoint(x: x0 + U * 0.01, y: H * 0.5 + U * 0.0))
    let sub2 = NSAttributedString(string: "iPhone · iPad · Apple Watch · Apple TV · Mac", attributes: [
        .font: NSFont.monospacedSystemFont(ofSize: U * 0.03, weight: .medium), .foregroundColor: NSColor(cgColor: rgb(lime, 0.85))!])
    sub2.draw(at: CGPoint(x: x0 + U * 0.01, y: H * 0.5 + U * 0.075))
    NSGraphicsContext.restoreGraphicsState()
}

let url = URL(fileURLWithPath: out)
let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
CGImageDestinationFinalize(dest)
print("wrote \(out) \(Int(W))×\(Int(H))")
