import SwiftUI
import MeridianCore

struct ThroughputCard: View {
    let store: AppStore
    var embedded = false
    @State private var menu = false
    var body: some View {
        let points = store.telemetry.history.window(minutes: store.minutes)
        let peak = points.map(\.down).max() ?? 0
        let ymax = max(peak, points.map(\.up).max() ?? 0)
        DeckCard(title: embedded ? "实时吞吐曲线" : "实时吞吐", icon: "waveform.path.ecg", embedded: embedded) {
            Button { menu.toggle() } label: {
                HStack(spacing: 5) {
                    Text(windowText(store.minutes))
                        .font(.ui(11.2, .medium))
                    Image(systemName: "chevron.down").font(.ui(8.5, .semibold)).foregroundStyle(P.inkTertiary)
                }
                .foregroundStyle(P.inkSecondary)
                .padding(.horizontal, 8.5).frame(height: 22)
                .background(P.recessed, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(SoftPress())
            .focusable(!embedded)
            .focusEffectDisabled()
            .accessibilityIdentifier("window.trigger")
            .meridianPopover(isPresented: $menu, arrowEdge: .bottom, scheme: store.theme.scheme) {
                VStack(spacing: 2) {
                    ForEach([10,30,60],id: \.self) { time in
                        GhostRow(title: "最近 " + windowText(time),selected: time == store.minutes) {
                            store.minutes = time
                            menu = false
                            store.toast("采样窗口 · 最近 " + windowText(time))
                        }
                    }
                }.padding(6).frame(width: 154).meridianGlass(.popover,cornerRadius: 12).visualBase().focusEffectDisabled()
            }
        } main: { size in
            let compact = size.width < 276
            let short = size.height < 180
            VStack(alignment: .leading, spacing: short ? 5 : 8) {
                HStack(alignment: .bottom, spacing: 0) {
                    indicator("下载", speed: store.telemetry.down, dot: P.sky, compact: compact, short: short)
                        .frame(width: compact ? 86 : 106, alignment: .leading)
                    Rectangle()
                        .fill(P.hairline)
                        .frame(width: 1, height: short ? 26 : 34)
                        .padding(.trailing, compact ? 10 : 14)
                    indicator("上传", speed: store.telemetry.up, dot: P.coral, compact: compact, short: short)
                        .frame(width: compact ? 86 : 106, alignment: .leading)
                    Spacer(minLength: 4)
                    if !compact {
                        VStack(alignment: .trailing, spacing: short ? 1.5 : 3) {
                            Text(store.demo ? "今日累计" : "本次累计")
                                .font(.ui(10.5, .regular))
                                .foregroundStyle(P.inkTertiary)
                            Text(UnitText.volume(store.telemetry.bytes))
                                .font(.telemetry(short ? 13 : 14.2, .semibold))
                                .tracking(-0.2)
                                .foregroundStyle(P.inkSecondary)
                        }
                        .lineLimit(1)
                    }
                }
                TrafficGraph(points: points, ceiling: ceiling(ymax), window: store.minutes,
                             active: store.proxyEnabled, idle: ymax == 0)
            }
            .padding(.top, short ? 5 : 9).padding(.bottom, short ? 4 : 8)
        } footer: {
            let top = UnitText.rate(ymax)
            Text("峰值 " + top.0 + " " + top.1.replacingOccurrences(of: "M/", with: "MB/").replacingOccurrences(of: "K/", with: "KB/"))
                .font(.telemetry(11.3, .medium))
            Spacer(minLength: 1)
            let statusText = !store.proxyEnabled
                ? (store.demo ? "代理已关闭" : "内核已停止")
                : (store.demo ? "60fps 平滑采样" : (store.telemetry.streamReady ? "内核实时采样" : "等待数据"))
            HStack(spacing: 5) {
                if store.proxyEnabled {
                    Circle().fill(P.jade).frame(width: 5, height: 5)
                }
                Text(statusText)
                    .foregroundStyle(store.proxyEnabled ? P.inkSecondary : P.inkTertiary)
            }
        }
    }

    private func windowText(_ minutes: Int) -> String { minutes == 60 ? "1 小时" : "\(minutes) 分钟" }
    private func ceiling(_ peak: Double) -> Double {
        TrafficCurve.ceiling(peak,demo:store.demo)
    }
    private func indicator(_ title: String, speed: Double, dot: Color, compact: Bool, short: Bool) -> some View {
        let formatted = UnitText.rate(speed)
        let displayUnit = formatted.1
            .replacingOccurrences(of: "M/", with: "MB/")
            .replacingOccurrences(of: "K/", with: "KB/")
            .replacingOccurrences(of: "G/", with: "GB/")
        return VStack(alignment: .leading, spacing: short ? 1 : 2.5) {
            HStack(spacing: 5) {
                Circle().fill(dot).frame(width: 5.5, height: 5.5)
                Text(title)
                    .font(.ui(11.2, .medium))
                    .foregroundStyle(P.inkSecondary)
            }
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(formatted.0)
                    .font(.telemetry(short ? 19.5 : (compact ? 21.5 : 24.5), .bold))
                    .tracking(-0.6)
                    .foregroundStyle(P.inkPrimary)
                Text(displayUnit)
                    .font(.telemetry(10.8, .medium))
                    .foregroundStyle(P.inkTertiary)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.8)
        .accessibilityElement(children: .combine)
    }
}

private struct TrafficGraph: View {
    let points: [RatePoint]
    let ceiling: Double
    let window: Int
    let active: Bool
    let idle: Bool
    @State private var hover: CGFloat?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let axisDigits = max(scaleLabel(ceiling).count,scaleLabel(ceiling/2).count)
            let margin: CGFloat = max(29,CGFloat(axisDigits)*6.7+8)
            let right: CGFloat = 8
            let plotWidth = max(1, size.width - margin - right)
            let end = points.last?.time ?? Date()
            let available = end.timeIntervalSince(points.first?.time ?? end)
            let duration = min(Double(window*60),max(30,available))
            let left = end.addingTimeInterval(-duration)
            let picked = hover.flatMap { x -> RatePoint? in
                let date = left.addingTimeInterval(duration*min(max(Double((x-margin)/plotWidth),0),1))
                guard let first = points.first, date >= first.time.addingTimeInterval(-1) else { return nil }
                return points.min { abs($0.time.timeIntervalSince(date)) < abs($1.time.timeIntervalSince(date)) }
            }
            ZStack(alignment: .topLeading) {
                let graph = Canvas { context, size in
                    let top: CGFloat = 8, base = size.height-11
                    let height = max(1,base-top)
                    func x(_ sample: RatePoint) -> CGFloat {
                        margin + plotWidth * sample.time.timeIntervalSince(left) / duration
                    }
                    func y(_ value: Double) -> CGFloat {
                        if value <= 0 { return base }
                        return min(base - 1.2, base - height * min(value / ceiling, 1))
                    }
                    for col in [0.25, 0.5, 0.75] {
                        let gx = margin + plotWidth * col
                        var vGuide = Path()
                        vGuide.move(to: CGPoint(x: gx, y: top))
                        vGuide.addLine(to: CGPoint(x: gx, y: base))
                        context.stroke(vGuide, with: .color(P.hairline.opacity(0.55)), style: .init(lineWidth: 0.5))
                    }
                    for factor in [1.0,0.5,0.0] {
                        let value = factor * ceiling
                        let row = y(value)
                        var guide = Path()
                        guide.move(to: CGPoint(x: margin,y: row))
                        guide.addLine(to: CGPoint(x: size.width-right, y: row))
                        context.stroke(guide,with: .color(P.hairline),style: .init(lineWidth: 0.65,dash: factor == 0 ? [] : [3,4]))
                        context.draw(Text(scaleLabel(value)).font(.telemetry(10.5)).foregroundStyle(P.inkTertiary),
                                     at: CGPoint(x: margin-6,y: row),anchor: .trailing)
                    }
                    guard let final = points.last else { return }
                    for down in [true,false] {
                        let ink = down ? P.sky : P.coral
                        let track = points.map { CGPoint(x:x($0),y:y(down ? $0.down : $0.up)) }
                        guard let first = track.first, let last = track.last else { continue }
                        var lines = Path()
                        lines.move(to: first)
                        for segment in TrafficCurve.segments(track) {
                            lines.addCurve(to: segment.end, control1: segment.control1, control2: segment.control2)
                        }
                        var area = lines
                        area.addLine(to: .init(x: last.x,y: base))
                        area.addLine(to: .init(x: first.x,y: base))
                        area.closeSubpath()
                        let gradient = Gradient(colors: down ? [P.sky.opacity(0.22),P.sky.opacity(0.05),P.sky.opacity(0.0)]
                                                           : [ink.opacity(0.13),ink.opacity(0.0)])
                        context.fill(area,with: .linearGradient(gradient,startPoint: CGPoint(x: 0,y: top),endPoint: CGPoint(x: 0,y: base)))
                        context.stroke(lines,with: .color(ink),style: .init(lineWidth: down ? 2.0 : 1.55,lineCap: .round,lineJoin: .round))
                        if let picked {
                            var cursor = Path()
                            cursor.move(to: .init(x: x(picked),y: top))
                            cursor.addLine(to: .init(x: x(picked),y: base))
                            if down { context.stroke(cursor,with: .color(P.borderStrong),lineWidth: 1) }
                            marker(&context,at: .init(x: x(picked),y: y(down ? picked.down : picked.up)),ink: ink)
                        } else if active && (down || final.down == 0) {
                            marker(&context,at: last,ink: ink)
                        }
                    }
                }
                ChartBacking(graph:graph,size:size,sample:points.last,window:window,
                             ceiling:ceiling,idle:idle,animated:!reduce)
                    .opacity(picked == nil ? 1 : 0)
                    .allowsHitTesting(false)
                if picked != nil {
                    graph
                }
                if let picked, let hover {
                    VStack(alignment: .leading,spacing: 3) {
                        Text(picked.time, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute().second()).foregroundStyle(P.inkSecondary)
                        Text("↓ " + UnitText.compact(picked.down)).foregroundStyle(P.skyInk)
                        Text("↑ " + UnitText.compact(picked.up)).foregroundStyle(P.coralInk)
                    }.font(.telemetry(10.5,.medium)).padding(7).meridianGlass(.popover,cornerRadius: 9)
                    .offset(x: max(0,min(size.width-108, hover > size.width*0.57 ? hover-113 : hover+10)), y: 2)
                    .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case let .active(location) = phase { hover = location.x } else { hover = nil }
            }
            .onChange(of: window) { hover = nil }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("实时吞吐曲线")
        .accessibilityValue("最近 \(window) 分钟")
    }

    private func marker(_ ctx: inout GraphicsContext, at point: CGPoint, ink: Color) {
        let path = Path.dot(at: point, radius: 3.7)
        ctx.fill(path,with: .color(Color(rgb: scheme == .dark ? 0x1A1F2B : 0xFFFFFF)))
        ctx.stroke(path,with: .color(ink),lineWidth: 1.8)
    }

    private func scaleLabel(_ bytes: Double) -> String {
        if bytes == 0 { return "0" }
        let (n,u) = UnitText.rate(bytes)
        return n.replacingOccurrences(of: #"\.0+$"#,with: "",options: .regularExpression) + u.prefix(1)
    }
}
