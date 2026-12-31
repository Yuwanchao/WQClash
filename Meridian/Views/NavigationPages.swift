import MeridianCore
import SwiftUI

struct NodesPage: View {
    let store: AppStore
    @AppStorage("nodesViewDensity") private var density = NodesDensity.grid
    @State private var filter = NodeFilter()
    @State private var revealRequest = 0
    @State private var frozenPingOrder: [String] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    private let columns = Array(repeating: GridItem(.flexible(minimum: 190), spacing: 12), count: 3)

    var body: some View {
        let group = store.visibleGroup
        let list = store.members(in: group)
        let rawVisible = filter.results(in: list, favorites: store.favoriteNodeIDs, index: store.nodeSearch)
        let visible: [FlightNode] = {
            guard store.testingNodes, filter.order == .latency, !frozenPingOrder.isEmpty else { return rawVisible }
            let rank = Dictionary(uniqueKeysWithValues: frozenPingOrder.enumerated().map { ($0.element, $0.offset) })
            return rawVisible.sorted { (rank[$0.id] ?? Int.max) < (rank[$1.id] ?? Int.max) }
        }()
        let selected = group?.selected
        let automatic = group?.automatic == true
        let locatedCount = list.filter(\.hasVerifiedLocation).count

        ScrollViewReader { scroll in
            VStack(spacing: 14) {
                groupBar(list, automatic: automatic)

                NodePickerBar(
                    filter: $filter,
                    density: $density,
                    nodes: list,
                    matches: visible.count,
                    favorites: store.favoriteNodeIDs,
                    canReveal: list.contains { $0.id == selected },
                    focusTick: store.searchFocusTick,
                    onSubmitSingle: {
                        if let only = visible.first, !automatic, !only.isInformational, store.canRoute {
                            store.selectNode(only, group: store.groupTab)
                        }
                    }
                ) {
                    guard let selected else { return }
                    if !visible.contains(where: { $0.id == selected }) { filter.clearConstraints() }
                    revealRequest += 1
                }
                .padding(.bottom, 2)
                .overlay(alignment: .bottom) { Hairline() }

                if automatic || (!store.demo && store.mode == .direct) {
                    Label(
                        automatic ? "该分组由内核自动选路，仅支持查看与测速" : "当前为直连模式，切换到规则或全局后可选择节点。",
                        systemImage: automatic ? "bolt.horizontal" : "info.circle"
                    )
                    .font(.ui(11.8, .medium))
                    .foregroundStyle(P.inkSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("nodes.groupHint")
                }

                if list.isEmpty {
                    EmptyState(icon: "globe.asia.australia", title: "暂无可选节点", detail: store.liveStatus)
                        .meridianGlass(.deckCard)
                } else if visible.isEmpty {
                    VStack(spacing: 6) {
                        EmptyState(icon: "magnifyingglass", title: "没有符合条件的节点").fixedSize()
                        Button("清除筛选") { filter.clearConstraints() }.buttonStyle(OutlineAction())
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .meridianGlass(.deckCard)
                } else {
                    results(visible, automatic: automatic)
                        .id(store.groupTab)
                        .onChange(of: filter) { _, _ in
                            if let top = visible.first?.id { scroll.scrollTo(top, anchor: .top) }
                        }
                        .task(id: revealRequest) {
                            guard revealRequest > 0, let selected else { return }
                            await Task.yield()
                            guard !Task.isCancelled else { return }
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                                scroll.scrollTo(selected, anchor: .center)
                            }
                            revealRequest = 0
                        }
                }

                workspaceFooter(totalCount: list.count, locatedCount: locatedCount)
            }
            .onChange(of: store.groupTab) { _, _ in
                revealRequest = 0
                frozenPingOrder = []
            }
            .onChange(of: store.testingNodes) { _, active in
                frozenPingOrder = (active && filter.order == .latency) ? rawVisible.map(\.id) : []
            }
        }
    }

    @ViewBuilder private func results(_ list: [FlightNode], automatic: Bool) -> some View {
        let cells = ForEach(list) { node in
            NodeTile(store: store, node: node, automatic: automatic, compact: density == .list)
                .id(node.id)
        }
        if density == .grid {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 12) { cells }
                    .padding(.horizontal, 2)
                    .padding(.vertical, 4)
            }
            .accessibilityIdentifier("nodes.gridResults")
        } else {
            ScrollView {
                LazyVStack(spacing: 0) { cells }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 5)
            }
            .frame(maxHeight: list.count > 24 ? .infinity : CGFloat(list.count) * 43 + 12)
            .layoutPriority(1)
            .meridianGlass(.deckCard, cornerRadius: 15)
            .accessibilityIdentifier("nodes.listResults")
            Spacer(minLength: 0)
        }
    }

    private func groupBar(_ list: [FlightNode], automatic: Bool) -> some View {
        let dark = scheme == .dark
        return HStack(spacing: 14) {
            Text("节点选路")
                .font(.ui(20, .bold))
                .tracking(-0.45)
                .foregroundStyle(P.inkPrimary)
                .fixedSize()

            ScrollViewReader { scroll in
                ScrollView(.horizontal) {
                    HStack(spacing: 3) {
                        ForEach(store.groups) { group in
                            let isSelected = group.name == store.groupTab
                            let countText = group.automatic ? "自动" : "\(group.members.count)"
                            Button {
                                store.groupTab = group.name
                            } label: {
                                HStack(spacing: 5) {
                                    Text(group.name)
                                        .font(.ui(12, isSelected ? .semibold : .medium))
                                    Text(countText)
                                        .font(.telemetry(10.8, .medium))
                                        .opacity(isSelected ? 0.68 : 0.52)
                                }
                                .foregroundStyle(isSelected ? (dark ? Color.white : P.skyInk) : P.inkSecondary)
                                .padding(.horizontal, 12)
                                .frame(height: 27)
                                .background {
                                    if isSelected {
                                        Capsule()
                                            .fill(MeridianSurfaceFill.activePill(dark: dark))
                                            .shadow(color: .black.opacity(dark ? 0.24 : 0.07), radius: 2.5, y: 1)
                                    }
                                }
                                .contentShape(Capsule())
                            }
                            .buttonStyle(SoftPress())
                            .focusEffectDisabled()
                            .id(group.id)
                            .accessibilityIdentifier("nodes.group." + group.name)
                            .accessibilityLabel(group.name + (group.automatic ? "，自动选路" : ""))
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                    .padding(3.5)
                    .background(P.recessed.opacity(dark ? 0.85 : 0.82), in: Capsule())
                    .overlay(Capsule().strokeBorder(P.hairline, lineWidth: 0.65))
                }
                .scrollIndicators(.hidden)
                .onAppear { scroll.scrollTo(store.groupTab) }
                .onChange(of: store.groupTab) { _, value in scroll.scrollTo(value) }
            }

            Spacer(minLength: 4)

            HStack(spacing: 8) {
                if store.canLocate {
                    let missed = list.filter(\.needsExitRetry)
                    if store.scanning == nil && !missed.isEmpty {
                        Button("重试 \(missed.count) 条") { store.locateGroup(missed) }
                            .buttonStyle(OutlineAction(tone: .jade, height: 32))
                            .disabled(store.probing || store.busy || store.switching)
                            .help("只重试本组上次检测失败或没有位置的线路，不切换当前线路。")
                            .accessibilityIdentifier("nodes.retryMissing")
                    }
                    Button { store.locateGroup(list) } label: {
                        if let progress = store.scanning {
                            Label("停止 \(progress.done)/\(progress.count)", systemImage: "stop.fill")
                        } else {
                            Label("定位本组", systemImage: "scope")
                        }
                    }
                    .buttonStyle(OutlineAction(height: 32))
                    .disabled(store.scanning == nil && (store.probing || store.busy || store.switching || list.isEmpty))
                    .help("通过本组各节点并行查询出口 IP 和位置，保持当前线路不变。再次点击可停止。")
                    .accessibilityIdentifier("nodes.locate")
                }

                Button { store.ping(list) } label: {
                    Label(store.testingNodes ? "停止测速" : "测速本组", systemImage: store.testingNodes ? "stop.fill" : "bolt.fill")
                }
                .buttonStyle(OutlineAction(height: 32))
                .disabled((!store.testingNodes && !store.canPing) || list.isEmpty)
                .accessibilityIdentifier("nodes.pingAll")

                if !automatic {
                    Button {
                        store.smartPick(in: store.groupTab)
                    } label: {
                        HStack(spacing: 5) {
                            if store.picking {
                                ProgressView().controlSize(.mini).tint(.white)
                            } else {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(Color(rgb: 0xF5C29B))
                            }
                            Text(store.picking ? "优选…" : "智能优选")
                        }
                    }
                    .buttonStyle(OutlineAction(filled: true, height: 32))
                    .disabled((!store.picking && !store.canRoute) || list.isEmpty)
                    .accessibilityIdentifier("nodes.smartPick")
                }
            }
        }
        .frame(height: 36)
    }

    private func workspaceFooter(totalCount: Int, locatedCount: Int) -> some View {
        let subName: String = {
            if store.demo && store.profiles.isEmpty {
                return store.sampleProfile == 0 ? "My" : "JP"
            }
            return store.currentProfile?.name ?? "本地配置"
        }()
        let locSummary = locatedCount > 0 ? "已定位 \(locatedCount) 条实测出口" : "共 \(totalCount) 条线路"
        return VStack(spacing: 8) {
            Hairline()
            HStack(spacing: 12) {
                Text("当前分组：\(store.groupTab) · \(locSummary)（点击右侧延迟胶囊仅单独测速，不切换线路）")
                    .font(.ui(11.3))
                    .foregroundStyle(P.inkSecondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button {
                    store.navigate(.overview)
                } label: {
                    Text("订阅 \(subName) · Mihomo \(store.version) (arm64) · ⌘1 返回全屏航图")
                        .font(.telemetry(11.2, .medium))
                        .foregroundStyle(P.inkTertiary)
                        .lineLimit(1)
                }
                .buttonStyle(SoftPress())
                .focusEffectDisabled()
            }
        }
    }
}

struct FilterStyle: ButtonStyle {
    let selected: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.ui(12,.medium)).foregroundStyle(selected ? Color.white : P.inkSecondary)
            .lineLimit(1).padding(.horizontal, 12).frame(height: 30)
            .background(selected ? P.sky : P.recessed, in: Capsule())
            .contentShape(Capsule()).opacity(configuration.isPressed ? 0.7 : 1)
            .meridianSelectableFilter(selected: selected)
    }
}

