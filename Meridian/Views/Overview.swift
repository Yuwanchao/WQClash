import MeridianCore
import SwiftUI

// MARK: - Aviation IATA & Region Badges

enum FlightCodes {
    private static let cityIATA: [String: String] = [
        "合肥": "HFE", "上海": "SHA", "北京": "PEK", "广州": "CAN", "深圳": "SZX",
        "杭州": "HGH", "成都": "CTU", "武汉": "WUH", "南京": "NKG", "重庆": "CKG",
        "西安": "XIY", "香港": "HKG", "台北": "TPE", "新北": "TPE", "桃园": "TPE",
        "彰化": "RMQ", "台中": "RMQ", "溪湖": "RMQ", "高雄": "KHH", "台南": "TNN",
        "新加坡": "SIN", "东京": "TYO", "大阪": "KIX", "福冈": "FUK", "首尔": "ICN",
        "圣何塞": "SJC", "洛杉矶": "LAX", "旧金山": "SFO", "硅谷": "SJC", "西雅图": "SEA",
        "纽约": "JFK", "芝加哥": "ORD", "达拉斯": "DFW", "迈阿密": "MIA", "檀香山": "HNL",
        "布法罗": "BUF", "伦敦": "LHR", "曼彻斯特": "MAN", "法兰克福": "FRA", "柏林": "BER",
        "阿姆斯特丹": "AMS", "巴黎": "CDG", "悉尼": "SYD", "墨尔本": "MEL", "布里斯班": "BNE",
        "温哥华": "YVR", "多伦多": "YYZ", "蒙特利尔": "YUL", "圣保罗": "GRU", "吉隆坡": "KUL",
        "胡志明市": "SGN", "河内": "HAN", "马尼拉": "MNL", "曼谷": "BKK", "清迈": "CNX",
        "雅加达": "CGK", "金边": "PNH", "孟买": "BOM", "德里": "DEL", "钦奈": "MAA",
        "奥克兰": "AKL", "惠灵顿": "WLG", "伊斯坦布尔": "IST", "苏黎世": "ZRH", "日内瓦": "GVA",
        "米兰": "MXP", "罗马": "FCO", "华沙": "WAW", "维也纳": "VIE", "布拉格": "PRG",
        "哥本哈根": "CPH", "奥斯陆": "OSL"
    ]

    private static let regionHubIATA: [Region: String] = [
        .us: "LAX", .jp: "TYO", .hk: "HKG", .sg: "SIN", .tw: "TPE", .kr: "ICN",
        .gb: "LHR", .de: "FRA", .nl: "AMS", .fr: "CDG", .au: "SYD", .ca: "YVR",
        .br: "GRU", .cn: "SHA", .my: "KUL", .th: "BKK", .vn: "SGN", .ph: "MNL",
        .id: "CGK", .india: "BOM", .nz: "AKL", .tr: "IST", .ch: "ZRH", .it: "MXP"
    ]

    static func originIATA(_ origin: OriginCity) -> String {
        if let code = cityIATA[origin.name] { return code }
        let letters = origin.id.uppercased().filter(\.isLetter)
        if letters.count >= 3 { return String(letters.prefix(3)) }
        return "LOC"
    }

    static func originSubtitle(_ origin: OriginCity) -> String {
        switch origin.id {
        case "hongkong": return "中国香港"
        case "taipei": return "中国台湾 · 台北"
        case "singapore": return "新加坡"
        case "tokyo": return "日本 · 东京"
        default: return "中国 · " + origin.name
        }
    }

    static func destinationIATA(node: FlightNode?, mode: RouteMode, enabled: Bool, demo: Bool) -> String {
        if !demo && !enabled { return "OFF" }
        if mode == .direct || node?.region == .local { return "DIR" }
        guard let node else { return "---" }
        if let label = node.place?.label, let code = cityIATA[label] { return code }
        if let code = regionHubIATA[node.region] { return code }
        let raw = node.region.rawValue.uppercased()
        return raw.count == 2 ? raw + "X" : "EXT"
    }

    static func regionBadgeCode(_ region: Region) -> String {
        switch region {
        case .all: "ALL"
        case .local: "LO"
        case .other: "EX"
        default: region.rawValue.uppercased()
        }
    }

    static func regionTone(_ region: Region) -> Tone {
        switch region {
        case .hk, .au, .ca: .jade
        case .jp, .kr, .gb, .fr: .wisteria
        case .tw, .de, .tr: .coral
        case .sg, .us, .nl, .all: .sky
        default: .teal
        }
    }
}

