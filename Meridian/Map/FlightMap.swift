import MeridianCore
import SwiftUI

struct FlightMap: View {
    let nodes: [FlightNode]
    let selected: FlightNode?
    let mediaID: String?
    let origin: OriginCity
    let mode: RouteMode
    let enabled: Bool
    let lens: MapLens
    let previewID: String?
    let ripple: MapRipple?
    var isBackground = false
    let select: (FlightNode) -> Void

    @State private var base: CGImage?
    @State private var renderedKey: MapKey?
    @State private var error = false
    @State private var plotCache = RoutePlotCache<RoutePlot>()
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase

    var body: some View {
        GeometryReader { bounds in
            let size = bounds.size
            let dark = scheme == .dark
            let plotKey = RoutePlotKey(
                size: size,
                nodes: nodes,
                selected: selected,
                mode: mode,
                enabled: enabled,
                mediaID: mediaID,
                origin: origin
            )
            let cached = plotCache.resolve(for: plotKey) {
                RoutePlot(size:size,nodes:nodes,selected:selected,mode:mode,enabled:enabled,mediaID:mediaID,origin:origin)
            }
            let plot = cached.plot
            let key = MapKey(size: size, displayScale: scale, dark: dark, lens: lens, extent: plot.extent, stage: plot.stage)
            ZStack {
                if let base {
                    Image(decorative: base, scale: key.density)
                        .resizable().interpolation(.high).frame(width: size.width,height: size.height)
                        .id(renderedKey).transition(.opacity)
                } else {
                    LinearGradient(
                        colors: dark
                            ? [Color(rgb: 0x09101D), Color(rgb: 0x0D1729), Color(rgb: 0x1A1A2B)]
                            : [Color(rgb: 0xC5D8EC), Color(rgb: 0xD9E5F1), Color(rgb: 0xF1DDD2)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                }
                if error && !isBackground {
                    Text("未能载入本机地图资源").font(.ui(12)).foregroundStyle(P.roseInk)
                        .padding(.top, 70).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
                if renderedKey?.extent.rasterExtent(rings: false) == key.extent.rasterExtent(rings: false) || base == nil {
                    InteractiveFlights(plot: plot, plotRevision: cached.revision, pool: nodes, selected: selected, dark: dark,
                                       previewID: isBackground ? nil : previewID, lens: lens,
                                       ripple: isBackground ? nil : ripple,
                                       paused: isBackground || reduceMotion || phase != .active,
                                       interactive: !isBackground, select: select)
                        .transition(.opacity)
                }
            }
            .task(id: key) {
                do {
                    if base != nil { try await Task.sleep(for: .milliseconds(35)) }
                    let raster = try await BaseMapCache.shared.image(for: key)
                    try Task.checkCancellation()
                    error = false
                    let animate = !reduceMotion && renderedKey?.size == key.size
                    withAnimation(animate ? .easeInOut(duration: 0.26) : nil) {
                        base = raster
                        renderedKey = key
                    }
                } catch is CancellationError {
                    return
                } catch { if !Task.isCancelled { self.error = true } }
            }
        }
    }
}

private struct InteractiveFlights: View {
    let plot: RoutePlot
    let plotRevision: UInt64
    let pool: [FlightNode]
    let selected: FlightNode?
    let dark: Bool
    let previewID: String?
    let lens: MapLens
    let ripple: MapRipple?
    let paused: Bool
    let interactive: Bool
    let select: (FlightNode) -> Void
    @State private var hoveredPinID: String?
    @State private var tooltipPoint: CGPoint?
    @State private var pickingMembers: Set<String>?
    private var group: CityPin? {
        guard let pickingMembers else { return nil }
        return plot.pins.first { pin in pin.members.contains { pickingMembers.contains($0.id) } }
    }
    var body: some View {
        let size = plot.viewport.size
        let liveNodes = Dictionary(pool.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        ZStack(alignment: .topLeading) {
            FlightStrokes(plot: plot, plotRevision: plotRevision, hoveredID: hoveredPinID ?? previewID, dark: dark)
                .equatable()
            FlightMotion(plot: plot, lens: lens, ripple: ripple, paused: paused)
            if interactive, let route = plot.active, let badge = plot.distancePoint {
                let liveActive = liveNodes[route.node.id] ?? (selected?.id == route.node.id ? selected : nil) ?? route.node
                HStack(spacing: 5.5) {
                    Image(systemName: "airplane")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(P.skyInk)
                    Text(route.distanceText)
                        .font(.telemetry(11.5, .semibold))
                        .foregroundStyle(P.inkPrimary)
                    Text("·")
                        .foregroundStyle(P.inkTertiary)
                    Text(liveActive.protocolLabel)
                        .font(.telemetry(11, .semibold))
                        .foregroundStyle(P.skyInk)
                    if let ms = liveActive.latency {
                        Text("·")
                            .foregroundStyle(P.inkTertiary)
                        Text("\(ms) ms")
                            .font(.telemetry(11.2, .semibold))
                            .foregroundStyle(ms <= 80 ? P.jadeInk : (ms <= 155 ? P.skyInk : P.coralInk))
                    }
                }
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 12)
                .frame(height: 28)
                .meridianGlass(.spatialSheet, cornerRadius: 14)
                .position(badge)
                .allowsHitTesting(false)
            }
            if interactive, let hoveredPinID, let tooltipPoint, pickingMembers == nil,
               let pin = plot.pins.first(where: { $0.route.node.id == hoveredPinID }) {
                FlightTooltip(
                    pin: pin,
                    node: liveNodes[pin.route.node.id] ?? (selected?.id == pin.route.node.id ? selected : nil) ?? pin.route.node,
                    point: tooltipPoint,
                    viewport: plot.viewport,
                    flying: plot.flying
                )
            }
        }
        .frame(width: size.width,height: size.height)
        .contentShape(Rectangle())
        .allowsHitTesting(interactive)
        .onContinuousHover { phase in
            guard interactive else { return }
            if case .active(let point) = phase, let pin = plot.nearest(to: point), pickingMembers == nil {
                let pinID = pin.route.node.id
                if hoveredPinID != pinID { hoveredPinID = pinID }
                if tooltipPoint != point { tooltipPoint = point }
            } else {
                if hoveredPinID != nil { hoveredPinID = nil }
                if tooltipPoint != nil { tooltipPoint = nil }
            }
        }
        .onTapGesture { point in
            guard interactive else { return }
            if let pin = plot.nearest(to: point) {
                hoveredPinID = nil
                tooltipPoint = nil
                if pin.members.count > 1 { pickingMembers = Set(pin.members.map(\.id)) }
                else if !pin.isActive && !pin.route.node.isInformational {
                    select(liveNodes[pin.route.node.id] ?? pin.route.node)
                }
            }
        }
        .meridianPopover(isPresented: Binding(get: { interactive && group != nil }, set: { if !$0 { pickingMembers = nil } }),
                         attachmentAnchor: .point(.init(x:(group?.position.x ?? 0)/max(1,size.width),
                                                        y:(group?.position.y ?? 0)/max(1,size.height))),
                         arrowEdge:.bottom) {
            if let group {
                let label = group.members.allSatisfy { $0.mapLabel == group.route.node.mapLabel }
                    ? group.route.node.mapLabel : group.route.node.region.label
                RouteList(title:label, members:group.members, pool:pool, selectedID:plot.active?.node.id) { node in
                    pickingMembers = nil
                    select(node)
                }
            }
        }
        .onChange(of: plot.active?.node.id) {
            hoveredPinID = nil
            tooltipPoint = nil
            pickingMembers = nil
        }
        .accessibilityElement(children: .ignore)
        .accessibilityHidden(!interactive)
        .accessibilityLabel(plot.active.map { "航线图，\(plot.viewport.origin.name)至\($0.node.mapLabel)，\($0.distanceText)，\($0.node.place?.explanation ?? "")" } ?? "航线图，暂无定位")
        .accessibilityActions {
            ForEach(plot.pins.flatMap(\.members)) { node in
                let live = liveNodes[node.id] ?? node
                Button("切换至" + live.displayTitle) { select(live) }
            }
        }
        .overlay(alignment: .topLeading) {
            if interactive {
                ForEach(plot.edges) { edge in
                    EdgeButton(edge:edge, pool:pool, selectedID:plot.active?.node.id, select:select)
                        .position(x:edge.frame.midX, y:edge.frame.midY)
                        .onHover {
                            if $0 {
                                hoveredPinID = nil
                                tooltipPoint = nil
                            }
                        }
                }
            }
        }
    }
}

private struct FlightTooltip: View {
    let pin: CityPin
    let node: FlightNode
    let point: CGPoint
    let viewport: MercatorViewport
    let flying: Bool

    var body: some View {
        let size = viewport.size
        let minX = viewport.leftInset + 152
        let maxX = max(minX, viewport.availableWidth - 152)
        let candidateY = min(viewport.bottomLimit - 66, max(viewport.topInset + 56, point.y < size.height/2 ? point.y+74 : point.y-74))
        let overlapsPin = abs(candidateY - point.y) < 56
        let targetX = overlapsPin
            ? (point.x + 162 <= maxX ? point.x + 162 : max(minX, point.x - 162))
            : min(max(minX, point.x), maxX)
        VStack(alignment: .leading, spacing: 5) {
            Text(node.flag + " " + node.displayTitle).font(.ui(12, .semibold))
                .lineLimit(2).truncationMode(.middle)
            HStack(spacing: 7) {
                Text(node.protocolLabel).font(.telemetry(11.5, .medium))
                Spacer(minLength: 2)
                Text(node.latencyLabel).font(.telemetry(11.5, .medium)).fixedSize()
                    .foregroundStyle((node.latency ?? 999) <= 80 ? P.jadeInk : P.coralInk)
            }
            if node.place != nil {
                Text(node.locationHelp).font(.ui(11.5)).lineLimit(4).foregroundStyle(P.skyInk)
            }
            let score = node.quality.score.map { "质量 \($0)" } ?? "未评分"
            let action = pin.members.count > 1
                ? "点击查看 \(pin.members.count) 条航线"
                : ((pin.isActive && flying) ? "当前航线" : "点击切换航线")
            Text(score + " · " + action).lineLimit(1)
                .font(.ui(11.5)).foregroundStyle(P.inkSecondary)
        }
        .padding(.vertical, 9).padding(.horizontal, 12).frame(width: 290)
        .meridianGlass(.popover, cornerRadius: 12)
        .position(x: targetX, y: candidateY)
        .zIndex(2)
        .allowsHitTesting(false)
    }
}

private struct EdgeButton: View {
    let edge: EdgeRoutes
    let pool: [FlightNode]
    let selectedID: String?
    let select: (FlightNode) -> Void
    @State private var show = false

    var body: some View {
        Button { show.toggle() } label: {
            Text("\(edge.id.arrow) \(edge.title) ×\(edge.members.count)")
                .font(.ui(11.5,.medium)).lineLimit(1).foregroundStyle(P.skyInk)
                .frame(width:edge.frame.width,height:edge.frame.height)
                .meridianGlass(.floatingPanel,cornerRadius:13)
                .contentShape(Capsule())
        }
        .buttonStyle(SoftPress()).focusEffectDisabled().help("查看当前视野外的线路")
        .accessibilityIdentifier("map.edge." + edge.id.rawValue)
        .meridianPopover(isPresented:$show) {
            RouteList(title:edge.title, members:edge.members, pool:pool, selectedID:selectedID) { node in
                show = false
                select(node)
            }
        }
    }
}

struct RouteList: View {
    let title: String
    let members: [FlightNode]
    var pool: [FlightNode]? = nil
    let selectedID: String?
    let select: (FlightNode) -> Void
    var body: some View {
        let liveByID = pool.map { Dictionary($0.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) }
        let liveMembers = liveByID.map { index in members.map { index[$0.id] ?? $0 } } ?? members
        let rows = RouteSelection.choices(members:liveMembers,selectedID:selectedID,in:pool)
        VStack(alignment:.leading,spacing:5) {
            Text("\(title) · \(rows.count) 条线路")
                .font(.ui(12,.semibold)).foregroundStyle(P.inkSecondary).padding(6)
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing:2) {
                        ForEach(rows) { row in
                            RouteChoice(row:row) { select(row.node) }.id(row.id)
                        }
                    }
                }
                .onAppear {
                    if let index = rows.firstIndex(where:\.isCurrent), index >= 6 {
                        scroll.scrollTo(rows[index].id,anchor:.center)
                    }
                }
            }
            .frame(height:CGFloat(min(6,rows.count))*48)
        }
        .padding(9).frame(width:354).meridianGlass(.popover,cornerRadius:14).visualBase().focusEffectDisabled()
    }
}