struct ConnectionsPage: View {
    let store: AppStore
    @State private var filter = ""
    @State private var hoveringTable = false
    @State private var frozenOrder: [String] = []
    @FocusState private var searching: Bool

    private func chainTone(_ chain: String) -> Tone {
        if chain.contains("DIRECT") || chain.contains("直连") { return .teal }
        if chain.contains("REJECT") { return .rose }
        if chain.contains("流媒体") { return .wisteria }
        if chain.contains("AI") { return .jade }
        return .sky
    }

    var body: some View {
        let rawList = store.proxyEnabled ? store.telemetry.links.filter { $0.matches(filter) } : []
        let list: [Flow] = {
            guard hoveringTable, !frozenOrder.isEmpty else { return rawList }
            let index = Dictionary(uniqueKeysWithValues: rawList.map { ($0.id, $0) })
            let kept = frozenOrder.compactMap { index[$0] }
            let keptSet = Set(kept.map(\.id))
            return kept + rawList.filter { !keptSet.contains($0.id) }
        }()
        VStack(spacing: 16) {
            HStack(spacing: 10) {
                HStack(spacing: 7) {
                    Image(systemName:"magnifyingglass").foregroundStyle(searching ? P.skyInk : P.inkTertiary).accessibilityHidden(true)
                    TextField("按域名、进程、规则或 UDP 过滤…",text: $filter)
                        .focused($searching)
                        .accessibilityLabel("过滤活跃连接")
                        .accessibilityIdentifier("connections.search")
                        .onExitCommand {
                            if filter.isEmpty { searching = false } else { filter = "" }
                        }
                    if !filter.isEmpty {
                        Button { filter = ""; searching = true } label: { Image(systemName:"xmark.circle.fill") }
                            .foregroundStyle(P.inkSecondary).accessibilityLabel("清除搜索")
                    }
                }
                .padding(.horizontal,12).frame(width: 290,height:32).background(P.recessed,in:Capsule())
                .overlay(Capsule().strokeBorder(searching ? P.sky.opacity(0.55) : P.hairline))
                Spacer()
                Text(filter.isEmpty ? "\(list.count) 条活跃" : "符合条件 \(list.count) / \(store.telemetry.links.count)")
                    .font(.telemetry(12)).foregroundStyle(P.inkSecondary)
                    .fixedMetricSlot(width: TelemetryLayout.connectionCounterWidth)
                if !list.isEmpty {
                    Button(filter.isEmpty ? "断开全部" : "断开筛选 (\(list.count))") {
                        store.closeAllFlows(filter.isEmpty ? nil : list)
                    }
                    .buttonStyle(OutlineAction(tone: .rose, height: 28))
                    .accessibilityIdentifier("connections.closeAll")
                    .fixedMetricSlot(width: TelemetryLayout.connectionActionWidth)
                }
            }
            Table(list) {
                TableColumn("目标主机 / 进程") { row in
                    VStack(alignment: .leading,spacing: 3) {
                        Text(row.host).font(.ui(12.5,.medium)).truncationMode(.middle)
                        Text((row.udp ? "UDP · " : "TCP · ") + row.process)
                            .font(.telemetry(11)).foregroundStyle(P.inkSecondary)
                    }.padding(.vertical,7).lineLimit(1).help(row.host)
                }.width(min: 165,ideal: 220)
                TableColumn("命中规则") { row in
                    Text(row.rule).font(.telemetry(11.5)).foregroundStyle(P.inkSecondary).lineLimit(1).help(row.rule)
                }.width(min: 94,ideal: 140)
                TableColumn("出口链路") { row in
                    Tag(title: row.displayChain, tone: chainTone(row.chain)).help(row.displayChain)
                }.width(min: 132,ideal: 175)
                TableColumn("总流量") { row in
                    Text(row.totalBytes > 0 ? UnitText.volume(row.totalBytes) : "—")
                        .font(.telemetry(11.5)).foregroundStyle(P.inkSecondary)
                        .frame(maxWidth:.infinity,alignment:.trailing)
                }.width(74)
                TableColumn("速率") { row in
                    Text(UnitText.compact(row.speed)).font(.telemetry(12,.semibold))
                        .frame(maxWidth:.infinity,alignment:.trailing)
                }.width(84)
                TableColumn("") { row in
                    Button { store.closeFlow(row) } label: {
                        Image(systemName: "xmark.circle").foregroundStyle(P.inkSecondary).frame(width:24,height:26)
                    }.buttonStyle(.plain).help("关闭此连接").accessibilityLabel("关闭 " + row.host)
                        .accessibilityIdentifier("connection.close." + row.id)
                }.width(28)
            }
            .tableStyle(.inset(alternatesRowBackgrounds: false))
            .scrollContentBackground(.hidden)
            .onHover { inside in
                hoveringTable = inside
                frozenOrder = inside ? rawList.map(\.id) : []
            }
            .overlay {
                if list.isEmpty {
                    EmptyState(icon:"network",title:!store.proxyEnabled ? "代理已关闭" : filter.isEmpty ? "暂无活跃连接" : "没有匹配的连接",
                               detail:filter.isEmpty ? store.connectionHint : "")
                }
            }
            .clipShape(RoundedRectangle(cornerRadius:15))
            .meridianGlass(.deckCard)
        }
        .onChange(of: store.searchFocusTick) { _, _ in searching = true }
    }
}