// MARK: - Spatial Full-Window Overview Overlay

struct Overview: View {
    let store: AppStore
    @State private var showPurityPopover = false
    @State private var showTelemetryPopover = false

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 1040
            let compactCapsule = geometry.size.width < 1180
            let inspectorWidth: CGFloat = wide ? 326 : 298
            let stage = MercatorViewport.Stage.spatial(for: geometry.size)
            let viewport = MercatorViewport(size: geometry.size, stage: stage)

            ZStack(alignment: .topLeading) {
                if store.canLocate, let node = store.active, node.location == nil, node.region != .local {
                    let frame = RoutePlot.unlocatedFrame(in: viewport)
                    UnlocatedExitBanner(store: store, node: node)
                        .frame(width: frame.width, height: frame.height)
                        .padding(.leading, frame.minX)
                        .padding(.top, frame.minY)
                }

                BoardingPassInspector(
                    store: store,
                    width: inspectorWidth,
                    showPurityPopover: $showPurityPopover
                )
                .frame(width: inspectorWidth)
                .padding(.leading, 78)
                .padding(.top, 52)
                .padding(.bottom, 20)

                JewelTelemetryCapsule(
                    store: store,
                    compact: compactCapsule,
                    expanded: $showTelemetryPopover
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .padding(.trailing, 20)
                .padding(.bottom, 20)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
    }
}

private struct UnlocatedExitBanner: View {
    let store: AppStore
    let node: FlightNode

    private var statusAnnouncement: String {
        if store.locationFailed {
            return "\(node.displayTitle)，未取得出口 IP"
        }
        return "\(node.displayTitle)，\(store.exitStatus)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(P.jadeInk)
                Text("已选").font(.ui(11, .medium)).foregroundStyle(P.jadeInk)
                Text(node.displayTitle).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 1)
                Text(node.protocolLabel).font(.telemetry(10.5, .medium)).foregroundStyle(P.jadeInk)
            }.font(.ui(12, .semibold))
            HStack(spacing: 6) {
                if store.locationFailed {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(P.coralInk)
                    Text("未取得出口 IP").foregroundStyle(P.coralInk)
                } else {
                    Text(store.exitStatus).foregroundStyle(P.inkSecondary)
                }
                Spacer(minLength: 3)
                if !store.probing && store.scanning == nil {
                    Button(store.locationFailed ? "重试" : "检测出口") { store.measureQuality() }
                        .buttonStyle(.plain)
                        .foregroundStyle(P.skyInk)
                        .disabled(store.busy || store.switching)
                }
            }.font(.ui(11.5, .medium))
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .meridianGlass(.spatialSheet, cornerRadius: 14)
        .accessibilityIdentifier("map.routes.pending")
        .announceStatus(statusAnnouncement, priority: .status)
    }
}

// MARK: - Left Boarding-Pass Inspector Sheet

private struct BoardingPassInspector: View {
    let store: AppStore
    let width: CGFloat
    @Binding var showPurityPopover: Bool
    @State private var showRegionFilter = false

    private func modeLabel(_ item: RouteMode) -> String {
        switch item {
        case .rule: "规则分流"
        case .global: "全局代理"
        case .direct: "直接连接"
        }
    }

    private var emptyLabel: String {
        if !store.demo && store.mode == .direct { return "直连模式不经过代理节点" }
        if !store.demo && !store.proxyEnabled { return store.liveStatus }
        return "该地区暂无其他备选航线"
    }

    private func splitRole(for nodeID: String) -> (String, Tone)? {
        guard store.mode == .rule else { return nil }
        for group in store.groups where group.name != store.primaryGroup && group.name != "GLOBAL" && group.selected == nodeID {
            let lower = group.name.lowercased()
            if lower.contains("github") || lower.contains("dev") {
                return ("GitHub 分流执飞中", .jade)
            }
            if group.name.contains("流媒体") || lower.contains("youtube") || lower.contains("video") || lower.contains("media") || lower.contains("netflix") {
                return ("\(group.name)执飞中", .wisteria)
            }
            if lower.contains("ai") || lower.contains("openai") || lower.contains("claude") {
                return ("AI 专线分流执飞中", .coral)
            }
            return ("\(group.name) 分流中", .sky)
        }
        return nil
    }

