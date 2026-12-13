// The first-start tour: three cards on what HexHound does, the two setup steps and how a
// drive starts (on the Mac: the map, the one address, mouse and keys). Skippable; Settings ›
// About & help opens it again.
import SwiftUI

struct TourView: View {
    @EnvironmentObject var model: AppModel
    @State private var page = 0

    struct Card: Identifiable {
        let id: Int
        let icon: String
        let title: String
        let body: String
    }

    static func cards(viewer: Bool) -> [Card] {
        let keys = viewer ? ["tour.v1", "tour.v2", "tour.v3"] : ["tour.1", "tour.2", "tour.3"]
        let icons = viewer ? ["map", "link", "computermouse"] : ["dot.radiowaves.left.and.right", "list.number", "car"]
        return keys.indices.map { i in
            let k = keys[i]
            return Card(id: i, icon: icons[i], title: tr(k + ".title"), body: tr(k + ".body"))
        }
    }

    private let cards = TourView.cards(viewer: Viewer.on)

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                TabView(selection: $page) {
                    ForEach(cards) { c in
                        card(c).tag(c.id).padding(.horizontal, 24)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .always))
                .indexViewStyle(.page(backgroundDisplayMode: .always))
                Button {
                    if page < cards.count - 1 { withAnimation { page += 1 } } else { model.tourFinished() }
                } label: {
                    Text(page < cards.count - 1 ? tr("tour.next") : tr("tour.go")).font(.title3.weight(.bold))
                }
                .buttonStyle(RadarButtonStyle())
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
            }
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
            .background(Theme.bg)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("setup.skip")) { model.tourFinished() } }
            }
        }
    }

    private func card(_ c: Card) -> some View {
        ScrollView {
            VStack(spacing: 18) {
                Image(systemName: c.icon)
                    .font(.system(size: 56, weight: .light))
                    .foregroundStyle(Theme.accent)
                    .shadow(color: Theme.accent.opacity(0.5), radius: 10)
                    .padding(.top, 40)
                    .accessibilityHidden(true)
                Text(c.title)
                    .font(.title2.weight(.bold))
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                Text(c.body)
                    .font(.body)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .radarPanel()
            }
            .padding(.bottom, 50)   // clear of the page dots
        }
    }
}