private struct RuleTesterCard: View {
    let store: AppStore
    @State private var test = "api.openai.com"
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("分流航线模拟测试").font(.ui(13,.semibold))
                Spacer()
                Text("输入域名或 IP 即时查看命中策略").foregroundStyle(P.inkTertiary)
            }.frame(height: 24)
            TextField("输入域名或 IP，例如 api.openai.com / youtube.com / 192.168.1.1",text: $test)
                .focused($focused)
                .font(.telemetry()).padding(.horizontal,14).frame(height:34)
                .background(P.recessed,in: Capsule())
                .overlay(Capsule().strokeBorder(focused ? P.sky.opacity(0.55) : P.hairline))
                .accessibilityIdentifier("rule.input")
                .onExitCommand {
                    if test.isEmpty { focused = false } else { test = "" }
                }
            if let result = RuleEngine.match(test, policies: store.rules, demo: store.demo) {
                let item = result.policy
                let tone = RulesPage.color(item)
                HStack(spacing: 7) {
                    Text(result.approximate ? "预估命中" : "命中")
                    Text(label(item)).font(.telemetry(12,.medium)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text("→ " + chain(item)).font(.ui(12,.medium)).lineLimit(1).truncationMode(.middle)
                }.foregroundStyle(tone.ink).padding(.horizontal,12).frame(height: 34)
                    .background(tone.soft, in: RoundedRectangle(cornerRadius: 10))
                    .help(result.approximate ? "存在需要地址、进程或外部规则集才能判断的前置规则。实际分流以内核为准。" : "仅在本机预演，不发出网络请求。")
            } else {
                Text(test.isEmpty ? "输入域名验证命中策略" : "无法匹配该域名")
                    .foregroundStyle(P.inkSecondary).padding(.horizontal, 12)
                    .frame(maxWidth:.infinity,minHeight:34,alignment:.leading).background(P.recessed,in: RoundedRectangle(cornerRadius:10))
            }
        }
        .padding(18).meridianGlass(.deckCard)
        .onChange(of: store.searchFocusTick) { _, _ in focused = true }
    }

    private func label(_ item: Policy) -> String {
        let demoLabels = ["RuleSet(AI)","GeoSite(streaming)","GeoSite(apple-cn)","MATCH"]
        if store.demo, demoLabels.indices.contains(item.id) {
            return demoLabels[item.id]
        }
        if item.type.uppercased() == "MATCH" || item.pattern == "默认兜底流量" || item.pattern.isEmpty {
            return item.type
        }
        return "\(item.type)(\(item.pattern))"
    }

    private func chain(_ item: Policy) -> String {
        guard let group = store.groups.first(where: { $0.name == item.target }) else { return item.target }
        guard let id = group.selected, let node = store.nodes.first(where: { $0.id == id }) else {
            return item.target
        }
        return item.target + " → " + node.name
    }
}

