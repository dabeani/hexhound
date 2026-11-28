// What a repeater in range still has to be asked: its name (ANON_REQ_TYPE_OWNER) or its
// regions — Swift port of src/asknext.js. Both go through ONE queue and one per-encounter
// budget because the companion tracks a single pending anon request (each send clears the
// one before, MyMesh.cpp:1570) and the repeater's anon limiter is shared across types.

public enum AskNext {
    public struct AskCtx: Equatable, Sendable {
        public var regionsOn: Bool
        public var namesOn: Bool
        public var regionsAnswered: Set<String>
        /// Only pubkeys CoreScope answered for WITHOUT a name.
        public var nameWanted: Set<String>
        public var named: [String: String]
        public init(regionsOn: Bool, namesOn: Bool, regionsAnswered: Set<String>, nameWanted: Set<String>, named: [String: String]) {
            self.regionsOn = regionsOn; self.namesOn = namesOn; self.regionsAnswered = regionsAnswered
            self.nameWanted = nameWanted; self.named = named
        }
    }

    public enum AskKind: String, Sendable { case owner, regions }

    /// The name goes first: it is the rarer gap.
    public static func nextAskKind(_ ctx: AskCtx, _ target: String) -> AskKind? {
        if ctx.namesOn && ctx.nameWanted.contains(target) && ctx.named[target] == nil { return .owner }
        if ctx.regionsOn && !ctx.regionsAnswered.contains(target) { return .regions }
        return nil
    }

    /// The `answered` predicate for RegionSched: a target counts as answered once it owes nothing.
    public static func settled(_ ctx: AskCtx) -> (String) -> Bool {
        { nextAskKind(ctx, $0) == nil }
    }

    /// Takes a target out of the queue once its last owed answer is in.
    public static func settle(_ queue: inout [String], _ ctx: AskCtx, _ target: String) {
        if nextAskKind(ctx, target) != nil { return }
        if let i = queue.firstIndex(of: target) { queue.remove(at: i) }
    }
}
