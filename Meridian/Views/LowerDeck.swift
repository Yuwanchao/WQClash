import MeridianCore
import SwiftUI

enum UnitText {
    static func volume(_ bytes: Int64) -> String {
        let value = Double(bytes)
        if value >= 1073741824 { return String(format: "%.1f GB", value / 1073741824) }
        if value >= 1048576 { return String(format: "%.1f MB", value / 1048576) }
        if value >= 1024 { return String(format: "%.0f KB", value / 1024) }
        return "\(bytes) B"
    }
    static func rate(_ bytes: Double, precise: Bool = false) -> (String, String) {
        let value = max(0, bytes)
        if value >= 1073741824 { return (String(format: "%.2f", value / 1073741824), "G/s") }
        if value >= 1048576 {
            return (String(format: precise || value < 10485760 ? "%.2f" : "%.1f", value / 1048576), "M/s")
        }
        if value >= 1024 { return (String(format: "%.0f", value / 1024), "K/s") }
        return (String(format: "%.0f", value), "B/s")
    }
    static func shortRate(_ bytes: Double) -> String {
        let value = max(0, bytes)
        if value >= 1073741824 { return String(format: "%.1fG", value / 1073741824) }
        if value >= 1048576 {
            return String(format: value >= 10485760 ? "%.1fM" : "%.2fM", value / 1048576)
        }
        if value >= 1024 { return String(format: "%.0fK", value / 1024) }
        return "\(Int(value))B"
    }
    static func compact(_ speed: Double) -> String {
        let (number, unit) = rate(speed, precise: true)
        return "\(number) \(unit)"
    }
    static func age(_ time: Date, now: Date = .now) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(time) / 60))
        if minutes == 0 { return "刚刚" }
        if minutes < 60 { return "\(minutes) 分钟前" }
        if minutes < 1440 { return "\(minutes / 60) 小时前" }
        return "\(minutes / 1440) 天前"
    }
}

struct DeckCard<Action: View, Main: View, Footer: View>: View {
    let title: String
    let icon: String
    var embedded = false
    @ViewBuilder var action: () -> Action
    @ViewBuilder var main: (CGSize) -> Main
    @ViewBuilder var footer: () -> Footer
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let iconShape = RoundedRectangle(cornerRadius: 6.5, style: .continuous)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ZStack {
                    iconShape.fill(dark ? Color.white.opacity(0.065) : Color(rgb: 0xF2F5F9))
                        .overlay(iconShape.strokeBorder(P.hairline, lineWidth: 0.65))
                    Image(systemName: icon)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(P.skyInk)
                }
                .frame(width: 23, height: 23)
                .accessibilityHidden(true)

                Text(title).font(.ui(13.4, .semibold)).tracking(-0.2)
                Spacer(minLength: 2)
                action()
            }.frame(height: 24)
            GeometryReader { proxy in main(proxy.size) }
            VStack(spacing: 0) {
                Hairline()
                Spacer(minLength: 0)
                HStack(spacing: 5) { footer() }
                    .font(.ui(11.3)).foregroundStyle(P.inkTertiary).lineLimit(1).minimumScaleFactor(0.82)
                    .frame(height: 18)
            }.frame(height: 28)
        }
        .padding(.vertical, embedded ? 15 : 15)
        .padding(.horizontal, embedded ? 18 : 17)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            if !embedded {
                Color.clear.meridianGlass(.deckCard, cornerRadius: 17)
            }
        }
    }
}

struct FlowBadge {
    let symbol: String
    let tone: Tone
    let title: String
    let shortName: String

    init(_ host: String) {
        let lower = host.lowercased()
        switch lower {
        case let h where h.contains("github") || h.contains("gitlab"):
            (symbol, tone, title, shortName) = ("chevron.left.forwardslash.chevron.right", .jade, host, "GitHub")
        case let h where h.contains("googlevideo") || h.contains("youtube") || h.contains("ytimg"):
            (symbol, tone, title, shortName) = ("play.tv.fill", .wisteria, lower.contains("googlevideo.com") ? "googlevideo.com" : host, "YouTube")
        case let h where h.contains("netflix") || h.contains("nflxvideo") || h.contains("disney") || h.contains("bamgrid") || h.contains("bilibili") || h.contains("hdslb") || h.contains("tiktok"):
            let label = (h.contains("netflix") || h.contains("nflxvideo")) ? "Netflix"
                : ((h.contains("disney") || h.contains("bamgrid")) ? "Disney+"
                    : (h.contains("tiktok") ? "TikTok" : "Bilibili"))
            (symbol, tone, title, shortName) = ("play.tv.fill", .rose, host, label)
        case let h where h.contains("claude") || h.contains("anthropic"):
            (symbol, tone, title, shortName) = ("sparkles", .coral, host, "Claude")
        case let h where h.contains("openai") || h.contains("chatgpt") || h.contains("oaistatic"):
            (symbol, tone, title, shortName) = ("sparkles", .jade, host, "ChatGPT")
        case let h where h.contains("gemini"):
            (symbol, tone, title, shortName) = ("wand.and.stars", .sky, host, "Gemini")
        case let h where h.contains("cursor"):
            (symbol, tone, title, shortName) = ("sparkles", .wisteria, host, "Cursor")
        case let h where h.contains("telegram") || h.hasSuffix("t.me"):
            (symbol, tone, title, shortName) = ("paperplane.fill", .sky, host, "Telegram")
        case let h where h.contains("discord"):
            (symbol, tone, title, shortName) = ("bubble.left.and.bubble.right.fill", .wisteria, host, "Discord")
        case let h where h.contains("spotify") || h.contains("scdn.co"):
            (symbol, tone, title, shortName) = ("waveform", .jade, host, "Spotify")
        case let h where h.contains("twitter") || h.contains("twimg") || h == "x.com" || h.hasSuffix(".x.com"):
            (symbol, tone, title, shortName) = ("at", .sky, host, "X")
        case let h where h.contains("icloud") || h.contains("apple") || h.contains("mzstatic"):
            let label = h.contains("icloud") ? "iCloud" : "Apple"
            (symbol, tone, title, shortName) = ("icloud.fill", .teal, host, label)
        case let h where h.contains("feishu") || h.contains("larksuite"):
            (symbol, tone, title, shortName) = ("bolt.horizontal.icloud.fill", .teal, host, "Feishu")
        case let h where h.contains("googleapis") || h.contains("google") || h.contains("gstatic") || h.contains("1e100") || h.contains("cloudflare"):
            let label = h.contains("cloudflare") ? "Cloudflare" : "Google"
            (symbol, tone, title, shortName) = ("bolt.horizontal.icloud.fill", .sky, host, label)
        default:
            let parts = host.split(separator: ".").map(String.init)
            let fallback = parts.count >= 2 ? parts[parts.count - 2].capitalized : host
            (symbol, tone, title, shortName) = ("globe", .wisteria, host, String(fallback.prefix(9)))
        }
    }
}

