import MeridianCore
import SwiftUI

struct FlightPath {
    let node: FlightNode
    let points: [CGPoint]
    let path: Path
    let distance: Int
    let destination: CGPoint
    let cumulative: [CGFloat]

    init?(node: FlightNode, viewport: MercatorViewport) {
        guard let location = node.location else { return nil }
        let start = viewport.origin.coord
        let lonSpan = abs(abs(location.lon - start.lon) - 180)
        let transPolar = lonSpan < 34 && location.lat * start.lat > 0
        let route = GreatCircle(from: start, to: location, steps: transPolar ? 192 : 72)
        self.node = node
        distance = route.km
        points = route.points.map(viewport.project)
        destination = viewport.project(location)
        var lengths: [CGFloat] = [0]
        var line = Path()
        line.move(to: points[0])
        for (a, b) in zip(points,points.dropFirst()) {
            line.addLine(to: b)
            lengths.append((lengths.last ?? 0) + hypot(b.x-a.x,b.y-a.y))
        }
        path = line
        cumulative = lengths
    }

    func point(at fraction: Double) -> CGPoint {
        let distance = (cumulative.last ?? 0) * fraction
        var low = 1
        var high = cumulative.count - 1
        while low < high {
            let mid = (low + high)/2
            if cumulative[mid] < distance { low = mid + 1 }
            else { high = mid }
        }
        let a = points[low-1], b = points[low]
        let weight = (distance-cumulative[low-1]) / max(0.0001,cumulative[low]-cumulative[low-1])
        return CGPoint(x: a.x+(b.x-a.x)*weight,y: a.y+(b.y-a.y)*weight)
    }
}

struct CityPin {
    let route: FlightPath
    let members: [FlightNode]
    let title: String
    let frame: CGRect?
    let isActive: Bool
    var position: CGPoint { route.destination }
    var isVerified: Bool { members.contains(where:\.hasVerifiedLocation) }
}

struct EdgeRoutes: Identifiable {
    let id: MapEdge
    let members: [FlightNode]
    let frame: CGRect

    var title: String {
        let regions = Set(members.map(\.region))
        if regions.isSubset(of: [.gb, .de, .nl, .fr]) { return "欧洲" }
        if regions.isSubset(of: [.ca, .us]) { return "北美" }
        if regions == [.au] { return "澳洲" }
        if regions == [.br] { return "南美" }
        if regions.count == 1, let region = regions.first, region != .other { return region.label }
        return "更多线路"
    }

    static func frame(for edge: MapEdge, in view: MercatorViewport, avoiding occupied: [CGRect],
                      arc: [CGPoint]) -> CGRect {
        let w: CGFloat = 104, h: CGFloat = 26
        let leftX = view.leftInset + 12
        let right = max(leftX, view.availableWidth - 12 - w)
        let topY = view.topInset + 8
        let bottom = max(topY, view.bottomLimit - 8 - h)
        let options = [0.5, 0.32, 0.68, 0.15, 0.85, 0.0, 1.0].map { fraction in
            let x = leftX + (right - leftX) * fraction
            let y = topY + (bottom - topY) * fraction
            let rect: CGRect
            switch edge {
            case .left: rect = .init(x:leftX, y:y, width:w, height:h)
            case .right: rect = .init(x:right, y:y, width:w, height:h)
            case .top: rect = .init(x:x, y:topY, width:w, height:h)
            case .bottom: rect = .init(x:x, y:bottom, width:w, height:h)
            }
            return rect
        }
        func cost(_ rect: CGRect) -> Int {
            let padded = rect.insetBy(dx:-5, dy:-5)
            return occupied.filter { padded.intersects($0) }.count * 100 + arc.filter { padded.contains($0) }.count
        }
        return options.min { cost($0) < cost($1) } ?? .zero
    }
}

struct RoutePlot {
    let extent: MercatorViewport.Extent
    let stage: MercatorViewport.Stage
    let viewport: MercatorViewport
    let origin: CGPoint
    let pins: [CityPin]
    let active: FlightPath?
    let secondary: FlightPath?
    let flying: Bool
    let edges: [EdgeRoutes]
    let originLabel: CGRect
    let distancePoint: CGPoint?
    var showDistance: Bool { distancePoint != nil }

