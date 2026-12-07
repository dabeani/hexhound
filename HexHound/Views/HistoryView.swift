// Drive history: every capture session that recorded something, newest first, kept on
// the phone. A drive shows its numbers, its route and its receptions on a map, and can be
// shared as GPX (route + receptions as waypoints) or GeoJSON.
import HexHoundKit
import MapKit

/// A past drive's hexes per SNR band, and its route (the history map stays on MapKit).
final class LiveBandOverlay: MKMultiPolygon {
    var band = 0
}

final class TrailOverlay: MKPolyline {}
import SwiftUI

enum DriveFormat {
    static func distance(_ m: Double) -> String {
        let f = MeasurementFormatter()
        f.unitOptions = .naturalScale
        f.numberFormatter.maximumFractionDigits = m < 1000 ? 0 : 1
        return f.string(from: Measurement(value: m, unit: UnitLength.meters))
    }

    static func duration(_ s: Double) -> String {
        let f = DateComponentsFormatter()
        f.allowedUnits = s >= 3600 ? [.hour, .minute] : [.minute, .second]
        f.unitsStyle = .abbreviated
        return f.string(from: s) ?? "\(Int(s)) s"
    }

    static func date(_ ms: Double) -> String {
        Date(timeIntervalSince1970: ms / 1000).formatted(date: .abbreviated, time: .shortened)
    }
}

struct HistoryView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List { RadarRows {
            if model.driveSummaries.isEmpty {
                Text(tr("hist.empty")).font(.footnote).foregroundStyle(Theme.muted)
            }
            ForEach(model.driveSummaries) { d in
                NavigationLink { DriveDetailView(summary: d) } label: { DriveRow(d: d) }
            }
            .onDelete { idx in for i in idx { model.deleteDrive(model.driveSummaries[i].id) } }
        }}
.radarList()
        .navigationTitle(tr("hist.title"))
    }
}

private struct DriveRow: View {
    let d: DriveSummary
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(DriveFormat.date(d.startedAt)).font(.body.weight(.semibold))
            Text([d.companion, DriveFormat.duration(d.durationS), DriveFormat.distance(d.distanceM)].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.footnote).foregroundStyle(Theme.muted)
            Text(tr("hist.counts.fmt", d.receptions, d.hexCells, d.nodes)).font(.caption.monospacedDigit()).foregroundStyle(Theme.muted)
            if let n = d.newCells, n > 0 {
                Text(tr("sum.new.fmt", n)).font(.caption.weight(.semibold)).foregroundStyle(Theme.ok)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct ShareFile: Identifiable {
    let url: URL
    var id: String { url.path }
}

struct DriveDetailView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let summary: DriveSummary
    @State private var session: DriveSession?
    @State private var share: ShareFile?
    @State private var confirmDelete = false

    var body: some View {
        List { RadarRows {
            Section {
                DriveMapView(session: session).frame(height: 300).listRowInsets(EdgeInsets())
            }
            Section {
                LabeledContent(tr("hist.started"), value: DriveFormat.date(summary.startedAt))
                LabeledContent(tr("hist.duration"), value: DriveFormat.duration(summary.durationS))
                LabeledContent(tr("hist.distance"), value: DriveFormat.distance(summary.distanceM))
                LabeledContent(tr("home.receptions"), value: "\(summary.receptions)")
                LabeledContent(tr("home.hexCells"), value: "\(summary.hexCells)")
                LabeledContent(tr("home.nodes"), value: "\(summary.nodes)")
                if let n = summary.newCells { LabeledContent(tr("home.fresh"), value: "\(n)") }
                if !summary.companion.isEmpty { LabeledContent(tr("set.companion"), value: summary.companion) }
            }
            Section {
                ShareDriveCardButton(summary: summary)
            } footer: {
                Text(tr("card.privacy"))
            }
            Section(tr("hist.export")) {
                Button { export(gpx: true) } label: { Label(tr("hist.gpx"), systemImage: "square.and.arrow.up") }
                Button { export(gpx: false) } label: { Label(tr("hist.geojson"), systemImage: "square.and.arrow.up") }
            }
            .disabled(session == nil)
            Section {
                Button(tr("hist.delete"), role: .destructive) { confirmDelete = true }
            }
        }}
.radarList()
        .navigationTitle(DriveFormat.date(summary.startedAt))
        .navigationBarTitleDisplayMode(.inline)
        .task { session = model.sessionStore.load(summary.id) }
        .sheet(item: $share) { f in ShareSheet(items: [f.url]) }
        .confirmationDialog(tr("hist.delete"), isPresented: $confirmDelete) {
            Button(tr("hist.delete"), role: .destructive) { model.deleteDrive(summary.id); dismiss() }
        }
    }

    private func export(gpx: Bool) {
        guard let s = session else { return }
        let stamp = Date(timeIntervalSince1970: s.summary.startedAt / 1000).formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))
            .replacingOccurrences(of: ":", with: "")
        let name = "hexhound-" + stamp + (gpx ? ".gpx" : ".geojson")
        if let u = try? writeShareFile(gpx ? SessionExport.gpx(s) : SessionExport.geojson(s), filename: name) { share = ShareFile(url: u) }
    }
}