struct HostFlowGroup: Identifiable {
    let id: String
    let host: String
    let chain: String
    let processSummary: String
    let count: Int
    let speed: Double
    let totalBytes: Int64

    static func aggregate(_ links: [Flow]) -> [HostFlowGroup] {
        var buckets: [String: (chain: String, process: String, count: Int, speed: Double, bytes: Int64)] = [:]
        for item in links {
            let key = item.host.lowercased()
            if var existing = buckets[key] {
                if item.speed > existing.speed {
                    existing.chain = item.displayChain
                    existing.process = item.process
                }
                existing.count += 1
                existing.speed += item.speed
                existing.bytes += item.totalBytes
                buckets[key] = existing
            } else {
                buckets[key] = (item.displayChain, item.process, 1, item.speed, item.totalBytes)
            }
        }
        let items = buckets.map { key, v in
            HostFlowGroup(
                id: key,
                host: links.first { $0.host.lowercased() == key }?.host ?? key,
                chain: v.chain,
                processSummary: v.process,
                count: v.count,
                speed: v.speed,
                totalBytes: v.bytes
            )
        }
        return items.sorted { a, b in
            let qa = a.speed >= 4096 ? Int64(a.speed / 2048) : 0
            let qb = b.speed >= 4096 ? Int64(b.speed / 2048) : 0
            if qa != qb { return qa > qb }
            if (a.speed > 64) != (b.speed > 64) { return a.speed > 64 }
            if a.totalBytes != b.totalBytes { return a.totalBytes > b.totalBytes }
            return a.id < b.id
        }
    }
}

// MARK: - Bottom-Right Jewel Telemetry Capsule & Expanded Panoramic Popover

struct JewelTelemetryCapsule: View {
    let store: AppStore
    let compact: Bool
    @Binding var expanded: Bool
    @State private var slotNames: [String] = []
    @State private var slotTones: [String: Tone] = [:]
    @State private var lastSlotRefresh: Date = .distantPast
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme

    private var links: [Flow] { store.proxyEnabled ? store.telemetry.links : [] }
    private var slotCount: Int { compact ? 2 : 3 }

    private struct RawAppMetric {
        let name: String
        let tone: Tone
        var speed: Double
        var bytes: Int64
    }

    private struct AppSlotItem: Identifiable {
        let id: String
        let name: String
        let tone: Tone
        let metric: String
        let placeholder: Bool
    }

    private func aggregateByApp(_ currentLinks: [Flow]) -> (map: [String: RawAppMetric], ranked: [RawAppMetric]) {
        let grouped = HostFlowGroup.aggregate(currentLinks)
        var byApp: [String: RawAppMetric] = [:]
        for item in grouped {
            let badge = FlowBadge(item.host)
            if var cur = byApp[badge.shortName] {
                cur.speed += item.speed
                cur.bytes += item.totalBytes
                byApp[badge.shortName] = cur
            } else {
                byApp[badge.shortName] = RawAppMetric(
                    name: badge.shortName,
                    tone: badge.tone,
                    speed: item.speed,
                    bytes: item.totalBytes
                )
            }
        }
        let ranked = byApp.values.sorted { a, b in
            let qa = a.speed >= 2048 ? Int64(a.speed / 1024) : 0
            let qb = b.speed >= 2048 ? Int64(b.speed / 1024) : 0
            if qa != qb { return qa > qb }
            if a.bytes != b.bytes { return a.bytes > b.bytes }
            return a.name < b.name
        }
        return (byApp, ranked)
    }

