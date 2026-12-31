import Foundation
import MeridianCore
import os

extension AppStore {
    func refreshProfiles() async {
        do { profiles = try await vault.list() }
        catch is DecodingError {
            issue = "无法读取本地订阅记录，请检查已保存的配置文件是否完整。"
        }
        catch { report(error) }
    }

    func requestRefresh(_ profile: ProfileRecord) {
        if !profile.remote || profile.needsLink { sheet = .subscriptionLink(profile) }
        else { modifyProfile(profile) }
    }

    func refreshCurrentSubscription() {
        if demo && profiles.isEmpty {
            sampleUpdate = .now
            toast("已同步演示订阅")
            return
        }
        if let current = currentProfile {
            if !current.remote || current.needsLink {
                showWindow()
                sheet = .subscriptionLink(current)
            } else {
                modifyProfile(current)
            }
        } else if let firstRemote = profiles.first(where: { $0.remote && !$0.needsLink }) {
            modifyProfile(firstRemote)
        } else if let first = profiles.first {
            showWindow()
            sheet = .subscriptionLink(first)
        } else {
            chooseSubscription()
        }
    }

    func refreshAllSubscriptions() {
        let targets = profiles.filter { $0.remote && !$0.needsLink }
        if demo && targets.isEmpty {
            sampleUpdate = .now
            toast("已同步演示订阅")
            return
        }
        guard !targets.isEmpty else {
            chooseSubscription()
            return
        }
        guard !profileBusy, !switching else { return }
        if busy {
            toast("正在切换线路，请稍候再试")
            return
        }
        profileBusy = true
        Task {
            var updatedIDs = Set<UUID>()
            var firstError: Error?
            for item in targets {
                if Task.isCancelled { break }
                do {
                    try await vault.refresh(item.id)
                    updatedIDs.insert(item.id)
                } catch {
                    if firstError == nil { firstError = error }
                }
            }
            await refreshProfiles()
            profileBusy = false
            if let active = activeProfileID, updatedIDs.contains(active), !demo, proxyEnabled {
                launchLive(profile: active)
            } else if !updatedIDs.isEmpty {
                toast(targets.count == 1 ? "订阅已更新并通过内核校验" : "已更新 \(updatedIDs.count)/\(targets.count) 份订阅")
            }
            if let firstError { report(firstError) }
        }
    }

    func modifyProfile(_ profile: ProfileRecord, remove: Bool = false) {
        guard !profileBusy, !switching else { return }
        if busy {
            toast("正在切换线路，请稍候再试")
            return
        }
        guard !remove || profile.id != activeProfileID || demo else {
            toast("请先停止内核并取消选用，或切换到其他订阅")
            return
        }
        profileBusy = true
        Task {
            var relaunchActive = false
            defer {
                profileBusy = false
                if relaunchActive { launchLive(profile: profile.id) }
            }
            do {
                if remove {
                    try await vault.delete(profile.id)
                    if pendingPort?.profile == profile.id { cancelPortWait() }
                    if UserDefaults.standard.string(forKey:"lastProfileID") == profile.id.uuidString {
                        UserDefaults.standard.removeObject(forKey:"lastProfileID")
                    }
                    await exitCache.remove(profile:profile.id)
                } else {
                    try await vault.refresh(profile.id)
                }
                await refreshProfiles()
                if !remove && activeProfileID == profile.id && !demo && proxyEnabled {
                    relaunchActive = true
                } else { toast(remove ? "已删除本地订阅" : "订阅已更新并通过内核校验") }
            } catch { report(error) }
        }
    }

    func chooseSubscription() {
        showQuick = false
        showWindow()
        sheet = nil
        navigate(.subscriptions)
        if profiles.isEmpty {
            sheet = .add
        } else {
            toast("请选择要启用的订阅")
        }
    }

