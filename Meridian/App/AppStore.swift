import AppKit
import MeridianCore
import Observation
import SwiftUI

enum Page: String, CaseIterable, Hashable {
    case overview = "视界", proxies = "节点", subscriptions = "订阅", connections = "连接"
    case rules = "规则", logs = "日志", unlock = "解锁"
}

enum Source: String, CaseIterable {
    case demo = "演示数据", live = "真实内核"
}

enum SettingsTab: String, CaseIterable {
    case general = "通用与外观", network = "内核与网络"
}

enum AppSheet: Identifiable {
    case preferences, add, subscriptionLink(ProfileRecord), editor(ProfileRecord), sample(Int)
    var id: String {
        switch self {
        case .preferences: "preferences"
        case .add: "add"
        case .subscriptionLink(let item): "link-" + item.id.uuidString
        case .editor(let item): item.id.uuidString
        case .sample(let index): "sample-\(index)"
        }
    }
}

@Observable @MainActor final class AppStore {
    var page = Page.overview
    var titlebarInset: CGFloat = 32
    var theme = Theme(rawValue: UserDefaults.standard.string(forKey: "appearance") ?? "") ?? .daylight {
        didSet { UserDefaults.standard.set(theme.rawValue, forKey: "appearance") }
    }
    var lens = MapLens.coast
    var origin = OriginCity.restored(from: UserDefaults.standard.data(forKey: "originCity")) {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(origin), forKey: "originCity") }
    }
    var locatingOrigin = false
    var detectedOrigin: OriginCity?
    @ObservationIgnored var originTask: Task<Void,Never>?
    func detectOrigin() {
        guard !locatingOrigin else { return }
        detectedOrigin = nil
        issue = nil
        locatingOrigin = true
        originTask = Task {
            defer { locatingOrigin = false }
            do {
                let city = try await OriginLookup.detect()
                guard !Task.isCancelled else { return }
                detectedOrigin = city
            } catch { report(MeridianError.originUnavailable) }
        }
    }
    var region = Region.all {
        didSet { nodeCache.invalidateRegionAlternatives() }
    }
    var ipMasked = false
    var minutes = 10
    var apiSource = Source.demo {
        didSet { nodeCache.invalidateSource() }
    }
    var proxyEnabled = true
    var proxyStatus = SystemProxyStatus()
    var recoverClearedProxy = UserDefaults.standard.bool(forKey: "recoverClearedProxy") {
        didSet { UserDefaults.standard.set(recoverClearedProxy, forKey: "recoverClearedProxy") }
    }
    var lastProxyEvent = ProxyEvent.latest
    var proxyNoticeDismissed = false
    @ObservationIgnored var pendingStartupProxy = false
    @ObservationIgnored var startupProxyAttempts = 0
    @ObservationIgnored var handoverAttempts: (service: String, count: Int, nextRetry: ContinuousClock.Instant)?
    var preferSystemProxy: Bool {
        get {
            let defaults = UserDefaults.standard
            if let explicit = defaults.object(forKey: "preferSystemProxy") as? Bool {
                return explicit
            }
            return lastProxyEvent != nil
        }
        set {
            UserDefaults.standard.set(newValue, forKey: "preferSystemProxy")
        }
    }
    var proxyPort: UInt16 = (try? LocalEndpoint.parse(UserDefaults.standard.string(forKey: "mixedPort") ?? "")) ?? LocalEndpoint.defaultPort
    var effectivePort: UInt16 { session?.port ?? proxyPort }
    var checkingProxy = false
    var switching = false
    var busy = false
    var probing = false
    var automaticLocation = UserDefaults.standard.object(forKey:"automaticExitLocation") as? Bool ?? true
    var locationFailed: Bool { !probing && active?.exitLookupFailed == true }
    var scanning: (done:Int, count:Int)?
    var testingMedia = false
    var testingMediaServices = Set<MediaService>()
    var testingNodes = false
    var testingNodeIDs = Set<String>()
    var picking = false
    var searchFocusTick = 0
    var mode = RouteMode.rule {
        didSet {
            nodeCache.invalidateSplitRoles()
            cachedSplitRoles = nil
        }
    }
    var groupTab = "节点选择"
    var primaryGroup = "节点选择" {
        didSet {
            nodeCache.invalidatePrimaryGroup()
            cachedSplitRoles = nil
        }
    }
    var nodes = DemoData.nodes {
        didSet { nodeCache.invalidateNodes() }
    }
    var groups = DemoData.groups {
        didSet {
            nodeCache.invalidateGroups()
            cachedSplitRoles = nil
        }
    }
    var rules = DemoData.rules
    var activeID: String? = "us-02" {
        didSet { nodeCache.invalidateAlternatives() }
    }
    var pendingNodeID: String?
    var pendingGroup: String?
    private var nodeHistory = NodeHistory() {
        didSet { nodeCache.invalidateAlternatives() }
    }
    @ObservationIgnored let nodeSearch = NodeSearchIndex()
    @ObservationIgnored private let nodeCache = DerivedNodeCache()
    @ObservationIgnored private var cachedSplitRoles: [String: (String, Tone)]?
    var previousRouteID: String? {
        didSet { nodeCache.invalidateAlternatives() }
    }
    var hoveredID: String?
    var ripple: MapRipple?
    var message: String?
    var issue: String?
    var sheet: AppSheet?
    var settingsTab = SettingsTab.general
    var portConflict: PortConflictRequest?
    var pendingPort: PendingPort?
    @ObservationIgnored var portWaitTask: Task<Void,Never>?
    var showQuick = false
    var version = "1.19"
    var telemetry = Telemetry()
    var media: [MediaService: ProbeResult] = MediaService.demo
    var profiles: [ProfileRecord] = []
    var activeProfileID: UUID?
    var sampleProfile = 0 {
        didSet { nodeCache.invalidateAreaCounts() }
    }
    var sampleUpdate = Date().addingTimeInterval(-720)
    var sampleOverrides = ["# 全局专线覆写\nmode: rule\n", "# 日本住宅落地\nmode: rule\n"]
    var shortcutGlobal = false
    var shortcutPreset: SpotlightPreset = .commandShiftK
    var liveStatus = "内核未启动"
    var profileBusy = false
    var automaticUpdates = UserDefaults.standard.object(forKey: "automaticUpdates") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(automaticUpdates, forKey: "automaticUpdates")
            rescheduleAutomaticUpdateLoop()
        }
    }
    var skippedUpdateVersion = UserDefaults.standard.string(forKey: "skippedUpdateVersion") {
        didSet {
            if let skippedUpdateVersion, !skippedUpdateVersion.isEmpty {
                UserDefaults.standard.set(skippedUpdateVersion, forKey: "skippedUpdateVersion")
            } else {
                UserDefaults.standard.removeObject(forKey: "skippedUpdateVersion")
            }
        }
    }
    var updateStatus = UpdateStatus.idle
    var showUpdatePopover = false
    var stoppedForUpdate = false

    @ObservationIgnored var session: LiveSession?
    @ObservationIgnored var streams = [Task<Void, Never>]()
    @ObservationIgnored var demoTimer: Task<Void, Never>?
    @ObservationIgnored var messageTimer: Task<Void, Never>?
    @ObservationIgnored var action: Task<Void, Never>?
    @ObservationIgnored var pingTask: Task<Void, Never>?
    @ObservationIgnored var qualityTask: Task<Void, Never>?
    @ObservationIgnored var nextLocationCheck: Date?
    @ObservationIgnored var mediaTask: Task<Void, Never>?
    @ObservationIgnored var updateStartupTask: Task<Void, Never>?
    @ObservationIgnored var updateLoopTask: Task<Void, Never>?
    @ObservationIgnored var updateCheckTask: Task<Void, Never>?
    @ObservationIgnored var updateCheckGeneration: UInt64 = 0
    @ObservationIgnored var activeUpdateCheckGeneration: UInt64?
    @ObservationIgnored var updateServiceStopped = false
    @ObservationIgnored var generation = 0
    @ObservationIgnored var routeRevision = 0
    @ObservationIgnored let manager: CoreManager
    @ObservationIgnored let systemProxy: SystemProxy
    @ObservationIgnored let vault: ProfileVault
    @ObservationIgnored let exitCache: ExitLocationCache
    @ObservationIgnored let updater: AppUpdateCoordinator
    @ObservationIgnored let spotlight = SpotlightHost()
    @ObservationIgnored let shortcut = Shortcut()
    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored var openMain: (() -> Void)?

    init() {
        let bundle = Bundle.main.bundleURL
        let root = MeridianEntry.dataRoot
        systemProxy = SystemProxy(root: root)
        let core = bundle.appendingPathComponent("Contents/Helpers/mihomo")
        manager = CoreManager(root: root, executable: core)
        vault = ProfileVault(root: root.appendingPathComponent("Profiles"), executable: core)
        exitCache = ExitLocationCache(root:root.appendingPathComponent("ExitLocations"))
        updater = AppUpdateCoordinator(root: root)
    }

    var demo: Bool { apiSource == .demo }
    var active: FlightNode? {
        guard let activeID else { return nil }
        return nodeCache.nodeIndex(for: nodes)[activeID]
    }
    var quality: Quality { active?.quality ?? .init() }
    var routeLabel: String {
        if !demo && !proxyEnabled { return "内核已停止" }
        return active?.displayTitle ?? (mode == .direct ? "直连放行" : "未选择")
    }
    var connectionHint: String {
        guard !demo, proxyEnabled, let session else { return "" }
        if let reason = proxyStatus.interruption { return reason.title + " · " + reason.hint }
        return proxyStatus.connected ? "系统代理已就绪 · 等待应用产生网络流量" : "系统代理未开启 · 当前仅监听 127.0.0.1:\(session.port)"
    }
    var canRoute: Bool { !busy && !switching && !profileBusy && (demo || (session != nil && mode != .direct)) }
    var canPing: Bool { !testingNodes && !picking && !busy && !switching && !profileBusy && (demo || session != nil) }
    var favoriteNodeIDs: Set<String> { nodeHistory.favorites }
    var recentNodeIDs: [String] { nodeHistory.recent }

    func toggleFavorite(_ node: FlightNode) { nodeHistory.toggle(node.id) }
    func rememberSelection(_ node: FlightNode) { nodeHistory.recordSelection(node.id) }

    func copyNodeName(_ node: FlightNode) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if pasteboard.setString(node.name,forType:.string) { toast("已复制节点原名") }
    }

    var visibleGroup: FlightGroup? { groups.first { $0.name == groupTab } }
    var primary: FlightGroup? { groups.first { $0.name == primaryGroup } }
    var currentProfile: ProfileRecord? { profiles.first { $0.id == activeProfileID } }
    var pool: [FlightNode] {
        nodeCache.pool(nodes: nodes, groups: groups, primaryGroup: primaryGroup, demo: demo)
    }
    var alternatives: [FlightNode] {
        nodeCache.alternatives(
            nodes: nodes,
            groups: groups,
            primaryGroup: primaryGroup,
            demo: demo,
            history: nodeHistory,
            activeID: activeID,
            region: region,
            retryID: previousRouteID
        )
    }
    var menuAlternatives: [FlightNode] {
        nodeCache.menuAlternatives(
            nodes: nodes,
            groups: groups,
            primaryGroup: primaryGroup,
            demo: demo,
            history: nodeHistory,
            activeID: activeID,
            retryID: previousRouteID
        )
    }
    var areaCounts: [Region:Int] {
        nodeCache.areaCounts(
            nodes: nodes,
            groups: groups,
            primaryGroup: primaryGroup,
            demo: demo,
            sampleProfile: sampleProfile,
            demoCounts: DemoData.counts
        )
    }
    var areas: Set<Region> {
        nodeCache.areas(
            nodes: nodes,
            groups: groups,
            primaryGroup: primaryGroup,
            demo: demo,
            sampleProfile: sampleProfile,
            demoCounts: DemoData.counts
        )
    }
    var splitRoles: [String: (String, Tone)] {
        let currentGroups = groups
        let currentPrimary = primaryGroup
        let currentMode = mode
        if let cached = cachedSplitRoles {
            return cached
        }
        let mapped = nodeCache.splitRoles(
            groups: currentGroups,
            primaryGroup: currentPrimary,
            mode: currentMode
        ).mapValues { badge -> (String, Tone) in
            let tone: Tone = switch badge.kind {
            case .developer: .jade
            case .media: .wisteria
            case .ai: .coral
            case .general: .sky
            }
            return (badge.label, tone)
        }
        cachedSplitRoles = mapped
        return mapped
    }
    func members(in group: FlightGroup?) -> [FlightNode] {
        nodeCache.members(in: group, nodes: nodes, demo: demo)
    }

    func start() {
        switching = true
        action = Task {
            do { try await systemProxy.recover() } catch { report(error) }
            proxyStatus = await systemProxy.status()
            await refreshProfiles()
            guard !Task.isCancelled else { return }
            switching = false
            let isolated = ProcessInfo.processInfo.environment["MERIDIAN_TEST_DIRECTORY"] != nil
            if issue == nil, let profile = CorePreference.startupProfile(in:profiles.map(\.id),isolated:isolated) {
                launchLive(profile:profile, useSystemProxy: !isolated && preferSystemProxy, automaticStartup: true)
            } else {
                startDemo()
                if !isolated, issue == nil, profiles.count > 1, UserDefaults.standard.bool(forKey:"preferLiveCore") {
                    toast("上次使用的订阅已不可用，请在订阅页重新选择")
                }
            }
        }
        let preference = SpotlightPreset.restore(.standard)
        shortcutPreset = preference.preset
        if preference.enabled { setGlobalShortcut(true) }
        startUpdateService()
    }

    func stop() async -> Bool {
        let alreadyRefusedRelease = proxyStatus.interruption == .releaseFailed
        cancelPortWait()
        updateServiceStopped = true
        activeUpdateCheckGeneration = nil
        updateStartupTask?.cancel()
        updateStartupTask = nil
        updateLoopTask?.cancel()
        updateLoopTask = nil
        updateCheckTask?.cancel()
        updateCheckTask = nil
        switching = true
        action?.cancel()
        await action?.value
        switching = true
        if !(await releaseSystemProxy()) && !alreadyRefusedRelease {
            switching = false
            updateServiceStopped = false
            rescheduleAutomaticUpdateLoop()
            showWindow()
            return false
        }
        shortcut.unregister()
        originTask?.cancel()
        spotlight.dismiss()
        demoTimer?.cancel()
        messageTimer?.cancel()
        disconnectStreams()
        await exitCache.flush()
        await manager.stop()
        return true
    }

    func navigate(_ destination: Page) {
        hoveredID = nil
        page = destination
    }

    func showWindow() {
        NSApp.activate()
        if let window, window.isVisible {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            openMain?()
            if let window {
                if window.isMiniaturized { window.deminiaturize(nil) }
                window.makeKeyAndOrderFront(nil)
            }
        }
    }

    func toast(_ text: String) {
        messageTimer?.cancel()
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.17)) { message = text }
        AccessibilityAnnouncer.announce(text, priority: .status)
        messageTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.6))
            guard !Task.isCancelled else { return }
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            withAnimation(reduceMotion ? nil : .easeIn(duration: 0.17)) { self?.message = nil }
        }
    }

    func openSettings(_ tab: SettingsTab = .general) {
        settingsTab = tab
        sheet = .preferences
    }

    func inspectPort(_ port: UInt16, intent: PortConflictRequest.Intent) {
        guard sheet == nil || sheet?.id == AppSheet.preferences.id, portConflict == nil else {
            issue = MeridianError.occupied(port).localizedDescription
            return
        }
        originTask?.cancel()
        detectedOrigin = nil
        issue = nil
        settingsTab = .network
        portConflict = PortConflictRequest(port:port, intent:intent)
        if sheet == nil {
            showWindow()
            sheet = .preferences
        }
    }

    func report(_ error: Error, portIntent: PortConflictRequest.Intent? = nil) {
        guard !Task.isCancelled else { return }
        let text = (error as? MeridianError)?.errorDescription ?? "操作失败，请检查本机内核与配置。"
        telemetry.log("ERROR", text)
        if let portIntent, case MeridianError.occupied(let port) = error {
            inspectPort(port, intent:portIntent)
        } else {
            issue = text
        }
    }

    func setGlobalShortcut(_ enabled: Bool, preset: SpotlightPreset? = nil) {
        let requested = preset ?? shortcutPreset
        func register(_ key: SpotlightPreset) -> Bool {
            shortcut.register(keyCode:key.keyCode, modifiers:key.modifiers) { [weak self] in
                guard let self else { return }
                self.spotlight.toggle(self)
            }
        }
        issue = nil
        shortcut.unregister()
        if enabled && !register(requested) {
            shortcutGlobal = shortcutGlobal && register(shortcutPreset)
            let detail = shortcutGlobal ? "已保留 \(shortcutPreset.title)。" : "应用内仍可使用 ⌘K。"
            issue = "无法注册 \(requested.title)，请检查快捷键冲突。" + detail
        } else {
            shortcutPreset = requested
            shortcutGlobal = enabled
        }
        shortcutPreset.save(enabled:shortcutGlobal, in:.standard)
    }

    private var shellPort: UInt16 { demo ? LocalEndpoint.defaultPort : effectivePort }
    var shellCopyMessage: String { "已复制终端代理命令（端口 \(shellPort)）" }

    func copyShellProxyCommand() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if pasteboard.setString(LocalEndpoint.shellCommand(port:shellPort),forType:.string) {
            toast(shellCopyMessage)
        } else { issue = "未能写入剪贴板，请重试。" }
    }

    func startDemo() {
        demoTimer?.cancel()
        demoTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(2400))
                guard let self, self.demo, !Task.isCancelled else { break }
                if self.proxyEnabled { self.telemetry.sample() }
            }
        }
    }

    func useSample(_ index: Int, notify: Bool = true) {
        sampleProfile = index
        nodes = DemoData.nodes.filter { index == 0 || $0.region == .jp }
        groups = DemoData.groups.map { group in
            FlightGroup(group.name, selected: index == 0 ? group.selected : "jp-01",
                        members: nodes.map(\.id), automatic: group.automatic)
        }
        primaryGroup = "节点选择"
        groupTab = primaryGroup
        region = .all
        activeID = primary?.selected
        if let configured = sampleOverrides.indices.contains(index) ? (try? ConfigBuilder.modeOverride(sampleOverrides[index])) : nil { mode = configured }
        media = MediaService.demo
        rules = DemoData.rules
        if notify { toast(index == 0 ? "已切换至主订阅" : "已切换至日本住宅落地") }
    }

    func changeMode(_ value: RouteMode) {
        guard !switching, !busy, !profileBusy, value != mode else { return }
        if !demo {
            changeLiveMode(value)
            return
        }
        mode = value
        let label: String = switch value { case .rule: "规则分流"; case .global: "全局接管"; case .direct: "直连放行" }
        toast("已切换至 " + label)
        telemetry.log("INFO", "出站模式 → " + label)
    }

    func toggleProxy() {
        guard !switching, !busy, !profileBusy else { return }
        if demo {
            proxyEnabled.toggle()
            telemetry.active = proxyEnabled
            toast(proxyEnabled ? "演示代理已开启" : "演示代理已关闭")
        } else if proxyEnabled { stopLive() }
        else if let activeProfileID { launchLive(profile:activeProfileID) }
        else { chooseSubscription() }
    }

    func selectNode(_ node: FlightNode, group: String? = nil, smart: Bool = false,
                    returnToOverview: Bool = false) {
        guard canRoute else { return }
        let name = group ?? primaryGroup
        guard let index = groups.firstIndex(where: { $0.name == name }),
              groups[index].members.contains(node.id) else { return }
        guard !groups[index].automatic else {
            toast("该分组由内核自动选路，仅支持查看与测速")
            return
        }
        if !demo {
            changeLiveNode(node,group:name,smart:smart,returnToOverview:returnToOverview)
            return
        }
        groups[index].selected = node.id
        previousRouteID = activeID
        activeID = node.id
        primaryGroup = name
        rememberSelection(node)
        announce(node,smart:smart,returnToOverview:returnToOverview)
    }

    func announce(_ node: FlightNode, smart: Bool, returnToOverview: Bool = false) {
        hoveredID = nil
        ripple = node.location.map { MapRipple(coord: $0) }
        let delay = node.latency.map { " · \($0) ms" } ?? ""
        let title = smart ? "已锁定最优航线" : "航线切换"
        toast("\(title)  \(origin.name) → \(node.flag) \(node.displayTitle)\(delay)")
        telemetry.log("INFO", "\(title) → \(node.name)")
        if returnToOverview { navigate(.overview) }
    }

    func smartPick() {
        smartPick(in: nil)
    }

    func smartPick(in groupName: String?) {
        if picking {
            pingTask?.cancel()
            picking = false
            toast("已停止智能优选")
            return
        }
        guard canRoute, !testingNodes else { return }
        let targetGroupName = groupName ?? primaryGroup
        let targetGroup = groups.first { $0.name == targetGroupName }
        let candidatesPool = members(in: targetGroup)
        if targetGroup?.automatic == true && !demo {
            toast("此分组由 Mihomo 自动选路")
            return
        }
        let activeRegion = groupName == nil ? region : .all
        picking = true
        let start = routeRevision
        pingTask?.cancel()
        pingTask = Task {
            defer { if !Task.isCancelled && routeRevision == start { picking = false } }
            let targets = candidatesPool.filter { !$0.isInformational && (activeRegion == .all || $0.region == activeRegion) }
            if demo { try? await Task.sleep(for: .milliseconds(460)) }
            else { await measure(targets, timeoutMs: 2200) }
            guard !Task.isCancelled, routeRevision == start else { return }
            let available = demo ? candidatesPool : candidatesPool.filter { $0.latency != nil }
            guard let node = FlightNode.best(in: available, region: activeRegion) else {
                toast("该分组暂无可用测速结果")
                return
            }
            selectNode(node, group: targetGroupName, smart: true)
        }
    }

    func ping(_ target: [FlightNode]) {
        if testingNodes && target.count > 1 {
            pingTask?.cancel()
            testingNodes = false
            testingNodeIDs = []
            toast("已停止测速")
            return
        }
        let filtered = target.filter { !$0.isInformational }
        guard canPing, !filtered.isEmpty else { return }
        let start = routeRevision
        testingNodes = true
        testingNodeIDs = Set(filtered.map(\.id))
        pingTask?.cancel()
        pingTask = Task {
            defer {
                if routeRevision == start && !Task.isCancelled {
                    testingNodes = false
                    testingNodeIDs = []
                }
            }
            if demo {
                try? await Task.sleep(for: .milliseconds(340))
                guard !Task.isCancelled, routeRevision == start else { return }
                let ids = Set(filtered.map(\.id))
                for i in nodes.indices where ids.contains(nodes[i].id) {
                    nodes[i].latency = max(36, (nodes[i].latency ?? 65) + Int.random(in: -6...6))
                    nodes[i].latencyFailed = false
                }
            } else { await measure(filtered) }
            guard !Task.isCancelled, routeRevision == start else { return }
            let ids = Set(filtered.map(\.id))
            let results = nodes.filter { ids.contains($0.id) && $0.latency != nil }
            if let item = results.first, let ms = item.latency, filtered.count == 1 {
                toast("测速完成  \(item.flag) \(item.displayTitle) · \(ms) ms")
            } else {
                toast("测速完成  \(results.count) / \(filtered.count) 个节点可用")
            }
        }
    }

    func closeFlow(_ flow: Flow) {
        telemetry.links.removeAll { $0.id == flow.id }
        guard !demo, let session else { return }
        Task {
            do { try await session.client.close(id: flow.id) }
            catch MeridianError.status(404) { return }
            catch { if self.session?.id == session.id { report(error) } }
        }
    }

    func closeAllFlows(_ target: [Flow]? = nil) {
        if let target {
            let ids = Set(target.map(\.id))
            guard !ids.isEmpty else { return }
            telemetry.links.removeAll { ids.contains($0.id) }
            if demo {
                toast("已断开 \(ids.count) 条筛选连接")
                return
            }
            guard let session else { return }
            Task {
                await withTaskGroup(of: Void.self) { group in
                    for id in ids {
                        group.addTask { _ = try? await session.client.close(id: id) }
                    }
                }
                if self.session?.id == session.id { toast("已断开 \(ids.count) 条筛选连接") }
            }
            return
        }
        let count = telemetry.links.count
        telemetry.links.removeAll()
        if demo {
            toast("已断开全部 \(count) 条连接")
            return
        }
        guard let session else { return }
        Task {
            do {
                try await session.client.closeAllConnections()
                if self.session?.id == session.id { toast("已断开全部活跃连接") }
            } catch {
                if self.session?.id == session.id { report(error) }
            }
        }
    }
}