    private func refreshSlots(force: Bool = false) {
        guard store.proxyEnabled, !links.isEmpty else {
            if !slotNames.isEmpty { slotNames = [] }
            return
        }
        let (byApp, ranked) = aggregateByApp(links)
        for entry in ranked { slotTones[entry.name] = entry.tone }

        let maxTracked = 3
        if force || slotNames.isEmpty {
            slotNames = Array(ranked.prefix(maxTracked).map(\.name))
            lastSlotRefresh = .now
            return
        }
        if hovering { return }

        let now = Date.now
        let elapsed = now.timeIntervalSince(lastSlotRefresh)
        let topChallenger = ranked.first { !slotNames.contains($0.name) }
        let hasHighBurst = (topChallenger?.speed ?? 0) >= 256 * 1024
        let hasMissing = slotNames.contains { byApp[$0] == nil }

        let minInterval: TimeInterval = hasHighBurst ? 1.8 : (hasMissing ? 2.4 : TelemetryLayout.slotHysteresisInterval)
        guard elapsed >= minInterval else { return }

        // Keep existing survivors in their exact relative slot positions so pills never play musical chairs.
        var next = slotNames.filter { byApp[$0] != nil }
        for candidate in ranked where next.count < maxTracked && !next.contains(candidate.name) {
            next.append(candidate.name)
        }

        // Only allow an unslotted challenger to replace the weakest slot in-place when it leads decisively.
        if next.count == maxTracked,
           let challenger = ranked.first(where: { !next.contains($0.name) }),
           challenger.speed >= 16 * 1024,
           let weakestIdx = next.indices.min(by: {
               let a = byApp[next[$0]]?.speed ?? 0
               let b = byApp[next[$1]]?.speed ?? 0
               return a < b
           }) {
            let weakestSpeed = byApp[next[weakestIdx]]?.speed ?? 0
            if challenger.speed > weakestSpeed * 2.2 + 8192 {
                next[weakestIdx] = challenger.name
            }
        }

        if next != slotNames {
            slotNames = next
        }
        lastSlotRefresh = now
    }

    private var fixedSlots: [AppSlotItem] {
        let (byApp, ranked) = aggregateByApp(links)
        var names = Array(slotNames.prefix(slotCount))
        if names.isEmpty {
            names = Array(ranked.prefix(slotCount).map(\.name))
        }
        var items: [AppSlotItem] = names.enumerated().map { idx, name in
            if let live = byApp[name] {
                let text = live.speed >= 128 ? UnitText.shortRate(live.speed) : (live.bytes > 0 ? UnitText.volume(live.bytes) : "0B")
                return AppSlotItem(id: "slot-\(idx)", name: name, tone: live.tone, metric: text, placeholder: false)
            }
            let fallbackTone = slotTones[name] ?? .sky
            return AppSlotItem(id: "slot-\(idx)", name: name, tone: fallbackTone, metric: "0B", placeholder: false)
        }
        while items.count < slotCount {
            let idx = items.count
            items.append(AppSlotItem(id: "slot-\(idx)", name: "空闲", tone: .sky, metric: "—", placeholder: true))
        }
        return items
    }

