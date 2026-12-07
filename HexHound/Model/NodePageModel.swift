// A node's CoreScope page for its card (phone, Mac and Apple TV): which tab is open, the
// periods, and what each tab read. Each tab is read when it is opened; another node starts
// over. The map that shows the card listens through `onChange` (to draw the reach lines)
// and `onReach` (to bring them into view).
import Foundation
import HexHoundKit

@MainActor
final class NodePageModel: ObservableObject {
    enum Tab: String, CaseIterable {
        case details, analytics, reach
        var title: String {
            switch self { case .details: tr("tab.details"); case .analytics: tr("tab.analytics"); case .reach: tr("tab.reach") }
        }
    }

    @Published private(set) var node: MeshNode?
    @Published var tab: Tab = .details { didSet { if tab != oldValue { load(); onChange?() } } }
    @Published var analyticsDays = 7 { didSet { if analyticsDays != oldValue { analytics = nil; load() } } }
    @Published var reachDays = 7 { didSet { if reachDays != oldValue { reach = nil; onChange?(); load() } } }
    /// One-way reach links too (CoreScope shows the two-way ones by default).
    @Published var reachOneWay = false { didSet { if reachOneWay != oldValue { onChange?() } } }
    @Published private(set) var detail: NodeDetail?
    @Published private(set) var analytics: NodeAnalytics?
    @Published private(set) var reach: NodeReach?
    @Published private(set) var error: String?
    @Published private(set) var loading = false

    /// What the reach lines depend on changed (tab, period, one-way, the answer).
    var onChange: (() -> Void)?
    /// A reach answer came in for `node`.
    var onReach: ((NodeReach, MeshNode) -> Void)?
    /// A node by key (a reach row opens it when the map knows it).
    var lookup: (String) -> MeshNode? = { _ in nil }
    /// Opens another node (a reach row).
    var open: (MeshNode) -> Void = { _ in }

    private let http: HTTPClient
    private let base: () -> String
    private var task: Task<Void, Never>?

    init(http: HTTPClient, base: @escaping () -> String) {
        self.http = http
        self.base = base
    }

    /// CoreScope's address (for its pages in the browser); "" without one.
    var webBase: String { base() }

    /// The reach lines to draw: the reach tab is open and its answer is in.
    var reachShown: NodeReach? { tab == .reach && node != nil ? reach : nil }

    /// The card shows this node now (nil: closed). Another node starts over.
    func show(_ n: MeshNode?) {
        guard n?.pubkey != node?.pubkey else { node = n; return }
        task?.cancel(); task = nil
        node = n
        detail = nil; analytics = nil; reach = nil; error = nil; loading = false
        onChange?()
        load()
    }

    /// Reads what the open tab shows, when it is not in yet.
    func load() {
        guard let n = node else { return }
        let b = base()
        guard !b.isEmpty else { return }
        let tab = self.tab, aDays = analyticsDays, rDays = reachDays
        switch tab {
        case .details: if detail != nil { return }
        case .analytics: if analytics?.days == aDays { return }
        case .reach: if reach?.days == rDays { return }
        }
        task?.cancel()
        error = nil; loading = true
        let http = self.http
        task = Task { @MainActor [weak self] in
            do {
                switch tab {
                case .details:
                    let d = try await NodeDetails.fetchDetail(http: http, base: b, pubkey: n.pubkey)
                    guard let self, !Task.isCancelled, self.node?.pubkey == n.pubkey else { return }
                    self.detail = d
                case .analytics:
                    let a = try await NodeDetails.fetchAnalytics(http: http, base: b, pubkey: n.pubkey, days: aDays)
                    guard let self, !Task.isCancelled, self.node?.pubkey == n.pubkey, self.analyticsDays == aDays else { return }
                    self.analytics = a
                case .reach:
                    let r = try await NodeDetails.fetchReach(http: http, base: b, pubkey: n.pubkey, days: rDays)
                    guard let self, !Task.isCancelled, self.node?.pubkey == n.pubkey, self.reachDays == rDays else { return }
                    self.reach = r
                    self.onChange?()
                    self.onReach?(r, n)
                }
                self?.loading = false
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.loading = false
                self.error = tr("page.error.fmt", (error as? CoverageError)?.description ?? "\(error)")
            }
        }
    }
}
