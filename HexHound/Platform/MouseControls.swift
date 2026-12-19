// Mouse, trackpad and keyboard on the maps, the way maps work on a Mac (HexHound's iPad app
// on Apple silicon) and on an iPad with a pointer:
//   left click: a node, link or cell (the maps' own tap); double click: zoom in
//   left drag: move the map; pinch: zoom; trackpad rotate: turn (the maps' own gestures)
//   wheel, also a smooth-scrolling one, and trackpad two-finger scroll up/down: zoom in or
//   out where the pointer is (as MapLibre and web maps do); a scroll sideways moves the map
//   right drag, or a drag with ⌥ or ⌃ held: turn the map sideways and, in 3D, tilt it up
//   and down (the 3D page does this itself where the right button reaches it, map3d.html)
//   right click: a menu at the pointer (the node there, zoom, centre, north up, coordinates)
// The keys (MapKeys in MapScreen): arrows move, ⌘+ / ⌘- zoom, ⌘← / ⌘→ turn, ⌥↑ / ⌥↓ tilt
// (3D), ⇧⌘↑ north up.
// A finger on a phone never triggers any of this.
import HexHoundKit
import SwiftUI
import UIKit

/// What a map (flat or 3D) does for the pointer and the keys.
@MainActor
protocol PointerMap: AnyObject {
    /// Zoom by `levels`, keeping the spot under `p` in place (nil: around the centre).
    func pointerZoom(_ levels: Double, at p: CGPoint?, animated: Bool)
    /// Move the map's content by `d` points (it follows the pointer); following stops.
    func pointerPan(_ d: CGPoint, animated: Bool)
    /// Turn by `degrees` (clockwise) and tilt by `tilt` degrees (the flat map does not tilt).
    func pointerTurn(degrees: Double, tilt: Double)
    func pointerNorth()
    var pointerBearing: Double { get }
    /// The nodes (none, one, or several on one spot) and the coordinate under `p`.
    func pointerSpot(at p: CGPoint, _ done: @escaping @MainActor ([MeshNode], CLLocationCoordinate2D) -> Void)
    func pointerOpen(_ n: MeshNode)
    /// The right button is down: the map's own drag must not move it meanwhile.
    func pointerRightButton(_ down: Bool)
    /// The map turns and tilts on the drag by itself (the 3D page, once it saw one).
    var pointerTurnsItself: Bool { get }
}

@MainActor
final class MouseControls: NSObject, UIGestureRecognizerDelegate, @preconcurrency UIEditMenuInteractionDelegate {
    /// Zoom levels per point of wheel travel, and the most one wheel event may zoom.
    static let wheelRate = 1.0 / 25
    static let wheelMax = 1.0
    /// The least one notch of a classic wheel zooms (some send only a point or two per notch).
    static let notchMin = 0.35
    /// What the scroll under way does, fixed at its start so it does not flip in between.
    private var scrollZooms = true
    /// As MapLibre GL's right drag: degrees per point sideways (turn) and up (tilt).
    static let turnRate = 0.8
    static let tiltRate = 0.5