    var body: some View {
        let dark = scheme == .dark
        let down = UnitText.rate(store.telemetry.down)
        let downUnit = down.1
            .replacingOccurrences(of: "M/", with: "MB/")
            .replacingOccurrences(of: "K/", with: "KB/")
            .replacingOccurrences(of: "G/", with: "GB/")
        let upText = UnitText.compact(store.telemetry.up)
            .replacingOccurrences(of: "M/", with: "MB/")
            .replacingOccurrences(of: "K/", with: "KB/")

        let capsuleWidth: CGFloat = compact ? 520 : 696
        let speedWidth: CGFloat = compact ? 112 : 124
        let sparkWidth: CGFloat = compact ? 86 : 114
        let pillWidth: CGFloat = compact ? 98 : 102
        let slotsWidth: CGFloat = compact ? 202 : 318
        let recentWave = Array(store.telemetry.history.points.suffix(32))
        let slots = (links.isEmpty && slotNames.isEmpty) ? [] : fixedSlots
        let telemetryAccessibilityValue: String = {
            var parts = ["下载 \(down.0) \(downUnit)，上传 \(upText)"]
            if !store.proxyEnabled {
                parts.append("代理已暂停")
            } else if links.isEmpty && slotNames.isEmpty {
                parts.append("本次累计 \(UnitText.volume(store.telemetry.bytes))")
            } else {
                let activeApps = slots
                    .filter { !$0.placeholder }
                    .map { "\($0.name) \($0.metric)" }
                if !activeApps.isEmpty {
                    parts.append("主要应用：\(activeApps.joined(separator: "，"))")
                }
                parts.append("\(links.count) 条活跃连接")
            }
            return parts.joined(separator: "，")
        }()

        Button {
            expanded.toggle()
        } label: {
            HStack(spacing: 0) {
                // 1. Fixed-width Speed Readout + Rolling Sparkline
                HStack(spacing: compact ? 8 : 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(store.proxyEnabled ? P.sky : P.coral)
                                .frame(width: 5.5, height: 5.5)
                            Text("实时 · ↑ " + upText)
                                .font(.telemetry(10.5, .medium))
                                .foregroundStyle(P.inkSecondary)
                                .lineLimit(1)
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 3.5) {
                            Text(down.0)
                                .font(.telemetry(compact ? 20.5 : 23, .bold))
                                .tracking(-0.65)
                                .foregroundStyle(dark ? Color.white : Color(rgb: 0x183554))
                            Text(downUnit)
                                .font(.telemetry(11.3, .medium))
                                .foregroundStyle(P.inkSecondary)
                        }
                        .lineLimit(1)
                        .minimumScaleFactor(0.84)
                    }
                    .frame(width: speedWidth, alignment: .leading)
                    .transaction { $0.animation = nil }

                    MiniWaveSparkline(
                        points: recentWave,
                        active: store.proxyEnabled,
                        demo: store.demo
                    )
                    .frame(width: sparkWidth, height: compact ? 36 : 38)
                }

                Spacer(minLength: compact ? 10 : 14)

                // 2. Stationary Vertical Hairline Divider
                Rectangle()
                    .fill(P.hairline)
                    .frame(width: 0.8, height: compact ? 32 : 34)

                Spacer(minLength: compact ? 10 : 14)

                // 3. Fixed-Grid App Slots (Zero Horizontal Shift)
                Group {
                    if links.isEmpty && slotNames.isEmpty {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(store.proxyEnabled ? P.jade.opacity(0.75) : P.inkTertiary.opacity(0.5))
                                .frame(width: 5.5, height: 5.5)
                            Text(store.proxyEnabled ? "本次累计 " + UnitText.volume(store.telemetry.bytes) : "代理已暂停")
                                .font(.telemetry(11.3, .medium))
                                .foregroundStyle(P.inkSecondary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 11)
                        .frame(width: slotsWidth, height: 29)
                        .background(
                            dark ? Color.white.opacity(0.05) : Color.white.opacity(0.68),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(P.hairline, lineWidth: 0.65)
                        )
                    } else {
                        HStack(spacing: 6) {
                            ForEach(slots) { slot in
                                HStack(spacing: 5) {
                                    Circle()
                                        .fill(slot.placeholder ? P.inkTertiary.opacity(0.32) : slot.tone.base)
                                        .frame(width: 6, height: 6)
                                    Text(slot.name)
                                        .font(.ui(11.2, slot.placeholder ? .medium : .semibold))
                                        .foregroundStyle(slot.placeholder ? P.inkTertiary.opacity(0.7) : P.inkPrimary)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    Spacer(minLength: 3)
                                    Text(slot.metric)
                                        .font(.telemetry(10.8, .semibold))
                                        .foregroundStyle(slot.placeholder ? P.inkTertiary.opacity(0.6) : slot.tone.ink)
                                        .lineLimit(1)
                                        .fixedSize()
                                }
                                .padding(.horizontal, 8.5)
                                .frame(width: pillWidth, height: 29)
                                .background(
                                    slot.placeholder
                                        ? (dark ? Color.white.opacity(0.025) : Color.white.opacity(0.36))
                                        : (dark ? Color.white.opacity(0.06) : Color.white.opacity(0.74)),
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(
                                            slot.placeholder ? P.hairline.opacity(0.55) : P.hairline,
                                            lineWidth: 0.65
                                        )
                                )
                            }
                        }
                        .frame(width: slotsWidth, height: 29, alignment: .leading)
                    }
                }
                .transaction { $0.animation = nil }

                Spacer(minLength: compact ? 6 : 10)

                // 4. Fixed-width Trailing Active Trigger
                Text(expanded ? "收起 ▾" : "\(links.count) 活跃 ▴")
                    .font(.telemetry(11.3, .semibold))
                    .foregroundStyle(P.skyInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(width: 55, alignment: .trailing)
                    .transaction { $0.animation = nil }
            }
            .padding(.horizontal, compact ? 15 : 18)
            .frame(width: capsuleWidth, height: 74)
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(SoftPress())
        .focusable(false)
        .focusEffectDisabled()
        .meridianGlass(.spatialSheet, cornerRadius: 22)
        .overlay {
            if expanded {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(P.sky.opacity(dark ? 0.55 : 0.40), lineWidth: 1.3)
                    .allowsHitTesting(false)
            }
        }
        .onHover { inside in
            hovering = inside
            if !inside { refreshSlots(force: false) }
        }
        .onAppear { refreshSlots(force: true) }
        .onChange(of: store.activeID) { _, _ in refreshSlots(force: true) }
        .onChange(of: store.proxyEnabled) { _, _ in refreshSlots(force: true) }
        .onChange(of: store.telemetry.history.points.last?.time) { _, _ in refreshSlots(force: false) }
        .popoverTriggerAccessibility(
            label: "实时速率",
            expanded: expanded,
            hint: expanded ? "点击收起吞吐波形与活跃域名流向" : "点击展开 10m/30m/1h 吞吐波形与活跃域名流向",
            valuePrefix: telemetryAccessibilityValue
        )
        .help("点击展开 10m/30m/1h 吞吐波形与活跃域名流向")
        .accessibilityIdentifier("overview.telemetryCapsule")
        .meridianPopover(isPresented: $expanded, arrowEdge: .top, scheme: store.theme.scheme) {
            TelemetryDetailPopover(store: store) {
                expanded = false
                store.navigate(.connections)
            }
        }
    }
}

private struct MiniWaveSparkline: View {
    let points: [RatePoint]
    let active: Bool
    let demo: Bool