    func switchSource(_ next: Source) {
        guard !switching, !busy else { return }
        if apiSource == next {
            // After a failed automatic launch the app is already showing
            // samples. An explicit choice of Demo must still be remembered.
            if next == .demo {
                if pendingPort?.profile != nil { cancelPortWait() }
                CorePreference.save(nil)
            }
            return
        }
        if pendingPort?.profile != nil { cancelPortWait() }
        if next == .live {
            if let target = CorePreference.lastProfile(in:profiles.map(\.id)) { launchLive(profile:target) }
            else { chooseSubscription() }
            return
        }
        action?.cancel()
        switching = true
        action = Task {
            defer { switching = false }
            guard await beginTransition() else { return }
            await manager.stop()
            guard !Task.isCancelled else { return }
            restoreDemo()
            CorePreference.save(nil)
            toast("已切换至演示数据")
        }
    }

    private func restoreDemo() {
        apiSource = .demo
        activeProfileID = nil
        mode = .rule
        proxyEnabled = true
        version = "1.19"
        liveStatus = "内核未启动"
        telemetry = Telemetry()
        useSample(sampleProfile,notify:false)
        startDemo()
    }

    private func beginTransition() async -> Bool {
        guard await releaseSystemProxy(), !Task.isCancelled else {
            switching = false
            return false
        }
        generation &+= 1
        demoTimer?.cancel()
        nodeSearch.reset()
        disconnectStreams()
        await exitCache.flush()
        session = nil
        hoveredID = nil
        ripple = nil
        issue = nil
        return true
    }

    func disconnectStreams() {
        streams.forEach { $0.cancel() }
        streams.removeAll()
        cancelChecks()
    }

    private func cancelChecks() {
        routeRevision &+= 1
        pingTask?.cancel()
        cancelLocationChecks()
        mediaTask?.cancel()
        testingNodes = false
        testingNodeIDs = []
        testingMedia = false
        testingMediaServices = []
        picking = false
    }

    func stopLive(failure: MeridianError? = nil) {
        guard !switching, !demo else { return }
        if pendingPort?.profile != nil { cancelPortWait() }
        action?.cancel()
        switching = true
        action = Task {
            defer { switching = false }
            let released = await releaseSystemProxy()
            guard !Task.isCancelled else { return }
            if !released && failure == nil { return }
            generation &+= 1
            demoTimer?.cancel()
            nodeSearch.reset()
            disconnectStreams()
            await exitCache.flush()
            session = nil
            hoveredID = nil
            ripple = nil
            if failure == nil { issue = nil }
            liveStatus = "正在停止内核…"
            await manager.stop()
            guard !Task.isCancelled else { return }
            proxyEnabled = false
            telemetry.active = false
            telemetry.links = []
            telemetry.streamReady = false
            activeID = nil
            nodes = []
            groups = []
            rules = []
            media = [:]
            liveStatus = "内核已停止，可重新启动"
            telemetry.log("INFO", liveStatus)
            if let failure { report(failure) }
        }
    }

    func launchLive(profile id: UUID, useSystemProxy: Bool = false, retryInBackground: Bool = false,
                    automaticStartup: Bool = false) {
        guard !switching, !busy else { return }
        if pendingPort?.profile != nil { cancelPortWait() }
        let previous = activeProfileID
        let wasDemo = demo
        let wasRunning = proxyEnabled
        switching = true
        action = Task {
            defer { switching = false }
            let wasConnected = await systemProxy.status().connected
            guard await beginTransition() else { return }
            liveStatus = "正在校验本机配置…"
            await manager.stop()
            do {
                try await connect(profile:id)
                if useSystemProxy || wasConnected {
                    await activateSystemProxy(
                        adoptingLocal: (useSystemProxy || wasConnected) && canAdoptSystemProxy,
                        automaticStartup: automaticStartup
                    )
                } else {
                    toast(canAdoptSystemProxy ? "订阅已启用 · 检测到已有本机代理，可在右上角接管" : "订阅已启用 · 仅本机 \(effectivePort) · 右上角可开启系统代理")
                }
            } catch {
                await manager.stop()
                guard !Task.isCancelled else { return }
                if wasDemo {
                    restoreDemo()
                } else if wasRunning, let previous, previous != id, (try? await connect(profile:previous)) != nil {
                    telemetry.log("WARN","启用新配置失败，已恢复先前配置")
                    if wasConnected { await activateSystemProxy() }
                } else {
                    await manager.stop()
                    proxyEnabled = false
                    activeID = nil
                    session = nil
                    telemetry.active = false
                    telemetry.streamReady = false
                    telemetry.links = []
                    groups = []; nodes = []; rules = []; media = [:]
                    liveStatus = "内核未启动，请检查端口及配置"
                }
                if case MeridianError.occupied(let port) = error, port == proxyPort {
                    let intent = PortConflictRequest.Intent.start(id, systemProxy:useSystemProxy || wasConnected)
                    if retryInBackground, let latest = try? await PortInspector.inspect(port), !Task.isCancelled {
                        waitForPort(port,initial:latest,intent:intent)
                    } else {
                        report(error,portIntent:intent)
                    }
                } else {
                    report(error)
                }
            }
        }
    }