/// A drive on a map: its route, and its receptions as hexes coloured by SNR in the same
/// grid as the live map (resolution follows the zoom).
struct DriveMapView: UIViewRepresentable {
    let session: DriveSession?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let v = MKMapView()
        v.delegate = context.coordinator
        v.pointOfInterestFilter = .excludingAll
        // Muted dark base map, so the scope colours of the hexes carry the picture.
        let cfg = MKStandardMapConfiguration(emphasisStyle: .muted)
        cfg.pointOfInterestFilter = .excludingAll
        v.preferredConfiguration = cfg
        v.showsCompass = true
        return v
    }

    func updateUIView(_ v: MKMapView, context: Context) {
        guard let s = session, context.coordinator.shown != s.id else { return }
        context.coordinator.show(s, on: v)
    }

    @MainActor
    final class Coordinator: NSObject, MKMapViewDelegate {
        var shown: String?
        private var session: DriveSession?
        private var res = -1

        func show(_ s: DriveSession, on v: MKMapView) {
            shown = s.id
            session = s
            v.removeOverlays(v.overlays)
            let coords = s.track.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
            if coords.count >= 2 { v.addOverlay(TrailOverlay(coordinates: coords, count: coords.count), level: .aboveLabels) }
            var rect = MKMapRect.null
            for c in coords + s.heard.map({ CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }) {
                rect = rect.union(MKMapRect(origin: MKMapPoint(c), size: MKMapSize(width: 1, height: 1)))
            }
            if !rect.isNull {
                v.setVisibleMapRect(rect, edgePadding: UIEdgeInsets(top: 30, left: 30, bottom: 30, right: 30), animated: false)
            }
            res = -1
            drawHexes(v)
        }

        private func zoom(_ v: MKMapView) -> Int {
            let width = max(Double(v.bounds.width), 320)
            return Int(log2(360 * width / (max(v.region.span.longitudeDelta, 1e-9) * 256)).rounded(.down))
        }

        private func drawHexes(_ v: MKMapView) {
            guard let s = session else { return }
            let r = ScreenHexGrid.resForZoom(zoom(v))
            guard r != res else { return }
            res = r
            v.removeOverlays(v.overlays.filter { $0 is LiveBandOverlay })
            var best: [String: Double?] = [:]
            for h in s.heard {
                let id = ScreenHexGrid.cellAt(lat: h.lat, lon: h.lon, res: r)
                if let cur = best[id] { if let snr = h.snr, cur == nil || snr > cur! { best[id] = snr } } else { best[id] = h.snr }
            }
            var bands: [Int: [MKPolygon]] = [:]
            for (id, snr) in best {
                guard let ring = ScreenHexGrid.boundary(id) else { continue }
                let c = ring.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
                bands[snrBand(snr), default: []].append(MKPolygon(coordinates: c, count: c.count))
            }
            for (b, polys) in bands {
                let o = LiveBandOverlay(polys)
                o.band = b
                v.addOverlay(o, level: .aboveRoads)
            }
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) { drawHexes(mapView) }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let t = overlay as? TrailOverlay {
                let r = MKPolylineRenderer(polyline: t)
                r.strokeColor = UIColor.white.withAlphaComponent(0.85)
                r.lineWidth = 3
                return r
            }
            if let h = overlay as? LiveBandOverlay {
                let r = MKMultiPolygonRenderer(multiPolygon: h)
                r.fillColor = snrBandColor(h.band).withAlphaComponent(0.7)
                r.strokeColor = UIColor.black.withAlphaComponent(0.55)
                r.lineWidth = 1
                return r
            }
            return MKOverlayRenderer(overlay: overlay)
        }
    }
}
