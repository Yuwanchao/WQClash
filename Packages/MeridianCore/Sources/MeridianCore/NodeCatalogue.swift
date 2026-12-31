import Foundation

/// A snapshot of Mihomo's proxy graph. Member lists are flattened for the map
/// while the original paths are kept for verified writes to nested selectors.
public struct NodeCatalogue: Sendable {
    public let nodes: [FlightNode]
    public let groups: [FlightGroup]
    public let directSelections: [String:String]
    private let values: [String:RemoteProxy]

    init(_ values: [String:RemoteProxy]) {
        self.init(values) { NodeGeography.classify(name: $0, type: $1) }
    }

    init(_ values: [String:RemoteProxy],
         metadata: (String, String) -> NodeGeography.Metadata) {
        self.values = values
        var rawChoices = [String:String]()
        for (name, proxy) in values where Self.manual(proxy) && proxy.hidden != true {
            if let now = proxy.now, proxy.all?.contains(now) == true {
                rawChoices[name] = now
            }
        }
        self.directSelections = rawChoices
        let omitted: Set<String> = ["direct", "reject", "rejectdrop", "pass", "passrule", "compatible", "dns", "reject-drop"]
        let leaves = values.keys.filter { name in
            guard let value = values[name], value.all == nil else { return false }
            return !omitted.contains(value.type.lowercased()) && value.hidden != true
        }
        let ids = Set(leaves)
        nodes = leaves.sorted().compactMap { name in
            guard let info = values[name] else { return nil }
            let resolved = metadata(name, info.type)
            var node = FlightNode(name: name, transport: info.type, latency: info.delay, metadata: resolved)
            node.latencyFailed = info.history?.last?.delay == 0
            return node
        }
        let names = values.keys.filter { values[$0]?.all != nil && values[$0]?.hidden != true }.sorted { a,b in
            if (a == "GLOBAL") != (b == "GLOBAL") { return b == "GLOBAL" }
            let ax = Self.manual(values[a]), bx = Self.manual(values[b])
            return ax == bx ? a < b : ax
        }
        groups = names.compactMap { name in
            let automatic = !Self.manual(values[name])
            var seen: Set<String> = [name]
            var pending = Array((values[name]?.all ?? []).reversed())
            var members: [String] = []
            while let next = pending.popLast() {
                guard seen.insert(next).inserted else { continue }
                if ids.contains(next) { members.append(next) }
                else if let inner = values[next]?.all {
                    if automatic || Self.manual(values[next]) { pending.append(contentsOf:inner.reversed()) }
                    else if let now = values[next]?.now { pending.append(now) }
                }
            }
            guard !members.isEmpty else { return nil }
            let selected = Self.follow(name, in:values)
            return FlightGroup(name, selected:selected.flatMap { ids.contains($0) ? $0 : nil },
                               members: members, automatic:automatic)
        }
    }

    private static func manual(_ value: RemoteProxy?) -> Bool {
        value?.type.lowercased() == "selector"
    }

    private static func follow(_ root: String, in values: [String:RemoteProxy]) -> String? {
        var seen: Set<String> = []
        var current = root
        while seen.insert(current).inserted, let value = values[current] {
            if value.all == nil { return current }
            guard let next = value.now else { return nil }
            current = next
        }
        return nil
    }

    public func selected(in group: String) -> String? {
        groups.first { $0.name == group }?.selected
    }

    public func primary(mode: RouteMode, rules: [Policy]) -> String {
        if mode == .global, groups.contains(where: { $0.name == "GLOBAL" }) { return "GLOBAL" }
        let normal = groups.filter { $0.name != "GLOBAL" }
        let targets = Set(normal.map(\.name))
        if let rule = rules.last(where: { ["MATCH","FINAL"].contains($0.type.uppercased()) && targets.contains($0.target) }) {
            return rule.target
        }
        if let first = rules.first(where: { targets.contains($0.target) }) { return first.target }
        return (normal.first ?? groups.first)?.name ?? ""
    }

    /// Find the shortest selectable path. An automatic group can only be
    /// entered at its current child. Cycles and stale names cannot loop.
    func route(to node: String, in group: String) -> [(String,String)]? {
        guard let root = groups.first(where:{ $0.name == group }),
              !root.automatic, root.members.contains(node) else { return nil }
        var seen: Set<String> = [group]
        var queue = [(group, [(String,String)]())]
        var i = 0
        while i < queue.count {
            let (name, path) = queue[i]
            i += 1
            guard let current = values[name] else { continue }
            let writable = Self.manual(current)
            let children = writable ? (current.all ?? []) : [current.now].compactMap { $0 }
            for next in children where seen.insert(next).inserted {
                let nextPath = writable && next != current.now ? path + [(name,next)] : path
                if next == node { return nextPath }
                if values[next]?.all != nil { queue.append((next,nextPath)) }
            }
        }
        return nil
    }
}
