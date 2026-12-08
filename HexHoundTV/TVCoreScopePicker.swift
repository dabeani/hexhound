// The CoreScope picker on the TV (as in the iPhone's setup and Settings): the servers on
// meshcore.observer that answer as a CoreScope, by country; choosing one fills in its
// address and saves it (ObserverDirectory).
import HexHoundKit
import SwiftUI

struct TVCoreScopePicker: View {
    let http: HTTPClient
    let current: String
    let pick: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: String?
    private enum Phase { case loading, done([ObserverDirectory.Found]), failed }
    @State private var phase = Phase.loading

    var body: some View {
        content
            .frame(maxWidth: 1400)
            .navigationTitle(tr("csdir.title"))
            .task { await load() }
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .loading:
            VStack(spacing: 30) {
                ProgressView()
                Text(tr("csdir.loading")).foregroundStyle(Theme.muted)
            }
        case .failed:
            retry(tr("csdir.error"))
        case .done(let all):
            let servers = all.filter { if case .coreScope = $0.kind { return true }; return false }
            if servers.isEmpty { retry(tr("csdir.none")) } else { list(servers, others: all.count - servers.count) }
        }
    }

    private func retry(_ text: String) -> some View {
        VStack(spacing: 30) {
            Text(text).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
            Button(tr("csdir.retry")) { Task { await load() } }
        }
    }

    private func list(_ servers: [ObserverDirectory.Found], others: Int) -> some View {
        let countries = servers.map(\.entry.country).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        return List {
            ForEach(countries, id: \.self) { c in
                Section(c) {
                    ForEach(servers.filter { $0.entry.country == c }) { f in row(f) }
                }
            }
            Section {
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    Text(tr("csdir.footer"))
                    if others > 0 { Text(tr("csdir.others.fmt", others)) }
                }
            }
        }
    }

    /// Light text on the dark list, dark text on the white focused row (tvOS turns the
    /// focused row white; coloured text vanished on it).
    private func row(_ f: ObserverDirectory.Found) -> some View {
        let coverage = f.kind == .coreScope(coverage: true)
        let on = focus == f.id
        let host = URL(string: f.entry.url)?.host ?? f.entry.url
        let inUse = ConfigLoader.webOrigin(current) == ConfigLoader.webOrigin(f.entry.url)
        return Button {
            pick(f.entry.url)
            dismiss()
        } label: {
            HStack(spacing: 24) {
                Image(systemName: coverage ? "hexagon.fill" : "hexagon")
                    .foregroundStyle(on ? .black : coverage ? Theme.ok : Theme.muted)
                VStack(alignment: .leading, spacing: 4) {
                    Text(f.entry.name).fontWeight(.semibold).foregroundStyle(on ? .black : .white)
                    Text(host).font(.callout.monospaced()).foregroundStyle(on ? .black.opacity(0.75) : Theme.accent)
                    Text(tr(coverage ? "csdir.coverage" : "csdir.nodesOnly")).font(.caption)
                        .foregroundStyle(on ? .black.opacity(0.6) : Theme.muted)
                }
                Spacer()
                if inUse { Text(tr("csdir.inUse")).font(.caption.weight(.semibold)).foregroundStyle(on ? .black : Theme.ok) }
            }
        }
        .focused($focus, equals: f.id)
    }

    private func load() async {
        phase = .loading
        switch await ObserverDirectory.load(http: http) {
        case .success(let f): phase = .done(f)
        case .failure: phase = .failed
        }
    }
}
