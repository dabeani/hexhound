// Drive mode: the numbers a driver can read at a glance on a car mount — receptions huge,
// cells, nodes and first-ever cells, the last node and its signal, and the status line.
// The screen stays on while it is open; it works upright and sideways.
import HexHoundKit
import SwiftUI

struct DriveModeView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var confirmStop = false

    var body: some View {
        GeometryReader { g in
            let wide = g.size.width > g.size.height
            ZStack {
                Color.black.ignoresSafeArea()
                if wide {
                    // landscape: the radar the full height on the right, the rest beside it
                    HStack(spacing: 20) {
                        VStack(spacing: 12) { status; hero; grid; lastNode; Spacer(minLength: 0); buttons }
                            .frame(maxWidth: .infinity)
                        radar.frame(width: max(0, g.size.height - 40))
                    }
                    .padding(20)
                } else {
                    // portrait: the radar takes all the room between the numbers and the buttons
                    VStack(spacing: 14) {
                        status
                        counts
                        lastNode
                        radar.frame(maxHeight: .infinity)
                        buttons
                    }
                    .padding(20)
                }
            }
        }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true; model.driveGate.markUsed() }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .onChange(of: model.connected) { c in if !c && !model.demoRunning { dismiss() } }
        .confirmationDialog(tr("home.stopConfirm.title"), isPresented: $confirmStop, titleVisibility: .visible) {
            Button(tr("home.stopConfirm.button"), role: .destructive) {
                Task { await model.stopCapture() }
                dismiss()
            }
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
    }

    /// As big as the screen allows (RadarScope stays square inside the room it gets).
    private var radar: some View {
        RadarScope(active: model.connected || model.demoRunning, blips: model.recent,
                   positions: model.radarPositions, me: model.radarMe,
                   heading: model.radarHeadingUp ? model.radarHeading : nil, track: model.radarHeading,
                   mapBehind: model.radarMap)
    }

    private var status: some View {
        let (icon, color, text): (String, Color, String) = {
            if model.demoRunning { return ("sparkles", Theme.blue, tr("st.demo")) }
            switch model.cockpitStatus {
            case .idle: return ("moon.zzz", Theme.muted, tr("st.idle"))
            case .linkDown: return ("antenna.radiowaves.left.and.right.slash", Theme.red, tr("st.linkDown"))
            case .noGPS: return ("location.slash", Theme.red, tr("st.noGPS"))
            case .uploadDown(let n): return ("icloud.slash", Theme.red, tr("st.uploadDown.fmt", n))
            case .reconnecting(let n): return ("arrow.triangle.2.circlepath", Theme.amber, tr("st.reconnecting.fmt", n))
            case .parked: return ("parkingsign.circle", Theme.amber, tr("st.parked"))
            case .allGood(let n): return ("checkmark.seal", Theme.ok, n > 0 ? tr("st.allGoodPending.fmt", n) : tr("st.allGood"))
            case .loginNeeded: return ("person.crop.circle.badge.exclamationmark", Theme.amber, tr("st.loginNeeded"))
            case .held(let n): return ("lock.icloud", Theme.amber, tr("st.held.fmt", n))
            }
        }()
        return HStack(spacing: 10) {
            Image(systemName: icon)
            Text(text).lineLimit(2).minimumScaleFactor(0.7)
            Spacer(minLength: 0)
        }
        .font(.title3.weight(.semibold))
        .foregroundStyle(color)
        .padding(12)
        .background(color.opacity(0.1))
        .overlay(alignment: .leading) { Rectangle().fill(color).frame(width: 4) }
    }

    private var hero: some View {
        VStack(spacing: 0) {
            Text("\(model.cRx)")
                .font(.system(size: 110, weight: .bold, design: .monospaced))
                .minimumScaleFactor(0.4).lineLimit(1)
                .foregroundStyle(Theme.accent)
                .shadow(color: Theme.accent.opacity(0.7), radius: 14)
                .contentTransition(.numericText())
                .animation(.easeOut, value: model.cRx)
            Text(tr("home.receptions")).font(.headline).kerning(3).textCase(.uppercase).foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity)
        .radarPanel(padding: 14)
        .accessibilityElement(children: .combine)
    }

    /// Portrait: all counts in one row, so the radar under them gets the room.
    private var counts: some View {
        HStack(spacing: 8) {
            cell(model.cRx, tr("home.receptions"), Theme.accent)
            cell(model.cHex, tr("home.hexCells"), Theme.accent)
            cell(model.cNodes, tr("home.nodes"), Theme.accent)
            if let f = model.cFresh { cell(f, tr("home.fresh"), Theme.ok) }
        }
    }

    private var grid: some View {
        HStack(spacing: 10) {
            cell(model.cHex, tr("home.hexCells"), Theme.accent)
            cell(model.cNodes, tr("home.nodes"), Theme.accent)
            if let f = model.cFresh { cell(f, tr("home.fresh"), Theme.ok) }
        }
    }

    private func cell(_ n: Int, _ label: String, _ color: Color) -> some View {
        VStack(spacing: 2) {
            Text("\(n)").font(.system(size: 44, weight: .bold, design: .monospaced)).foregroundStyle(color)
                .minimumScaleFactor(0.5).lineLimit(1)
                .contentTransition(.numericText()).animation(.easeOut, value: n)
            Text(label).font(.caption.weight(.semibold)).textCase(.uppercase).foregroundStyle(Theme.muted)
                .lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity)
        .radarPanel(padding: 10)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var lastNode: some View {
        if let line = model.lastHeardLine {
            HStack(spacing: 12) {
                Rectangle().fill(Theme.snr(model.snrValue)).frame(width: 12, height: 12)
                Text(line).font(.title3).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if let s = model.snrValue {
                    Text(String(format: "%+.1f dB", s)).font(.title2.weight(.bold).monospacedDigit()).foregroundStyle(Theme.snr(s))
                }
            }
            .radarPanel()
            .accessibilityElement(children: .combine)
        }
    }

    private var buttons: some View {
        HStack(spacing: 12) {
            Button { dismiss() } label: { Label(tr("dm.exit"), systemImage: "arrow.down.right.and.arrow.up.left") }
                .buttonStyle(RadarButtonStyle(color: Theme.muted))
            if model.connected {
                Button { confirmStop = true } label: { Label(tr("ck.stop"), systemImage: "stop.fill") }
                    .buttonStyle(RadarButtonStyle(color: Theme.red))
            } else if model.demoRunning {
                Button { model.stopDemoDrive(); dismiss() } label: { Label(tr("demo.stop"), systemImage: "stop.fill") }
                    .buttonStyle(RadarButtonStyle(color: Theme.blue))
            }
        }
    }
}