    private weak var map: PointerMap?
    private var menuInteraction: UIEditMenuInteraction?
    private var spot: (nodes: [MeshNode], coord: CLLocationCoordinate2D, at: CGPoint)?
    private var rightDragger: UIPanGestureRecognizer?
    private var rightClicker: UITapGestureRecognizer?
    /// Mouse and trackpad only. A finger is a direct touch: iOS does not hold a finger tap
    /// to `buttonMaskRequired`, so without this every tap on the map opened the menu.
    static let pointerTouches = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]

    init(_ map: PointerMap, on view: UIView) {
        self.map = map
        super.init()
        func scrolls(_ action: Selector, _ mask: UIScrollTypeMask) -> UIPanGestureRecognizer {
            let g = UIPanGestureRecognizer(target: self, action: action)
            g.allowedScrollTypesMask = mask
            g.allowedTouchTypes = []   // scrolls only
            return g
        }
        // A pan takes any button: this one only the right (gestureRecognizer(_:shouldReceive:)).
        let right = UIPanGestureRecognizer(target: self, action: #selector(rightDrag(_:)))
        right.allowedTouchTypes = Self.pointerTouches
        rightDragger = right
        let click = UITapGestureRecognizer(target: self, action: #selector(rightClick(_:)))
        click.buttonMaskRequired = .secondary
        click.allowedTouchTypes = Self.pointerTouches
        rightClicker = click
        for g in [scrolls(#selector(wheel(_:)), .discrete), scrolls(#selector(scroll(_:)), .continuous), right, click] {
            g.delegate = self
            g.delaysTouchesEnded = false   // they only watch (see OSMMap)
            view.addGestureRecognizer(g)
        }
        let m = UIEditMenuInteraction(delegate: self)
        view.addInteraction(m)
        menuInteraction = m
    }

    /// Wheel travel to zoom levels: away from you (content down) zooms in, as in a browser.
    static func wheelZoom(_ dy: CGFloat) -> Double { max(-wheelMax, min(wheelMax, Double(dy) * wheelRate)) }
    /// One notch of a classic wheel: at least `notchMin`, so a notch always shows.
    static func notchZoom(_ dy: CGFloat) -> Double {
        let z = wheelZoom(dy)
        return z == 0 ? 0 : (z > 0 ? max(z, notchMin) : min(z, -notchMin))
    }
    /// A smooth scroll (smooth wheel, trackpad, Magic Mouse) zooms when it starts mostly up
    /// or down, and moves the map when it starts sideways.
    static func scrollZooms(_ d: CGPoint) -> Bool { abs(d.y) >= abs(d.x) }

    private func delta(_ g: UIPanGestureRecognizer) -> CGPoint? {
        guard g.state == .began || g.state == .changed else { return nil }
        let t = g.translation(in: g.view)
        g.setTranslation(.zero, in: g.view)
        return t == .zero ? nil : t
    }

    @objc private func wheel(_ g: UIPanGestureRecognizer) {
        guard let d = delta(g) else { return }
        let dz = Self.notchZoom(d.y)
        if dz != 0 { map?.pointerZoom(dz, at: g.location(in: g.view), animated: false) }
    }

    @objc private func scroll(_ g: UIPanGestureRecognizer) {
        if g.state == .began { scrollZooms = Self.scrollZooms(g.translation(in: g.view)) }
        guard let d = delta(g) else { return }
        if scrollZooms {
            let dz = Self.wheelZoom(d.y)
            if dz != 0 { map?.pointerZoom(dz, at: g.location(in: g.view), animated: false) }
        } else {
            map?.pointerPan(d, animated: false)
        }
    }

    @objc private func rightDrag(_ g: UIPanGestureRecognizer) {
        if map?.pointerTurnsItself != true, let d = delta(g) { map?.pointerTurn(degrees: Double(d.x) * Self.turnRate, tilt: -Double(d.y) * Self.tiltRate) }
        if [.ended, .cancelled, .failed].contains(g.state) { map?.pointerRightButton(false) }
    }

    @objc private func rightClick(_ g: UITapGestureRecognizer) {
        map?.pointerRightButton(false)
        guard let map, let v = g.view else { return }
        let p = g.location(in: v)
        map.pointerSpot(at: p) { [weak self] nodes, coord in
            guard let self else { return }
            self.spot = (nodes, coord, p)
            self.menuInteraction?.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: p))
        }
    }

    nonisolated func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    /// The right click takes only the right mouse button; the turn drag also a left drag with
    /// ⌥ or ⌃ held. Every press tells the map whether it turns, so its own drag holds still.
    nonisolated func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive event: UIEvent) -> Bool {
        MainActor.assumeIsolated {
            guard g === rightDragger || g === rightClicker, event.type == .touches else { return true }
            if g === rightClicker { return event.buttonMask.contains(.secondary) }
            let turn = Self.turns(event.buttonMask, event.modifierFlags)
            map?.pointerRightButton(turn)
            return turn
        }
    }

    /// A press that turns and tilts: the right button, or the left with ⌥ or ⌃ held.
    static func turns(_ buttons: UIEvent.ButtonMask, _ keys: UIKeyModifierFlags) -> Bool {
        buttons.contains(.secondary) || !keys.intersection([.alternate, .control]).isEmpty
    }

    /// The touch types each recognizer this adds will take (tests).
    static func touchTypes(on view: UIView) -> [[NSNumber]] {
        (view.gestureRecognizers ?? []).filter { $0.delegate is MouseControls }.map(\.allowedTouchTypes)
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard let s = spot, let map else { return nil }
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
        if abs(map.pointerBearing.truncatingRemainder(dividingBy: 360)) > 0.5 {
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