    init(size: CGSize, nodes: [FlightNode], selected: FlightNode?, mode: RouteMode, enabled: Bool, mediaID: String?,
         origin city: OriginCity) {
        let rawMediaNode = enabled && mode == .rule ? nodes.first { $0.id == mediaID } : nil
        let mediaNode: FlightNode? = {
            guard let m = rawMediaNode, let mLoc = m.location else { return nil }
            guard let sLoc = selected?.location else { return m }
            var delta = abs(mLoc.lon - sLoc.lon).truncatingRemainder(dividingBy: 360)
            if delta > 180 { delta = 360 - delta }
            return delta <= 140 ? m : nil
        }()
        let leading = [selected, mediaNode].compactMap { $0 }
        extent = .init(destinations: nodes.compactMap(\.location), flyingTo: leading.compactMap(\.location), origin:city)
        let spatialStage = MercatorViewport.Stage.spatial(for: size)
        stage = spatialStage
        let view = MercatorViewport(size: size, extent: extent, stage: spatialStage)
        viewport = view
        let start = view.project(city.coord)
        origin = start
        flying = enabled && mode != .direct
        active = selected.flatMap { FlightPath(node: $0, viewport: view) }
        secondary = mediaNode?.location != selected?.location
            ? mediaNode.flatMap { FlightPath(node: $0, viewport: view) } : nil

        // The current route owns its marker. Nearby nodes remain selectable
        // from the marker instead of disappearing behind the first name.
        var seen = Set<String>()
        var routes: [FlightPath] = []
        var members: [[FlightNode]] = []
        var outside: [MapEdge:[FlightNode]] = [:]
        for node in leading + nodes {
            guard let location = node.location, seen.insert(node.id).inserted else { continue }
            let point = view.project(location)
            if let direction = view.edge(for: point), node.id != selected?.id {
                outside[direction, default: []].append(node)
                continue
            }
            if let index = routes.firstIndex(where: { route in
                if route.node.location == location { return true }
                guard node.place?.source != .sample, route.node.region == node.region else { return false }
                let distance = hypot(route.destination.x - point.x,route.destination.y - point.y)
                return distance < (route.node.mapLabel == node.mapLabel ? 14 : 8)
            }) {
                members[index].append(node)
            } else if let path = FlightPath(node: node, viewport: view) {
                routes.append(path)
                members.append([node])
            }
        }
        let textWidth = min(108, ceil((city.name as NSString).size(withAttributes: [
            .font: NSFont.systemFont(ofSize:12,weight:.semibold)]).width) + 20)
        let leftX = start.x - 11 - textWidth
        let originX = leftX > view.leftInset + 8 ? leftX : min(start.x + 11, view.availableWidth - textWidth - 6)
        let originY = min(view.bottomLimit - 28, max(view.topInset + 4, start.y - 11))
        originLabel = CGRect(x: originX, y: originY, width: textWidth, height: 22)
        var occupied = [originLabel.insetBy(dx:-3,dy:-2), CGRect(x:start.x-8,y:start.y-8,width:16,height:16)]
        for lat in [-40,-20,0,20,40,60] {
            let y = view.project(GeoCoord(Double(lat),120)).y
            if y > view.topInset + 16 && y < view.bottomLimit - 14 {
                occupied.append(CGRect(x: view.leftInset + 8, y: y - 22, width: 38, height: 18))
            }
        }
        if flying && selected != nil && active == nil && selected?.region != .local {
            occupied.append(Self.unlocatedFrame(in: view).insetBy(dx:-4,dy:-4))
        }
        let markers = routes.map { CGRect(x:$0.destination.x-7,y:$0.destination.y-7,width:14,height:14) }
        if let active, flying, active.distance > 1800 {
            let width = CGFloat(active.metrics.count) * 7.4 + 34
            let rect = view.distanceBadge(near:active.point(at:0.5), arc:active.points, width:width,
                                          avoiding:occupied + markers)
            if let rect {
                occupied.append(rect)
                distancePoint = CGPoint(x:rect.midX, y:rect.midY)
            } else {
                distancePoint = nil
            }
        } else { distancePoint = nil }

        var groups = [EdgeRoutes]()
        for edge in MapEdge.allCases {
            guard let alternatives = outside[edge], !alternatives.isEmpty else { continue }
            let frame = EdgeRoutes.frame(for:edge, in:view, avoiding:occupied + markers, arc:active?.points ?? [])
            groups.append(EdgeRoutes(id:edge, members:alternatives, frame:frame))
            occupied.append(frame.insetBy(dx:-3,dy:-3))
        }
        edges = groups
        let order = Dictionary(nodes.enumerated().map { ($0.element.id,$0.offset) }, uniquingKeysWith:min)
        for i in members.indices where members[i].count > 1 {
            members[i].sort { order[$0.id,default:Int.max] < order[$1.id,default:Int.max] }
        }
        let activePoints = flying ? (active?.points ?? []) : []
        var cities: [CityPin] = []
        for (index,route) in routes.enumerated() {
            let p = route.destination
            let isCurrent = route.node.id == selected?.id
            let group = members[index]
            var title = route.node.mapLabel
            if isCurrent && route.node.place?.source == .estimated {
                title = "预估 · " + title
            } else if isCurrent && route.node.place?.source == .previous {
                title = "上次 · " + title
            } else if !isCurrent, group.count == 1, route.node.place?.source != .estimated,
                      let label = RouteSelection.pinLabel(for:route.node) {
                title = label
            }
            if group.count > 1 && !isCurrent && group.contains(where: { $0.mapLabel != title }) {
                title = route.node.region.label
            }
            if group.count > 1 { title += " ×\(group.count)" }
            let pillPad: CGFloat = isCurrent ? 20 : 12
            let labelH: CGFloat = isCurrent ? 22 : 18
            let w = min(142, ceil((title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize:12,weight:.semibold)]).width) + pillPad)
            let above = ((route.node.location?.lat ?? 0) > 36 && !isCurrent) || route.node.region == .jp
            let centered = route.node.region == .us && !isCurrent
            let left = route.node.region == .hk || (isCurrent && route.node.region == .us)
            let x = centered ? p.x - w/2 : (left ? p.x - 10 - w : p.x + 10)
            let y = above ? p.y - labelH - 7 : p.y + 8
            var candidates = [
                CGRect(x:x, y:y, width:w, height:labelH),
                CGRect(x:x, y:above ? p.y+8 : p.y-labelH-6, width:w, height:labelH),
                CGRect(x:p.x+11, y:p.y-labelH/2, width:w, height:labelH),
                CGRect(x:p.x-11-w, y:p.y-labelH/2, width:w, height:labelH),
                CGRect(x:p.x-w/2, y:p.y+10, width:w, height:labelH),
                CGRect(x:p.x-w/2, y:p.y-labelH-9, width:w, height:labelH)
            ]
            if isCurrent {
                for dx in [p.x-w-11, p.x+11] {
                    for dy in [p.y-labelH-6, p.y+8] {
                        candidates.append(CGRect(x:dx,y:dy,width:w,height:labelH))
                    }
                }
            }
            if route.node.region == .jp && !isCurrent && routes.contains(where: {
                $0.node.region == .jp && $0.node.id != route.node.id && ($0.node.id == selected?.id || $0.destination.x > p.x)
            }) { candidates = [] }
            var label = candidates.first { rect in
                rect.maxX < view.availableWidth - 4 && rect.minX > view.leftInset + 4 &&
                rect.minY > view.topInset + 2 && rect.maxY < view.bottomLimit - 4 &&
                !occupied.contains(where: { $0.intersects(rect) }) &&
                !markers.contains(where: { $0.intersects(rect) }) &&
                !activePoints.contains(where: { rect.insetBy(dx:-2,dy:-2).contains($0) })
            }
            if label == nil && isCurrent {
                let fallback = candidates.map { rect in
                    CGRect(x:min(view.availableWidth-w-5,max(view.leftInset+6,rect.minX)),
                           y:min(view.bottomLimit-labelH-6,max(view.topInset+4,rect.minY)),width:w,height:labelH)
                }
                func overlaps(_ frame: CGRect) -> Int {
                    let collisions = (occupied + markers).filter { $0.intersects(frame) }.count
                    let crossesRoute = route.points.contains { frame.insetBy(dx:-2,dy:-2).contains($0) }
                    return collisions * 2 + (crossesRoute ? 1 : 0)
                }
                label = fallback.min { overlaps($0) < overlaps($1) }
            }
            if let label { occupied.append(label.insetBy(dx:-2,dy:-2)) }
            cities.append(CityPin(route:route, members:group, title:title, frame:label, isActive:isCurrent))
        }
        pins = cities
    }

    static func unlocatedFrame(in view: MercatorViewport) -> CGRect {
        CGRect(x: view.leftInset + 14, y: view.topInset + 6, width: 266, height: 50)
    }

    func nearest(to point: CGPoint) -> CityPin? {
        guard point.x > viewport.leftInset, point.x < viewport.availableWidth,
              (viewport.topInset...viewport.bottomLimit).contains(point.y) else { return nil }
        let closest = pins.min(by: {
            hypot($0.position.x-point.x,$0.position.y-point.y) < hypot($1.position.x-point.x,$1.position.y-point.y)
        })
        if let closest, hypot(closest.position.x-point.x,closest.position.y-point.y) < 7 {
            return closest
        }
        if let labelled = pins.first(where: { $0.frame?.contains(point) == true }) {
            return labelled
        }
        if let closest, hypot(closest.position.x-point.x,closest.position.y-point.y) < 12 {
            return closest
        }
        return nil
    }
}

