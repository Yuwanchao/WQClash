import CoreGraphics
import Foundation

/// A projection of one map marker, in subscription order. Neither a display
/// name nor an IP-derived location is a key for selecting a proxy.
public struct RouteSelection: Sendable {
    public struct Row: Sendable, Identifiable {
        public let node: FlightNode
        public let label: String
        public let isCurrent: Bool
        public let ordinal: Int?
        public var id: String { node.id }
    }

    public let title: String
    public let count: Int
    public let rows: [Row]

    public init?(members: [FlightNode], selectedID: String) {
        let ordered = Self.choices(members: members, selectedID: selectedID)
        guard let index = ordered.firstIndex(where: \.isCurrent),
              let location = ordered[index].node.place, location.source != .sample else { return nil }
        let current = ordered[index].node
        let sameCity = members.allSatisfy { $0.mapLabel == current.mapLabel }
        let commonRegion = members.allSatisfy { $0.region == current.region } && current.region != .other
        let place = sameCity || !commonRegion ? current.mapLabel : current.region.label
        switch location.source {
        case .estimated: title = "预估 · " + place
        case .previous: title = "上次 · " + place
        default: title = place
        }
        count = ordered.count
        rows = index < 3 ? Array(ordered.prefix(3)) :
            Array(ordered.prefix(2)) + ordered.filter(\.isCurrent)
    }

    private struct Prefix: Hashable {
        let city: String
        let region: Region
        let title: String

        init?(_ node: FlightNode) {
            guard let place = node.place else { return nil }
            city = place.label
            region = node.region
            title = node.displayTitle
        }
    }

    public static func currentLabel(for node: FlightNode, in _: [FlightNode]) -> String {
        node.displayTitle
    }

    public static func stripLabel(for node: FlightNode, in pool: [FlightNode], compact _: Bool) -> String {
        guard let key = Prefix(node) else { return node.stripLabel }
        let local = pool.filter { Prefix($0) == key }
        guard local.count > 1, let row = choices(members:local,selectedID:node.id).first(where:\.isCurrent)
            else { return node.stripLabel }
        return node.flag + " " + row.label
    }

    /// Number only same-city exact display-title collisions, in subscription
    /// order. When a full pool is provided, ordinals match the top FlightStrip.
    public static func choices(members: [FlightNode], selectedID: String?, in pool: [FlightNode]? = nil) -> [Row] {
        var seen = Set<String>()
        let unique = members.filter { seen.insert($0.id).inserted }
        let referenceSource = pool ?? unique
        var poolSeen = Set<String>()
        let uniquePool = referenceSource.filter { poolSeen.insert($0.id).inserted }
        let poolKeys = uniquePool.map(Prefix.init)
        var counts = [Prefix:Int]()
        for case let key? in poolKeys { counts[key,default:0] += 1 }
        var next = [Prefix:Int]()
        var ordinals = [String:Int]()
        for (node, key) in zip(uniquePool, poolKeys) {
            if let key, counts[key,default:0] > 1 {
                next[key,default:0] += 1
                ordinals[node.id] = next[key]
            }
        }
        return unique.map { node in
            let number = ordinals[node.id]
            let label = node.displayTitle + (number.map { " #\($0)" } ?? "")
            return Row(node:node,label:label,isCurrent:node.id == selectedID,ordinal:number)
        }
    }

    public static func pinLabel(for node: FlightNode) -> String? {
        // A route can advertise a different city from its observed exit.
        // The geographical label belongs to the pin, the title to the picker.
        node.place?.label
    }

    /// The title and row heights match the floating control. Keep the full
    /// control in the map's unobstructed rectangle, with a short leader.
    public static let rowHeight: CGFloat = 26
    public static let headerHeight: CGFloat = 24
    public static let inset: CGFloat = 6
    public var size: CGSize {
        CGSize(width: 216, height: Self.inset*2 + Self.headerHeight + CGFloat(rows.count)*Self.rowHeight)
    }

    public func frame(near pin: CGPoint, in viewport: MercatorViewport, avoiding obstacles: [CGRect],
                      route: [CGPoint]) -> CGRect {
        let minX = viewport.leftInset + 8
        let minY = viewport.topInset + 9
        let maxY = viewport.bottomLimit - 10
        let bounds = CGRect(
            x: minX,
            y: minY,
            width: max(1, viewport.availableWidth - 8 - minX),
            height: max(1, maxY - minY)
        )
        let w = size.width, h = size.height, gap: CGFloat = 15
        let left = pin.x - gap - w, right = pin.x + gap, below = pin.y + gap, above = pin.y - gap - h
        let x = pin.x - w/2, y = pin.y - h/2
        let options: [CGPoint] = [
            CGPoint(x:x,y:below), CGPoint(x:right,y:y), CGPoint(x:left,y:y), CGPoint(x:x,y:above),
            CGPoint(x:right,y:above+gap), CGPoint(x:left,y:above+gap),
            CGPoint(x:right,y:below-gap), CGPoint(x:left,y:below-gap),
            CGPoint(x:pin.x-24,y:below), CGPoint(x:pin.x-w+24,y:below),
            CGPoint(x:pin.x-24,y:above), CGPoint(x:pin.x-w+24,y:above)
        ]
        var best = CGRect.zero
        var lowest = Int.max
        for (rank, point) in options.enumerated() {
            let f = CGRect(x: min(max(bounds.minX,point.x),bounds.maxX-w).rounded(),
                           y: min(max(bounds.minY,point.y),bounds.maxY-h).rounded(), width:w,height:h)
            let margin = f.insetBy(dx:-4,dy:-4)
            var score = rank
            if f.insetBy(dx:-11,dy:-11).contains(pin) { score += 1_000_000 }
            for rect in obstacles where margin.intersects(rect) { score += 1_000 }
            for p in route where margin.contains(p) { score += 20 }
            if score < lowest { best = f; lowest = score }
            if score == 0 { break }
        }
        return best
    }
}