    var body: some View {
        let innerWidth = width - 36
        let modeItemWidth = floor((innerWidth - 6) / 3)

        VStack(spacing: 12) {
            // 1. Header + Outbound Mode Switch
            VStack(spacing: 11) {
                HStack(spacing: 10) {
                    Button {
                        store.openSettings()
                    } label: {
                        MeridianMark()
                            .frame(width: 28, height: 28)
                            .contentShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                    }
                    .buttonStyle(SoftPress())
                    .focusEffectDisabled()
                    .meridianIconButtonAccessibility(
                        label: "打开 WQClash 设置",
                        help: "打开设置 ⌘,"
                    )
                    .accessibilityIdentifier("overview.brandSettings")

                    VStack(alignment: .leading, spacing: 2) {
                        Button {
                            store.openSettings()
                        } label: {
                            Text("WQClash")
                                .font(.ui(15, .bold))
                                .tracking(-0.35)
                                .foregroundStyle(P.inkPrimary)
                        }
                        .buttonStyle(SoftPress())
                        .focusEffectDisabled()

                        Button {
                            store.openSettings(.network)
                        } label: {
                            let statusText: String = {
                                if store.demo {
                                    return store.proxyEnabled ? "系统代理已接管 · 7897" : "演示代理已暂停"
                                }
                                return store.accessLabel.isEmpty ? "本机监听 · \(store.effectivePort)" : store.accessLabel
                            }()
                            let statusColor: Color = {
                                if store.proxyWarning != nil { return P.coralInk }
                                if store.demo { return store.proxyEnabled ? P.jadeInk : P.inkTertiary }
                                return store.proxyStatus.connected ? P.jadeInk : (store.proxyEnabled ? P.skyInk : P.coralInk)
                            }()
                            HStack(spacing: 4) {
                                if store.checkingProxy {
                                    ProgressView().controlSize(.mini)
                                }
                                Text(statusText)
                                    .font(.telemetry(11, .medium))
                                    .foregroundStyle(statusColor)
                                    .lineLimit(1)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(SoftPress())
                        .focusEffectDisabled()
                        .help(store.accessHint)
                        .accessibilityIdentifier("proxy.status")
                    }

                    Spacer(minLength: 4)

                    AccessToggle(store: store, switchOnly: true)
                        .fixedSize()
                }

                SlidingPill(
                    items: RouteMode.allCases,
                    selected: store.mode,
                    label: modeLabel,
                    height: 32,
                    itemWidth: modeItemWidth,
                    style: .quiet,
                    onSelect: store.changeMode
                )
                .disabled(store.switching || store.busy || (!store.proxyEnabled && !store.demo))
            }

            // 2. Sculptural IATA Boarding Pass Card
            BoardingPassCard(store: store, showPurityPopover: $showPurityPopover)

            // 3. Multi-Route Split & Standby Candidates
            VStack(spacing: 6) {
                HStack {
                    Text("多路分流与备选航点")
                        .font(.ui(11.3, .medium))
                        .foregroundStyle(P.inkTertiary)
                    Spacer(minLength: 4)
                    if !store.pool.isEmpty {
                        Button("全部 \(store.pool.count) ›") {
                            store.groupTab = store.primaryGroup
                            store.navigate(.proxies)
                        }
                        .buttonStyle(SoftPress())
                        .focusEffectDisabled()
                        .font(.ui(11.3, .semibold))
                        .foregroundStyle(P.skyInk)
                    }
                }
                .padding(.horizontal, 3)

                let candidates = store.alternatives
                if candidates.isEmpty {
                    Text(emptyLabel)
                        .font(.ui(11.8))
                        .foregroundStyle(P.inkTertiary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(8)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 5) {
                            ForEach(candidates) { node in
                                InspectorCandidateRow(
                                    store: store,
                                    node: node,
                                    splitRole: splitRole(for: node.id)
                                )
                            }
                        }
                        .padding(.vertical, 1)
                    }
                    .id(store.region)
                    .scrollIndicators(.automatic)
                    .accessibilityIdentifier("console.alternatives")
                }
            }
            .frame(maxHeight: .infinity)

            // 4. Region Filter + Smart Pick + Subscription/Mihomo Footer
            VStack(spacing: 10) {
                Hairline()

                HStack(spacing: 8) {
                    Button {
                        showRegionFilter.toggle()
                    } label: {
                        HStack(spacing: 5) {
                            Text(store.region.label)
                                .font(.ui(11.8, .medium))
                                .foregroundStyle(P.inkPrimary.opacity(0.85))
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(P.inkTertiary)
                        }
                        .padding(.horizontal, 11)
                        .frame(height: 35)
                        .background(P.recessed.opacity(0.95), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(P.hairline, lineWidth: 0.75)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }
                    .buttonStyle(SoftPress())
                    .focusEffectDisabled()
                    .accessibilityIdentifier("region.trigger")
                    .meridianPopover(isPresented: $showRegionFilter, arrowEdge: .bottom, scheme: store.theme.scheme) {
                        RegionPickerMenu(counts: store.areaCounts, selected: .region(store.region)) { scope in
                            if case .region(let area) = scope { store.region = area }
                            showRegionFilter = false
                        }
                    }

                    Button {
                        store.smartPick()
                    } label: {
                        HStack(spacing: 6) {
                            if store.picking {
                                ProgressView().controlSize(.mini).tint(.white)
                            } else {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Color(rgb: 0xF5C29B))
                            }
                            Text(store.picking ? "正在优选…" : "智能优选航线")
                                .font(.ui(12.3, .semibold))
                                .foregroundStyle(Color.white)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 35)
                        .background(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(P.smartPickGradient)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .strokeBorder(.white.opacity(0.20), lineWidth: 0.65)
                                )
                                .shadow(color: .black.opacity(0.18), radius: 5, y: 2)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }
                    .buttonStyle(SoftPress())
                    .focusEffectDisabled()
                    .disabled((!store.picking && !store.canRoute) || store.pool.isEmpty)
                    .accessibilityIdentifier("node.best")
                }

                HStack(spacing: 4) {
                    Button {
                        store.navigate(.subscriptions)
                    } label: {
                        let subSummary: String = {
                            if store.demo && store.profiles.isEmpty {
                                return store.sampleProfile == 0 ? "订阅 My · 30 / 100 GB" : "订阅 JP · 14 / 200 GB"
                            }
                            let name = store.currentProfile?.name ?? "本地配置"
                            if let (used, total) = store.currentProfile?.quota, total > 0 {
                                return "订阅 \(name) · \(Int(used.rounded())) / \(Int(total.rounded())) GB"
                            }
                            return "订阅 \(name)"
                        }()
                        Text(subSummary)
                            .font(.telemetry(10.8, .medium))
                            .foregroundStyle(P.inkSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .buttonStyle(SoftPress())
                    .focusEffectDisabled()
                    .help("打开订阅管理 ⌘3")

                    Button {
                        store.refreshCurrentSubscription()
                    } label: {
                        ZStack {
                            if store.profileBusy {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 9.8, weight: .semibold))
                                    .foregroundStyle(P.inkSecondary)
                            }
                        }
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(SoftPress())
                    .focusEffectDisabled()
                    .disabled(store.profileBusy || store.switching)
                    .help("更新当前订阅 ⇧⌘R")
                    .accessibilityLabel("更新当前订阅")
                    .accessibilityIdentifier("overview.refreshSubscription")

                    Spacer(minLength: 4)

                    Button {
                        store.openSettings(.network)
                    } label: {
                        let memText = store.telemetry.memory.map { " · \($0 / 1048576) MB" } ?? ""
                        let coreText = (!store.demo && !store.proxyEnabled) ? "内核已停止" : "Mihomo arm64\(memText)"
                        Text(coreText)
                            .font(.telemetry(10.8, .medium))
                            .foregroundStyle(P.inkTertiary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .buttonStyle(SoftPress())
                    .focusEffectDisabled()
                    .help("打开内核与网络设置")
                    .accessibilityIdentifier("settings.core")
                }
                .padding(.horizontal, 2)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .meridianGlass(.spatialSheet, cornerRadius: 22)
        .contextMenu {
            if store.canLocate && store.pool.count > 1 {
                Button(store.scanning == nil ? "定位本组全部出口" : "停止定位") { store.locateGroup(store.pool) }
                    .disabled(store.scanning == nil && (store.probing || store.switching || store.busy))
            }
        }
    }
}

private struct BoardingPassCard: View {
    let store: AppStore
    @Binding var showPurityPopover: Bool
    @Environment(\.colorScheme) private var scheme

    private var distanceLabel: String {
        if !store.demo && !store.proxyEnabled { return "已停止" }
        if store.mode == .direct || store.active?.region == .local { return "本机直连" }
        guard let loc = store.active?.location else { return store.probing ? "定位中…" : "待定位" }
        let km = GreatCircle(from: store.origin.coord, to: loc).km
        let prefix = store.active?.hasVerifiedLocation == true ? "" : "≈ "
        return prefix + km.formatted(.number.locale(Locale(identifier: "en_US"))) + " km"
    }

    private var destinationSubtitle: String {
        if !store.demo && !store.proxyEnabled { return store.liveStatus }
        if store.mode == .direct || store.active?.region == .local { return "不经代理" }
        guard let node = store.active else { return "未选择" }
        let country = node.region == .all || node.region == .other ? "" : node.region.label
        if let city = node.place?.label {
            if country.isEmpty || country == city { return city }
            return country + " · " + city
        }
        return store.canLocate ? store.exitStatus : node.placeSummary
    }

    private var purityLabel: String {
        if store.probing && store.quality.score == nil { return "纯度检测中…" }
        if let score = store.quality.score {
            let prefix: String = {
                if store.quality.residential == true && store.quality.native == true { return "原生住宅" }
                if store.quality.residential == true { return "住宅 IP" }
                if store.quality.native == true { return "原生 IP" }
                return "出口纯度"
            }()
            return "\(prefix) · \(score) 分"
        }
        return store.locationFailed ? "纯度待重试" : "出口纯度详情"
    }

    private var purityAccessibilityLabel: String {
        purityLabel.hasPrefix("出口纯度") ? purityLabel : "出口纯度，\(purityLabel)"
    }

    private var unlockSummary: String {
        let unlocked = [MediaService.claude, .gemini, .chatgpt, .netflix, .youtube]
            .filter { store.media[$0]?.status == .available }
            .prefix(3)
            .map(\.rawValue)
        if !unlocked.isEmpty {
            return unlocked.joined(separator: " · ") + " ✓"
        }
        return "流媒体解锁 ›"
    }

    var body: some View {
        let dark = scheme == .dark
        let node = store.active
        let cardShape = RoundedRectangle(cornerRadius: 18, style: .continuous)

        VStack(spacing: 11) {
            // Top bar: Title + Latency Pill
            HStack(spacing: 6) {
                Text("当前执飞主航线")
                    .font(.ui(11, .semibold))
                    .foregroundStyle(P.skyInk)
                if store.quality.locationDisputed {
                    Text("定位分歧")
                        .font(.ui(10, .semibold))
                        .foregroundStyle(P.coralInk)
                        .padding(.horizontal, 5.5).padding(.vertical, 1)
                        .background(P.coralWash, in: Capsule())
                }
                Spacer(minLength: 4)
                Button {
                    if let node { store.ping([node]) }
                } label: {
                    let ms = node?.latency
                    let tone: Tone = {
                        guard let ms else { return .sky }
                        return ms <= 80 ? .jade : (ms <= 165 ? .jade : .coral)
                    }()
                    Text(ms.map { "\($0) ms" } ?? (node?.latencyFailed == true ? "重测" : "测速"))
                        .font(.telemetry(11, .bold))
                        .foregroundStyle(ms != nil ? tone.ink : P.inkSecondary)
                        .lineLimit(1)
                        .padding(.horizontal, 8.5)
                        .padding(.vertical, 2.5)
                        .background(ms != nil ? tone.wash : P.recessed, in: Capsule())
                }
                .buttonStyle(SoftPress())
                .focusEffectDisabled()
                .disabled(node == nil || !store.canPing)
                .help("重新测量当前主航线延迟")
                .accessibilityIdentifier("node.ping")
                .fixedMetricSlot(width: TelemetryLayout.boardingPassLatencyWidth)
            }

            // Middle: Origin IATA ✈ Destination IATA
            HStack(alignment: .center, spacing: 8) {
                Button {
                    store.openSettings(.general)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(FlightCodes.originIATA(store.origin))
                            .font(.telemetry(27, .bold))
                            .tracking(-1.1)
                            .foregroundStyle(P.inkPrimary)
                        Text(FlightCodes.originSubtitle(store.origin))
                            .font(.ui(11.2, .medium))
                            .foregroundStyle(P.inkSecondary)
                            .lineLimit(1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(SoftPress())
                .focusEffectDisabled()
                .help("起点城市：\(store.origin.name)（点击可在设置中切换）")

                VStack(spacing: 4) {
                    Text(distanceLabel)
                        .font(.telemetry(10.5, .semibold))
                        .foregroundStyle(P.skyInk)
                        .lineLimit(1)

                    HStack(spacing: 5) {
                        Rectangle().fill(P.sky.opacity(0.28)).frame(height: 1)
                        Image(systemName: "airplane")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(P.skyInk)
                        Rectangle().fill(P.coral.opacity(0.36)).frame(height: 1)
                    }

                    let ipText = store.probing && store.quality.ip == nil
                        ? "检测出口…"
                        : (store.locationFailed ? "未取得 IP" : store.quality.address(masked: store.ipMasked))
                    Button {
                        store.ipMasked.toggle()
                    } label: {
                        Text(ipText)
                            .font(.telemetry(10.4, .medium))
                            .foregroundStyle(P.coralInk)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .buttonStyle(SoftPress())
                    .focusEffectDisabled()
                    .meridianCompositeTrigger(
                        label: "出口 IP",
                        value: ipText,
                        hint: store.ipMasked ? "点击显示完整出口 IP" : "点击打码隐藏出口 IP",
                        help: store.ipMasked ? "点击显示完整出口 IP" : "点击打码隐藏出口 IP"
                    )
                    .accessibilityIdentifier("ip.mask")
                }
                .frame(maxWidth: .infinity)

                Button {
                    store.groupTab = store.primaryGroup
                    store.navigate(.proxies)
                } label: {
                    VStack(alignment: .trailing, spacing: 3) {
                        Text(FlightCodes.destinationIATA(node: node, mode: store.mode, enabled: store.proxyEnabled, demo: store.demo))
                            .font(.telemetry(27, .bold))
                            .tracking(-1.1)
                            .foregroundStyle(P.skyInk)
                        Text(destinationSubtitle)
                            .font(.ui(11.2, .medium))
                            .foregroundStyle(P.inkSecondary)
                            .lineLimit(1)
                            .accessibilityIdentifier("route.exitLocation")
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(SoftPress())
                .focusEffectDisabled()
                .accessibilityIdentifier("node.current")
                .help("打开节点选路工作台 ⌘2")
            }

            // Bottom: Node Title, Protocol & Purity Popover Trigger
            VStack(spacing: 8) {
                Hairline()

                Button {
                    store.groupTab = store.primaryGroup
                    store.navigate(.proxies)
                } label: {
                    HStack(spacing: 6) {
                        Text(store.routeLabel)
                            .font(.ui(13, .bold))
                            .foregroundStyle(P.inkPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .accessibilityIdentifier("route.destination")
                        Spacer(minLength: 4)
                        if let mult = node?.multiplierBadge {
                            Text(mult)
                                .font(.telemetry(10, .semibold))
                                .foregroundStyle(P.skyInk)
                                .padding(.horizontal, 5).padding(.vertical, 1.5)
                                .background(P.skyWash, in: Capsule())
                        }
                        if let proto = node?.protocolLabel {
                            Text(proto)
                                .font(.telemetry(10.2, .semibold))
                                .foregroundStyle(P.inkSecondary)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(P.recessed, in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                                .fixedSize()
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(SoftPress())
                .focusEffectDisabled()
                .help(node.map { $0.name + "\n" + $0.locationHelp } ?? store.liveStatus)

                HStack(spacing: 6) {
                    Button {
                        showPurityPopover.toggle()
                    } label: {
                        let good = (store.quality.score ?? 85) >= 80
                        HStack(spacing: 3.5) {
                            Text(purityLabel)
                            Text(showPurityPopover ? "▾" : "›")
                                .opacity(0.75)
                        }
                        .font(.telemetry(10.8, .bold))
                        .foregroundStyle(showPurityPopover ? Color.white : (good ? P.jadeInk : P.coralInk))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background {
                            if showPurityPopover {
                                RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                    .fill(
                                        LinearGradient(
                                            colors: good
                                                ? [Color(rgb: 0x3C8868), Color(rgb: 0x2D6E52)]
                                                : [Color(rgb: 0xC46E4E), Color(rgb: 0x9E5035)],
                                            startPoint: .top,
                                            endPoint: .bottom
                                        )
                                    )
                            } else {
                                RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                    .fill(good ? P.jadeWash : P.coralWash)
                            }
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                    }
                    .buttonStyle(SoftPress())
                    .focusable(false)
                    .focusEffectDisabled()
                    .meridianCompositeTrigger(
                        label: purityAccessibilityLabel,
                        value: showPurityPopover ? "已展开" : "已收起",
                        hint: showPurityPopover ? "关闭出口纯度与三方定位详情" : "查看 IPPure 与 Net.Coffee 双表盘纯度及三方定位来源",
                        help: "查看 IPPure + Net.Coffee 双表盘纯度与三方定位来源"
                    )
                    .accessibilityIdentifier("overview.purityTrigger")

                    Spacer(minLength: 2)

                    Button {
                        store.navigate(.unlock)
                    } label: {
                        Text(unlockSummary)
                            .font(.ui(10.8, .medium))
                            .foregroundStyle(P.inkSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .buttonStyle(SoftPress())
                    .focusEffectDisabled()
                    .help("打开流媒体与 AI 解锁检测 ⌘7")
                }
            }
        }
        .padding(14)
        .background(
            LinearGradient(
                colors: dark
                    ? [Color(rgb: 0x4886C4, opacity: 0.20), Color(rgb: 0x1A2334, opacity: 0.72), Color(rgb: 0xD08460, opacity: 0.17)]
                    : [P.sky.opacity(0.12), Color.white.opacity(0.66), P.coral.opacity(0.12)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: cardShape
        )
        .overlay(
            cardShape.strokeBorder(
                dark ? Color(rgb: 0x84BEF6, opacity: 0.22) : P.sky.opacity(0.22),
                lineWidth: 0.95
            )
        )
        .meridianPopover(
            isPresented: $showPurityPopover,
            attachmentAnchor: .point(.init(x: 1.0, y: 0.84)),
            arrowEdge: .trailing,
            scheme: store.theme.scheme
        ) {
            PurityDetailPopover(store: store)
        }
    }
}

private struct InspectorCandidateRow: View {
    let store: AppStore
    let node: FlightNode
    let splitRole: (String, Tone)?
    @State private var hover = false
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let dark = scheme == .dark
        let pending = store.pendingNodeID == node.id && store.pendingGroup == store.primaryGroup
        let primarySelectable = store.primary?.automatic != true
        let tone = FlightCodes.regionTone(node.region)
        let shape = RoundedRectangle(cornerRadius: 12.5, style: .continuous)

        HStack(spacing: 6) {
            Button {
                store.selectNode(node)
            } label: {
                HStack(spacing: 9) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(tone.wash)
                        if pending {
                            ProgressView().controlSize(.mini)
                        } else {
                            Text(FlightCodes.regionBadgeCode(node.region))
                                .font(.telemetry(10, .bold))
                                .foregroundStyle(tone.ink)
                        }
                    }
                    .frame(width: 25, height: 20)

                    VStack(alignment: .leading, spacing: 1.5) {
                        HStack(spacing: 4.5) {
                            if store.favoriteNodeIDs.contains(node.id) {
                                Image(systemName: "star.fill")
                                    .font(.system(size: 9))
                                    .foregroundStyle(P.coral)
                            }
                            Text(node.displayTitle)
                                .font(.ui(12.2, (hover || splitRole != nil) ? .semibold : .medium))
                                .foregroundStyle(P.inkPrimary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            if let badge = node.multiplierBadge, (node.rateMultiplier ?? 1) > 1.5 {
                                Text(badge)
                                    .font(.telemetry(9.2, .semibold))
                                    .foregroundStyle(P.roseInk)
                                    .padding(.horizontal, 4.5).padding(.vertical, 1)
                                    .background(P.roseSoft, in: Capsule())
                                    .fixedSize()
                            }
                        }

                        if let (roleTitle, roleTone) = splitRole {
                            Text(roleTitle)
                                .font(.ui(10.3, .medium))
                                .foregroundStyle(roleTone.ink)
                                .lineLimit(1)
                        } else {
                            Text(node.placeSummary + " · " + node.protocolLabel)
                                .font(.ui(10.3))
                                .foregroundStyle(P.inkTertiary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(SoftPress())
            .focused($focused)
            .focusEffectDisabled()
            .disabled(!primarySelectable || (!store.canRoute && store.pendingNodeID == nil))
            .allowsHitTesting(store.canRoute && primarySelectable)
            .accessibilityIdentifier("candidate." + node.id)
            .accessibilityLabel(node.displayTitle + "，" + node.displayMeta + (pending ? "，切换中" : ""))
            .help(node.name + "\n" + node.displayMeta + "\n" + node.locationHelp)

            LatencyButton(store: store, node: node, compact: true)
                .fixedMetricSlot(width: TelemetryLayout.compactLatencyPillWidth)
        }
        .padding(.leading, 10)
        .padding(.trailing, 7)
        .frame(height: 44)
        .background(
            pending
                ? P.skyWash
                : (dark
                    ? Color.white.opacity(hover ? 0.08 : (splitRole != nil ? 0.06 : 0.035))
                    : Color.white.opacity(hover ? 0.78 : (splitRole != nil ? 0.66 : 0.45))),
            in: shape
        )
        .overlay(
            shape.strokeBorder(
                pending || focused
                    ? P.sky.opacity(0.45)
                    : (splitRole != nil || hover ? P.hairline : Color.clear),
                lineWidth: 0.75
            )
        )
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hover)
        .onHover { enter in
            hover = enter
            if enter { store.hoveredID = node.id }
            else if store.hoveredID == node.id { store.hoveredID = nil }
        }
        .onDisappear {
            if store.hoveredID == node.id { store.hoveredID = nil }
        }
    }
}

// MARK: - Shared MenuBar Candidate Row & RegionMark

struct CandidateLabel: View {
    let store: AppStore
    let node: FlightNode
    var inMenu = false
    @State private var hover = false
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let pending = store.pendingNodeID == node.id && store.pendingGroup == store.primaryGroup
        let primary = store.primary?.automatic != true
        HStack(spacing: 5) {
            Button { store.selectNode(node) } label: {
                HStack(spacing: 6) {
                    if pending {
                        ProgressView().controlSize(.mini).frame(width: 16)
                    } else {
                        RegionMark(region: node.region, size: 13)
                    }
                    if store.favoriteNodeIDs.contains(node.id) {
                        Image(systemName: "star.fill").font(.ui(9)).foregroundStyle(P.coral)
                            .accessibilityLabel("常用")
                    }
                    Text(node.displayTitle).font(.ui(12, hover ? .semibold : .medium)).lineLimit(1).truncationMode(.tail)
                    if node.quality.locationDisputed {
                        Image(systemName: "info.circle").font(.ui(10.5)).foregroundStyle(P.coralInk)
                    }
                    if let badge = node.multiplierBadge, (node.rateMultiplier ?? 1) > 1.5 {
                        Text(badge)
                            .font(.telemetry(9.5, .semibold))
                            .foregroundStyle(P.roseInk)
                            .padding(.horizontal, 4.5).padding(.vertical, 1)
                            .background(P.roseSoft, in: Capsule())
                            .fixedSize()
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(SoftPress()).focused($focused).focusEffectDisabled()
            .disabled(!primary || (!store.canRoute && store.pendingNodeID == nil))
            .allowsHitTesting(store.canRoute && primary)
            .accessibilityIdentifier((inMenu ? "menu.node." : "candidate.") + node.id)
            .accessibilityLabel(node.displayTitle + "，" + node.displayMeta + (pending ? "，切换中" : ""))
            .accessibilityAddTraits(pending ? .isSelected : [])
            .help(node.name + "\n" + node.displayMeta + "\n" + node.locationHelp)
            LatencyButton(store: store, node: node, compact: true)
                .fixedMetricSlot(width: TelemetryLayout.compactLatencyPillWidth)
        }
        .frame(height: 33).padding(.horizontal, 7)
        .background(
            pending ? P.skyWash : (hover ? P.recessed : .clear),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(pending || focused ? P.sky.opacity(0.45) : .clear, lineWidth: 0.8)
        )
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hover)
        .contentShape(Rectangle())
        .onHover { enter in
            hover = enter
            if !inMenu {
                if enter { store.hoveredID = node.id }
                else if store.hoveredID == node.id { store.hoveredID = nil }
            }
        }
        .onDisappear { if !inMenu && store.hoveredID == node.id { store.hoveredID = nil } }
    }
}

struct RegionMark: View {
    let region: Region
    let size: CGFloat
    var body: some View {
        if region == .tw {
            Text("TW").font(.telemetry(size * 0.62, .bold)).foregroundStyle(P.tealInk)
                .padding(.horizontal, 3).padding(.vertical, 2)
                .background(P.tealSoft, in: RoundedRectangle(cornerRadius: 4)).fixedSize()
        } else {
            Text(region.flag).font(.ui(size)).frame(width: size + 3).fixedSize()
        }
    }
}