    private func connect(profile id: UUID) async throws {
        try Task.checkCancellation()
        let state = try await vault.sessionState(id)
        let content = state.content
        let live = try await manager.start(profile:content, mixedPort: proxyPort, mode: state.mode)
        if !state.selections.isEmpty {
            await live.client.restoreSelections(state.selections)
        }
        async let configuration = live.client.configuration()
        async let policies = live.client.rules()
        async let catalogue = live.client.catalogue()
        let (config, freshRules, graph) = try await (configuration,policies,catalogue)
        let previous = await exitCache.restore(profile:id,session:live.id,content:content,nodes:graph.nodes)
        try Task.checkCancellation()
        apiSource = .live
        activeProfileID = id
        CorePreference.save(id)
        session = live
        mode = config.mode
        rules = freshRules
        nodes = []
        groups = []
        media = [:]
        proxyEnabled = true
        pendingStartupProxy = false
        startupProxyAttempts = 0
        handoverAttempts = nil
        version = live.version.trimmingCharacters(in:CharacterSet(charactersIn:"v"))
        telemetry.clear()
        apply(graph,reset:true,previous:previous)
        liveStatus = "内核运行中 · 127.0.0.1:\(live.port)"
        telemetry.log("INFO","Mihomo \(live.version) · \(liveStatus)")
        subscribe(to:live)
    }

    private func apply(_ graph: NodeCatalogue, reset: Bool = false, previous: [String:NodePlace] = [:]) {
        let target = graph.primary(mode:mode,rules:rules)
        let id = mode == .direct ? nil : graph.selected(in:target)
        let changed = id != activeID || reset
        let now = Date()
        let old = Dictionary(uniqueKeysWithValues:nodes.map { ($0.id,$0) })
        let snapshot = graph.nodes.map { node -> FlightNode in
            var value = node
            if let restored = previous[node.id] { value.lastExit = restored }
            if let cached = old[node.id], cached.transport == node.transport {
                value.quality = cached.quality
                if let priorExit = cached.lastExit { value.lastExit = priorExit }
                value.exitLookupFailed = cached.exitLookupFailed
                if value.latency == nil && !value.latencyFailed {
                    value.latency = cached.latency
                    value.latencyFailed = cached.latencyFailed
                }
            }
            value.prepareExit(isCurrent:node.id == id, changed:changed, now:now)
            return value
        }
        let groupsChanged = graph.groups != groups
        if snapshot != nodes { nodes = snapshot }
        if groupsChanged { groups = graph.groups }
        if primaryGroup != target { primaryGroup = target }
        if reset || visibleGroup == nil { groupTab = target; region = .all }
        if changed {
            cancelChecks()
            media = [:]
            previousRouteID = reset ? nil : activeID
            activeID = id
        } else if groupsChanged {
            mediaTask?.cancel()
            testingMedia = false
            testingMediaServices = []
            media = [:]
        }
        if !areas.contains(region) { region = .all }
        scheduleLocationCheck(initial:reset)
    }

