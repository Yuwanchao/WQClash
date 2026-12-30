import Foundation
import MeridianCore
import OSLog

extension ProxyInterruption {
    var title: String {
        switch self {
        case .noNetwork: "正在等待网络"
        case .differentNetwork: "主网络已切换"
        case .verifying: "正在复核系统代理"
        case .unavailable: "暂时无法确认系统代理"
        case .cleared: "系统代理已被清空"
        case .disabled: "系统代理已在外部关闭"
        case .otherProxy: "系统代理配置已更改"
        case .automaticProxy: "系统已启用自动代理"
        case .recoveryFailed: "系统代理未能自动恢复"
        case .watchdogFailed: "代理保护进程已停止"
        case .releaseFailed: "未能释放系统代理"
        }
    }

    var hint: String {
        switch self {
        case .noNetwork, .differentNetwork: "原网络的接管记录已保留，重新连上后会自动核对。"
        case .verifying: "目前无法确认系统流量经过 WQClash。"
        case .unavailable: "正在等待系统设置同步，原接管记录已保留。"
        case .cleared: "HTTP、HTTPS 和 SOCKS 均已关闭，本机端口仍可用。"
        case .disabled: "WQClash 已停止接管，本机端口仍可用。"
        case .otherProxy, .automaticProxy: "已保留外部设置，WQClash 已停止接管。"
        case .recoveryFailed: "请确认当前线路可用，再手动接入。"
        case .watchdogFailed: "已释放系统代理，请重新接入。"
        case .releaseFailed: "内核仍在运行，请在网络设置中检查并重试。"
        }
    }
}

/// Only a predefined description and timestamp are retained, never a server or URL.
struct ProxyEvent: Codable {
    let title: String
    let time: Date

    static var latest: Self? {
        guard let data = UserDefaults.standard.data(forKey: "lastProxyEvent") else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: "lastProxyEvent")
        Logger(subsystem: "local.meridian.client", category: "SystemProxy").notice("\(title, privacy: .public)")
    }
}

struct PendingPort: Identifiable, Equatable {
    let id = UUID()
    let port: UInt16
    let intent: PortConflictRequest.Intent
    var progress: String
    var hasOwner: Bool

    var profile: UUID? {
        if case .start(let id, _) = intent { return id }
        return nil
    }
}

extension AppStore {
    var usesSubscription: Bool { !demo && activeProfileID != nil }

    var proxyWarning: ProxyInterruption? {
        guard usesSubscription, proxyEnabled, !proxyNoticeDismissed,
              let interruption = proxyStatus.interruption,
              ![.verifying, .noNetwork, .differentNetwork].contains(interruption) else { return nil }
        return interruption
    }

    var proxyPaused: Bool { usesSubscription && proxyStatus.managed && !proxyStatus.connected }

    var canAdoptSystemProxy: Bool {
        usesSubscription && proxyEnabled && proxyStatus.adoptablePort == effectivePort
    }

    var canReconnect: Bool {
        guard proxyEnabled && usesSubscription else { return false }
        if proxyStatus.interruption == .differentNetwork { return !proxyStatus.hasOtherProxy }
        return !proxyStatus.managed && !proxyStatus.hasOtherProxy
    }

    var accessLabel: String {
        if let pendingPort {
            return pendingPort.profile == nil ? "\(effectivePort) → \(pendingPort.port)" : "待启动 \(pendingPort.port)"
        }
        if demo { return "演示" }
        if checkingProxy || pendingStartupProxy { return proxyStatus.managed ? "续接中" : "接入中" }
        if proxyPaused {
            if proxyStatus.interruption == .noNetwork { return "等待网络" }
            if proxyStatus.interruption == .differentNetwork { return "切换网络中" }
            return "复核中"
        }
        if !proxyEnabled { return "内核已停" }
        if !usesSubscription { return "未选订阅" }
        if canAdoptSystemProxy {
            return proxyStatus.activeLocalProtocols.count == 3 ? "待接管" : "部分接入 \(proxyStatus.activeLocalProtocols.count)/3"
        }
        if proxyWarning != nil { return "代理已停" }
        return proxyStatus.connected ? "系统 \(effectivePort)" : "仅本机 \(effectivePort)"
    }