private struct RouteChoice: View {
    let row: RouteSelection.Row
    let choose: () -> Void
    @State private var hover = false

    private var weight: Font.Weight { row.isCurrent ? .semibold : .medium }
    private var background: Color {
        if row.isCurrent { return P.jadeSoft }
        return hover ? P.recessed : Color.clear
    }
    private var mark: some View {
        let size: CGFloat = row.isCurrent ? 14 : 11
        return Image(systemName:row.isCurrent ? "checkmark.circle.fill" : "circle")
            .font(Font.ui(size,.semibold)).frame(width:15)
            .foregroundStyle(row.isCurrent ? P.jadeInk : P.inkTertiary)
    }
    private var content: some View {
        HStack(spacing:6) {
            mark
            RegionMark(region:row.node.region,size:12)
            VStack(alignment:.leading,spacing:3) {
                Text(row.label).font(.ui(12.5,weight)).lineLimit(1).truncationMode(.middle)
                Text(row.node.displayMeta).font(.ui(11))
                    .foregroundStyle(row.node.hasVerifiedLocation ? P.inkSecondary : P.skyInk)
                    .lineLimit(1)
            }
            Spacer(minLength:0)
            Text(row.node.latencyLabel).font(.telemetry(11,.medium)).fixedSize().foregroundStyle(P.skyInk)
        }
        .padding(.horizontal,8).frame(height:46)
        .background(background,in:RoundedRectangle(cornerRadius:7,style:.continuous))
        .contentShape(Rectangle())
    }
    var body: some View {
        let label = (row.isCurrent ? "当前线路，" : "切换线路，") + row.label + "，" + row.node.displayMeta + "，" + row.node.latencyLabel
        Group {
            if row.isCurrent { content.accessibilityElement(children:.combine) }
            else { Button(action:choose) { content }.buttonStyle(.plain).focusable(false).focusEffectDisabled() }
        }
            .onHover { hover = $0 }
            .help(row.node.name + "\n" + row.node.locationHelp)
            .accessibilityLabel(label)
            .accessibilityAddTraits(row.isCurrent ? .isSelected : [])
            .accessibilityIdentifier(row.isCurrent ? "map.routes.current" : "map.routes.alternative")
    }
}

