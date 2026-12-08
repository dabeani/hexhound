// "Test connection" (Settings and the setup screen): tries the broker login and the
// CoreScope from the form as it is — saved or not — and says what works.
import HexHoundKit
import SwiftUI

struct ConnectionTestView: View {
    @EnvironmentObject var model: AppModel
    let settings: ConnectionSettings
    /// First-time setup: told whether the broker answered (its "Ready" checklist).
    var onResult: ((Bool) -> Void)? = nil
    @State private var running = false
    @State private var lines: [(ok: Bool?, text: String)] = []

    var body: some View {
        Button {
            Task { await run() }
        } label: {
            HStack {
                if running { ProgressView().padding(.trailing, 4) }
                Label(running ? tr("test.running") : tr("test.button"), systemImage: "checkmark.shield")
            }
        }
        .disabled(running || (!settings.isConfigured && ConfigLoader.webOrigin(settings.corescopeUrl).isEmpty))
        ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
            Label {
                Text(l.text).font(.footnote)
            } icon: {
                Image(systemName: l.ok == true ? "checkmark.circle.fill" : l.ok == false ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(l.ok == true ? Theme.ok : l.ok == false ? Theme.red : Theme.amber)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func run() async {
        running = true
        lines = []
        let r = await model.testConnection(settings)
        var out: [(Bool?, String)] = []
        switch r.broker {
        case .ok?: out.append((true, tr("test.broker.ok")))
        case .refused(let m)?: out.append((false, tr("test.broker.refused.fmt", m)))
        case .unreachable(let m)?: out.append((false, tr("test.broker.unreachable.fmt", m)))
        case .timeout?: out.append((false, tr("test.broker.timeout")))
        case nil:
            // no broker (allowed) says what that means; a broken address says so
            let empty = settings.mqttUrl.trimmingCharacters(in: .whitespaces).isEmpty
            out.append(empty ? (nil, tr("mqtt.off")) : (false, tr("set.err.badUrl")))
        }
        switch r.corescope {
        case .ok?: out.append((true, tr("test.cs.ok")))
        case .coverageOff?: out.append((nil, tr("test.cs.off")))
        case .http(let s)?: out.append((false, tr("test.cs.http.fmt", s)))
        case .unreachable(let m)?: out.append((false, tr("test.cs.unreachable.fmt", m)))
        case nil: out.append((nil, tr("test.cs.none")))
        }
        lines = out
        running = false
        if case .ok? = r.broker { onResult?(true) } else { onResult?(false) }
    }
}
