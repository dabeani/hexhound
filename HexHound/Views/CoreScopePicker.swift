// Fills in the CoreScope address from meshcore.observer (setup and Settings): the page's
// list is read, every server on it is asked whether it is a CoreScope, and only those are
// offered, by country, with what they can do for HexHound (ObserverDirectory).
import HexHoundKit
import SwiftUI

/// The button under the CoreScope address; picking a server writes its address there.
struct CoreScopePickButton: View {
    @Binding var url: String
    let http: HTTPClient
    @State private var open = false

    var body: some View {
        Button { open = true } label: {
            Label(tr("csdir.button"), systemImage: "list.bullet.rectangle.portrait")
        }
        .sheet(isPresented: $open) {
            CoreScopePicker(http: http, current: url) { picked in
                url = picked
                open = false
            }
        }
    }
}

struct CoreScopePicker: View {
    let http: HTTPClient
    let current: String
    let pick: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    private enum Phase { case loading, done([ObserverDirectory.Found]), failed }
    @State private var phase = Phase.loading

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(tr("csdir.title"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(tr("common.cancel")) { dismiss() } }
                }
        }
        .task { await load() }
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .loading:
            VStack(spacing: 14) {
                ProgressView()
                Text(tr("csdir.loading")).font(.footnote).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.bg)
        case .failed:
            message(tr("csdir.error"))
        case .done(let all):
            let servers = all.filter { if case .coreScope = $0.kind { return true }; return false }
            if servers.isEmpty { message(tr("csdir.none")) } else { list(servers, others: all.count - servers.count) }
        }
    }

    private func message(_ text: String) -> some View {
        VStack(spacing: 14) {
            Text(text).font(.footnote).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
            Button(tr("csdir.retry")) { Task { await load() } }.buttonStyle(.bordered)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg)
    }

    private func list(_ servers: [ObserverDirectory.Found], others: Int) -> some View {
        let countries = servers.map(\.entry.country).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        return List { RadarRows {
            ForEach(countries, id: \.self) { c in
                Section(c) {
                    ForEach(servers.filter { $0.entry.country == c }) { f in row(f) }
                }
            }
            Section {
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(tr("csdir.footer"))
                    if others > 0 { Text(tr("csdir.others.fmt", others)) }
                }
            }
        }}
        .radarList()
    }

    private func row(_ f: ObserverDirectory.Found) -> some View {
        let coverage = f.kind == .coreScope(coverage: true)
        let host = URL(string: f.entry.url)?.host ?? f.entry.url
        let inUse = ConfigLoader.webOrigin(current) == ConfigLoader.webOrigin(f.entry.url)
        return Button { pick(f.entry.url) } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: coverage ? "hexagon.fill" : "hexagon")
                    .foregroundStyle(coverage ? Theme.ok : Theme.muted)
                    .frame(width: 22)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(f.entry.name).font(.body.weight(.semibold)).foregroundStyle(.primary)
                    Text(host).font(.footnote.monospaced()).foregroundStyle(Theme.accent)
                    Text(tr(coverage ? "csdir.coverage" : "csdir.nodesOnly")).font(.caption).foregroundStyle(Theme.muted)
                }
                Spacer(minLength: 0)
                if inUse {
                    Text(tr("csdir.inUse")).font(.caption.weight(.semibold)).foregroundStyle(Theme.ok)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }

    private func load() async {
        phase = .loading
        switch await ObserverDirectory.load(http: http) {
        case .success(let f): phase = .done(f)
        case .failure: phase = .failed
        }
    }
}