struct RulesPage: View {
    let store: AppStore
    var body: some View {
        VStack(spacing: 16) {
            RuleTesterCard(store: store)
            if store.rules.isEmpty {
                EmptyState(icon:"text.line.first.and.arrowtriangle.forward",title:"暂无规则")
                    .meridianGlass(.deckCard)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        let lastID = store.rules.last?.id
                        ForEach(store.rules) { rule in
                            let tone = Self.color(rule)
                            HStack(spacing: 12) {
                                Text(rule.type).font(.telemetry(11.7,.medium)).foregroundStyle(tone.ink)
                                    .lineLimit(1).minimumScaleFactor(0.68).frame(width:116,height:22)
                                    .background(tone.soft,in: RoundedRectangle(cornerRadius:5))
                                Text(rule.pattern).font(.telemetry(12)).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(rule.target).font(.ui(12,.medium)).foregroundStyle(tone.ink).lineLimit(1)
                            }
                            .padding(.horizontal,18).frame(height:44)
                            .overlay(alignment: .bottom) {
                                if rule.id != lastID { Hairline() }
                            }
                        }
                    }
                }
                .frame(maxHeight: store.rules.count > 20 ? .infinity : CGFloat(store.rules.count)*45)
                .meridianGlass(.deckCard)
            }
            Spacer(minLength:0)
        }
    }

    static func color(_ item: Policy) -> Tone {
        if item.target == "DIRECT" { return .teal }
        if item.target == "REJECT" { return .rose }
        if item.target.contains("流媒体") { return .wisteria }
        if item.target.contains("AI") { return .jade }
        return .sky
    }
}

