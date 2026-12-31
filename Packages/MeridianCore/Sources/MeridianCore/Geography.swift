import CoreGraphics
import Foundation

public struct GeoCoord: Hashable, Codable, Sendable {
    public let lat: Double
    public let lon: Double
    public init(_ lat: Double, _ lon: Double) {
        self.lat = lat
        self.lon = lon
    }
    public static let shanghai = GeoCoord(31.23, 121.47)
}

public struct OriginCity: Hashable, Codable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let coord: GeoCoord
    public init(id: String, name: String, coord: GeoCoord) {
        self.id = id
        self.name = name
        self.coord = coord
    }
    public static let shanghai = Self(id:"shanghai", name:"上海", coord:.shanghai)
    public static let hefei = Self(id:"hefei", name:"合肥", coord:.init(31.87,117.28))
    public static let presets: [Self] = [
        .shanghai, .init(id:"beijing", name:"北京", coord:.init(39.90,116.40)),
        .init(id:"guangzhou", name:"广州", coord:.init(23.13,113.26)),
        .init(id:"shenzhen", name:"深圳", coord:.init(22.54,114.06)),
        .init(id:"hangzhou", name:"杭州", coord:.init(30.27,120.15)),
        .init(id:"chengdu", name:"成都", coord:.init(30.57,104.07)),
        .hefei,
        .init(id:"wuhan", name:"武汉", coord:.init(30.59,114.31)),
        .init(id:"nanjing", name:"南京", coord:.init(32.06,118.80)),
        .init(id:"chongqing", name:"重庆", coord:.init(29.56,106.55)),
        .init(id:"xian", name:"西安", coord:.init(34.34,108.94)),
        .init(id:"hongkong", name:"香港", coord:.init(22.32,114.17)),
        .init(id:"taipei", name:"台北", coord:.init(25.03,121.56)),
        .init(id:"singapore", name:"新加坡", coord:.init(1.35,103.82)),
        .init(id:"tokyo", name:"东京", coord:.init(35.68,139.69))
    ]
    public static func restored(from data: Data?) -> Self {
        guard let data, let city = try? JSONDecoder().decode(Self.self, from: data),
              city.isValid else { return .shanghai }
        return city
    }
    var isValid: Bool {
        !name.isEmpty && name.count <= 48 && !name.contains(where: \.isNewline) &&
        (-90...90).contains(coord.lat) && (-180...180).contains(coord.lon) &&
        (coord.lat != 0 || coord.lon != 0)
    }
}

public enum MapEdge: String, CaseIterable, Sendable, Identifiable {
    case left, right, top, bottom
    public var id: Self { self }
    public var arrow: String {
        switch self {
        case .left: "←"
        case .right: "→"
        case .top: "↑"
        case .bottom: "↓"
        }
    }
}

public struct MercatorViewport: Sendable {
    /// The raster and all overlay paths must use the same extent. Keep the
    /// Pacific framing for ordinary routes, expanding it for east-coast arcs
    /// whose northernmost point can be thousands of km beyond either end.
    public struct Extent: Hashable, Sendable {
        fileprivate var west = 93.0
        fileprivate var east = 254.0
        fileprivate var north = mercY(55)
        fileprivate var south = mercY(-6)

        public private(set) var origin: OriginCity

        public init(destinations: [GeoCoord] = [], flyingTo: [GeoCoord] = [], origin: OriginCity = .shanghai) {
            self.origin = origin
            let start = origin.coord
            let focus = flyingTo.first.map { Self.longitude($0.lon, near:start.lon) } ?? start.lon
            if (92...160).contains(start.lon) && (85...300).contains(focus) {
                for pin in destinations {
                    let lon = Self.longitude(pin.lon, near: start.lon)
                    guard (92...297).contains(lon) && (-40...55).contains(pin.lat) else { continue }
                    include(pin)
                }
            } else {
                // Reframe the active corridor, not the union of Europe and
                // all Pacific alternatives. Distant pins get an edge control.
                let span = flyingTo.isEmpty ? 72.0 : 24.0
                west = start.lon - span
                east = start.lon + span
                north = mercY(start.lat) + 0.38
                south = mercY(start.lat) - 0.38
            }
            include(start)
            for city in Set(flyingTo) {
                for point in GreatCircle(from:start, to:city, steps:72).points { include(point) }
            }
        }