    var accessHint: String {
        if let pendingPort { return "等待端口 \(pendingPort.port) · \(pendingPort.progress)。可在设置中取消。" }
        if demo { return "演示开关仅控制模拟数据" }
        if !usesSubscription { return "请先启用订阅。" }
        if canAdoptSystemProxy {
            let protocols = proxyStatus.activeLocalProtocols.joined(separator: "、")
            let missing = ["HTTP", "HTTPS", "SOCKS"].filter { !proxyStatus.activeLocalProtocols.contains($0) }
            let action = missing.isEmpty ? "接管后由 WQClash 管理" : "接管将补齐 " + missing.joined(separator: "、")
            return "\(protocols) 已指向 127.0.0.1:\(effectivePort)。\(action)，关闭时停用三项代理。"
        }
        if let reason = proxyStatus.interruption { return reason.title + "。" + reason.hint }
        if proxyStatus.managed {
            return proxyStatus.connected
                ? "当前网络的 HTTP、HTTPS 和 SOCKS 已接入 WQClash。关闭或退出时恢复原设置。"
                : "系统代理已发生变化，请关闭开关以恢复仍由 WQClash 管理的设置。"
        }
        if let port = proxyStatus.localPort {
            return "系统 HTTPS 当前指向 127.0.0.1:\(port)。开启后将 HTTP、HTTPS 和 SOCKS 切到 WQClash，关闭时恢复。"
        }
        return "开启后将当前网络的 HTTP、HTTPS 和 SOCKS 切到 WQClash，关闭或退出时恢复原设置。"
    }

    func toggleAccess() {
        guard !busy, !switching, !profileBusy else { return }
        guard usesSubscription else { toggleProxy(); return }
        if !proxyEnabled && !proxyStatus.managed, let activeProfileID {
            preferSystemProxy = true
            launchLive(profile: activeProfileID, useSystemProxy: true)
            return
        }
        busy = true
        issue = nil
        pendingStartupProxy = false
        handoverAttempts = nil
        action = Task {
            defer { busy = false }
            if proxyStatus.managed {
                preferSystemProxy = false
                if await releaseSystemProxy() {
                    toast(proxyStatus.hasDeferredRestore ? "已关闭系统代理 · 原网络恢复记录已保留" : "已关闭 WQClash 系统代理 · 已恢复原设置")
                }
            } else {
                preferSystemProxy = true
                await activateSystemProxy(adoptingLocal: canAdoptSystemProxy)
            }
        }
    }

    func cancelPortWait() {
        portWaitTask?.cancel()
        portWaitTask = nil
        pendingPort = nil
    }

