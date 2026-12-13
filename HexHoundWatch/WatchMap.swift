// The map page: Apple Maps around you, tilted in 3D (Settings), with this drive's hex
// cells (first-ever ones in lime), the heard nodes whose position is known in their
// signal colour, and you. It follows you until you move the map; the location button
// brings it back. A node tapped in Heard opens here, centred on that node.
import HexHoundKit
import MapKit
import SwiftUI

struct MapPage: View {
    @Bindable var model: WatchModel
    @AppStorage("watch.map3d") private var threeD = true
    @AppStorage("watch.mapLook") private var look = "standard"
    @AppStorage("watch.headingUp") private var headingUp = false
    @Environment(\.isLuminanceReduced) private var dimmed

    @State private var camera: MapCameraPosition = .automatic
    /// DEBUG `-watchMapDistance m` (screenshots: far enough to see the neighbours).
    @State private var distance: Double = UserDefaults.standard.double(forKey: "watchMapDistance") > 0 ? UserDefaults.standard.double(forKey: "watchMapDistance") : 1800
    @State private var following = true
    @State private var lastSet = Date(timeIntervalSince1970: 0)
    @State private var placed = false

    private var s: WatchState { model.state }
    private var focused: WatchBlip? { model.focus.flatMap { id in s.blips.first { $0.id == id && $0.position != nil } } }

    var body: some View {
        Map(position: $camera, interactionModes: [.pan, .zoom]) {
            ForEach(s.cells, id: \.self) { c in
                if let ring = HexGrid.hexBoundary(c) {
                    MapPolygon(coordinates: ring.map(Self.coord))
                        .foregroundStyle(WTheme.accent.opacity(0.22))
                        .stroke(WTheme.accent.opacity(0.7), lineWidth: 1)
                }
            }
            ForEach(s.freshCells, id: \.self) { c in
                if let ring = HexGrid.hexBoundary(c) {
                    MapPolygon(coordinates: ring.map(Self.coord))
                        .foregroundStyle(WTheme.ok.opacity(0.35))
                        .stroke(WTheme.ok, lineWidth: 1)
                }
            }
            ForEach(s.blips.filter { $0.position != nil }) { b in
                Annotation(b.id == model.focus ? b.name : "", coordinate: Self.coord(b.position!)) {
                    Circle().fill(WTheme.snr(b.snr))
                        .frame(width: b.id == model.focus ? 14 : 9, height: b.id == model.focus ? 14 : 9)
                        .overlay(Circle().stroke(b.fresh ? WTheme.ok : .black.opacity(0.6), lineWidth: b.fresh ? 2 : 1))
                }
            }
            if let me = s.me {
                Annotation("", coordinate: Self.coord(me)) {
                    Image(systemName: s.heading == nil ? "circle.fill" : "location.north.fill")
                        .font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                        .rotationEffect(.degrees(headingUp ? 0 : (s.heading ?? 0)))
                        .shadow(color: .black, radius: 2)
                }
            }
        }
        .mapStyle(style)
        .onMapCameraChange(frequency: .onEnd) { ctx in
            // Only a hand gesture counts (not our own moves, nor the map's first framing):
            // it keeps its zoom, and moving away stops following until the button.
            guard placed, Date().timeIntervalSince(lastSet) > 1.2 else { return }
            distance = ctx.camera.distance
            if let t = target, Self.metres(ctx.camera.centerCoordinate, t) > 60 { following = false }
        }
        .task {
            // the map frames itself once when it is ready: put our camera back after that
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            place(animated: false)
            placed = true
        }
        .overlay(alignment: .bottom) { footer }
        .overlay {
            if s.me == nil && focused == nil && s.blips.allSatisfy({ $0.position == nil }) {
                Text(tr("watch.map.empty")).font(.caption2).multilineTextAlignment(.center)
                    .padding(6).background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .opacity(dimmed ? 0.6 : 1)
        .navigationTitle(tr("watch.page.map"))
        .onAppear { following = model.focus == nil; place(animated: false) }
        .onChange(of: model.focus) { _, f in following = f == nil; place(animated: true) }
        .onChange(of: s.me) { _, _ in if following { place(animated: true) } }
        .onChange(of: threeD) { _, _ in place(animated: true) }
        .onChange(of: headingUp) { _, _ in place(animated: true) }
    }

    @ViewBuilder private var footer: some View {
        HStack(spacing: 6) {
            if let f = focused {
                VStack(alignment: .leading, spacing: 0) {
                    Text(f.name).font(.caption2.weight(.semibold)).lineLimit(1)
                    Text(WTheme.snrText(f.snr) + (f.distanceM.map { " · " + RadarGeo.formatDistance($0) } ?? ""))
                        .font(.system(size: 10).monospacedDigit()).foregroundStyle(WTheme.snr(f.snr))
                }
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 6))
            }
            Spacer(minLength: 0)
            if (!following || model.focus != nil) && s.me != nil {
                Button {
                    model.focus = nil
                    following = true
                    place(animated: true)
                } label: { Image(systemName: "location.fill") }
                .buttonStyle(.borderedProminent).tint(WTheme.accent.opacity(0.8))
                .frame(width: 36, height: 36)
                .accessibilityLabel(tr("watch.follow"))
            }
        }
        .padding(.horizontal, 6).padding(.bottom, 2)
    }

    private var style: MapStyle {
        switch look {
        case "imagery": return .imagery(elevation: threeD ? .realistic : .flat)
        case "hybrid": return .hybrid(elevation: threeD ? .realistic : .flat, pointsOfInterest: .excludingAll)
        default: return .standard(elevation: threeD ? .realistic : .flat, pointsOfInterest: .excludingAll)
        }
    }

    /// Where the camera should look: the focused node, else you, else any known node.
    private var target: CLLocationCoordinate2D? {
        if let f = focused?.position { return Self.coord(f) }
        if let me = s.me { return Self.coord(me) }
        return s.blips.compactMap(\.position).first.map(Self.coord)
    }

    private func place(animated: Bool) {
        guard let t = target else { return }
        let heading = headingUp && focused == nil ? (s.heading ?? 0) : 0
        let cam = MapCamera(centerCoordinate: t, distance: distance, heading: heading, pitch: threeD ? 60 : 0)
        lastSet = Date()
        if animated { withAnimation(.easeInOut(duration: 0.6)) { camera = .camera(cam) } } else { camera = .camera(cam) }
    }

    static func coord(_ p: WatchPoint) -> CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon) }
    static func coord(_ p: LatLon) -> CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon) }

    static func metres(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        RadarGeo.distanceM(LatLon(lat: a.latitude, lon: a.longitude), LatLon(lat: b.latitude, lon: b.longitude))
    }
}
