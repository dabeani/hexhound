// Mouse, trackpad and keyboard on the maps, the way maps work on a Mac (HexHound's iPad app
// on Apple silicon) and on an iPad with a pointer. PointerLayer takes the events, both maps
// (flat and 3D) answer the same:
//   left click: a node, link or cell; double click: zoom in there
//   left drag: move the map
//   right drag, or a drag with ⌥ or ⌃ held: sideways turns the map, up and down tilts it
//   wheel, trackpad two-finger scroll up/down: zoom where the pointer is; a scroll sideways
//   moves the map; trackpad pinch and twist: zoom and turn
//   right click: a menu at the pointer (the nodes there, zoom, centre, north up, coordinates)
// The keys (MapKeys in MapScreen): arrows move, ⌘+ / ⌘- zoom, ⌘← / ⌘→ turn, ⌥↑ / ⌥↓ tilt,
// ⇧⌘↑ north up.
// A finger never triggers any of this.
import HexHoundKit
import SwiftUI
import UIKit

/// What a map (flat or 3D) does for the pointer, its menu and the keys.
@MainActor
protocol PointerMap: PointerTarget {
    func pointerNorth()
    /// Not north up (or the flat map tilted): the menu offers to set it straight.
    var pointerTurned: Bool { get }
    /// The nodes (none, one, or several on one spot) and the coordinate under `p`.
    func pointerSpot(at p: CGPoint, _ done: @escaping @MainActor ([MeshNode], CLLocationCoordinate2D) -> Void)
    func pointerOpen(_ n: MeshNode)
}

/// How far the mouse goes, the same on both maps (turn and tilt: MapLibre GL's own numbers).
enum MouseRates {
    /// Zoom levels per point of wheel or scroll (a Mac sends 13 points for one slow notch).
    static let wheel = 1.0 / 45
    /// Degrees per point of a right drag: sideways turns, up tilts towards the horizon.
    static let turn = 0.8
    static let tilt = 0.5
    /// The flat map's steepest tilt.
    static let maxTilt = 60.0
}

/// The pointer layer with its right-click menu, over whichever map is on screen.
@MainActor
final class MouseControls: NSObject, @preconcurrency UIEditMenuInteractionDelegate {
    let layer = PointerLayer(frame: .zero)
    private let map: () -> PointerMap?
    private var menuInteraction: UIEditMenuInteraction?
    private var spot: (nodes: [MeshNode], coord: CLLocationCoordinate2D, at: CGPoint)?

    init(_ map: @escaping () -> PointerMap?) {
        self.map = map
        super.init()
        layer.alwaysMouse = Viewer.on
        if UIDevice.current.userInterfaceIdiom != .phone { PointerLayer.listen() }
        layer.target = { map() }
        layer.menu = { [weak self] p in self?.openMenu(at: p) }
        // The menu sits on a view of its own: its secondary-click recognizer on the layer
        // would take the right button away from the drag.
        let host = UIView(frame: layer.bounds)
        host.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.backgroundColor = .clear
        layer.addSubview(host)
        let m = UIEditMenuInteraction(delegate: self)
        host.addInteraction(m)
        menuInteraction = m
    }

    private func openMenu(at p: CGPoint) {
        map()?.pointerSpot(at: p) { [weak self] nodes, coord in
            guard let self else { return }
            self.spot = (nodes, coord, p)
            self.menuInteraction?.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: p))
        }
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard let s = spot, let map = map() else { return nil }
        var groups: [UIMenu] = []
        if !s.nodes.isEmpty {
            groups.append(UIMenu(options: .displayInline, children: s.nodes.prefix(10).map { n in
                UIAction(title: tr("mouse.open.fmt", n.name.isEmpty ? n.hash : n.name), image: UIImage(systemName: "info.circle")) { [weak map] _ in map?.pointerOpen(n) }
            }))
        }
        let mid: CGPoint? = interaction.view.map { CGPoint(x: $0.bounds.midX, y: $0.bounds.midY) }
        var moves: [UIMenuElement] = [
            UIAction(title: tr("mouse.zoomIn"), image: UIImage(systemName: "plus.magnifyingglass")) { [weak map] _ in
                map?.pointerZoom(1, at: s.at, animated: true)
            },
            UIAction(title: tr("mouse.zoomOut"), image: UIImage(systemName: "minus.magnifyingglass")) { [weak map] _ in
                map?.pointerZoom(-1, at: s.at, animated: true)
            },
        ]
        if let mid {
            moves.append(UIAction(title: tr("mouse.centre"), image: UIImage(systemName: "scope")) { [weak map] _ in
                map?.pointerPan(CGPoint(x: mid.x - s.at.x, y: mid.y - s.at.y), animated: true)
            })
        }
        if map.pointerTurned {
            moves.append(UIAction(title: tr("radar.northUp"), image: UIImage(systemName: "location.north.line")) { [weak map] _ in
                map?.pointerNorth()
            })
        }
        groups.append(UIMenu(options: .displayInline, children: moves))
        let text = Self.coordinateText(s.coord)
        groups.append(UIMenu(options: .displayInline, children: [
            UIAction(title: tr("mouse.copy"), subtitle: text, image: UIImage(systemName: "doc.on.doc")) { _ in
                UIPasteboard.general.string = text
            },
        ]))
        return UIMenu(children: groups)
    }

    static func coordinateText(_ c: CLLocationCoordinate2D) -> String {
        String(format: "%.5f, %.5f", c.latitude, c.longitude)
    }
}

/// The map keys, as in Apple's Maps: arrows move the map, ⌘+ / ⌘- zoom, ⌘← / ⌘→ turn,
/// ⇧⌘↑ north up. Invisible buttons that only carry the shortcuts.
struct MapKeys: View {
    let map: LiveMap

    var body: some View {
        ZStack {
            key(.upArrow, []) { map.keyPan(dx: 0, dy: -1) }
            key(.downArrow, []) { map.keyPan(dx: 0, dy: 1) }
            key(.leftArrow, []) { map.keyPan(dx: -1, dy: 0) }
            key(.rightArrow, []) { map.keyPan(dx: 1, dy: 0) }
            key("+", .command) { map.keyZoom(1) }
            key("=", .command) { map.keyZoom(1) }
            key("-", .command) { map.keyZoom(-1) }
            key(.leftArrow, .command) { map.keyTurn(-15) }
            key(.rightArrow, .command) { map.keyTurn(15) }
            key(.upArrow, .option) { map.keyTilt(10) }
            key(.downArrow, .option) { map.keyTilt(-10) }
            key(.upArrow, [.command, .shift]) { map.keyNorth() }
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }

    private func key(_ k: KeyEquivalent, _ m: EventModifiers, _ action: @escaping () -> Void) -> some View {
        Button("", action: action).keyboardShortcut(k, modifiers: m)
    }
}
