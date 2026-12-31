import AppKit
import CoreText
import MeridianCore

enum MapLens: String, CaseIterable, Sendable {
    case coast = "晨昏航图", dots = "精密点阵", rtt = "延迟波纹"

    func title(dark: Bool) -> String {
        self == .coast ? (dark ? "午夜航图" : "晨昏航图") : rawValue
    }
}

struct MapKey: Hashable, Sendable {
    let width: Int
    let height: Int
    let density: Double
    let dark: Bool
    let increasedContrast: Bool
    let lens: MapLens
    let extent: MercatorViewport.Extent
    let stage: MercatorViewport.Stage
    init(size: CGSize, displayScale: CGFloat, dark: Bool, increasedContrast: Bool = false, lens: MapLens,
         extent: MercatorViewport.Extent, stage: MercatorViewport.Stage) {
        width = max(1, Int(size.width.rounded()))
        height = max(1, Int(size.height.rounded()))
        density = min(3, max(2, displayScale))
        self.dark = dark
        self.increasedContrast = increasedContrast
        self.lens = lens
        self.extent = extent.rasterExtent(rings: lens == .rtt)
        self.stage = stage
    }
    var size: CGSize { CGSize(width: width, height: height) }
}

private struct Geometry: Decodable {
    enum Keys: String, CodingKey { case type, coordinates }
    struct Vertex: Decodable {
        let latitude: Double
        let longitude: Double
        init(from decoder: Decoder) throws {
            var pair = try decoder.unkeyedContainer()
            longitude = try pair.decode(Double.self)
            latitude = try pair.decode(Double.self)
        }
    }
    struct Feature: Decodable { let geometry: Geometry }
    struct Collection: Decodable { let features: [Feature] }
    let paths: [[Vertex]]

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        switch try container.decode(String.self, forKey: .type) {
        case "LineString": paths = [try container.decode([Vertex].self, forKey: .coordinates)]
        case "Polygon", "MultiLineString": paths = try container.decode([[Vertex]].self, forKey: .coordinates)
        case "MultiPolygon": paths = try container.decode([[[Vertex]]].self, forKey: .coordinates).flatMap { $0 }
        default: throw CocoaError(.fileReadCorruptFile)
        }
    }

    static func load(_ name: String) throws -> [[Vertex]] {
        guard let url = Bundle.main.url(forResource: name, withExtension: "geojson") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try JSONDecoder().decode(Collection.self, from: Data(contentsOf: url, options: .mappedIfSafe))
            .features.flatMap(\.geometry.paths)
    }
}

/// Cache by projected bounds, appearance and size, independent of live telemetry.
actor BaseMapCache {
    static let shared = BaseMapCache()
    private var land: [[Geometry.Vertex]] = []
    private var boundaries: [[Geometry.Vertex]] = []
    private var images: [(MapKey, CGImage)] = []

    func image(for key: MapKey) throws -> CGImage {
        if let i = images.firstIndex(where: { $0.0 == key }) {
            let entry = images.remove(at: i)
            images.append(entry)
            return entry.1
        }
        if land.isEmpty { land = try Geometry.load("ne_50m_land") }
        if boundaries.isEmpty { boundaries = try Geometry.load("ne_50m_admin_0_boundary_lines_land") }
        try Task.checkCancellation()
        let renderer = try ChartRenderer(key: key)
        let image = try renderer.draw(land: land, boundaries: boundaries)
        try Task.checkCancellation()
        images.append((key,image))
        while images.count > 1 && (images.count > 7 || images.reduce(0, { $0 + $1.1.bytesPerRow * $1.1.height }) > 80_000_000) {
            images.removeFirst()
        }
        return image
    }
}

private struct ChartRenderer {
    let key: MapKey
    let viewport: MercatorViewport
    let context: CGContext
    let colorSpace: CGColorSpace
    let width: CGFloat
    let height: CGFloat
    var dark: Bool { key.dark }
    var increasedContrast: Bool { key.increasedContrast }
    var dots: Bool { key.lens == .dots }
    private var oceanHalo: CGColor { color(dark ? 0x0D1729 : 0xD9E5F1, 0.88) }