private struct FlightMotion: View {
    let plot: RoutePlot
    let lens: MapLens
    let ripple: MapRipple?
    let paused: Bool
    @State private var settled: Transition?

    private struct Transition: Equatable {
        let main: String?
        let media: String?
        let lens: MapLens
        let origin: GeoCoord
        let ripple: Date?
        let size: CGSize
    }

    var body: some View {
        let key = Transition(main:plot.flying ? plot.active?.node.id : nil,media:plot.secondary?.node.id,
                             lens:lens,origin:plot.viewport.origin.coord,ripple:ripple?.startedAt,
                             size:plot.viewport.size)
        Group {
            if paused || settled != key {
                transition
            } else if key.main != nil || key.media != nil || lens == .rtt {
                PacketLayer(plot:plot,lens:lens)
            }
        }
        .allowsHitTesting(false)
        .task(id:key) {
            try? await Task.sleep(for:.milliseconds(1450))
            if !Task.isCancelled { settled = key }
        }
    }

    private var transition: some View {
        TimelineView(.animation(minimumInterval: 1.0/60, paused: paused)) { tick in
            let time = tick.date.timeIntervalSinceReferenceDate
            Canvas { context, _ in
                if let flight = plot.active, plot.flying {
                    packets(&context, flight, time: time, count: 3, period: 5.1, radius: 3.2)
                }
                if let media = plot.secondary {
                    packets(&context, media, time: time, count: 2, period: 3.6, radius: 2.1)
                }
                if lens == .rtt {
                    let t = time.truncatingRemainder(dividingBy: 4)/4
                    context.stroke(.dot(at: plot.origin, radius: 12 + plot.viewport.scale*1.8*t),
                                   with: .color(P.sky.opacity(0.65*(1-t))), lineWidth: 1.2)
                }
                if let ripple {
                    let age = tick.date.timeIntervalSince(ripple.startedAt)
                    if age >= 0 && age < 1.4 {
                        context.stroke(.dot(at: plot.viewport.project(ripple.coord),radius: 6+age*48),
                                       with: .color(P.coral.opacity(exp(-2.8*age))), lineWidth: 2)
                    }
                }
            }
        }.allowsHitTesting(false)
    }

    private func packets(_ context: inout GraphicsContext, _ route: FlightPath, time: Double,
                         count: Int, period: Double, radius: CGFloat) {
        for i in 0..<count {
            let t = (time/period + Double(i)/Double(count)).truncatingRemainder(dividingBy: 1)
            let p = route.point(at: t)
            let ink: Color = count == 2 ? P.wisteria : (t < 0.34 ? P.jade : (t < 0.68 ? P.sky : P.coral))
            context.fill(.dot(at: p,radius: radius+2), with: .color(ink.opacity(0.26)))
            context.fill(.dot(at: p,radius: radius), with: .color(.white))
            context.stroke(.dot(at: p,radius: radius), with: .color(ink), lineWidth: 1.35)
        }
    }
}