    var body: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height
            let top: CGFloat = 5
            let base = h - 4
            let usableH = max(1, base - top)
            guard points.count > 1 else {
                var flat = Path()
                flat.move(to: CGPoint(x: 2, y: base - 1.5))
                flat.addLine(to: CGPoint(x: w - 5, y: base - 1.5))
                context.stroke(flat, with: .color(P.sky.opacity(0.35)), style: .init(lineWidth: 1.6, lineCap: .round))
                return
            }
            let peak = max(points.map(\.down).max() ?? 0, points.map(\.up).max() ?? 0)
            // Keep a calm 128 KB/s floor so tiny background heartbeats stay tranquil instead of jumping vertically.
            let ceilVal = max(131_072, TrafficCurve.ceiling(peak, demo: demo))
            let coords: [CGPoint] = points.enumerated().map { idx, pt in
                let x = 2 + (w - 7) * CGFloat(idx) / CGFloat(max(1, points.count - 1))
                let ratio = active ? min(1, max(0, pt.down / ceilVal)) : 0
                let y = base - usableH * CGFloat(ratio)
                return CGPoint(x: x, y: min(base - 1, max(top, y)))
            }
            guard let first = coords.first, let last = coords.last else { return }
            var line = Path()
            line.move(to: first)
            for seg in TrafficCurve.segments(coords) {
                line.addCurve(to: seg.end, control1: seg.control1, control2: seg.control2)
            }
            var area = line
            area.addLine(to: CGPoint(x: last.x, y: base))
            area.addLine(to: CGPoint(x: first.x, y: base))
            area.closeSubpath()
            context.fill(
                area,
                with: .linearGradient(
                    Gradient(colors: [P.sky.opacity(0.26), P.sky.opacity(0.0)]),
                    startPoint: CGPoint(x: 0, y: top),
                    endPoint: CGPoint(x: 0, y: base)
                )
            )
            context.stroke(
                line,
                with: .color(P.sky),
                style: .init(lineWidth: 1.9, lineCap: .round, lineJoin: .round)
            )
            if active {
                context.fill(.dot(at: last, radius: 2.9), with: .color(P.sky))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct TelemetryDetailPopover: View {
    let store: AppStore
    let onOpenConnections: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            ThroughputCard(store: store, embedded: true)
                .frame(width: 392)
            Rectangle()
                .fill(P.hairline)
                .frame(width: 0.8)
                .padding(.vertical, 14)
            FlowCard(store: store, embedded: true, onOpenConnections: onOpenConnections)
                .frame(width: 392)
        }
        .frame(width: 785, height: 256)
        .meridianGlass(.popover, cornerRadius: 20)
        .visualBase()
        .focusEffectDisabled()
    }
}

struct FlowCard: View {
    let store: AppStore
    var embedded = false
    var onOpenConnections: (() -> Void)? = nil
    @State private var hoveredFlowID: String?
    @State private var frozenHosts: [String] = []
    private var links: [Flow] { store.proxyEnabled ? store.telemetry.links : [] }

    private var groupedFlows: [HostFlowGroup] {
        let sorted = HostFlowGroup.aggregate(links)
        guard hoveredFlowID != nil, !frozenHosts.isEmpty else { return sorted }
        let lookup = Dictionary(uniqueKeysWithValues: sorted.map { ($0.id, $0) })
        let pinned = frozenHosts.compactMap { lookup[$0] }
        let pinnedSet = Set(pinned.map(\.id))
        return pinned + sorted.filter { !pinnedSet.contains($0.id) }
    }

    private func openConnections() {
        if let onOpenConnections { onOpenConnections() }
        else { store.navigate(.connections) }
    }