    init(key: MapKey) throws {
        self.key = key
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB) else { throw CocoaError(.fileReadUnknown) }
        colorSpace = cs
        viewport = MercatorViewport(size: key.size, extent: key.extent, stage: key.stage)
        width = key.size.width
        height = key.size.height
        let w = Int(width * key.density), h = Int(height * key.density)
        guard w > 0, h > 0, w <= 16384, h <= 16384, w * h < 52_000_000,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw CocoaError(.fileReadTooLarge) }
        context = ctx
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: key.density, y: -key.density)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        ctx.setAllowsAntialiasing(true)
    }

    private func color(_ value: UInt32, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat((value>>16)&255)/255, green: CGFloat((value>>8)&255)/255,
                blue: CGFloat(value&255)/255, alpha: alpha)
    }

    private func gradient(_ colors: [CGColor], locations: [CGFloat]? = nil, start: CGPoint = .zero, end: CGPoint) {
        let gradient: CGGradient?
        if let locations {
            gradient = locations.withUnsafeBufferPointer { ptr in
                CGGradient(colorsSpace: colorSpace, colors: colors as CFArray, locations: ptr.baseAddress)
            }
        } else {
            gradient = CGGradient(colorsSpace: colorSpace, colors: colors as CFArray, locations: nil)
        }
        guard let gradient else { return }
        context.drawLinearGradient(gradient, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    private func radialGlow(_ colors: [CGColor], locations: [CGFloat], center: CGPoint, radius: CGFloat) {
        let gradient = locations.withUnsafeBufferPointer { ptr in
            CGGradient(colorsSpace: colorSpace, colors: colors as CFArray, locations: ptr.baseAddress)
        }
        guard let gradient else { return }
        context.drawRadialGradient(
            gradient,
            startCenter: center,
            startRadius: 12,
            endCenter: center,
            endRadius: radius,
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
    }

    private func label(_ text: String, at point: CGPoint, color: CGColor, halo: CGColor? = nil, centered: Bool = false, mono: Bool = true) {
        let weight: NSFont.Weight = increasedContrast ? .medium : .regular
        let font = mono ? NSFont.monospacedSystemFont(ofSize: 12, weight: weight) : NSFont.systemFont(ofSize: 12, weight: weight)
        let fillAttributes: [NSAttributedString.Key: Any] = [
            .font: font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
        ]
        let fillLine = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: fillAttributes))
        let length = CGFloat(CTLineGetTypographicBounds(fillLine, nil, nil, nil))
        let origin = CGPoint(x: centered ? -length / 2 : 0, y: -4)
        context.saveGState()
        context.translateBy(x: point.x, y: point.y)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        if let halo {
            let haloAttributes: [NSAttributedString.Key: Any] = [
                .font: font,
                NSAttributedString.Key(kCTStrokeColorAttributeName as String): halo,
                NSAttributedString.Key(kCTStrokeWidthAttributeName as String): CGFloat(22.0)
            ]
            let haloLine = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: haloAttributes))
            context.textPosition = origin
            CTLineDraw(haloLine, context)
        }
        context.textPosition = origin
        CTLineDraw(fillLine, context)
        context.restoreGState()
    }

    private func touchesLand(_ rect: CGRect, in landPath: CGPath) -> Bool {
        for x in [rect.minX, rect.midX, rect.maxX] {
            for y in [rect.minY, rect.midY, rect.maxY] {
                if landPath.contains(CGPoint(x: x, y: y), using: .evenOdd) { return true }
            }
        }
        return false
    }

    private func grid(avoiding landPath: CGPath) {
        let color = color(dark ? 0x8CB4E2 : 0x46668A, increasedContrast ? (dark ? 0.14 : 0.15) : (dark ? 0.068 : 0.075))
        let ink = self.color(
            dark ? (increasedContrast ? 0xEEF5FC : 0xD2E1F4) : (increasedContrast ? 0x111E2C : 0x1E3348),
            increasedContrast ? 0.96 : (dark ? 0.82 : 0.86)
        )
        context.setStrokeColor(color)
        context.setLineWidth(0.65)
        let latLabelX = viewport.leftInset + 10
        for lat in [-40,-20,0,20,40,60] {
            let y = viewport.project(GeoCoord(Double(lat),120)).y
            guard y > viewport.topInset && y < height - 56 else { continue }
            context.strokeLineSegments(between: [CGPoint(x: 0, y: y),CGPoint(x: width, y: y)])
            if y > viewport.topInset + 16 && y < viewport.bottomLimit - 14 {
                let box = CGRect(x: latLabelX - 2, y: y - 20, width: 34, height: 14)
                if !touchesLand(box, in: landPath) {
                    label(lat == 0 ? "0°" : "\(abs(lat))°" + (lat > 0 ? "N" : "S"), at: CGPoint(x: latLabelX, y: y-9), color: ink, halo: oceanHalo)
                }
            }
        }
        let lonStep = viewport.scale * .pi / 6 < 52 ? 60 : 30
        let leftClear = max(viewport.leftInset + 36, 440.0)
        let rightClear = max(leftClear, width - 610)
        var lastLabelX = -1000.0
        for lon in stride(from: -540, through: 720, by: lonStep) {
            let x = viewport.project(latitude: 20, unwrappedLongitude: Double(lon)).x
            guard x >= 0, x <= width else { continue }
            context.strokeLineSegments(between: [CGPoint(x: x,y: 0), CGPoint(x: x,y: height)])
            guard x > leftClear, x < rightClear, x - lastLabelX >= 46 else { continue }
            let value = (lon % 360 + 360) % 360
            let title = value == 0 || value == 180 ? "\(value)°" : (value < 180 ? "\(value)°E" : "\(360-value)°W")
            let box = CGRect(x: x - 20, y: height - 22, width: 40, height: 14)
            guard !touchesLand(box, in: landPath) else { continue }
            lastLabelX = x
            label(title, at: CGPoint(x: x, y: height-9), color: ink, halo: oceanHalo, centered: true)
        }
    }

    private func isMapSeam(_ a: Geometry.Vertex, _ b: Geometry.Vertex) -> Bool {
        (abs(a.longitude) > 179.96 && abs(b.longitude) > 179.96 && a.longitude * b.longitude > 0) ||
        (abs(a.latitude) > 89.8 && abs(b.latitude) > 89.8)
    }

    private func geometry(_ lines: [[Geometry.Vertex]], closed: Bool, shelf: Bool = false, seamFree: Bool = false) throws -> CGPath {
        let result = CGMutablePath()
        let bounds = CGRect(origin: .zero, size: key.size).insetBy(dx: -9, dy: -9)
        let circumference = .pi * 2 * viewport.scale
        for (i, line) in lines.enumerated() where line.count > 1 {
            if i.isMultiple(of: 32) { try Task.checkCancellation() }
            let points = line.map { viewport.project(latitude: $0.latitude, unwrappedLongitude: $0.longitude) }
            var rect = CGRect.null
            for p in points { rect = rect.union(CGRect(x: p.x,y: p.y,width: 0.001,height: 0.001)) }
            guard rect.minY < bounds.maxY && rect.maxY > bounds.minY else { continue }
            // Let small reefs keep their own fine outline without magnifying them
            // into disconnected 13 pt circles when drawing the continental shelf.
            if (closed || seamFree), max(rect.width, rect.height) < (shelf ? 2.7 : 0.48) { continue }
            let start = Int(ceil((bounds.minX - rect.maxX)/circumference))
            let end = Int(floor((bounds.maxX - rect.minX)/circumference))
            if end < start { continue }
            // The data includes both east and west halves of the antimeridian.
            for copy in start...end {
                let dx = Double(copy) * circumference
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
                    if index + 1 < points.count && abs(p.x-previous.x) + abs(p.y-previous.y) < (shelf ? 1.7 : 0.55) { continue }
                    path.addLine(to: p)
                    previous = p
                    prevVertex = v
                }
                if closed {
                    path.closeSubpath()
                } else if seamFree, let firstV = line.first, let firstP = points.first, !isMapSeam(prevVertex, firstV) {
                    path.addLine(to: firstP)
                }
                result.addPath(path, transform: CGAffineTransform(translationX: dx, y: 0))
            }
        }
        return result
    }

    private func stipple() {
        let stride: CGFloat = dots ? 5 : 5.5
        let r: CGFloat = dots ? 1.05 : 0.68
        let ink = dots ? color(dark ? 0x9CC2E8 : 0x3D5E80, dark ? 0.48 : 0.40)
                       : color(dark ? 0x9AC4F0 : 0x4A6A8A, dark ? 0.12 : 0.095)
        // A 2×2 tile keeps half-point spacings integral on both 2x and 3x screens.
        // A single tiled draw also avoids replaying the land clip for each row.
        let side = Int((2 * stride * key.density).rounded())
        guard let tile = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                   bytesPerRow: 0, space: colorSpace,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        tile.scaleBy(x: key.density, y: key.density)
        tile.setFillColor(ink)
        for x in [stride * 0.5, stride * 1.5] {
            for y in [stride * 0.5, stride * 1.5] {
                tile.fillEllipse(in: .init(x: x-r, y: y-r, width: 2*r, height: 2*r))
            }
        }
        if let image = tile.makeImage() {
            context.draw(image, in: .init(x: 0, y: 0, width: stride * 2, height: stride * 2), byTiling: true)
        }
    }

    private func stroke(_ path: CGPath, width: CGFloat, ink: CGColor) {
        context.addPath(path)
        context.setStrokeColor(ink)
        context.setLineWidth(width)
        context.strokePath()
    }

    func draw(land: [[Geometry.Vertex]], boundaries: [[Geometry.Vertex]]) throws -> CGImage {
        let sea = dark
            ? [color(0x09101D), color(0x0D1729), color(0x131A2D), color(0x1A1A2B)]
            : [color(0xC5D8EC), color(0xD9E5F1), color(0xEAE2E4), color(0xF1DDD2)]
        gradient(sea, locations: [0.0, 0.44, 0.76, 1.0], start: .zero, end: CGPoint(x: width, y: height))
        if dark {
            radialGlow(
                [color(0xD88666, 0.15), color(0x628AC6, 0.07), color(0x0D1729, 0)],
                locations: [0.0, 0.50, 1.0],
                center: CGPoint(x: width * 0.84, y: height * 0.39),
                radius: max(width * 0.44, 420)
            )
        } else {
            radialGlow(
                [color(0xF6C4A4, 0.35), color(0xE8B8AA, 0.12), color(0xE8B8AA, 0)],
                locations: [0.0, 0.54, 1.0],
                center: CGPoint(x: width * 0.84, y: height * 0.38),
                radius: max(width * 0.45, 440)
            )
        }
        let landPath = try geometry(land, closed: true)
        grid(avoiding: landPath)
        if !dots {
            let shelf = try geometry(land, closed: false, shelf: true, seamFree: true)
            context.saveGState()
            context.setShouldAntialias(true)
            stroke(shelf, width: 14, ink: color(dark ? 0x488ADF : 0x5682AA, dark ? 0.075 : 0.10))
            stroke(shelf, width: 4.8, ink: color(dark ? 0x649ACE : 0x527EA6, dark ? 0.13 : 0.15))
            context.restoreGState()
        }
        try Task.checkCancellation()
        context.saveGState()
        context.addPath(landPath)
        context.clip(using: .evenOdd)
        if !dots {
            let colors = dark
                ? [color(0x1D2B42, 0.82), color(0x162236, 0.77)]
                : [color(0xFFFFFF, 0.76), color(0xF9FBFE, 0.69)]
            gradient(colors, end: CGPoint(x: 0, y: height))
        }
        stipple()
        context.setLineDash(phase: 0, lengths: [2.5, 3.2])
        stroke(
            try geometry(boundaries, closed: false),
            width: 0.7,
            ink: color(dark ? 0x9AB8D8 : 0x526E8A, dark ? 0.14 : 0.15)
        )
        context.restoreGState()
        let coastline = try geometry(land, closed: false, seamFree: true)
        stroke(
            coastline,
            width: dots ? 0.85 : 1.0,
            ink: color(dark ? 0x82B0E4 : 0x4E7298, dots ? 0.28 : (dark ? 0.36 : 0.34))
        )
        try Task.checkCancellation()
        if key.lens == .rtt { rings() }
        guard let image = context.makeImage() else { throw CocoaError(.fileReadUnknown) }
        return image
    }

    private func rings() {
        let center = viewport.project(viewport.origin.coord)
        let radius = viewport.scale * .pi / 180 * 23
        let ringStroke = color(dark ? 0x9AC3E8 : 0x38628A, increasedContrast ? 0.62 : 0.43)
        let labelInk = color(
            dark ? (increasedContrast ? 0xEEF5FC : 0xA8CEEE) : (increasedContrast ? 0x112C4A : 0x1A436B),
            increasedContrast ? 0.98 : (dark ? 0.90 : 0.92)
        )
        context.saveGState()
        for i in 1...6 {
            let r = radius * Double(i)
            let frame = CGRect(x: center.x-r, y: center.y-r, width: 2*r, height: 2*r)
            context.setLineDash(phase: 0, lengths: [4,4])
            context.setLineWidth(1)
            context.setStrokeColor(ringStroke)
            context.strokeEllipse(in: frame)
            if center.x+r > viewport.leftInset + 24 && center.x+r < viewport.availableWidth-26 && radius >= 56 {
                label("\(i*40)ms", at: CGPoint(x: center.x+r, y: center.y+16), color: labelInk, halo: oceanHalo, centered: true)
            }
        }
        context.restoreGState()
    }
}