@Observable @MainActor final class Telemetry {
    var history = DemoData.history()
    var links = DemoData.links {
        didSet { hostGroups = HostFlowGroup.aggregate(links) }
    }
    private(set) var hostGroups: [HostFlowGroup] = HostFlowGroup.aggregate(DemoData.links)
    var logs = DemoData.logs
    var logRevision: UInt64 = 0
    var memory: Int64? = 58 * 1024 * 1024
    var bytes: Int64 = 4_939_212_390
    var active = true
    var streamReady = true
    private var tick = 0
    @ObservationIgnored nonisolated let logEpoch = LogEpoch()
    var down: Double { active ? (history.points.last?.down ?? 0) : 0 }
    var up: Double { active ? (history.points.last?.up ?? 0) : 0 }

    func clear() {
        history = RateHistory()
        links = []
        clearLogs()
        memory = nil
        bytes = 0
        active = true
        streamReady = false
    }

    func clearLogs() {
        logEpoch.advance()
        logs = []
        logRevision &+= 1
    }

    func sample() {
        tick += 1
        let t = Double(tick)
        let downMB = 12.4 + 7.8*sin(t/10.3) + 2.9*sin(t/3.8) + Double.random(in:-0.65...0.65)
        let upMB = 1.86 + 0.53*sin(t/10.3) + 0.23*sin(t/6.1) + Double.random(in:-0.08...0.08)
        history.append(.init(down: downMB * 1048576, up: upMB * 1048576))
        if tick.isMultiple(of: 5), let flow = links.randomElement() {
            log("INFO", "[\(flow.udp ? "UDP" : "TCP")] \(flow.host) → \(flow.chain)")
        }
    }

    func log(_ level: String, _ text: String) {
        appendLogs([LogItem(level, text)])
    }

    func appendLogs(_ batch: [LogItem], epoch: UInt64? = nil) {
        guard !batch.isEmpty else { return }
        if let epoch, epoch != logEpoch.current { return }
        var updated = logs
        LogRetention.append(batch, to: &updated)
        logs = updated
        logRevision &+= 1
    }
}
