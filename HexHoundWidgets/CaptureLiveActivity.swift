// Lock screen + Dynamic Island for a running capture session.
//   compact   leading: antenna in the link colour · trailing: receptions
//   minimal   antenna in the link colour
//   expanded  receptions / nodes / hex cells, last node with its SNR, link, broker, queue
//   lock      the same as expanded, as a banner
// When the app stops updating (killed, or the phone ran out of power for it), the system
// marks the activity stale after two minutes and this says so instead of showing old
// numbers as live.
import ActivityKit
import SwiftUI
import WidgetKit

@main
struct HexHoundWidgetBundle: WidgetBundle {
    var body: some Widget {
        CaptureLiveActivity()
        SessionWidget()
        if #available(iOS 18.0, *) { CaptureControl() }
    }
}

private func tr(_ key: String, _ args: CVarArg...) -> String {
    let f = Bundle.main.localizedString(forKey: key, value: nil, table: nil)
    if args.isEmpty { return f }
    return withVaList(args) { NSString(format: f, locale: Locale.current, arguments: $0) as String }
}

private func snrColor(_ s: Double?) -> Color {
    let (r, g, b) = SnrScale.rgb(s)
    return Color(red: r, green: g, blue: b)
}

// The app's radar palette.
private let green = Color(red: 0.651, green: 1.000, blue: 0.239)    // #a6ff3d ok
private let cyan = Color(red: 0.000, green: 0.898, blue: 1.000)     // #00e5ff accent
private let red = Color(red: 1.000, green: 0.180, blue: 0.388)      // #ff2e63
private let amber = Color(red: 1.000, green: 0.702, blue: 0.000)    // #ffb300

struct CaptureLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CaptureActivityAttributes.self) { ctx in
            LockScreenView(attrs: ctx.attributes, state: ctx.state, stale: ctx.isStale)
                .padding(14)
                .activityBackgroundTint(Color.black.opacity(0.92))
                .activitySystemActionForegroundColor(cyan)
        } dynamicIsland: { ctx in
            let s = ctx.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label {
                        Text("\(s.receptions)").font(.title3.weight(.bold).monospacedDigit())
                    } icon: {
                        Image(systemName: "antenna.radiowaves.left.and.right").foregroundStyle(s.linkUp ? green : red)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(tr("la.nodes.fmt", s.nodes)).font(.caption.monospacedDigit())
                        Text(tr("la.hex.fmt", s.hexCells)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        if s.pending > 0 && !s.brokerUp {
                            Text(tr("la.queued.fmt", s.pending)).font(.caption2.monospacedDigit()).foregroundStyle(amber)
                        }
                    }
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(ctx.attributes.companionName).font(.caption.weight(.semibold)).lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 6) {
                        LastHeardLine(state: s)
                        StatusRow(state: s, stale: ctx.isStale)
                    }
                }
            } compactLeading: {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .foregroundStyle(s.linkUp ? (s.paused ? amber : green) : red)
            } compactTrailing: {
                Text("\(s.receptions)")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(snrColor(s.lastSnr))
            } minimal: {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .foregroundStyle(s.linkUp ? green : red)
            }
            .keylineTint(green)
        }
    }
}

private struct LockScreenView: View {
    let attrs: CaptureActivityAttributes
    let state: CaptureActivityAttributes.ContentState
    let stale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "antenna.radiowaves.left.and.right").foregroundStyle(state.linkUp ? green : red)
                Text("HEXHOUND").font(.headline.monospaced()).kerning(2).foregroundStyle(cyan)
                Text("· " + attrs.companionName).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Text(attrs.startedAt, style: .timer).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            HStack(spacing: 0) {
                stat(state.receptions, tr("la.receptions"))
                stat(state.nodes, tr("la.nodes"))
                stat(state.hexCells, tr("la.hexCells"))
                // Amber while receptions pile up with no upload running.
                stat(state.pending, tr("la.pending"), state.pending > 0 && !state.brokerUp ? amber : nil)
            }
            LastHeardLine(state: state)
            StatusRow(state: state, stale: stale)
        }
        .foregroundStyle(.white)
    }

    private func stat(_ n: Int, _ label: String, _ tint: Color? = nil) -> some View {
        VStack(spacing: 1) {
            Text("\(n)").font(.title3.weight(.bold).monospacedDigit()).foregroundStyle(tint ?? .white)
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct LastHeardLine: View {
    let state: CaptureActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 6) {
            Rectangle().fill(snrColor(state.lastSnr)).frame(width: 7, height: 7)
            Text(state.lastNode ?? tr("la.nothingYet")).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
            Spacer()
            if let s = state.lastSnr {
                Text(String(format: "%.1f dB", s)).font(.caption.monospacedDigit()).foregroundStyle(snrColor(s))
            }
            if let at = state.lastHeardAt {
                Text(at, style: .relative).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }
}

private struct StatusRow: View {
    let state: CaptureActivityAttributes.ContentState
    let stale: Bool

    var body: some View {
        HStack(spacing: 10) {
            if stale {
                pill(tr("la.stale"), amber)
            } else {
                pill(state.linkUp ? tr("la.linkUp") : tr("la.linkDown"), state.linkUp ? green : red)
                pill(state.brokerUp ? tr("la.uploading") : tr("la.notUploading"), state.brokerUp ? green : red)
                if state.paused { pill(tr("la.paused"), amber) }
                if !state.gpsOk { pill(tr("la.noGps"), amber) }
                if let b = state.battery {
                    pill("🔋 \(b) %", b >= 25 ? green : b >= 10 ? amber : red)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func pill(_ t: String, _ c: Color) -> some View {
        Text(t)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(c.opacity(0.12))
            .overlay(Rectangle().stroke(c.opacity(0.6), lineWidth: 1))
            .foregroundStyle(c)
    }
}