    /// A pending port belongs to the app, not to the lifetime of a sheet.
    /// Keep forwarding through the old core until both sockets can be moved.
    func waitForPort(_ port: UInt16, initial: PortInspection, intent: PortConflictRequest.Intent) {
        guard LocalEndpoint.allowed(port), let action = intent.whenFree else { return }
        switch intent {
        case .inspect: return
        case .apply: guard port != proxyPort else { return }
        case .start: guard port == proxyPort else { return }
        }
        cancelPortWait()
        issue = nil
        let pending = PendingPort(port:port,intent:intent,progress:initial.progressText,hasOwner:!initial.owners.isEmpty)
        pendingPort = pending
        portConflict = nil
        if case .apply(true) = intent, case .preferences = sheet { sheet = nil }
        telemetry.log("INFO","等待端口 \(port) 空闲后\(action)")
        portWaitTask = Task { [weak self] in
            var release = PortRelease()
            var interval = 300
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for:.milliseconds(interval))
                    let report = try await PortInspector.inspect(port)
                    guard let self, !Task.isCancelled, self.pendingPort?.id == pending.id else { return }
                    if self.pendingPort?.progress != report.progressText {
                        self.pendingPort?.progress = report.progressText
                    }
                    if self.pendingPort?.hasOwner != !report.owners.isEmpty {
                        self.pendingPort?.hasOwner = !report.owners.isEmpty
                    }
                    interval = report.isFree ? 550 : (report.waitingForRelease ? 1000 : 2500)
                    guard release.observe(report), !self.busy, !self.switching, !self.profileBusy else { continue }
                    if case .start(let id, let proxy) = intent {
                        self.portWaitTask = nil
                        self.pendingPort = nil
                        if self.portConflict?.port == port { self.portConflict = nil }
                        guard self.proxyPort == port, self.profiles.contains(where: { $0.id == id }) else { return }
                        self.launchLive(profile:id, useSystemProxy:proxy, retryInBackground:true)
                        return
                    }
                    do {
                        try self.applyPort(port,fromWait:true)
                        return
                    } catch MeridianError.occupied {
                        release = PortRelease()
                    }
                } catch {
                    guard let self, !Task.isCancelled, self.pendingPort?.id == pending.id else { return }
                    self.pendingPort = nil
                    self.portWaitTask = nil
                    self.report(error)
                    return
                }
            }
        }
    }

    func applyPort(_ port: UInt16, closeAfter: Bool = false, fromWait: Bool = false) throws {
        guard !busy, !switching, !profileBusy else { return }
        guard port != proxyPort else {
            if closeAfter { sheet = nil }
            return
        }
        if !fromWait { cancelPortWait() }
        // Reject conflicts before releasing the current system proxy or
        // changing any stored setting. The running core rechecks before PATCH.
        try LocalEndpoint.available(port)
        if fromWait {
            portWaitTask = nil
            pendingPort = nil
            if portConflict?.port == port { portConflict = nil }
        }
        busy = true
        action = Task {
            defer { busy = false }
            let prior = await systemProxy.status()
            let wasConnected = prior.connected
            if prior.managed, !(await releaseSystemProxy()) { return }
            do {
                try Task.checkCancellation()
                if let current = session {
                    let moved = try await current.moving(to: port)
                    guard current.id == session?.id else { throw MeridianError.staleSelection }
                    session = moved
                    liveStatus = "内核运行中 · 127.0.0.1:\(port)"
                }
                proxyPort = port
                UserDefaults.standard.set(String(port), forKey: "mixedPort")
                if wasConnected { await activateSystemProxy() }
                else { toast("本机代理端口已设为 \(port)") }
                telemetry.log("INFO","本机代理端口已切换至 \(port)")
                if closeAfter, issue == nil, case .preferences = sheet { sheet = nil }
            } catch {
                if let reason = error as? MeridianError, reason == .portRecovery {
                    stopLive(failure:reason)
                    return
                }
                if wasConnected { await activateSystemProxy() }
                if fromWait, !Task.isCancelled, let reason = error as? MeridianError,
                   reason == .occupied(port) || reason == .unavailable,
                   let latest = try? await PortInspector.inspect(port), !Task.isCancelled,
                   reason == .occupied(port) || !latest.isFree {
                    waitForPort(port,initial:latest,intent:.apply(closeAfter:false))
                    return
                }
                report(error, portIntent: .apply(closeAfter:closeAfter))
            }
        }
    }

    func activateSystemProxy(adoptingLocal: Bool = false, automaticStartup: Bool = false) async {
        guard let session, usesSubscription, proxyEnabled, !Task.isCancelled else { return }
        checkingProxy = true
        defer { checkingProxy = false }
        do {
            proxyStatus = try await systemProxy.enable(using: session, adoptingLocal: adoptingLocal)
            proxyNoticeDismissed = false
            pendingStartupProxy = false
            startupProxyAttempts = 0
            handoverAttempts = nil
            preferSystemProxy = true
            guard !Task.isCancelled, self.session?.id == session.id else {
                _ = await releaseSystemProxy()
                return
            }
            telemetry.log("INFO", "已接入系统代理 · 127.0.0.1:\(session.port)")
            if adoptingLocal {
                let event = ProxyEvent(title: "已接管当前网络的三项代理", time: Date())
                lastProxyEvent = event
                event.save()
            }
            toast("系统代理已接入 · 127.0.0.1:\(session.port)")
        } catch {
            proxyStatus = await systemProxy.status()
            if automaticStartup {
                let reason = error as? MeridianError
                let transient = reason == .proxyPreflight || reason == .timedOut || reason == .unavailable ||
                    (proxyStatus.primaryService == nil && reason == .proxyConflict)
                if transient && startupProxyAttempts < 6 {
                    pendingStartupProxy = true
                    startupProxyAttempts += 1
                    telemetry.log("INFO", "等待网络就绪后自动开启系统代理（\(startupProxyAttempts)/6）")
                    if startupProxyAttempts == 1 {
                        toast("内核已就绪 · 网络连上后将自动开启系统代理")
                    }
                    return
                }
                pendingStartupProxy = false
                telemetry.log("WARN", (error as? MeridianError)?.errorDescription ?? "启动时未能自动开启系统代理")
                return
            }
            report(error)
        }
    }

    func releaseSystemProxy() async -> Bool {
        checkingProxy = proxyStatus.managed
        defer { checkingProxy = false }
        do {
            try await systemProxy.disable()
            proxyNoticeDismissed = false
            let wasManaged = proxyStatus.managed
            proxyStatus = await systemProxy.status()
            if wasManaged {
                telemetry.log("INFO", proxyStatus.hasDeferredRestore ? "已释放当前会话，原网络位置的恢复记录已保留" : "已释放系统代理")
            }
            return true
        } catch {
            proxyStatus = await systemProxy.status()
            report(error)
            return false
        }
    }

    func refreshSystemProxy() async {
        guard let session else { return }
        if pendingStartupProxy && preferSystemProxy && !proxyStatus.managed && !checkingProxy {
            let current = await systemProxy.status()
            if current.primaryService != nil {
                await activateSystemProxy(adoptingLocal: canAdoptSystemProxy, automaticStartup: true)
            }
            return
        }
        let status = await systemProxy.refresh(recoveringWith: recoverClearedProxy ? session : nil) {
            UserDefaults.standard.bool(forKey: "recoverClearedProxy")
        }
        guard !Task.isCancelled, !switching, !busy, self.session?.id == session.id,
              self.session?.port == session.port else { return }

        // Automatically follow primary network transitions (e.g. waking on a new Wi-Fi or unplugging Ethernet).
        if status.interruption == .differentNetwork, let targetService = status.primaryService, !checkingProxy {
            if let attempt = handoverAttempts, attempt.service == targetService, ContinuousClock.now < attempt.nextRetry {
                if status != proxyStatus { proxyStatus = status }
                return
            }
            checkingProxy = true
            defer { checkingProxy = false }
            do {
                let handedOver = try await systemProxy.handover(using: session)
                guard !Task.isCancelled, self.session?.id == session.id else { return }
                proxyStatus = handedOver
                proxyNoticeDismissed = false
                handoverAttempts = nil
                preferSystemProxy = true
                let title = "网络切换后已自动续接系统代理"
                let event = ProxyEvent(title: title, time: Date())
                lastProxyEvent = event
                event.save()
                telemetry.log("INFO", "\(title) · 127.0.0.1:\(session.port)")
                toast("网络已切换 · 系统代理已自动续接")
                return
            } catch let error as MeridianError where error == .proxyConflict || error == .proxyPermission || error == .unsafeConfiguration {
                handoverAttempts = nil
                try? await systemProxy.disable()
                proxyStatus = await systemProxy.status()
                telemetry.log("WARN", "新网络存在其他代理或权限限制，已暂停自动续接")
                toast("当前网络已有其他代理配置，未自动覆盖")
                return
            } catch {
                let previousCount = (handoverAttempts?.service == targetService) ? (handoverAttempts?.count ?? 0) : 0
                let nextCount = previousCount + 1
                if nextCount >= 4 {
                    handoverAttempts = nil
                    try? await systemProxy.disable()
                    proxyStatus = await systemProxy.status()
                    telemetry.log("WARN", "新网络暂未连通外网，系统代理已自动挂起")
                    toast("新网络暂未连通，联网后可一键开启系统代理")
                } else {
                    handoverAttempts = (targetService, nextCount, ContinuousClock.now + .seconds(3))
                    if status != proxyStatus { proxyStatus = status }
                }
                return
            }
        }

        if status.connected {
            handoverAttempts = nil
        }
        guard status != proxyStatus else { return }
        let previous = proxyStatus
        proxyStatus = status
        guard status.interruption != previous.interruption || status.autoRecovered != previous.autoRecovered
        else { return }
        proxyNoticeDismissed = false
        let title: String
        if let reason = status.interruption, ![.verifying, .noNetwork, .differentNetwork].contains(reason) {
            title = reason.title
        } else if status.autoRecovered && !previous.autoRecovered {
            title = "系统代理被清空后已自动恢复"
        } else if status.connected, previous.interruption != nil, previous.interruption != .verifying {
            title = "已确认原网络的系统代理恢复"
        } else { return }
        let event = ProxyEvent(title: title, time: Date())
        lastProxyEvent = event
        event.save()
        telemetry.log(status.interruption == nil ? "INFO" : "WARN", title)
        if status.connected { toast(title) }
    }
}