struct LogsPage: View {
    private struct FilterKey: Equatable {
        let revision: UInt64
        let selection: String
        let query: String
        let follow: Bool
    }

    let store: AppStore
    @State private var selection = "全部"
    @State private var query = ""
    @State private var follow = true
    @State private var pausedSnapshot: [LogItem]?
    @State private var pausedRevision: UInt64 = 0
    @State private var filteredLogs: [LogItem]
    @State private var lastScrolledID: UUID?
    @FocusState private var searching: Bool
    private let labels = ["全部","Info","Warn","Error"]

    init(store: AppStore) {
        self.store = store
        _filteredLogs = State(initialValue: LogFilter.filter(store.telemetry.logs, selection: "全部", query: ""))
    }

    private var filterKey: FilterKey {
        FilterKey(
            revision: follow ? store.telemetry.logRevision : pausedRevision,
            selection: selection,
            query: query,
            follow: follow
        )
    }

    private func recomputeFilteredLogs() {
        let source = follow ? store.telemetry.logs : (pausedSnapshot ?? store.telemetry.logs)
        filteredLogs = LogFilter.filter(source, selection: selection, query: query)
    }

    private func scrollToLatest(_ id: UUID?, proxy: ScrollViewProxy) {
        guard follow, let id, id != lastScrolledID else { return }
        lastScrolledID = id
        proxy.scrollTo(id, anchor: .bottom)
    }

