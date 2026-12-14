// What kind of node it is, at a glance: a symbol inside the role-coloured bubble (colour
// and shape both say it, so it also works without telling the colours apart).
//   repeater   radio mast with waves      relays packets, the mesh's towers
//   companion  phone with waves           a radio paired with someone's phone
//   room       two chat bubbles           a room server people log into
//   sensor     gauge                      measures and reports
//   other      question mark              CoreScope does not know the role
// Every role has the same bubble size. Used by both maps (as map images), the Apple TV
// map, the legend and the node sheet. Shared with the Apple TV app.
import UIKit

@MainActor
enum RoleIcon {
    static let roles = ["repeater", "companion", "room", "sensor", ""]

    static func symbol(_ role: String) -> String {
        switch role {
        case "repeater": return "antenna.radiowaves.left.and.right"
        case "companion": return "iphone.radiowaves.left.and.right"
        case "room": return "bubble.left.and.bubble.right.fill"
        case "sensor": return "gauge.with.dots.needle.33percent"
        default: return "questionmark"
        }
    }

    /// White on the dark bubbles, near-black on the yellow sensor bubble.
    static func glyphColor(_ role: String) -> UIColor {
        role == "sensor" ? UIColor(white: 0.1, alpha: 1) : .white
    }

    /// The map image name for a role ("hh-role-repeater", … "hh-role-other").
    static func imageName(_ role: String) -> String { "hh-role-" + (role.isEmpty || !roles.contains(role) ? "other" : role) }

    /// The style-spec expression picking the image by the feature's "role".
    static var imageExpression: [Any] {
        var m: [Any] = ["match", ["get", "role"]]
        for r in roles where !r.isEmpty { m += [r, imageName(r)] }
        return m + [imageName("")]
    }

    private static var cache: [String: UIImage] = [:]

    /// The symbol alone, centred in a `side`-point square: drawn by the maps over the bubble.
    static func glyph(_ role: String, side: CGFloat = 20) -> UIImage {
        let key = "g|\(role)|\(side)"
        if let i = cache[key] { return i }
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 2
        let img = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: fmt).image { _ in
            draw(role, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        cache[key] = img
        return img
    }

    /// The bubble with its symbol: the legend, the node sheet, the Apple TV's pins.
    static func badge(_ role: String, diameter d: CGFloat, ring: Bool = true) -> UIImage {
        let key = "b|\(role)|\(d)|\(ring)"
        if let i = cache[key] { return i }
        let img = UIGraphicsImageRenderer(size: CGSize(width: d, height: d)).image { ctx in
            let r = CGRect(x: 0, y: 0, width: d, height: d).insetBy(dx: ring ? 1 : 0, dy: ring ? 1 : 0)
            ctx.cgContext.setFillColor(Theme.roleUIColor(role).cgColor)
            ctx.cgContext.fillEllipse(in: r)
            if ring {
                ctx.cgContext.setStrokeColor(UIColor.black.withAlphaComponent(0.6).cgColor)
                ctx.cgContext.setLineWidth(max(1, d / 14))
                ctx.cgContext.strokeEllipse(in: r)
            }
            draw(role, in: r.insetBy(dx: d * 0.2, dy: d * 0.2))
        }
        cache[key] = img
        return img
    }

    /// The symbol fitted into a box, keeping its proportions.
    static func draw(_ role: String, in box: CGRect) {
        let cfg = UIImage.SymbolConfiguration(pointSize: box.height * 0.8, weight: .bold)
        guard let sym = (UIImage(systemName: symbol(role), withConfiguration: cfg) ?? UIImage(systemName: "circle.fill", withConfiguration: cfg))?
            .withTintColor(glyphColor(role), renderingMode: .alwaysOriginal) else { return }
        let s = sym.size
        let k = min(box.width / s.width, box.height / s.height)
        let w = s.width * k, h = s.height * k
        sym.draw(in: CGRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h))
    }

    /// PNG data URLs of the glyphs for the 3D page (40 px for 20 points, pixel ratio 2).
    static func pageIcons() -> [String: String] {
        var out: [String: String] = [:]
        for r in roles {
            if let png = glyph(r).pngData() { out[imageName(r)] = "data:image/png;base64," + png.base64EncodedString() }
        }
        return out
    }
}

import SwiftUI

/// The role's bubble with its symbol, for lists, the legend and cards.
struct RoleBadge: View {
    let role: String
    var size: CGFloat = 18

    var body: some View {
        Image(uiImage: RoleIcon.badge(role, diameter: size))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