extension FlightPath {
    var metrics: String { distanceText + (node.latency.map { " · \($0) ms" } ?? "") }

    var distanceText: String {
        (node.hasVerifiedLocation ? "" : "≈ ") + distance.formatted(.number.locale(Locale(identifier:"en_US"))) + " km"
    }
}

struct FlightStrokes: View {
    let plot: RoutePlot
    let hoveredID: String?
    let dark: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Canvas { context, _ in
            referenceCities(&context)
            for pin in plot.pins where !pin.isActive {
                let preview = hoveredID != nil && pin.members.contains { $0.id == hoveredID }
                if !preview && pin.route.points.contains(where: { $0.y < 0 || $0.y > plot.viewport.size.height }) { continue }
                if preview {
                    var halo = context
                    halo.opacity = dark ? 0.22 : 0.14
                    halo.stroke(pin.route.path, with: .color(P.sky), style: .init(lineWidth: 5, lineCap: .round))
                    context.stroke(pin.route.path, with: .color(P.sky), style: .init(lineWidth: 1.7, lineCap: .round, dash: [5, 3.5]))
                } else {
                    let ink = P.sky.opacity(dark ? 0.18 : 0.12)
                    context.stroke(pin.route.path, with: .color(ink), style: .init(lineWidth: 0.75, lineCap: .round, dash: [2.5, 4.5]))
                }
            }
            if let secondary = plot.secondary {
                stroke(&context, route: secondary, primary: false)
            }
            if plot.flying, let active = plot.active {
                stroke(&context, route: active, primary: true)
            }
            for pin in plot.pins.reversed() {
                let selected = pin.isActive && plot.flying
                let hot = hoveredID != nil && pin.members.contains { $0.id == hoveredID }
                let pigment: Color = hot ? P.wisteria : selected ? Color(rgb: dark ? 0xF2AE88 : 0xC47252) :
                    pin.route.node.id == plot.secondary?.node.id ? P.wisteria : P.sky
                marker(&context,point:pin.position,color:pigment,highlighted:selected || hot,verified:pin.isVerified)
                if let frame = pin.frame {
                    city(&context, text: pin.title, frame: frame,
                         bold: selected || hot, accent: pigment)
                }
            }
            marker(&context, point: plot.origin, color: P.jade, highlighted: true)
            if plot.flying, let end = plot.active?.destination,
               hypot(end.x-plot.origin.x, end.y-plot.origin.y) < 9 {
                context.stroke(.dot(at:plot.origin,radius:8),with:.color(P.coral),lineWidth:2.5)
            }
            city(&context, text: plot.viewport.origin.name, frame: plot.originLabel,
                 bold: true, accent: P.jade)
        }.allowsHitTesting(false)
    }

    private func referenceCities(_ context: inout GraphicsContext) {
        let cities: [(String,GeoCoord)] = [
            ("北京",.init(39.90,116.40)), ("首尔",.init(37.56,126.98)), ("台北",.init(25.03,121.56)),
            ("曼谷",.init(13.75,100.50)), ("马尼拉",.init(14.60,120.98)),
            ("檀香山",.init(21.31,-157.86)), ("西雅图",.init(47.61,-122.33))
        ]
        let available = CGRect(
            x: plot.viewport.leftInset + 8,
            y: plot.viewport.topInset + 12,
            width: max(1, plot.viewport.availableWidth - plot.viewport.leftInset - 16),
            height: max(1, plot.viewport.bottomLimit - plot.viewport.topInset - 22)
        )
        var occupied = plot.pins.compactMap(\.frame)
        occupied.append(contentsOf: plot.edges.map { $0.frame.insetBy(dx:-4,dy:-4) })
        for pin in plot.pins {
            occupied.append(CGRect(x:pin.position.x-10,y:pin.position.y-10,width:20,height:20))
        }
        occupied.append(plot.originLabel.insetBy(dx:-4,dy:-4))
        occupied.append(CGRect(x:plot.origin.x-10,y:plot.origin.y-10,width:20,height:20))
        if let p = plot.distancePoint {
            occupied.append(CGRect(x:p.x-96,y:p.y-15,width:192,height:30))
        }
        let increasedContrast = contrast == .increased
        let subdued = (
            dark
                ? Color(rgb: increasedContrast ? 0xF0F6FC : 0xD6E4F4)
                : Color(rgb: increasedContrast ? 0x111E2C : 0x1D334A)
        ).opacity(increasedContrast ? 0.96 : (dark ? 0.85 : 0.88))
        let haloColor = dark ? Color(rgb: 0x0D1729) : Color(rgb: 0xD9E5F1)
        for (name, city) in cities {
            if name == plot.viewport.origin.name { continue }
            let p = plot.viewport.project(city)
            let r = CGRect(x:p.x-4,y:p.y-10,width:CGFloat(name.count)*12+12,height:20)
            guard available.contains(r), !occupied.contains(where:{ $0.intersects(r) }),
                  plot.active?.points.contains(where: { r.contains($0) }) != true else { continue }
            occupied.append(r)
            context.fill(.dot(at:p,radius:1.9),with:.color(subdued))
            let title = Text(name).font(.ui(11.5, increasedContrast ? .semibold : .medium))
            let outline = context.resolve(title.foregroundStyle(haloColor))
            let foreground = context.resolve(title.foregroundStyle(subdued))
            var halo = context
            halo.opacity = 0.85
            for i in 0..<8 {
                let theta = Double(i) * Double.pi / 4
                halo.draw(outline, at: CGPoint(x: p.x + 5 + 1.5 * cos(theta), y: p.y + 1.5 * sin(theta)), anchor: .leading)
            }
            context.draw(foreground, at: CGPoint(x: p.x + 5, y: p.y), anchor: .leading)
        }
    }

    private func stroke(_ context: inout GraphicsContext, route: FlightPath, primary: Bool) {
        let colors = primary
            ? (dark
                ? [Color(rgb: 0x5ED3A4), Color(rgb: 0x6EC0FA), Color(rgb: 0xF2AE88)]
                : [Color(rgb: 0x3C8868), Color(rgb: 0x366B9E), Color(rgb: 0xC47252)])
            : [P.jade, P.wisteria]
        let gradient = GraphicsContext.Shading.linearGradient(
            Gradient(colors: colors),
            startPoint: plot.origin,
            endPoint: route.destination
        )
        if primary {
            let shadowPath = route.path.applying(CGAffineTransform(translationX: 0, y: 6))
            context.stroke(
                shadowPath,
                with: .color(Color(rgb: dark ? 0x050912 : 0x1E4268, opacity: dark ? 0.34 : 0.11)),
                style: StrokeStyle(lineWidth: 4.5, lineCap: .round)
            )
        }
        var outerGlow = context
        outerGlow.opacity = dark ? 0.25 : 0.16
        outerGlow.stroke(route.path, with: gradient, style: StrokeStyle(lineWidth: primary ? 11.5 : 5.5, lineCap: .round))

        var innerGlow = context
        innerGlow.opacity = dark ? 0.42 : 0.30
        innerGlow.stroke(route.path, with: gradient, style: StrokeStyle(lineWidth: primary ? 5.2 : 3.2, lineCap: .round))

        context.stroke(route.path, with: gradient, style: StrokeStyle(lineWidth: primary ? 2.7 : 1.7, lineCap: .round))
        if primary {
            context.stroke(
                route.path,
                with: .color(.white.opacity(dark ? 0.50 : 0.70)),
                style: StrokeStyle(lineWidth: 0.85, lineCap: .round)
            )
        }
    }

    private func marker(_ context: inout GraphicsContext, point: CGPoint, color: Color,
                        highlighted: Bool, verified: Bool = true) {
        if !verified {
            let ring = Path.dot(at: point, radius: highlighted ? 6.2 : 4.6)
            let ink = highlighted ? P.wisteria : P.sky
            if highlighted {
                context.fill(.dot(at: point, radius: 11.5), with: .color(ink.opacity(0.18)))
            }
            context.fill(ring, with: .color(ink.opacity(0.16)))
            context.stroke(ring, with: .color(ink.opacity(0.95)), lineWidth: 1.6)
            return
        }
        if highlighted {
            context.fill(.dot(at: point, radius: 14.0), with: .color(color.opacity(dark ? 0.22 : 0.17)))
            context.stroke(.dot(at: point, radius: 9.0), with: .color(color.opacity(dark ? 0.50 : 0.38)), lineWidth: 1.1)
        }
        let circle = Path.dot(at: point, radius: highlighted ? 5.0 : 3.6)
        context.fill(circle, with: .color(color))
        context.stroke(circle, with: .color(.white.opacity(dark ? 0.88 : 0.96)), lineWidth: 1.55)
        if highlighted {
            context.fill(.dot(at: point, radius: 1.7), with: .color(.white.opacity(0.95)))
        }
    }

    private func city(_ context: inout GraphicsContext, text: String, frame: CGRect, bold: Bool, accent: Color) {
        let position = CGPoint(x: frame.midX, y: frame.midY)
        if bold {
            let pill = Path(roundedRect: frame, cornerRadius: 7.5, style: .continuous)
            let shadowRect = Path(roundedRect: frame.offsetBy(dx: 0, dy: 2), cornerRadius: 7.5, style: .continuous)
            context.fill(shadowRect, with: .color(Color.black.opacity(dark ? 0.34 : 0.08)))
            context.fill(pill, with: .color(dark ? Color(rgb: 0x101725, opacity: 0.90) : Color.white.opacity(0.90)))
            context.stroke(pill, with: .color(dark ? Color.white.opacity(0.14) : accent.opacity(0.24)), lineWidth: 0.85)
            let resolved = context.resolve(Text(text).font(.ui(11.8, .semibold)).foregroundStyle(P.inkPrimary))
            context.draw(resolved, at: position, anchor: .center)
            return
        }
        let title = Text(text).font(.ui(11.8, .medium))
        let outline = context.resolve(title.foregroundStyle(dark ? Color(rgb: 0x101622) : Color(rgb: 0xF4F8FB)))
        let foreground = context.resolve(title.foregroundStyle(P.inkPrimary.opacity(0.86)))
        var halo = context
        halo.opacity = 0.72
        for i in 0..<8 {
            let theta = Double(i)*Double.pi/4
            halo.draw(outline, at: CGPoint(x: position.x + 1.7*cos(theta), y: position.y + 1.7*sin(theta)), anchor: .center)
        }
        context.draw(foreground, at: position, anchor: .center)
    }
}

extension Path {
    static func dot(at point: CGPoint, radius: CGFloat) -> Self {
        Path(ellipseIn: CGRect(x: point.x-radius, y: point.y-radius, width: radius*2, height: radius*2))
    }
}