    func changeLiveMode(_ next: RouteMode) {
        guard let session, !busy, !profileBusy else { return }
        busy = true
        cancelChecks()
        action = Task {
            defer { busy = false }
            do {
                // GLOBAL is initially DIRECT on some cores. On the user's
                // first switch, carry the active rule-mode choice across.
                if next == .global, let node = activeID,
                   let global = groups.first(where:{ $0.name == "GLOBAL" }),
                   global.selected == nil, global.members.contains(node) {
                    _ = try await session.client.select(node:node,group:global.name)
                }
                mode = try await session.client.setMode(next)
                let graph = try await session.client.catalogue()
                try Task.checkCancellation()
                guard self.session?.id == session.id else { return }
                apply(graph,reset:true)
                if let profileID = activeProfileID {
                    try? await vault.saveSelectionState(selections: graph.directSelections, mode: mode, for: profileID)
                }
                media = [:]
                toast("已切换至\(mode.title)模式")
            } catch {
                guard self.session?.id == session.id else { return }
                await reconcile(session)
                report(error)
            }
        }
    }

    func changeLiveNode(_ node: FlightNode, group: String, smart: Bool, returnToOverview: Bool) {
        guard let session, !busy, !profileBusy else { return }
        if groups.first(where:{ $0.name == group })?.automatic == true {
            toast("此分组由 Mihomo 自动选路")
            return
        }
        pendingNodeID = node.id
        pendingGroup = group
        busy = true
        mediaTask?.cancel()
        testingMedia = false
        testingMediaServices = []
        if group == primaryGroup {
            cancelLocationChecks()
        }
        action = Task {
            defer {
                pendingNodeID = nil
                pendingGroup = nil
                busy = false
            }
            do {
                let graph = try await session.client.select(node:node.id,group:group)
                try Task.checkCancellation()
                guard self.session?.id == session.id else { return }
                apply(graph)
                if let profileID = activeProfileID {
                    try? await vault.saveSelectionState(selections: graph.directSelections, for: profileID)
                }
                rememberSelection(node)
                if let current = active, current.id == node.id {
                    announce(current,smart:smart,returnToOverview:returnToOverview)
                } else { toast("\(group) 已选用 \(node.displayTitle)") }
            } catch {
                guard self.session?.id == session.id else { return }
                await reconcile(session)
                report(error)
            }
        }
    }

    func reconcile(_ live: LiveSession) async {
        let start = routeRevision
        guard !Task.isCancelled, let config = try? await live.client.configuration(),
              let graph = try? await live.client.catalogue(), session?.id == live.id,
              start == routeRevision, !Task.isCancelled else { return }
        mode = config.mode
        apply(graph)
    }

    func measure(_ target: [FlightNode], timeoutMs: Int = 2600) async {
        guard let session, !target.isEmpty else { return }
        let single = target.count == 1
        let pending = OSAllocatedUnfairLock(initialState: [String: Int?]())
        let lastFlush = OSAllocatedUnfairLock(initialState: ContinuousClock.now)

        @Sendable func flushIfNeeded(force: Bool) async {
            if !force {
                let now = ContinuousClock.now
                let ready = lastFlush.withLock { last -> Bool in
                    guard now - last >= .milliseconds(70) else { return false }
                    last = now
                    return true
                }
                guard ready else { return }
            }
            let batch = pending.withLock { dict -> [String: Int?] in
                guard !dict.isEmpty else { return [:] }
                let copy = dict
                dict.removeAll(keepingCapacity: true)
                return copy
            }
            guard !batch.isEmpty else { return }
            await MainActor.run {
                guard !Task.isCancelled, self.session?.id == session.id else { return }
                for index in self.nodes.indices {
                    let id = self.nodes[index].id
                    guard let pos = batch.index(forKey: id) else { continue }
                    let delay = batch[pos].value
                    self.nodes[index].latency = delay
                    self.nodes[index].latencyFailed = (delay == nil)
                    self.testingNodeIDs.remove(id)
                }
            }
        }

        await session.client.pingStream(
            nodes: target.map(\.id),
            target: session.pingTarget,
            timeoutMs: timeoutMs,
            concurrency: 32
        ) { key, delay in
            pending.withLock { $0[key] = delay }
            await flushIfNeeded(force: single)
        }
        await flushIfNeeded(force: true)
    }