    var body: some View {
        let logs = filteredLogs
        VStack(spacing:14) {
            HStack(spacing:8) {
                ForEach(labels,id:\.self) { label in
                    Button(label) { selection = label }
                        .buttonStyle(FilterStyle(selected: selection == label))
                        .meridianSelectableFilter(selected: selection == label)
                }
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(searching ? P.skyInk : P.inkTertiary).accessibilityHidden(true)
                    TextField("搜索日志关键字…", text: $query)
                        .focused($searching)
                        .accessibilityLabel("搜索日志")
                        .accessibilityIdentifier("logs.search")
                        .onExitCommand {
                            if query.isEmpty { searching = false } else { query = "" }
                        }
                    if !query.isEmpty {
                        Button { query = ""; searching = true } label: { Image(systemName: "xmark.circle.fill") }
                            .foregroundStyle(P.inkSecondary).accessibilityLabel("清除日志搜索")
                    }
                }
                .padding(.horizontal, 10).frame(width: 210, height: 30).background(P.recessed, in: Capsule())
                .overlay(Capsule().strokeBorder(searching ? P.sky.opacity(0.55) : P.hairline))
                Spacer()
                Text(follow ? "实时流" : "已暂停").font(.telemetry(11.5)).foregroundStyle(follow ? P.inkTertiary : P.coralInk)
                Button {
                    follow.toggle()
                    if follow {
                        pausedSnapshot = nil
                    } else {
                        pausedSnapshot = store.telemetry.logs
                        pausedRevision = store.telemetry.logRevision
                        lastScrolledID = nil
                    }
                } label: {
                    Image(systemName: follow ? "arrow.down.to.line.circle.fill" : "arrow.down.to.line.circle")
                }
                .foregroundStyle(P.skyInk)
                .meridianIconButtonAccessibility(
                    label: follow ? "暂停跟随最新日志" : "恢复跟随最新日志",
                    help: follow ? "暂停滚动以复制查看" : "恢复跟随最新日志",
                    value: follow ? "实时流" : "已暂停"
                )
                Button {
                    store.telemetry.clearLogs()
                    lastScrolledID = nil
                    if follow {
                        pausedSnapshot = nil
                    } else {
                        pausedSnapshot = []
                        pausedRevision = store.telemetry.logRevision
                    }
                } label: { Image(systemName:"trash") }
                    .padding(.leading,5)
                    .foregroundStyle(P.inkSecondary)
                    .meridianIconButtonAccessibility(label: "清空日志", help: "清空显示")
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:10) {
                        ForEach(logs) { log in
                            let tone: Tone = switch log.level {
                            case "WARN", "WARNING": .coral
                            case "ERROR": .rose
                            case "DNS": .teal
                            default: .sky
                            }
                            HStack(alignment:.firstTextBaseline,spacing:10) {
                                Text(log.time,format:.dateTime.hour(.twoDigits(amPM:.omitted)).minute().second())
                                    .foregroundStyle(P.inkTertiary)
                                Text(log.level).foregroundStyle(tone.ink).frame(width:52,height:21)
                                    .background(tone.soft,in: RoundedRectangle(cornerRadius:5))
                                Text(log.text).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
                            }.font(.telemetry(12)).id(log.id)
                        }
                    }.padding(18)
                }
                .overlay {
                    if logs.isEmpty {
                        EmptyState(icon:"text.alignleft", title: query.isEmpty ? "当前级别暂无日志" : "没有匹配的日志")
                    }
                }
                .meridianGlass(.deckCard)
                .onChange(of: filterKey, initial: true) { _, _ in
                    recomputeFilteredLogs()
                }
                .onChange(of: filteredLogs.last?.id, initial: true) { _, id in
                    scrollToLatest(id, proxy: proxy)
                }
                .onChange(of: follow) { _, active in
                    if active {
                        recomputeFilteredLogs()
                        scrollToLatest(filteredLogs.last?.id, proxy: proxy)
                    }
                }
            }
        }
        .onChange(of: store.searchFocusTick) { _, _ in searching = true }
    }
}
