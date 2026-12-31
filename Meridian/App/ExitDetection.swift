import Foundation
import MeridianCore

extension AppStore {
    var canLocate: Bool {
        !demo && proxyEnabled && mode != .direct && session != nil &&
            activeProfileID != nil && activeID != nil
    }

    var exitStatus: String {
        if probing { return "正在定位出口…" }
        if let place = active?.verifiedPlace {
            return (place.source == .previous ? "上次出口 " : "出口 ") + place.label
        }
        if locationFailed { return "出口检测失败" }
        if let code = quality.exitCountryCode {
            let region = Region(rawValue:code.lowercased())?.label ?? code
            return region + " · 无城市信息"
        }
        return quality.ip == nil ? "待定位" : "出口位置未知"
    }

    func setAutomaticLocation(_ enabled: Bool) {
        automaticLocation = enabled
        UserDefaults.standard.set(enabled,forKey:"automaticExitLocation")
        if enabled { scheduleLocationCheck() }
        else if probing && !demo { cancelLocationChecks() }
    }

    func cancelLocationChecks() {
        qualityTask?.cancel()
        qualityTask = nil
        nextLocationCheck = nil
        probing = false
        scanning = nil
    }

    /// Called after the controller confirms a selection, including automatic
    /// policy changes. Periodic graph updates must not start a probe every time.
    func scheduleLocationCheck(initial: Bool = false) {
        guard automaticLocation, canLocate, !probing, scanning == nil,
              nextLocationCheck.map({ $0 <= .now }) ?? true else { return }
        measureQuality(automatic:true,initial:initial)
    }

    func measureQuality(automatic: Bool = false, initial: Bool = false) {
        guard !probing, scanning == nil, let id = activeID,
              automatic || (!busy && !switching), demo || canLocate else { return }
        let start = routeRevision
        let live = session
        let group = primaryGroup
        let policy = mode
        probing = true
        qualityTask = Task {
            defer {
                if !Task.isCancelled && routeRevision == start { probing = false }
            }
            do {
                if demo {
                    try await Task.sleep(for:.milliseconds(420))
                    guard routeRevision == start, let i = nodes.firstIndex(where:{ $0.id == id }) else { return }
                    nodes[i].quality.checkedAt = .now
                    toast("出口纯度已复测")
                    return
                }
                guard let live else { return }
                if automatic {
                    // Brief debounce so rapid clicks cancel cleanly without waiting 1.5s.
                    try await Task.sleep(for:.milliseconds(initial ? 60 : 100))
                }
                try Task.checkCancellation()
                guard session?.id == live.id, routeRevision == start, activeID == id else { return }
                let value = try await live.measureExit(
                    node: id,
                    group: group,
                    selected: id,
                    mode: policy,
                    full: true
                ) { partial in
                    await MainActor.run {
                        guard !Task.isCancelled, self.session?.id == live.id,
                              self.routeRevision == start, self.activeID == id else { return }
                        self.applyPartialExit(partial, for: id)
                    }
                }
                try Task.checkCancellation()
                guard session?.id == live.id, routeRevision == start, activeID == id else { return }
                await acceptExit(value,for:id,live:live)
                if !automatic && !Task.isCancelled && routeRevision == start {
                    toast(value.trust == nil || value.score == nil ? "部分检测服务未返回评分" : "出口纯度已复测")
                }
            } catch MeridianError.staleSelection {
                guard !Task.isCancelled, let live, session?.id == live.id else { return }
                await reconcile(live)
                if !automatic { toast("内核选路已更新，请重新复测") }
            } catch {
                guard !Task.isCancelled, routeRevision == start, activeID == id else { return }
                markExitFailure(for:id)
                if automatic {
                    telemetry.log("WARN","出口定位失败，可以手动复测")
                } else { report(error) }
            }
        }
    }

