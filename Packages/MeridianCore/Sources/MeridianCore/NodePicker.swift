import Foundation

/// Both lists store exact selector keys. Display titles and exit IPs may change
/// or collide, even within the same subscription.
public struct NodeHistory {
    public private(set) var favorites: Set<String>
    public private(set) var recent: [String]
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        favorites = Set(defaults.stringArray(forKey:"favoriteNodeIDs") ?? [])
        var seen = Set<String>()
        recent = Array((defaults.stringArray(forKey:"recentNodeIDs") ?? [])
            .filter { seen.insert($0).inserted }.prefix(10))
    }

    public mutating func toggle(_ id: String) {
        if !favorites.insert(id).inserted { favorites.remove(id) }
        defaults.set(favorites.sorted(),forKey:"favoriteNodeIDs")
    }

    public mutating func recordSelection(_ id: String) {
        guard recent.first != id else { return }
        recent = [id] + recent.filter { $0 != id }.prefix(9)
        defaults.set(recent,forKey:"recentNodeIDs")
    }

    /// Apply the region filter before ranking. Equal ranks retain the order
    /// of the policy group, independent of the most recent UI interactions.
    public func alternatives(in nodes: [FlightNode], active: String?, region: Region,
                             retry: String?) -> [FlightNode] {
        let recentRank = Dictionary(
            recent.enumerated().map { ($1, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        func rank(_ node: FlightNode) -> (Int, Int) {
            if node.id == retry && node.needsExitRetry && !node.hasVerifiedLocation { return (0, 0) }
            if favorites.contains(node.id) { return (1, 0) }
            if let index = recentRank[node.id] { return (2, index) }
            return (3, node.latencyRank)
        }
        return nodes.filter { $0.id != active && (region == .all || $0.region == region) }
            .sorted { rank($0) < rank($1) }
    }
}

private extension FlightNode {
    var latencyRank: Int {
        if latencyFailed { return .max }
        return latency ?? Int.max - 1
    }
}

/// Transliteration is shared by the node picker and Spotlight. Reuse the
/// spelling across keystrokes and latency refreshes, even for large groups.
public final class NodeSearchIndex {
    private struct CacheKey: Hashable {
        let id: String
        let transport: String
        let region: Region
        let placeLabel: String
    }

    private var spellings = [String:String]()
    private var entries = [CacheKey:String]()

    private static let polyphones: [(String, String)] = [
        ("重庆", "chongqing cq"),
        ("长沙", "changsha cs"),
        ("厦门", "xiamen xm")
    ]

    public init() {}

    public func reset() {
        spellings.removeAll()
        entries.removeAll()
    }

    private static func fold(_ value: String) -> String {
        value.folding(options:[.caseInsensitive,.diacriticInsensitive,.widthInsensitive],
                      locale:Locale(identifier:"en_US_POSIX"))
    }

    private func terms(_ text: String) -> String {
        if text.isEmpty { return "" }
        if let cached = spellings[text] { return cached }
        let base = Self.fold(text)
        var result = base
        if !text.unicodeScalars.allSatisfy(\.isASCII),
           let latin = text.applyingTransform(.toLatin,reverse:false) {
            let words = Self.fold(latin).split(whereSeparator:{ !$0.isLetter && !$0.isNumber })
            result += " " + words.joined() + " " + String(words.compactMap(\.first))
            for (hanzi, extra) in Self.polyphones where text.contains(hanzi) {
                result += " " + extra
            }
        }
        spellings[text] = result
        return result
    }

    public static func tokens(_ query: String) -> [String] {
        fold(query).split(whereSeparator:\.isWhitespace).map(String.init)
    }

    public func matches(_ node: FlightNode, tokens: [String]) -> Bool {
        guard !tokens.isEmpty else { return true }
        let region = node.region
        let place = node.place?.label ?? ""
        let key = CacheKey(id: node.id, transport: node.transport, region: region, placeLabel: place)
        let corpus: String
        if let existing = entries[key] {
            corpus = existing
        } else {
            let joined = [
                terms(node.name),
                terms(node.displayTitle),
                Self.fold(node.transport),
                Self.fold(node.protocolLabel),
                region.rawValue,
                terms(region.label),
                Self.fold(region.englishName),
                terms(place)
            ].joined(separator: "\n")
            entries[key] = joined
            corpus = joined
        }
        return tokens.allSatisfy { corpus.contains($0) }
    }
}

public struct NodeFilter: Hashable {
    public enum Scope: Hashable { case region(Region), favorites }
    public enum Order: String, CaseIterable { case subscription = "订阅顺序", latency = "延迟优先" }
    public var query = ""
    public var scope = Scope.region(.all)
    public var order = Order.subscription
    public var hideFailed = false
    public init() {}

    public func results(in nodes: [FlightNode], favorites: Set<String>, index: NodeSearchIndex) -> [FlightNode] {
        let tokens = NodeSearchIndex.tokens(query)
        let matches = nodes.filter { node in
            if hideFailed && node.latencyFailed { return false }
            switch scope {
            case .favorites: guard favorites.contains(node.id) else { return false }
            case .region(let area): guard area == .all || area == node.region else { return false }
            }
            return index.matches(node,tokens:tokens)
        }
        return order == .latency ? matches.sorted { $0.latencyRank < $1.latencyRank } : matches
    }

    /// Revealing a filtered-out selection should always succeed and retain the
    /// user's preferred ordering.
    public mutating func clearConstraints() {
        query = ""
        scope = .region(.all)
        hideFailed = false
    }
}

public enum SpotlightRanking {
    public static let emptyQueryPinnedNodeLimit = 6

    public static func rankedNodes(
        in pool: [FlightNode],
        favorites: Set<String>,
        recent: [String],
        activeID: String?
    ) -> [FlightNode] {
        let recentRank = Dictionary(
            recent.enumerated().map { ($1, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        func tier(_ node: FlightNode) -> (Int, Int) {
            if favorites.contains(node.id) { return (0, node.latency ?? Int.max - 1) }
            if let r = recentRank[node.id] { return (1, r) }
            if node.id == activeID { return (2, 0) }
            if node.latencyFailed { return (4, Int.max) }
            return (3, node.latency ?? Int.max - 1)
        }
        return pool.filter { !$0.isInformational }.sorted { a, b in
            let ta = tier(a), tb = tier(b)
            return ta.0 != tb.0 ? ta.0 < tb.0 : ta.1 < tb.1
        }
    }

    public static func filteredNodes(
        in pool: [FlightNode],
        query: String,
        canRoute: Bool,
        favorites: Set<String>,
        recent: [String],
        activeID: String?,
        index: NodeSearchIndex
    ) -> [FlightNode] {
        guard canRoute else { return [] }
        let ranked = rankedNodes(in: pool, favorites: favorites, recent: recent, activeID: activeID)
        let tokens = NodeSearchIndex.tokens(query)
        guard !tokens.isEmpty else { return ranked }
        return ranked.filter { index.matches($0, tokens: tokens) }
    }

    public static func arrange<Option>(
        query: String,
        leadingCommands: [Option],
        nodeOptions: [Option],
        trailingCommands: [Option],
        matchesCommand: (Option, [String]) -> Bool
    ) -> [Option] {
        let trimmed = query.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            let pinnedCount = min(emptyQueryPinnedNodeLimit, nodeOptions.count)
            return leadingCommands
                + Array(nodeOptions.prefix(pinnedCount))
                + trailingCommands
                + Array(nodeOptions.dropFirst(pinnedCount))
        }
        let tokens = NodeSearchIndex.tokens(query)
        let filteredCommands = (leadingCommands + trailingCommands).filter { matchesCommand($0, tokens) }
        return nodeOptions + filteredCommands
    }
}

public struct SplitRoleBadge: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case developer
        case media
        case ai
        case general
    }

    public let label: String
    public let kind: Kind

    public init(label: String, kind: Kind) {
        self.label = label
        self.kind = kind
    }

    /// Computes a node-ID-to-badge map once per `groups`, `primaryGroup`, and `mode` change.
    /// The first matching non-primary, non-`GLOBAL` group in `groups` wins.
    public static func map(
        groups: [FlightGroup],
        primaryGroup: String,
        mode: RouteMode
    ) -> [String: SplitRoleBadge] {
        guard mode == .rule else { return [:] }
        var result = [String: SplitRoleBadge]()
        for group in groups {
            guard group.name != primaryGroup,
                  group.name != "GLOBAL",
                  let selected = group.selected,
                  result[selected] == nil else {
                continue
            }
            let lower = group.name.lowercased()
            if lower.contains("github") || lower.contains("dev") {
                result[selected] = SplitRoleBadge(label: "GitHub 分流执飞中", kind: .developer)
            } else if group.name.contains("流媒体") || lower.contains("youtube") || lower.contains("video") || lower.contains("media") || lower.contains("netflix") {
                result[selected] = SplitRoleBadge(label: "\(group.name)执飞中", kind: .media)
            } else if lower.contains("ai") || lower.contains("openai") || lower.contains("claude") {
                result[selected] = SplitRoleBadge(label: "AI 专线分流执飞中", kind: .ai)
            } else {
                result[selected] = SplitRoleBadge(label: "\(group.name) 分流中", kind: .general)
            }
        }
        return result
    }
}

/// Caches derived node lookup indices and collections for `@MainActor` UI stores.
/// Callers must invoke the matching `invalidate*` hook whenever underlying inputs mutate.
public final class DerivedNodeCache {
    private var cachedNodeIndex: [String: FlightNode]?
    private var cachedPool: [FlightNode]?
    private var cachedAlternatives: [FlightNode]?
    private var cachedMenuAlternatives: [FlightNode]?
    private var cachedAreaCounts: [Region: Int]?
    private var cachedAreas: Set<Region>?
    private var cachedSplitRoles: [String: SplitRoleBadge]?

    public private(set) var nodeIndexBuildCount = 0

    public init() {}

    public func invalidateNodes() {
        cachedNodeIndex = nil
        cachedPool = nil
        cachedAlternatives = nil
        cachedMenuAlternatives = nil
        cachedAreaCounts = nil
        cachedAreas = nil
    }

    public func invalidateGroups() {
        cachedPool = nil
        cachedAlternatives = nil
        cachedMenuAlternatives = nil
        cachedAreaCounts = nil
        cachedAreas = nil
        cachedSplitRoles = nil
    }

    public func invalidatePrimaryGroup() {
        cachedPool = nil
        cachedAlternatives = nil
        cachedMenuAlternatives = nil
        cachedAreaCounts = nil
        cachedAreas = nil
        cachedSplitRoles = nil
    }

    public func invalidateSource() {
        cachedPool = nil
        cachedAlternatives = nil
        cachedMenuAlternatives = nil
        cachedAreaCounts = nil
        cachedAreas = nil
    }

    public func invalidateAreaCounts() {
        cachedAreaCounts = nil
        cachedAreas = nil
    }

    public func invalidateAlternatives() {
        cachedAlternatives = nil
        cachedMenuAlternatives = nil
    }

    public func invalidateRegionAlternatives() {
        cachedAlternatives = nil
    }

    public func invalidateSplitRoles() {
        cachedSplitRoles = nil
    }

    public func nodeIndex(for nodes: [FlightNode]) -> [String: FlightNode] {
        if let cached = cachedNodeIndex {
            return cached
        }
        nodeIndexBuildCount += 1
        let index = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        cachedNodeIndex = index
        return index
    }

    public func members(in group: FlightGroup?, nodes: [FlightNode], demo: Bool) -> [FlightNode] {
        guard let group else { return demo ? nodes : [] }
        let index = nodeIndex(for: nodes)
        return group.members.compactMap { index[$0] }
    }

    public func pool(
        nodes: [FlightNode],
        groups: [FlightGroup],
        primaryGroup: String,
        demo: Bool
    ) -> [FlightNode] {
        if let cached = cachedPool {
            return cached
        }
        let primary = groups.first { $0.name == primaryGroup }
        let result = members(in: primary, nodes: nodes, demo: demo)
        cachedPool = result
        return result
    }

    public func alternatives(
        nodes: [FlightNode],
        groups: [FlightGroup],
        primaryGroup: String,
        demo: Bool,
        history: NodeHistory,
        activeID: String?,
        region: Region,
        retryID: String?
    ) -> [FlightNode] {
        if let cached = cachedAlternatives {
            return cached
        }
        let currentPool = pool(nodes: nodes, groups: groups, primaryGroup: primaryGroup, demo: demo)
        let result = history.alternatives(in: currentPool, active: activeID, region: region, retry: retryID)
        cachedAlternatives = result
        return result
    }

    public func menuAlternatives(
        nodes: [FlightNode],
        groups: [FlightGroup],
        primaryGroup: String,
        demo: Bool,
        history: NodeHistory,
        activeID: String?,
        retryID: String?
    ) -> [FlightNode] {
        if let cached = cachedMenuAlternatives {
            return cached
        }
        let currentPool = pool(nodes: nodes, groups: groups, primaryGroup: primaryGroup, demo: demo)
        let result = history.alternatives(in: currentPool, active: activeID, region: .all, retry: retryID)
        cachedMenuAlternatives = result
        return result
    }

    public func areaCounts(
        nodes: [FlightNode],
        groups: [FlightGroup],
        primaryGroup: String,
        demo: Bool,
        sampleProfile: Int,
        demoCounts: [Region: Int]
    ) -> [Region: Int] {
        if let cached = cachedAreaCounts {
            return cached
        }
        let result: [Region: Int]
        if demo {
            result = sampleProfile == 0 ? demoCounts : [.all: 12, .jp: 12]
        } else {
            let list = pool(nodes: nodes, groups: groups, primaryGroup: primaryGroup, demo: false)
            result = list.reduce(into: [Region.all: list.count]) { $0[$1.region, default: 0] += 1 }
        }
        cachedAreaCounts = result
        return result
    }

    public func areas(
        nodes: [FlightNode],
        groups: [FlightGroup],
        primaryGroup: String,
        demo: Bool,
        sampleProfile: Int,
        demoCounts: [Region: Int]
    ) -> Set<Region> {
        if let cached = cachedAreas {
            return cached
        }
        let counts = areaCounts(
            nodes: nodes,
            groups: groups,
            primaryGroup: primaryGroup,
            demo: demo,
            sampleProfile: sampleProfile,
            demoCounts: demoCounts
        )
        let result = Set(counts.keys)
        cachedAreas = result
        return result
    }

    public func splitRoles(
        groups: [FlightGroup],
        primaryGroup: String,
        mode: RouteMode
    ) -> [String: SplitRoleBadge] {
        if let cached = cachedSplitRoles {
            return cached
        }
        let result = SplitRoleBadge.map(groups: groups, primaryGroup: primaryGroup, mode: mode)
        cachedSplitRoles = result
        return result
    }
}