        fileprivate static func longitude(_ value: Double, near reference: Double) -> Double {
            let delta = value - reference
            if delta < -180 { return value + 360 }
            if delta > 180 { return value - 360 }
            return value
        }

        /// Coastline and dot rasters depend on the bounds alone. Only the
        /// latency rings require the precise origin within unchanged bounds.
        public func rasterExtent(rings: Bool) -> Self {
            var value = self
            if !rings { value.origin = .shanghai }
            return value
        }

        private mutating func include(_ coordinate: GeoCoord) {
            let x = Self.longitude(coordinate.lon, near:origin.coord.lon)
            let y = mercY(coordinate.lat)
            west = min(west, floor(x - 10))
            east = max(east, ceil(x + 12))
            north = max(north, y + 0.095)
            south = min(south, y - 0.11)
        }
    }

    public struct Stage: Hashable, Sendable {
        public let left: Double
        public let right: Double
        public let top: Double
        public let bottom: Double

        public init(left: Double, right: Double, top: Double = 56, bottom: Double = 104) {
            self.left = left
            self.right = right
            self.top = top
            self.bottom = bottom
        }

        public static func spatial(for size: CGSize) -> Self {
            let leftReserve: Double = size.width >= 1040 ? 422 : (size.width >= 780 ? 392 : 0)
            let bottomReserve: Double = size.height >= 560 ? 104 : 60
            return Self(left: leftReserve, right: 20, top: 56, bottom: bottomReserve)
        }
    }

    public let size: CGSize
    public let scale: Double
    public let leftInset: Double
    public let topInset: Double
    public let availableWidth: Double
    public let bottomLimit: Double
    public let origin: OriginCity
    private let offX: Double
    private let offY: Double
    private let west: Double
    private let north: Double

    public init(size: CGSize, extent: Extent = Extent(), stage: Stage? = nil) {
        self.size = size
        origin = extent.origin
        let minX = stage?.left ?? 0
        let rightReserve = stage?.right ?? (size.width >= 780 ? 292 : 0)
        let maxX = max(minX + 1, size.width - rightReserve)
        let clearWidth = max(1, maxX - minX)
        let minY = stage?.top ?? 46
        let bottomReserve = stage?.bottom ?? 50
        let maxY = max(minY + 150, size.height - bottomReserve)
        let clearHeight = max(150, maxY - minY)

        leftInset = minX
        topInset = minY
        availableWidth = maxX
        bottomLimit = maxY

        west = extent.west * .pi / 180
        north = extent.north
        let height = north - extent.south
        let span = (extent.east - extent.west) * .pi / 180
        scale = min(clearWidth / span, clearHeight / height)
        offX = minX + (clearWidth - span * scale) * 0.50
        offY = minY + (clearHeight - height * scale) * (stage == nil ? 0.52 : 0.48)
    }

    public static func mercY(_ lat: Double) -> Double {
        log(tan(.pi / 4 + min(82, max(-82, lat)) * .pi / 360))
    }

    public func project(_ coordinate: GeoCoord) -> CGPoint {
        project(latitude: coordinate.lat, unwrappedLongitude: Extent.longitude(coordinate.lon, near:origin.coord.lon))
    }

    public func edge(for point: CGPoint) -> MapEdge? {
        let left = (leftInset + 7) - point.x, right = point.x - (availableWidth - 7)
        let above = (topInset + 5) - point.y, below = point.y - (bottomLimit - 4)
        // Near a corner, choose the edge first crossed from the map centre.
        // Sydney is south of the European corridor even when it is also a
        // few pixels to its right.
        let horizontal = max(left, right) / max(1, availableWidth - leftInset - 14)
        let vertical = max(above, below) / max(1, bottomLimit - topInset - 9)
        if vertical > horizontal, above > 0 || below >= 0 { return above > below ? .top : .bottom }
        if left > 0 || right >= 0 { return left > right ? .left : .right }
        if above > 0 || below >= 0 { return above > below ? .top : .bottom }
        return nil
    }

