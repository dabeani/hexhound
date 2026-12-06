// The shareable drive card: a 4:5 image in the radar style with the drive's numbers and the
// SHAPE of the route (no map, no place names, no coordinates), so sharing it does not show
// where the driver lives. ImageRenderer turns it into a picture for the share sheet.
import HexHoundKit
import SwiftUI

struct DriveCardView: View {
    let summary: DriveSummary
    let session: DriveSession?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("HEXHOUND").font(.system(size: 22, weight: .bold, design: .monospaced)).kerning(3)
                    .foregroundStyle(Theme.accent).shadow(color: Theme.accent.opacity(0.7), radius: 6)
                Spacer()
                Text(Date(timeIntervalSince1970: summary.startedAt / 1000).formatted(date: .abbreviated, time: .omitted))
                    .font(.system(size: 13, design: .monospaced)).foregroundStyle(Theme.muted)
            }
            route
                .frame(maxWidth: .infinity)
                .aspectRatio(1, contentMode: .fit)
                .radarPanel(padding: 0)
            HStack(spacing: 0) {
                big(DriveFormat.distance(summary.distanceM), tr("card.distance"))
                big(DriveFormat.duration(summary.durationS), tr("card.time"))
                if let n = summary.newCells { big("\(n)", tr("home.fresh"), color: Theme.ok) }
            }
            HStack(spacing: 0) {
                big("\(summary.hexCells)", tr("home.hexCells"))
                big("\(summary.nodes)", tr("home.nodes"))
                big("\(summary.receptions)", tr("home.receptions"))
            }
            Text(tr("card.footer")).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity, alignment: .center)
        }
        .padding(22)
        .frame(width: 360)
        .background(Color.black)
        .environment(\.colorScheme, .dark)
    }

    private var route: some View {
        Canvas { gc, size in
            let w = size.width, h = size.height
            // Faint rings, like the scope.
            for f in [0.25, 0.5, 0.75] {
                let r = min(w, h) * f / 2 * 2
                gc.stroke(Path(ellipseIn: CGRect(x: w / 2 - r / 2, y: h / 2 - r / 2, width: r, height: r)),
                          with: .color(Theme.accent.opacity(0.10)), lineWidth: 1)
            }
            guard let s = session else { return }
            let l = DriveCard.layout(s, pad: 0.1)
            if l.track.count > 1 {
                var p = Path()
                p.move(to: CGPoint(x: l.track[0].x * w, y: l.track[0].y * h))
                for q in l.track.dropFirst() { p.addLine(to: CGPoint(x: q.x * w, y: q.y * h)) }
                var g = gc
                g.addFilter(.shadow(color: Theme.accent, radius: 4))
                g.stroke(p, with: .color(Theme.accent.opacity(0.9)), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            }
            for (pt, snr) in l.heard {
                let c = Theme.snr(snr)
                gc.fill(Path(ellipseIn: CGRect(x: pt.x * w - 3, y: pt.y * h - 3, width: 6, height: 6)), with: .color(c))
            }
        }
    }

    private func big(_ value: String, _ label: String, color: Color = Theme.accent) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.system(size: 22, weight: .bold, design: .monospaced)).foregroundStyle(color)
                .lineLimit(1).minimumScaleFactor(0.6)
            Text(label).font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.muted).textCase(.uppercase)
                .lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity)
    }

    /// The card as a picture (3× for a crisp 1080-pixel-wide image).
    @MainActor
    static func image(_ summary: DriveSummary, _ session: DriveSession?) -> UIImage? {
        let r = ImageRenderer(content: DriveCardView(summary: summary, session: session))
        r.scale = 3
        return r.uiImage
    }
}

/// "Share drive card": renders the card and opens the share sheet with the picture.
struct ShareDriveCardButton: View {
    @EnvironmentObject var model: AppModel
    let summary: DriveSummary
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let img = image {
                ShareLink(item: Image(uiImage: img), preview: SharePreview(tr("card.title"), image: Image(uiImage: img))) {
                    Label(tr("card.share"), systemImage: "square.and.arrow.up.on.square")
                }
            } else {
                Label(tr("card.share"), systemImage: "square.and.arrow.up.on.square").foregroundStyle(Theme.muted)
            }
        }
        .task(id: summary.id) {
            image = DriveCardView.image(summary, model.sessionStore.load(summary.id))
        }
    }
}
