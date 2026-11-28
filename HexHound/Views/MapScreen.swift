// Map: live coverage of this session (index.html #view-map), with the follow-GPS button.
import SwiftUI

struct MapScreen: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ZStack(alignment: .topTrailing) {
            LiveMapView(map: model.liveMap).ignoresSafeArea(edges: .top)
            VStack(alignment: .trailing, spacing: 8) {
                Button { model.liveMap.followNow() } label: {
                    Image(systemName: model.mapFollow ? "location.fill" : "location")
                        .font(.title3)
                        .padding(10)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .accessibilityLabel(tr("map.follow"))
                Text(tr("map.live"))
                    .font(.caption2)
                    .padding(6)
                    .background(.ultraThinMaterial, in: Capsule())
            }
            .padding()
        }
    }
}