    /// Keep the mileage and RTT clear of the active arc, including routes
    /// that run predominantly north–south. Never cover a city to fit a badge.
    public func distanceBadge(near mid: CGPoint, arc: [CGPoint], width: CGFloat,
                              avoiding obstacles: [CGRect]) -> CGRect? {
        let half = max(36, width / 2)
        let bounds = CGRect(
            x: leftInset + 8,
            y: topInset + 6,
            width: availableWidth - leftInset - 16,
            height: bottomLimit - topInset - 10
        )
        guard bounds.width >= half * 2, bounds.height >= 28 else { return nil }
        let y = mid.y < (topInset + 32) ? 24.0 : -22.0
        let offsets: [(CGFloat, CGFloat)] = [
            (0, y), (0, -y), (0, 42), (0, -42),
            (half + 20, 0), (-half - 20, 0),
            (half + 20, 30), (-half - 20, 30), (half + 20, -30), (-half - 20, -30)
        ]
        for (dx, dy) in offsets {
            let x = min(bounds.maxX - half, max(bounds.minX + half, mid.x + dx))
            let y = min(bounds.maxY - 14, max(bounds.minY + 14, mid.y + dy))
            let rect = CGRect(x:x - half, y:y - 14, width:half * 2, height:28)
            if !obstacles.contains(where:rect.intersects) && !arc.contains(where:rect.contains) {
                return rect
            }
        }
        return nil
    }

    /// Each polygon must be translated as a whole. Wrapping individual points
    /// would draw a line through the Pacific where a ring crosses Greenwich.
    public func project(latitude: Double, unwrappedLongitude: Double) -> CGPoint {
        CGPoint(x: offX + (unwrappedLongitude * .pi / 180 - west) * scale,
                y: offY + (north - Self.mercY(latitude)) * scale)
    }
}

public extension MercatorViewport {
    /// Projects each land ring once and builds the land fill, optional
    /// continental shelf, and coastline paths from the shared projected points.
    func landPaths(
        for rings: [[GeoCoord]],
        size: CGSize? = nil,
        includeShelf: Bool
    ) throws -> (fill: CGPath, shelf: CGPath?, coastline: CGPath) {
        try landPaths(for: rings, size: size ?? self.size, includeShelf: includeShelf) { coord in
            project(latitude: coord.lat, unwrappedLongitude: coord.lon)
        }
    }

    /// Projects open polylines (such as administrative boundaries) without
    /// size culling or seam splitting.
    func polylinePath(
        for lines: [[GeoCoord]],
        size: CGSize? = nil
    ) throws -> CGPath {
        try polylinePath(for: lines, size: size ?? self.size) { coord in
            project(latitude: coord.lat, unwrappedLongitude: coord.lon)
        }
    }
}

extension MercatorViewport {
    func landPaths(
        for rings: [[GeoCoord]],
        size: CGSize,
        includeShelf: Bool,
        project: (GeoCoord) -> CGPoint
    ) throws -> (fill: CGPath, shelf: CGPath?, coastline: CGPath) {
        let fill = CGMutablePath()
        let shelf: CGMutablePath? = includeShelf ? CGMutablePath() : nil
        let coastline = CGMutablePath()
        let bounds = CGRect(origin: .zero, size: size).insetBy(dx: -9, dy: -9)
        let circumference = .pi * 2 * scale
        for (i, ring) in rings.enumerated() where ring.count > 1 {
            if i.isMultiple(of: 32) { try Task.checkCancellation() }
            let points = ring.map(project)
            var rect = CGRect.null
            for p in points {
                rect = rect.union(CGRect(x: p.x, y: p.y, width: 0.001, height: 0.001))
            }
            guard rect.minY < bounds.maxY && rect.maxY > bounds.minY else { continue }
            let extent = max(rect.width, rect.height)
            // Let small reefs keep their own fine outline without magnifying them
            // into disconnected 13 pt circles when drawing the continental shelf.
            if extent < 0.48 { continue }
            let start = Int(ceil((bounds.minX - rect.maxX) / circumference))
            let end = Int(floor((bounds.maxX - rect.minX) / circumference))
            if end < start { continue }
            let fillSubpath = Self.subpath(for: ring, points: points, closed: true, seamFree: false, threshold: 0.55)
            let coastlineSubpath = Self.subpath(for: ring, points: points, closed: false, seamFree: true, threshold: 0.55)
            let shelfSubpath = (includeShelf && extent >= 2.7)
                ? Self.subpath(for: ring, points: points, closed: false, seamFree: true, threshold: 1.7)
                : nil
            // The data includes both east and west halves of the antimeridian.
            for copy in start...end {
                let transform = CGAffineTransform(translationX: Double(copy) * circumference, y: 0)
                fill.addPath(fillSubpath, transform: transform)
                coastline.addPath(coastlineSubpath, transform: transform)
                if let shelfSubpath {
                    shelf?.addPath(shelfSubpath, transform: transform)
                }
            }
        }
        return (fill: fill, shelf: shelf, coastline: coastline)
    }

