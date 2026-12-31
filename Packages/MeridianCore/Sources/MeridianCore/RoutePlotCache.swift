import CoreGraphics
import Foundation

/// Equatable ripple trigger for map route switches and exit-location updates.
public struct MapRipple: Equatable, Sendable {
    public let coord: GeoCoord
    public let startedAt: Date

    public init(coord: GeoCoord, startedAt: Date = .now) {
        self.coord = coord
        self.startedAt = startedAt
    }
}

/// Equatable geometry key capturing only inputs that affect `RoutePlot` layout,
/// great-circle paths, pin clustering, label collision avoidance, and the
/// active distance-badge width budget.
public struct RoutePlotKey: Equatable, Sendable {
    public struct NodeSignature: Equatable, Sendable {
        public let id: String
        public let location: GeoCoord?
        public let mapLabel: String
        public let region: Region
        public let placeSource: NodePlace.Source?
        public let hasVerifiedLocation: Bool
        public let isInformational: Bool

        public init(_ node: FlightNode) {
            self.id = node.id
            self.location = node.location
            self.mapLabel = node.mapLabel
            self.region = node.region
            self.placeSource = node.place?.source
            self.hasVerifiedLocation = node.hasVerifiedLocation
            self.isInformational = node.isInformational
        }
    }

    public let size: CGSize
    public let origin: OriginCity
    public let mode: RouteMode
    public let enabled: Bool
    public let selectedID: String?
    public let selectedNode: NodeSignature?
    public let resolvedMediaID: String?
    public let activeLatencyDigits: Int?
    public let nodes: [NodeSignature]

    public init(
        size: CGSize,
        nodes: [FlightNode],
        selected: FlightNode?,
        mode: RouteMode,
        enabled: Bool,
        mediaID: String?,
        origin: OriginCity
    ) {
        self.size = size
        self.origin = origin
        self.mode = mode
        self.enabled = enabled
        self.selectedID = selected?.id
        self.selectedNode = selected.map(NodeSignature.init)
        self.resolvedMediaID = Self.resolveMediaID(
            nodes: nodes,
            selected: selected,
            mode: mode,
            enabled: enabled,
            mediaID: mediaID
        )
        let flying = enabled && mode != .direct
        self.activeLatencyDigits = flying ? selected?.latency.map { String($0).count } : nil
        self.nodes = nodes.map(NodeSignature.init)
    }

    /// Resolves the secondary media route ID using the same eligibility rules as `RoutePlot`.
    public static func resolveMediaID(
        nodes: [FlightNode],
        selected: FlightNode?,
        mode: RouteMode,
        enabled: Bool,
        mediaID: String?
    ) -> String? {
        guard enabled, mode == .rule, let mediaID,
              let media = nodes.first(where: { $0.id == mediaID }),
              let mediaLocation = media.location else { return nil }
        guard let selectedLocation = selected?.location else { return media.id }
        var delta = abs(mediaLocation.lon - selectedLocation.lon).truncatingRemainder(dividingBy: 360)
        if delta > 180 { delta = 360 - delta }
        return delta <= 140 ? media.id : nil
    }
}

/// Main-actor reference cache box memoizing a synchronously built plot by `RoutePlotKey`
/// and issuing a monotonic revision token for O(1) child view diffing.
@MainActor
public final class RoutePlotCache<Plot> {
    public struct Entry {
        public let key: RoutePlotKey
        public let plot: Plot
        public let revision: UInt64
    }

    private var entry: Entry?
    private var nextRevision: UInt64 = 0
    public private(set) var buildCount: Int = 0

    public init() {}

    public func resolve(for key: RoutePlotKey, build: () -> Plot) -> Entry {
        if let entry, entry.key == key {
            return entry
        }
        nextRevision &+= 1
        buildCount += 1
        let built = Entry(key: key, plot: build(), revision: nextRevision)
        entry = built
        return built
    }
}

/// Equatable render key for `FlightStrokes` so pointer motion within the same
/// pin does not invalidate canvas drawing.
public struct FlightStrokesKey: Equatable, Sendable {
    public let plotRevision: UInt64
    public let hoveredID: String?
    public let dark: Bool

    public init(plotRevision: UInt64, hoveredID: String?, dark: Bool) {
        self.plotRevision = plotRevision
        self.hoveredID = hoveredID
        self.dark = dark
    }
}

/// Decouples hovered pin identity from raw pointer coordinates.
public struct MapHoverState: Equatable, Sendable {
    public var hoveredPinID: String?
    public var tooltipPoint: CGPoint?

    public init(hoveredPinID: String? = nil, tooltipPoint: CGPoint? = nil) {
        self.hoveredPinID = hoveredPinID
        self.tooltipPoint = tooltipPoint
    }

    public mutating func update(pinID: String?, point: CGPoint?) {
        if hoveredPinID != pinID { hoveredPinID = pinID }
        if tooltipPoint != point { tooltipPoint = point }
    }

    public mutating func clear() {
        if hoveredPinID != nil { hoveredPinID = nil }
        if tooltipPoint != nil { tooltipPoint = nil }
    }

    public func strokesKey(plotRevision: UInt64, previewID: String?, dark: Bool) -> FlightStrokesKey {
        FlightStrokesKey(plotRevision: plotRevision, hoveredID: hoveredPinID ?? previewID, dark: dark)
    }
}
