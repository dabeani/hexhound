// HexHound on the watch face: cells, nodes and receptions of the drive, and whether
// capture runs. Reads the last state the watch app stored in the shared App Group
// (WatchModel); the app asks for a redraw when capture starts or stops, and at most every
// 5 minutes while it runs. Tapping a complication opens the watch app.
import HexHoundKit
import SwiftUI
import WidgetKit

struct StateEntry: TimelineEntry {
    let date: Date
    let state: WatchState
}

struct StateProvider: TimelineProvider {
    static let appGroup = "group.at.1tld.hexhound"
    static let stateKey = "watch.state"

    static func load() -> WatchState {
        guard let d = UserDefaults(suiteName: appGroup)?.data(forKey: stateKey),
              let s = WatchState.decode([WatchState.contextKey: d]) else { return WatchState() }
        return s
    }

    func placeholder(in context: Context) -> StateEntry {
        var s = WatchState(); s.capturing = true; s.receptions = 128; s.hexCells = 42; s.nodes = 17
        return StateEntry(date: Date(), state: s)
    }

    func getSnapshot(in context: Context, completion: @escaping (StateEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : StateEntry(date: Date(), state: WatchSync.forFace(Self.load(), now: Date())))
    }

    /// A capturing state that is never followed by another (the iPhone app was closed, or
    /// the stop never reached the watch) stops counting as capturing after 15 minutes.
    func getTimeline(in context: Context, completion: @escaping (Timeline<StateEntry>) -> Void) {
        let s = Self.load(), now = Date()
        var entries = [StateEntry(date: now, state: WatchSync.forFace(s, now: now))]
        let staleAt = s.sentAt.addingTimeInterval(WatchSync.faceStaleAfterS + 1)
        if s.capturing || s.connecting, staleAt > now {
            entries.append(StateEntry(date: staleAt, state: WatchSync.forFace(s, now: staleAt)))
        }
        completion(Timeline(entries: entries, policy: .never))
    }
}

private let cyan = Color(red: 0.000, green: 0.898, blue: 1.000)
private let lime = Color(red: 0.651, green: 1.000, blue: 0.239)

struct ComplicationView: View {
    @Environment(\.widgetFamily) private var family
    let entry: StateEntry
    var s: WatchState { entry.state }

    var body: some View {
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 0) {
                    Image(systemName: s.capturing ? "dot.radiowaves.left.and.right" : "hexagon")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(s.capturing ? lime : .secondary)
                    Text("\(s.hexCells)").font(.system(.body, design: .rounded).weight(.bold)).minimumScaleFactor(0.5)
                        .foregroundStyle(cyan)
                    Text(tr("wc.cells")).font(.system(size: 8)).foregroundStyle(.secondary)
                }
            }
            .widgetAccentable()
        case .accessoryCorner:
            Image(systemName: s.capturing ? "dot.radiowaves.left.and.right" : "hexagon")
                .font(.title3).foregroundStyle(s.capturing ? lime : .secondary)
                .widgetLabel { Text("\(s.hexCells) " + tr("wc.cells")) }
        case .accessoryInline:
            Label("\(s.hexCells) " + tr("wc.cells") + " · \(s.nodes) " + tr("wc.nodes"),
                  systemImage: s.capturing ? "dot.radiowaves.left.and.right" : "hexagon")
        default: // .accessoryRectangular
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Image(systemName: s.capturing ? "dot.radiowaves.left.and.right" : "hexagon")
                    Text("HexHound").font(.headline)
                    Spacer(minLength: 0)
                    Text(s.capturing ? tr("wc.capturing") : tr("wc.idle")).font(.caption2)
                        .foregroundStyle(s.capturing ? lime : .secondary)
                }
                Text("\(s.hexCells) " + tr("wc.cells") + " · \(s.nodes) " + tr("wc.nodes")).font(.caption.monospacedDigit())
                    .foregroundStyle(cyan)
                Text("\(s.receptions) " + tr("wc.rx")).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
            .widgetAccentable()
        }
    }
}

@main
struct HexHoundComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "HexHoundWatch", provider: StateProvider()) { e in
            ComplicationView(entry: e).containerBackground(.black, for: .widget)
        }
        .configurationDisplayName("HexHound")
        .description(tr("wc.desc"))
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline, .accessoryCorner])
    }
}
