// Renders the HexHound app icon (1024×1024, no alpha) with CoreGraphics:
//   swift icon/make-icon.swift <out.png>
// A hound's head in profile inside a pointy-top hexagon — the coverage map's cell — sniffing
// out radio waves. Colours are the app's: #0f1115 background, #2ecc71 green.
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

// Background: deep blue-black diagonal gradient.
let bg = CGGradient(colorsSpace: cs, colors: [rgb(0x18232f), rgb(0x0b0e13)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: 0), end: CGPoint(x: S, y: S), options: [])

// Faint hex grid, like the coverage map.
ctx.setStrokeColor(rgb(0x2ecc71, 0.07))
ctx.setLineWidth(3)
let gr: CGFloat = 74
let w = sqrt(3) * gr
var row = 0
var y: CGFloat = -gr
while y < S + gr {
    var x: CGFloat = (row % 2 == 0) ? 0 : w / 2
    while x < S + w {
        ctx.addPath(hexPath(cx: x, cy: y, r: gr))
        x += w
    }
    y += 1.5 * gr
    row += 1
}
ctx.strokePath()

// The big hex cell.
let hc = CGPoint(x: 512, y: 520)
let hr: CGFloat = 372
ctx.saveGState()
ctx.addPath(hexPath(cx: hc.x, cy: hc.y, r: hr))
ctx.clip()
let cell = CGGradient(colorsSpace: cs, colors: [rgb(0x15392a), rgb(0x0f1a17)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(cell, startCenter: CGPoint(x: 600, y: 420), startRadius: 0, endCenter: hc, endRadius: hr * 1.1, options: [.drawsAfterEndLocation])
ctx.restoreGState()
ctx.addPath(hexPath(cx: hc.x, cy: hc.y, r: hr))
ctx.setStrokeColor(rgb(0x2ecc71))
ctx.setLineWidth(30)
ctx.setLineJoin(.round)
ctx.strokePath()

// Radio waves from the nose: three arcs opening to the right.
let dx: CGFloat = -34
let nose = CGPoint(x: 662 + dx, y: 446)
for (i, r) in [CGFloat(64), 110, 156].enumerated() {
    ctx.addArc(center: nose, radius: r, startAngle: -.pi / 180 * 42, endAngle: .pi / 180 * 42, clockwise: false)
    ctx.setStrokeColor(rgb(0x2ecc71, [1.0, 0.72, 0.45][i]))
    ctx.setLineWidth(26)
    ctx.setLineCap(.round)
    ctx.strokePath()
}

// The hound: head and neck in profile, facing right, long snout.
let head: [(CGFloat, CGFloat)] = [
    (300, 430), (338, 352), (408, 312), (478, 318), (528, 350),   // back of skull → crown → brow
    (566, 378), (640, 404), (676, 420), (684, 446), (672, 470),   // stop, long snout, nose
    (620, 488), (566, 500), (548, 528), (500, 548),               // lip, jaw
    (470, 606), (470, 700), (486, 920), (250, 920),               // throat, neck front, runs under the hex edge
    (264, 640), (276, 520),                                        // neck back
]
let headPts = head.map { ($0.0 + dx, $0.1) }
let earPtsShift: (([(CGFloat, CGFloat)]) -> [(CGFloat, CGFloat)]) = { $0.map { ($0.0 + dx, $0.1) } }
// Everything of the hound stays inside the cell, so the neck ends at its border.
ctx.saveGState()
ctx.addPath(hexPath(cx: hc.x, cy: hc.y, r: hr - 15))
ctx.clip()
let headShade = CGGradient(colorsSpace: cs, colors: [rgb(0xf4f6f8), rgb(0xc9d1da)] as CFArray, locations: [0, 1])!
ctx.saveGState()
ctx.addPath(poly(headPts))
ctx.clip()
ctx.drawLinearGradient(headShade, start: CGPoint(x: 400, y: 300), end: CGPoint(x: 400, y: 760), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
ctx.restoreGState()

// Long drooping ear.
let ear: [(CGFloat, CGFloat)] = [(352, 358), (430, 340), (468, 392), (462, 500), (424, 610), (372, 628), (336, 560), (330, 446)]
let earShade = CGGradient(colorsSpace: cs, colors: [rgb(0x7d8896), rgb(0x56606c)] as CFArray, locations: [0, 1])!
ctx.saveGState()
ctx.addPath(poly(earPtsShift(ear)))
ctx.clip()
ctx.drawLinearGradient(earShade, start: CGPoint(x: 400, y: 340), end: CGPoint(x: 400, y: 630), options: [])
ctx.restoreGState()

// Nose, eye, collar with a green tag.
ctx.setFillColor(rgb(0x0f1115))
ctx.fillEllipse(in: CGRect(x: 658 + dx, y: 424, width: 34, height: 34))
ctx.fillEllipse(in: CGRect(x: 528 + dx, y: 378, width: 24, height: 24))
ctx.setStrokeColor(rgb(0x2ecc71))
ctx.setLineWidth(26)
ctx.setLineCap(.round)
ctx.move(to: CGPoint(x: 262 + dx, y: 668))
ctx.addLine(to: CGPoint(x: 476 + dx, y: 652))
ctx.strokePath()
ctx.setFillColor(rgb(0x2ecc71))
ctx.addPath(hexPath(cx: 440 + dx, cy: 700, r: 28))
ctx.fillPath()
ctx.restoreGState()

// Redraw the cell border over the neck, so the hound sits IN the cell.
ctx.addPath(hexPath(cx: hc.x, cy: hc.y, r: hr))
ctx.setStrokeColor(rgb(0x2ecc71))
ctx.setLineWidth(30)
ctx.setLineJoin(.round)
ctx.strokePath()

let img = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: img)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
