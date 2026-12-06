// Home Screen / Lock Screen widget: is capture running, this session's numbers or the last
// drive's, and (medium) a Start/Stop button. Plus, on iOS 18, a Control Center control.
// Both read WidgetState from the App Group the app writes; buttons open hexhound:// URLs,
// so the action always runs in the app (which starting GPS needs anyway).
import AppIntents
import SwiftUI
import WidgetKit

private func wtr(_ key: String, _ args: CVarArg...) -> String {
    let f = Bundle.main.localizedString(forKey: key, value: nil, table: nil)
    if args.isEmpty { return f }
    return withVaList(args) { NSString(format: f, locale: Locale.current, arguments: $0) as String }
}

// The app's radar palette: scope cyan on black, phosphor grey for secondary text.
private let green = Color(red: 0.000, green: 0.898, blue: 1.000)    // #00e5ff
private let muted = Color(red: 0.435, green: 0.549, blue: 0.588)    // #6f8c96
private let bg = Color.black

struct SessionEntry: TimelineEntry {
    let date: Date
    let state: WidgetState
}

struct SessionProvider: TimelineProvider {
    func placeholder(in context: Context) -> SessionEntry {
        var s = WidgetState()
        s.receptions = 128; s.hexCells = 42; s.nodes = 17
        return SessionEntry(date: Date(), state: s)
    }
    func getSnapshot(in context: Context, completion: @escaping (SessionEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : SessionEntry(date: Date(), state: WidgetState.load()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<SessionEntry>) -> Void) {
        // The app reloads the widget when capture starts/stops and every few minutes meanwhile.
        completion(Timeline(entries: [SessionEntry(date: Date(), state: WidgetState.load())], policy: .never))
    }
}

struct SessionWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetState.widgetKind, provider: SessionProvider()) { e in
            SessionWidgetView(state: e.state)
        }
        .configurationDisplayName(wtr("la.w.name"))
        .description(wtr("la.w.desc"))
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
    }
}

private struct SessionWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let state: WidgetState

    var body: some View {
        content
            .widgetURL(CaptureURL.open("home").url)
            .widgetBackground(bg)
    }

    @ViewBuilder private var content: some View {
        switch family {
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Label(state.capturing ? wtr("la.w.capturing") : "HexHound", systemImage: "antenna.radiowaves.left.and.right")
                    .font(.headline)
                if state.capturing {
                    Text(wtr("la.w.counts.fmt", state.receptions, state.hexCells)).font(.caption.monospacedDigit())
                } else if let l = state.last {
                    Text(wtr("la.w.counts.fmt", l.receptions, l.hexCells)).font(.caption.monospacedDigit())
                    Text(l.startedAt, style: .date).font(.caption2)
                }
            }
        case .systemMedium:
            HStack(spacing: 14) {
                summary
                Spacer(minLength: 0)
                Link(destination: (state.capturing ? CaptureURL.stop : CaptureURL.start).url) {
                    VStack(spacing: 6) {
                        Image(systemName: state.capturing ? "stop.circle.fill" : "play.circle.fill").font(.system(size: 38))
                        Text(state.capturing ? wtr("la.w.stop") : wtr("la.w.start")).font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(state.capturing ? Color(red: 1.000, green: 0.180, blue: 0.388) : green)
                    .frame(width: 92)
                }
            }
            .foregroundStyle(.white)
        default:
            summary.foregroundStyle(.white)
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(state.capturing ? green : muted).frame(width: 8, height: 8)
                Text(state.capturing ? wtr("la.w.capturing") : wtr("la.w.idle")).font(.caption.weight(.semibold))
            }
            if state.capturing {
                stat(state.receptions, wtr("la.receptions"))
                Text(wtr("la.w.counts2.fmt", state.hexCells, state.nodes)).font(.caption2.monospacedDigit()).foregroundStyle(muted)
                if state.pending > 0 { Text(wtr("la.queued.fmt", state.pending)).font(.caption2).foregroundStyle(.orange) }
            } else if let l = state.last {
                Text(wtr("la.w.lastDrive")).font(.caption2).foregroundStyle(muted)
                stat(l.receptions, wtr("la.receptions"))
                Text(l.startedAt, style: .relative).font(.caption2).foregroundStyle(muted)
            } else {
                Text(wtr("la.w.noDrive")).font(.caption2).foregroundStyle(muted)
            }
        }
    }

    private func stat(_ n: Int, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("\(n)").font(.title.weight(.bold).monospacedDigit())
            Text(label).font(.caption2).foregroundStyle(muted)
        }
    }
}

private extension View {
    @ViewBuilder func widgetBackground(_ c: Color) -> some View {
        if #available(iOS 17.0, *) { containerBackground(c, for: .widget) } else { background(c) }
    }
}

// MARK: Control Center (iOS 18)

@available(iOS 18.0, *)
struct CaptureStateValue: ControlValueProvider {
    var previewValue: Bool { false }
    func currentValue() async throws -> Bool { WidgetState.load().capturing }
}

@available(iOS 18.0, *)
struct CaptureControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: WidgetState.controlKind, provider: CaptureStateValue()) { capturing in
            ControlWidgetButton(action: OpenURLIntent((capturing ? CaptureURL.stop : CaptureURL.start).url)) {
                Label(capturing ? wtr("la.w.stop") : wtr("la.w.start"),
                      systemImage: capturing ? "stop.circle.fill" : "antenna.radiowaves.left.and.right")
            }
        }
        .displayName("la.w.controlName")
        .description("la.w.controlDesc")
    }
}