    var body: some View {
        let grouped = groupedFlows
        DeckCard(title: embedded ? "活跃域名流向" : "活跃流向", icon: "arrow.up.right", embedded: embedded) {
            Button(action: openConnections) {
                HStack(spacing: 3.5) {
                    Text("全部 \(links.count) 条连接")
                    Image(systemName: "chevron.right").font(.system(size: 8.5, weight: .bold))
                }
                .font(.ui(11.2, .semibold))
                .foregroundStyle(P.skyInk)
                .padding(.horizontal, 9).frame(height: 22)
                .background(P.skyWash, in: Capsule())
            }
            .buttonStyle(SoftPress())
            .focusable(false)
            .focusEffectDisabled()
            .accessibilityIdentifier("flows.all")
        } main: { size in
            if grouped.isEmpty {
                if store.usesSubscription && store.proxyEnabled && !store.proxyStatus.managed {
                    VStack(spacing: size.height < 153 ? 6 : 9) {
                        Image(systemName: "point.3.connected.trianglepath.dotted")
                            .font(.system(size: 21, weight: .light)).foregroundStyle(P.sky)
                        Text("暂无活跃连接").font(.ui(13, .medium))
                        Text(store.connectionHint).font(.ui(11.5)).foregroundStyle(P.inkSecondary)
                            .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.9)
                        HStack(spacing: 7) {
                            Button("开启系统代理") { store.toggleAccess() }
                                .buttonStyle(OutlineAction(tone: .jade, height: 26))
                                .focusable(!embedded)
                                .focusEffectDisabled()
                                .accessibilityIdentifier("flow.enableProxy")
                                .disabled(store.busy || store.switching || store.profileBusy)
                            Button("复制终端命令") { store.copyShellProxyCommand() }
                                .buttonStyle(OutlineAction(height: 26))
                                .focusable(!embedded)
                                .focusEffectDisabled()
                                .accessibilityIdentifier("flow.copyProxy")
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    EmptyState(
                        icon: "point.3.connected.trianglepath.dotted",
                        title: store.proxyEnabled ? "暂无活跃连接" : "代理已关闭",
                        detail: store.connectionHint
                    )
                }
            } else {
                let visibleCount = min(grouped.count, size.height >= 200 ? 5 : 4)
                let slots = max(4, visibleCount)
                let topSpeed = max(grouped.prefix(visibleCount).map(\.speed).max() ?? 1, 64 * 1024)
                let rowHeight = min(44, (size.height - 6) / CGFloat(slots))
                VStack(spacing: 1) {
                    ForEach(Array(grouped.prefix(visibleCount).enumerated()), id: \.element.id) { index, flow in
                        let badge = FlowBadge(flow.host)
                        let hot = hoveredFlowID == flow.id
                        let ratio = min(1, max(0.08, flow.speed / topSpeed))
                        let isDirect = flow.chain.contains("直连") || flow.chain.uppercased().contains("DIRECT")
                        let dotColor = isDirect ? P.jade : P.sky
                        let boxSize: CGFloat = rowHeight < 37 ? 23 : 25
                        let boxShape = RoundedRectangle(cornerRadius: 7, style: .continuous)
                        Button(action: openConnections) {
                            HStack(spacing: 10) {
                                ZStack {
                                    boxShape.fill(badge.tone.wash)
                                        .overlay(boxShape.strokeBorder(badge.tone.base.opacity(0.20), lineWidth: 0.65))
                                    Image(systemName: badge.symbol)
                                        .font(.system(size: rowHeight < 37 ? 10.5 : 11.2, weight: .semibold))
                                        .foregroundStyle(badge.tone.ink)
                                }
                                .frame(width: boxSize, height: boxSize)
                                .accessibilityHidden(true)

                                VStack(alignment: .leading, spacing: rowHeight < 37 ? 0.5 : 1.5) {
                                    HStack(spacing: 5) {
                                        Text(badge.title)
                                            .font(.ui(12.2, .semibold))
                                            .foregroundStyle(P.inkPrimary)
                                            .truncationMode(.middle)
                                        if flow.count > 1 {
                                            Text("×\(flow.count)")
                                                .font(.telemetry(9.8, .semibold))
                                                .foregroundStyle(P.inkTertiary)
                                                .fixedSize()
                                        }
                                    }
                                    HStack(spacing: 4.5) {
                                        Circle().fill(dotColor).frame(width: 4.5, height: 4.5)
                                        Text(flow.chain)
                                            .font(.ui(10.6, .regular))
                                            .foregroundStyle(P.inkSecondary)
                                            .truncationMode(.tail)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)

                                VStack(alignment: .trailing, spacing: 3) {
                                    Text(flow.speed < 32 && flow.totalBytes > 0 ? UnitText.volume(flow.totalBytes) : UnitText.compact(flow.speed))
                                        .font(.telemetry(11.6, flow.speed < 32 ? .medium : .semibold))
                                        .foregroundStyle(flow.speed < 1024 ? P.inkSecondary : P.inkPrimary)
                                        .lineLimit(1)
                                    Capsule()
                                        .fill(P.recessed)
                                        .frame(width: 44, height: 2.6)
                                        .overlay(alignment: .trailing) {
                                            Capsule()
                                                .fill(dotColor.opacity(flow.speed >= 32 ? 0.76 : 0.22))
                                                .frame(width: 44 * (flow.speed >= 32 ? ratio : 0.14))
                                        }
                                }
                                .fixedMetricSlot(width: TelemetryLayout.flowSpeedColumnWidth)
                            }
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                            .frame(height: rowHeight)
                            .background(
                                hot ? P.recessed.opacity(0.9) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(SoftPress())
                        .focusable(false)
                        .focusEffectDisabled()
                        .onHover { enter in
                            if enter {
                                if hoveredFlowID == nil { frozenHosts = grouped.map(\.id) }
                                hoveredFlowID = flow.id
                            } else if hoveredFlowID == flow.id {
                                hoveredFlowID = nil
                                frozenHosts = []
                            }
                        }
                        .help(flow.host + " · " + flow.processSummary)
                        .overlay(alignment: .top) {
                            if index > 0 && !hot { Hairline().padding(.horizontal, 6) }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.top, 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        } footer: {
            let udp = links.filter(\.udp).count
            Text("TCP \(links.count - udp) · UDP \(udp)").font(.telemetry(11.2, .medium))
            Spacer(minLength: 1)
            Text((hoveredFlowID != nil ? "悬停已锁定排序 · " : "") + "\(grouped.count) 个活跃域名")
        }
    }
}

// MARK: - Dual-Gauge Exit Purity & Geolocation Consensus Popover

struct PurityDetailPopover: View {
    let store: AppStore

    var body: some View {
        let quality = store.quality
        let missing = store.locationFailed ? "无数据" : "待测"
        let risk = quality.score.map { max(0, min(100, 100 - $0)) }
        let purityTone: Tone = {
            guard let s = quality.score else { return .jade }
            return s >= 80 ? .jade : (s >= 60 ? .coral : .rose)
        }()
        let trustTone: Tone = {
            guard let t = quality.trust else { return .sky }
            return t >= 80 ? .sky : (t >= 60 ? .coral : .rose)
        }()

        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(P.jadeWash)
                    Image(systemName: "shield.lefthalf.filled")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(P.jadeInk)
                }
                .frame(width: 24, height: 24)

                Text("出口纯度与定位核验")
                    .font(.ui(13.5, .bold))
                    .foregroundStyle(P.inkPrimary)

                Spacer(minLength: 4)

                Button {
                    store.measureQuality()
                } label: {
                    HStack(spacing: 4.5) {
                        ZStack {
                            if store.probing {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 9.8, weight: .semibold))
                            }
                        }
                        .frame(width: 11, height: 11)
                        Text("复测")
                            .font(.ui(11.2, .semibold))
                    }
                    .foregroundStyle(P.inkSecondary)
                    .padding(.horizontal, 9.5)
                    .frame(height: 23)
                    .background(P.recessed, in: Capsule())
                    .overlay(Capsule().strokeBorder(P.hairline, lineWidth: 0.65))
                }
                .buttonStyle(SoftPress())
                .focusable(false)
                .focusEffectDisabled()
                .disabled(store.probing || store.scanning != nil || !store.proxyEnabled || (!store.demo && !store.canLocate))
                .accessibilityIdentifier("quality.check")
                .help(store.demo ? "刷新演示数据" : "通过当前节点向 IPPure、IP.SB、Net.Coffee 复测出口 IP、位置和可用评分。")
            }

            HStack(spacing: 9) {
                MeterPanel(
                    title: "IPPure",
                    caption: "纯净分",
                    value: quality.score,
                    badge: quality.residential.map { $0 ? "住宅 IP" : "机房 IP" } ?? missing,
                    tone: purityTone,
                    favorable: quality.residential == true,
                    diameter: 76,
                    compressed: false
                )
                MeterPanel(
                    title: "Net.Coffee",
                    caption: "信任分",
                    value: quality.trust,
                    badge: quality.native.map { $0 ? (store.demo ? "原生 IP" : "原生 IP") : "广播 IP" } ?? missing,
                    tone: trustTone,
                    favorable: quality.native == true,
                    diameter: 76,
                    compressed: false
                )
            }
            .frame(height: 110)

            HStack(spacing: 7) {
                MicroMetricCell(
                    label: "AI 亲和",
                    text: quality.ai.map { "\($0)/10" },
                    fraction: quality.ai.map { Double($0) / 10.0 },
                    color: P.sky
                )
                MicroMetricCell(
                    label: "TikTok",
                    text: quality.tiktok.map { "\($0)/10" },
                    fraction: quality.tiktok.map { Double($0) / 10.0 },
                    color: P.sky
                )
                MicroMetricCell(
                    label: "欺诈风险",
                    text: risk.map(String.init),
                    fraction: risk.map { Double($0) / 100.0 },
                    color: (risk ?? 0) <= 25 ? P.jade : ((risk ?? 0) <= 50 ? P.coral : P.rose)
                )
            }
            .frame(height: 38)

            Hairline()

            VStack(alignment: .leading, spacing: 6) {
                let disputed = quality.locationDisputed
                let citySummary = store.active?.place?.label ?? store.exitStatus
                HStack(spacing: 6) {
                    Text("三方定位来源 (IPPure / IP.SB / Net.Coffee)")
                        .font(.ui(11, .medium))
                        .foregroundStyle(P.inkSecondary)
                    Spacer(minLength: 4)
                    Text(quality.exitReports.isEmpty ? citySummary : "\(citySummary) · \(disputed ? "有分歧" : "无分歧")")
                        .font(.ui(11, .semibold))
                        .foregroundStyle(disputed ? P.coralInk : P.jadeInk)
                        .lineLimit(1)
                }

                if !quality.exitReports.isEmpty {
                    VStack(spacing: 4) {
                        ForEach(quality.exitReports, id: \.provider) { report in
                            HStack(spacing: 6) {
                                Text(report.provider.rawValue)
                                    .font(.telemetry(10.5, .medium))
                                    .foregroundStyle(P.inkTertiary)
                                    .frame(width: 66, alignment: .leading)
                                Text(report.label)
                                    .font(.ui(11))
                                    .foregroundStyle(P.inkPrimary)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                                if quality.mapProvider == report.provider {
                                    Text("地图采用")
                                        .font(.ui(9.8, .semibold))
                                        .foregroundStyle(P.skyInk)
                                        .padding(.horizontal, 5.5).padding(.vertical, 1.5)
                                        .background(P.skySoft, in: Capsule())
                                }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }

                HStack(spacing: 6) {
                    Text(quality.isp ?? (store.canLocate ? store.exitStatus : "出口待测"))
                        .font(.telemetry(10.8, .medium))
                        .foregroundStyle(P.inkTertiary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if let last = quality.checkedAt {
                        TimelineView(.everyMinute) { tick in
                            let minutes = max(0, Int(tick.date.timeIntervalSince(last) / 60))
                            Text(minutes == 0 ? "刚刚刷新" : "\(minutes)m 前")
                                .font(.telemetry(10.8))
                                .foregroundStyle(P.inkTertiary)
                                .fixedSize()
                        }
                    } else {
                        Text(store.locationFailed ? "可重试" : "自动检测中")
                            .font(.ui(10.8))
                            .foregroundStyle(P.inkTertiary)
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 344)
        .meridianGlass(.popover, cornerRadius: 20)
        .visualBase()
        .focusEffectDisabled()
    }
}

private struct MicroMetricCell: View {
    let label: String
    let text: String?
    let fraction: Double?
    let color: Color
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        VStack(alignment: .leading, spacing: 4.5) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(label)
                    .font(.ui(10.3, .medium))
                    .foregroundStyle(P.inkSecondary)
                Spacer(minLength: 2)
                Text(text ?? "—")
                    .font(.telemetry(11.2, .bold))
                    .foregroundStyle(text == nil ? P.inkTertiary : P.inkPrimary)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.82)

            GeometryReader { geo in
                Capsule()
                    .fill(P.recessed)
                    .overlay(alignment: .leading) {
                        if let fraction {
                            Capsule()
                                .fill(color.opacity(0.86))
                                .frame(width: max(4, geo.size.width * min(1, max(0.05, fraction))))
                        }
                    }
            }
            .frame(height: 2.8)
        }
        .padding(.horizontal, 8.5)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            dark ? Color.white.opacity(0.045) : Color(rgb: 0xF6F9FB),
            in: shape
        )
        .overlay(shape.strokeBorder(P.hairline, lineWidth: 0.65))
    }
}

private struct MeterPanel: View {
    let title: String
    let caption: String
    let value: Int?
    let badge: String
    let tone: Tone
    let favorable: Bool
    let diameter: CGFloat
    let compressed: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.ui(compressed ? 10.6 : 11.2, .semibold))
                    .foregroundStyle(P.inkSecondary)
                Spacer(minLength: 2)
                HStack(spacing: 3.5) {
                    Circle()
                        .fill(value == nil ? P.inkTertiary.opacity(0.45) : (favorable ? P.jade : P.coral))
                        .frame(width: 4.8, height: 4.8)
                    Text(badge)
                        .font(.ui(compressed ? 9.8 : 10.4, .semibold))
                        .foregroundStyle(favorable ? tone.ink : P.inkSecondary)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.85)

            Spacer(minLength: 2)

            ZStack {
                ArcGaugeCanvas(value: value, color: tone.base, diameter: diameter)
                VStack(spacing: 0) {
                    if let value {
                        Text(String(value))
                            .font(.telemetry(min(22, diameter * 0.30), .bold))
                            .tracking(-0.5)
                            .foregroundStyle(P.inkPrimary)
                    } else {
                        Text("—")
                            .font(.telemetry(min(18, diameter * 0.25), .medium))
                            .foregroundStyle(P.inkTertiary)
                    }
                    Text(caption)
                        .font(.ui(compressed ? 9.2 : 9.8, .medium))
                        .foregroundStyle(P.inkTertiary)
                }
                .offset(y: 2)
            }
            .frame(width: diameter, height: diameter * 0.88)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.top, compressed ? 6.5 : 8.5)
        .padding(.bottom, compressed ? 4 : 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            dark ? Color.white.opacity(0.045) : Color(rgb: 0xF6F9FB),
            in: shape
        )
        .overlay(shape.strokeBorder(P.hairline, lineWidth: 0.7))
        .accessibilityElement(children: .combine)
    }
}

private struct ArcGaugeCanvas: View {
    let value: Int?
    let color: Color
    let diameter: CGFloat

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height * 0.54)
            let lineWidth: CGFloat = diameter < 64 ? 3.8 : 4.6
            let radius = min(size.width, size.height / 0.88) / 2 - lineWidth - 3.5
            let startDeg = 135.0
            let sweepDeg = 270.0

            let ticks = 19
            let tickInner = radius + lineWidth * 0.85 + 1.5
            let tickOuter = tickInner + (diameter < 64 ? 2.0 : 2.6)
            for i in 0..<ticks {
                let fraction = Double(i) / Double(ticks - 1)
                let rad = (startDeg + sweepDeg * fraction) * .pi / 180
                let isMajor = i.isMultiple(of: 6)
                var tick = Path()
                tick.move(to: CGPoint(x: center.x + cos(rad) * tickInner, y: center.y + sin(rad) * tickInner))
                tick.addLine(to: CGPoint(x: center.x + cos(rad) * (tickOuter + (isMajor ? 0.9 : 0)),
                                         y: center.y + sin(rad) * (tickOuter + (isMajor ? 0.9 : 0))))
                context.stroke(
                    tick,
                    with: .color(isMajor ? P.borderStrong : P.hairline),
                    style: StrokeStyle(lineWidth: isMajor ? 1.1 : 0.75, lineCap: .round)
                )
            }

            var track = Path()
            track.addArc(
                center: center,
                radius: radius,
                startAngle: .degrees(startDeg),
                endAngle: .degrees(startDeg + sweepDeg),
                clockwise: false
            )
            context.stroke(
                track,
                with: .color(P.borderStrong.opacity(0.55)),
                style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
            )

            if let value {
                let pct = min(1, max(0.03, Double(value) / 100.0))
                let endDeg = startDeg + sweepDeg * pct
                var active = Path()
                active.addArc(
                    center: center,
                    radius: radius,
                    startAngle: .degrees(startDeg),
                    endAngle: .degrees(endDeg),
                    clockwise: false
                )
                context.stroke(
                    active,
                    with: .color(color),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
            }
        }
    }
}
