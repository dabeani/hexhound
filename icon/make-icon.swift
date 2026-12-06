// Renders the HexHound app icon (1024×1024, no alpha) with CoreGraphics:
//   swift icon/make-icon.swift <out.png>
// A radar scope at night: a cyan hexagon (the coverage map's cell) on pure black, range
// rings, a sweep, a few blips, and the hound's head drawn as a glowing outline, nose to
// the sweep. Colours are the app's: #000000 background, #00e5ff scope cyan, #a6ff3d blips.
import AppKit
import CoreGraphics
import Foundation

let S: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon-1024.png"

let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0,
                    space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
// Work in top-left coordinates.
ctx.translateBy(x: 0, y: S)
ctx.scaleBy(x: 1, y: -1)

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: a)
}
let cyan: UInt32 = 0x00e5ff
let lime: UInt32 = 0xa6ff3d

func hexPath(cx: CGFloat, cy: CGFloat, r: CGFloat) -> CGPath {
    let p = CGMutablePath()
    for i in 0..<6 {
        let a = CGFloat.pi / 180 * (60 * CGFloat(i) - 90) // pointy top
        let pt = CGPoint(x: cx + r * cos(a), y: cy + r * sin(a))
        i == 0 ? p.move(to: pt) : p.addLine(to: pt)
    }
    p.closeSubpath()
    return p
}

func poly(_ pts: [(CGFloat, CGFloat)]) -> CGPath {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: pts[0].0, y: pts[0].1))
    for q in pts.dropFirst() { p.addLine(to: CGPoint(x: q.0, y: q.1)) }
    p.closeSubpath()
    return p
}

/// Strokes a path with a soft glow under a crisp line.
func glowStroke(_ path: CGPath, _ color: UInt32, width: CGFloat, glow: CGFloat) {
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: glow, color: rgb(color, 0.9))
    ctx.addPath(path)
    ctx.setStrokeColor(rgb(color))
    ctx.setLineWidth(width)
    ctx.setLineJoin(.round)
    ctx.setLineCap(.round)
    ctx.strokePath()
    ctx.restoreGState()
}

// Background: pure black with a faint cyan bloom in the middle.
ctx.setFillColor(rgb(0x000000))
ctx.fill(CGRect(x: 0, y: 0, width: S, height: S))
let c = CGPoint(x: 512, y: 512)
let bloom = CGGradient(colorsSpace: cs, colors: [rgb(cyan, 0.16), rgb(cyan, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(bloom, startCenter: c, startRadius: 0, endCenter: c, endRadius: 470, options: [])

let hr: CGFloat = 400
let cell = hexPath(cx: c.x, cy: c.y, r: hr)

ctx.saveGState()
ctx.addPath(cell)
ctx.clip()

// Range rings and crosshair.
for r in [CGFloat(110), 220, 330] {
    ctx.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
}
ctx.setStrokeColor(rgb(cyan, 0.22))
ctx.setLineWidth(5)
ctx.strokePath()
ctx.move(to: CGPoint(x: c.x - hr, y: c.y)); ctx.addLine(to: CGPoint(x: c.x + hr, y: c.y))
ctx.move(to: CGPoint(x: c.x, y: c.y - hr)); ctx.addLine(to: CGPoint(x: c.x, y: c.y + hr))
ctx.setStrokeColor(rgb(cyan, 0.16))
ctx.setLineWidth(4)
ctx.strokePath()

// The sweep: a 70° wedge fading out behind its leading edge (pointing up-right).
let lead = -CGFloat.pi / 180 * 38          // leading edge angle (top-left coordinates, y down)
let span = CGFloat.pi / 180 * 70
let steps = 70
for i in 0..<steps {
    let a0 = lead - span * CGFloat(i + 1) / CGFloat(steps)
    let a1 = lead - span * CGFloat(i) / CGFloat(steps)
    let p = CGMutablePath()
    p.move(to: c)
    p.addArc(center: c, radius: hr * 1.2, startAngle: a0, endAngle: a1, clockwise: false)
    p.closeSubpath()
    ctx.addPath(p)
    ctx.setFillColor(rgb(cyan, 0.42 * pow(1 - CGFloat(i) / CGFloat(steps), 1.6)))
    ctx.fillPath()
}
let edge = CGMutablePath()
edge.move(to: c)
edge.addLine(to: CGPoint(x: c.x + hr * 1.2 * cos(lead), y: c.y + hr * 1.2 * sin(lead)))
glowStroke(edge, cyan, width: 7, glow: 18)

// Blips: what the hound has found.
for (x, y, r) in [(CGFloat(700), CGFloat(300), CGFloat(15)), (770, 470, 11), (640, 205, 9), (300, 690, 8)] {
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 22, color: rgb(lime))
    ctx.setFillColor(rgb(lime))
    ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
    ctx.restoreGState()
}

// The hound: head and neck in profile, facing the sweep, drawn as a glowing outline.
let dx: CGFloat = -60, dy: CGFloat = 40
let head: [(CGFloat, CGFloat)] = [
    (300, 430), (338, 352), (408, 312), (478, 318), (528, 350),   // back of skull → crown → brow
    (566, 378), (640, 404), (676, 420), (684, 446), (672, 470),   // stop, long snout, nose
    (620, 488), (566, 500), (548, 528), (500, 548),               // lip, jaw
    (470, 606), (470, 700), (486, 980), (250, 980),               // throat, neck front, out of the cell
    (264, 640), (276, 520),                                        // neck back
].map { ($0.0 + dx, $0.1 + dy) }
let ear: [(CGFloat, CGFloat)] = [(352, 358), (430, 340), (468, 392), (462, 500), (424, 610), (372, 628), (336, 560), (330, 446)]
    .map { ($0.0 + dx, $0.1 + dy) }
// Black inside, so rings and sweep do not show through the head.
ctx.addPath(poly(head))
ctx.setFillColor(rgb(0x000000))
ctx.fillPath()
glowStroke(poly(head), cyan, width: 16, glow: 26)
glowStroke(poly(ear), cyan, width: 12, glow: 18)
// Eye and nose.
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 16, color: rgb(cyan))
ctx.setFillColor(rgb(cyan))
ctx.fillEllipse(in: CGRect(x: 528 + dx, y: 378 + dy, width: 26, height: 26))
ctx.fillEllipse(in: CGRect(x: 656 + dx, y: 424 + dy, width: 34, height: 34))
ctx.restoreGState()
ctx.restoreGState()

// The cell's border on top.
glowStroke(cell, cyan, width: 22, glow: 34)

let img = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: img)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
