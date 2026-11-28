// Stored region-discovery answers → the rows of the Home "declared scopes" panel —
// Swift port of src/regionsview.js.
//
// An EMPTY declared list is a real answer (the repeater flood-allows nothing), never
// rendered blank. '*' is split out of the names: it is the root of the region tree and
// governs only whether a plain unscoped FLOOD is forwarded (simple_repeater/MyMesh.cpp
// :562-571), a different question than any region name answers.

public struct RegionsRow: Equatable, Sendable {
    public let target: String
    public let name: String
    public let regions: [String]
    public let unscoped: Bool
    public let declaresNothing: Bool
    public let truncated: Bool
}

public enum RegionsView {
    public static let rowsMax = 5

    /// The most recent rowsMax answers (oldest-first in), most-recent-first out.
    public static func rows(_ answers: [RegionAnswer]) -> [RegionsRow] {
        answers.suffix(rowsMax).reversed().map { a in
            let named = a.regions.filter { $0 != "*" }
            return RegionsRow(target: a.target, name: a.name ?? "", regions: named, unscoped: a.regions.contains("*"),
                              declaresNothing: named.isEmpty, truncated: a.truncated)
        }
    }
}
