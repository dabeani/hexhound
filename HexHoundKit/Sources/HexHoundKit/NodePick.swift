// Which nodes a tap can mean. Nodes often share one mast or one house: their dots lie on
// each other, and taking just one of them made the others impossible to open.

public enum NodePick {
    /// The items within `reach` of the tap that are about as near as the nearest one (at most
    /// `margin` further), nearest first. One item: the tap was clear. Several: ask which.
    /// An item given twice (drawn in two layers) counts once, at its smaller distance.
    public static func near<K: Hashable>(_ items: [(key: K, distance: Double)], reach: Double, margin: Double) -> [K] {
        let hits = items.filter { $0.distance <= reach }.sorted { $0.distance < $1.distance }
        guard let first = hits.first else { return [] }
        var seen = Set<K>()
        return hits.filter { $0.distance <= first.distance + margin && seen.insert($0.key).inserted }.map(\.key)
    }
}