    /// A group scan is user-initiated, cancellable, and dispatches across the
    /// core's private exit measurement lanes in parallel without touching the
    /// active traffic selector.
    func locateGroup(_ list: [FlightNode]) {
        if scanning != nil {
            qualityTask?.cancel()
            scanning = nil
            toast("已停止定位")
            return
        }
        guard canLocate, !probing, !busy, !switching, let live = session, let selected = activeID else { return }
        let targets = list.filter { $0.region != .local && !$0.isInformational }
        guard !targets.isEmpty else { return }
        let start = routeRevision
        scanning = (0, targets.count)
        qualityTask = Task {
            defer { if !Task.isCancelled && routeRevision == start { scanning = nil } }
            var done = 0
            var found = 0
            var toProbe: [String] = []
            let now = Date()

            // 1. Reuse fresh verified locations (< 5 minutes) immediately.
            let snapshotByID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
            for item in targets {
                let latest = snapshotByID[item.id] ?? item
                if let checked = latest.quality.checkedAt,
                   latest.quality.exitPlace != nil,
                   now.timeIntervalSince(checked) < 300 {
                    done += 1
                    found += 1
                } else {
                    toProbe.append(item.id)
                }
            }
            scanning = (done, targets.count)

            // 2. For larger groups, sort untested nodes by a short ping first.
            if toProbe.count > 6 {
                let untested = toProbe.compactMap { id -> FlightNode? in
                    guard let n = snapshotByID[id], n.latency == nil && !n.latencyFailed else { return nil }
                    return n
                }
                if !untested.isEmpty {
                    await measure(untested, timeoutMs: 2000)
                    guard !Task.isCancelled, routeRevision == start,
                          session?.id == live.id, activeID == selected else { return }
                }
            }

            // A latency failure is not proof that an exit lookup will fail.
            // Put slow routes last, but always try every requested route.
            let latestByID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
            let workQueue = toProbe.sorted {
                (latestByID[$0]?.latency ?? 9_999) < (latestByID[$1]?.latency ?? 9_999)
            }

            let lanes = min(max(1, live.exitLaneCount), max(1, workQueue.count))

            await withTaskGroup(of: (Int, String, Result<Quality, Error>).self) { group in
                var freeSlots = Array((0..<lanes).reversed())
                var nextIndex = 0

                func enqueueAvailable() {
                    while nextIndex < workQueue.count, let slot = freeSlots.popLast() {
                        let nodeID = workQueue[nextIndex]
                        nextIndex += 1
                        group.addTask {
                            let outcome: Result<Quality, Error>
                            do {
                                outcome = .success(try await live.measureGroupExit(node: nodeID, slot: slot))
                            } catch {
                                outcome = .failure(error)
                            }
                            return (slot, nodeID, outcome)
                        }
                    }
                }

                enqueueAvailable()
                for await (slot, nodeID, outcome) in group {
                    if Task.isCancelled || routeRevision != start || session?.id != live.id || activeID != selected {
                        group.cancelAll()
                        return
                    }
                    freeSlots.append(slot)
                    enqueueAvailable()

                    switch outcome {
                    case .success(let result):
                        await acceptExit(result, for: nodeID, live: live, persist: false)
                        guard !Task.isCancelled, routeRevision == start, session?.id == live.id else {
                            group.cancelAll()
                            return
                        }
                        if result.exitPlace != nil { found += 1 }
                    case .failure:
                        markExitFailure(for: nodeID)
                    }
                    done += 1
                    scanning = (done, targets.count)
                }
            }
            await exitCache.flush(session: live.id)
            guard !Task.isCancelled, routeRevision == start else { return }
            toast("已定位 \(found) / \(targets.count) 条线路")
        }
    }

    private func markExitFailure(for id: String) {
        guard let index = nodes.firstIndex(where:{ $0.id == id }) else { return }
        nodes[index].clearExit(failed:true)
        if id == activeID { nextLocationCheck = Date().addingTimeInterval(120) }
    }

    private func applyPartialExit(_ value: Quality, for id: String) {
        guard let index = nodes.firstIndex(where: { $0.id == id }) else { return }
        var node = nodes[index]
        let oldPoint = node.location
        node.acceptExit(value)
        nodes[index] = node
        if id == activeID, let point = node.location, oldPoint != point {
            ripple = MapRipple(coord: point)
        }
        if !areas.contains(region) { region = .all }
    }

    private func acceptExit(_ value: Quality, for id: String, live: LiveSession, persist: Bool = true) async {
        guard !Task.isCancelled, session?.id == live.id,
              let index = nodes.firstIndex(where:{ $0.id == id }) else { return }
        var node = nodes[index]
        let oldPoint = node.location
        node.acceptExit(value)
        let merged = node.quality
        nodes[index] = node
        if id == activeID {
            nextLocationCheck = Date().addingTimeInterval(merged.ip != nil ? 1800 : 180)
            if let point = node.location, oldPoint != point { ripple = MapRipple(coord: point) }
        }
        if !areas.contains(region) { region = .all }
        await exitCache.record(merged,for:node,session:live.id,persist:persist)
    }
}