    private func subscribe(to live: LiveSession) {
        let client = live.client
        watch(live,name:"流量",feed:client.traffic) { [weak self] sample in
            guard let self else { return }
            telemetry.history.append(.init(down:Double(sample.down),up:Double(sample.up)))
            telemetry.streamReady = true
        }
        var reducer = FlowReducer()
        watch(live,name:"连接",feed:client.connectionsFeed) { [weak self] frame in
            guard let self else { return }
            telemetry.bytes = frame.total
            telemetry.links = reducer.update(frame)
        }
        watch(live,name:"内存",feed:client.memory) { [weak self] sample in
            self?.telemetry.memory = sample.inuse > 0 ? sample.inuse : nil
        }
        watchLogs(live)
        streams.append(Task { [weak self] in
            var ticks = 0
            while !Task.isCancelled {
                try? await Task.sleep(for:.seconds(2))
                guard let self, !Task.isCancelled, self.session?.id == live.id else { return }
                if !(await self.manager.isRunning) {
                    guard !Task.isCancelled, self.session?.id == live.id else { return }
                    self.stopLive(failure:.coreExited)
                    return
                }
                ticks += 1
                if !self.busy, !self.switching {
                    await self.refreshSystemProxy()
                }
                if ticks.isMultiple(of:8), !self.busy, !self.testingNodes, !self.picking,
                   !self.probing, self.scanning == nil, !self.testingMedia {
                    await self.reconcile(live)
                }
            }
        })
    }

    private func watchLogs(_ live: LiveSession) {
        let client = live.client
        let sessionID = live.id
        let epoch = telemetry.logEpoch
        streams.append(Task.detached(priority: .utility) { [weak self] in
            var retries = 0
            while !Task.isCancelled {
                let received = OSAllocatedUnfairLock(initialState: false)
                do {
                    let stream = client.logs()
                    try await LiveLogBatcher.consume(stream, epoch: epoch) { batch, batchEpoch in
                        received.withLock { $0 = true }
                        await MainActor.run {
                            guard let self, !Task.isCancelled, self.session?.id == sessionID else { return }
                            self.telemetry.appendLogs(batch, epoch: batchEpoch)
                        }
                    }
                    if received.withLock({ $0 }) { retries = 0 }
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    if received.withLock({ $0 }) { retries = 0 }
                    let shouldWarn = retries == 0
                    let active = await MainActor.run { () -> Bool in
                        guard let self, !Task.isCancelled, self.session?.id == sessionID else { return false }
                        if shouldWarn { self.telemetry.log("WARN", "日志推送中断，正在重连…") }
                        return true
                    }
                    guard active else { return }
                }
                guard !Task.isCancelled else { return }
                let stillActive = await MainActor.run { () -> Bool in
                    guard let self, !Task.isCancelled, self.session?.id == sessionID else { return false }
                    return true
                }
                guard stillActive else { return }
                retries = min(5, retries + 1)
                try? await Task.sleep(for: .seconds(retries))
            }
        })
    }

    private func watch<T: Sendable>(_ live: LiveSession, name: String,
                                    feed: @escaping () -> AsyncThrowingStream<T,Error>,
                                    update: @escaping (T) -> Void) {
        streams.append(Task { [weak self] in
            var retries = 0
            while !Task.isCancelled {
                do {
                    for try await value in feed() {
                        guard !Task.isCancelled, self?.session?.id == live.id else { return }
                        retries = 0
                        update(value)
                    }
                } catch {
                    guard !Task.isCancelled, self?.session?.id == live.id else { return }
                    if retries == 0 { self?.telemetry.log("WARN","\(name)推送中断，正在重连…") }
                    if name == "流量" { self?.telemetry.streamReady = false }
                }
                guard let self, !Task.isCancelled, self.session?.id == live.id else { return }
                retries = min(5,retries+1)
                try? await Task.sleep(for:.seconds(retries))
            }
        })
    }
}