    func polylinePath(
        for lines: [[GeoCoord]],
        size: CGSize,
        project: (GeoCoord) -> CGPoint
    ) throws -> CGPath {
        let result = CGMutablePath()
        let bounds = CGRect(origin: .zero, size: size).insetBy(dx: -9, dy: -9)
        let circumference = .pi * 2 * scale
        for (i, line) in lines.enumerated() where line.count > 1 {
            if i.isMultiple(of: 32) { try Task.checkCancellation() }
            let points = line.map(project)
            var rect = CGRect.null
            for p in points {
                rect = rect.union(CGRect(x: p.x, y: p.y, width: 0.001, height: 0.001))
            }
            guard rect.minY < bounds.maxY && rect.maxY > bounds.minY else { continue }
            let start = Int(ceil((bounds.minX - rect.maxX) / circumference))
            let end = Int(floor((bounds.maxX - rect.minX) / circumference))
            if end < start { continue }
            let lineSubpath = Self.subpath(for: line, points: points, closed: false, seamFree: false, threshold: 0.55)
            for copy in start...end {
                let transform = CGAffineTransform(translationX: Double(copy) * circumference, y: 0)
                result.addPath(lineSubpath, transform: transform)
            }
        }
        return result
    }

    private static func isMapSeam(_ a: GeoCoord, _ b: GeoCoord) -> Bool {
        (abs(a.lon) > 179.96 && abs(b.lon) > 179.96 && a.lon * b.lon > 0) ||
        (abs(a.lat) > 89.8 && abs(b.lat) > 89.8)
    }

    private static func subpath(
        for line: [GeoCoord],
        points: [CGPoint],
        closed: Bool,
        seamFree: Bool,
        threshold: CGFloat
    ) -> CGPath {
        let path = CGMutablePath()
        var previous = points[0]
        var prevVertex = line[0]
        path.move(to: previous)
        for index in 1..<points.count {
            let p = points[index]
            let v = line[index]
            if seamFree && isMapSeam(prevVertex, v) {
                path.move(to: p)
                previous = p
                prevVertex = v
                continue
            }
            if index + 1 < points.count && abs(p.x - previous.x) + abs(p.y - previous.y) < threshold {
                continue
            }
            path.addLine(to: p)
            previous = p
            prevVertex = v
        }
        if closed {
            path.closeSubpath()
        } else if seamFree, let firstV = line.first, let firstP = points.first, !isMapSeam(prevVertex, firstV) {
            path.addLine(to: firstP)
        }
        return path
    }
}

public struct GreatCircle: Sendable {
    public let points: [GeoCoord]
    public let km: Int

    public init(from a: GeoCoord, to b: GeoCoord, steps: Int = 64) {
        let n = max(1, steps)
        let p1 = a.lat * .pi / 180, l1 = a.lon * .pi / 180
        let p2 = b.lat * .pi / 180, l2 = b.lon * .pi / 180
        let first = SIMD3(cos(p1)*cos(l1), cos(p1)*sin(l1), sin(p1))
        let last = SIMD3(cos(p2)*cos(l2), cos(p2)*sin(l2), sin(p2))
        let dot = min(1, max(-1, (first * last).sum()))
        let omega = acos(dot)
        km = Int((omega * 6371).rounded())
        let normal = last - first * dot
        let length = sqrt((normal * normal).sum())
        let tangent = length > 1e-12 ? normal / length : SIMD3(-sin(l1), cos(l1), 0)
        points = (0...n).map { index in
            if index == 0 { return a }
            if index == n { return b }
            let angle = Double(index) / Double(n) * omega
            let v = first * cos(angle) + tangent * sin(angle)
            return GeoCoord(atan2(v.z, hypot(v.x, v.y)) * 180 / .pi, atan2(v.y, v.x) * 180 / .pi)
        }
    }
}
