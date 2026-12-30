import Foundation
import Darwin

public struct SystemProxyStatus: Equatable, Sendable {
    public let managed: Bool
    public let connected: Bool
    public let primaryService: String?
    public let localPort: Int?
    public let interruption: ProxyInterruption?
    public let autoRecovered: Bool
    public let hasOtherProxy: Bool
    public let hasDeferredRestore: Bool
    public let adoptablePort: UInt16?
    public let activeLocalProtocols: [String]

    public init() { self.init(lease: nil, service: nil, settings: [:]) }

    init(lease: ProxyLease?, service: String?, settings: [String: Any],
         interruption: ProxyInterruption? = nil, autoRecovered: Bool = false,
         hasDeferredRestore: Bool = false) {
        managed = lease != nil
        primaryService = service
        connected = lease.map { $0.service == service && ProxyLease.routed(settings, port: $0.port) } ?? false
        let https = ProxyLease.endpoint("HTTPS", in: settings)
        localPort = https.enabled == 1 && https.host == "127.0.0.1" ? https.port : nil
        self.interruption = connected && interruption != .releaseFailed ? nil : interruption
        self.autoRecovered = connected && autoRecovered
        hasOtherProxy = !connected && !ProxySnapshot(settings).inactive
        self.hasDeferredRestore = hasDeferredRestore
        let ports = ProxyLease.protocols.compactMap { key -> UInt16? in
            let entry = ProxyLease.endpoint(key, in: settings)
            guard entry.enabled == 1, entry.host == "127.0.0.1", let port = entry.port else { return nil }
            return UInt16(exactly: port)
        }
        if lease == nil, let port = ports.first, port > 0, ProxyLease.canAdopt(settings, port: port) {
            adoptablePort = port
            activeLocalProtocols = ProxyLease.protocols.filter { ProxyLease.endpoint($0, in: settings).enabled == 1 }
        } else {
            adoptablePort = nil
            activeLocalProtocols = []
        }
    }
}

struct ProxyWatch: Sendable {
    let running: @Sendable () -> Bool
    let close: @Sendable () -> Void

    static func start(_ id: UUID) throws -> ProxyWatch {
        guard let executable = Bundle.main.executableURL else { throw MeridianError.missingHelper }
        let process = Process()
        let channel = Pipe()
        process.executableURL = executable
        process.arguments = ["--watch-system-proxy", id.uuidString]
        process.standardInput = channel
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw MeridianError.missingHelper }
        let pipe = channel.fileHandleForWriting
        return ProxyWatch(running: { process.isRunning }, close: { try? pipe.close() })
    }
}

/// Keep the live preferences and helper at the boundary. Tests run the actual
/// session, locking and journal code with an isolated in-memory network.
struct ProxyEnvironment: Sendable {
    var primary: @Sendable () -> String? = { NetworkPreferences.primaryService }
    var applied: @Sendable () -> [String: Any]? = { NetworkPreferences.applied }
    var configured: @Sendable (String) -> [String: Any]? = NetworkPreferences.configured
    var edit: @Sendable (String, Bool, ([String: Any]) throws -> [String: Any]) throws -> Void = NetworkPreferences.edit
    var watch: @Sendable (UUID) throws -> ProxyWatch = ProxyWatch.start
}

/// Only an explicit activation creates a lease. An optional one-shot repair
/// can reuse that exact lease and never captures a new service or baseline.
public actor SystemProxy {
    private static let networkQueue = DispatchQueue(label: "local.meridian.system-proxy", qos: .userInitiated)

    private enum EnableEditResult: Sendable {
        case succeeded(original: ProxyLease, saved: ProxyLease)
        case failed(error: any Error, original: ProxyLease?, saved: ProxyLease?)
    }

    private enum RepairEditResult: Sendable {
        case succeeded
        case failed(error: any Error, started: Bool)
    }

    private let directory: URL
    private let environment: ProxyEnvironment
    private var lease: ProxyLease?
    private var control: RuntimeLock?
    private var observer: ProxyWatch?
    private var monitor = ProxyMonitor()
    private var interruption: ProxyInterruption?
    private var repairID: UUID?
    private var recovered = false
    private var deferred: [UUID: String] = [:]
    private var deferredFailure: String?
    private var editing = false
    private var editWaiters: [CheckedContinuation<Void, Never>] = []

    public init(root: URL) {
        self.init(root: root, environment: ProxyEnvironment())
    }

    init(root: URL, environment: ProxyEnvironment) {
        directory = root.appendingPathComponent("SystemProxy")
        self.environment = environment
    }

    private static func runBlocking<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            networkQueue.async {
                continuation.resume(with: Result { try work() })
            }
        }
    }

    private static func runBlockingValue<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            networkQueue.async {
                continuation.resume(returning: work())
            }
        }
    }

    private func beginEdit() async {
        while editing {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                editWaiters.append(continuation)
            }
        }
        editing = true
    }

    private func endEdit() {
        editing = false
        if !editWaiters.isEmpty {
            editWaiters.removeFirst().resume()
        }
    }

    public func status() -> SystemProxyStatus {
        SystemProxyStatus(lease: lease, service: environment.primary(),
                          settings: environment.applied() ?? [:], interruption: interruption,
                          autoRecovered: recovered, hasDeferredRestore: !deferred.isEmpty)
    }

    public func recover() async throws {
        await beginEdit()
        defer { endEdit() }
        try await recoverUnlocked()
    }

    private func recoverUnlocked() async throws {
        let directory = self.directory
        let environment = self.environment
        do {
            deferred = try await Self.runBlocking {
                try Self.recover(in: directory, matching: nil, environment: environment)
            }
            deferredFailure = nil
            if lease == nil && interruption == .releaseFailed { interruption = nil }
        }
        catch MeridianError.anotherInstance { return }
        catch { throw MeridianError.proxyRestore }
    }

    /// Called only from the non-UI entry point of the bundled executable.
    /// A pipe reaches EOF on normal exit, a crash, or SIGKILL. A new session
    /// cannot accidentally be undone by an old helper that wakes up late.
    public static func watch(root: URL, id: UUID) {
        guard isatty(STDIN_FILENO) == 0 else { return }
        _ = try? FileHandle.standardInput.read(upToCount: 1)
        let directory = root.appendingPathComponent("SystemProxy")
        for _ in 0..<20 {
            do {
                _ = try recover(in: directory, matching: id)
                return
            } catch { Thread.sleep(forTimeInterval: 0.25) }
        }
    }

    private static func recover(in directory: URL, matching id: UUID?,
                                environment: ProxyEnvironment = ProxyEnvironment()) throws -> [UUID: String] {
        let file = directory.appendingPathComponent("previous.json")
        guard FileManager.default.fileExists(atPath: directory.path) else { return [:] }
        let lock = try RuntimeLock(directory)
        return try withExtendedLifetime(lock) {
            var pending: [UUID: String] = [:]
            // A watchdog is scoped to its original UUID. It must never replay
            // a different location's journal or a newer session's config.
            let parked = id == nil ? try ProxyRecovery.parkedFiles(in: directory) : []
            if FileManager.default.fileExists(atPath: file.path) {
                let saved = try ProxyRecovery.read(file)
                guard id == nil || id == saved.id else { return [:] }
                if try !ProxyRecovery.restore(saved, file: file, environment: environment) {
                    pending[saved.id] = saved.service
                }
            }
            for url in parked {
                let saved = try ProxyRecovery.read(url)
                if try !ProxyRecovery.restore(saved, file: url, environment: environment) {
                    pending[saved.id] = saved.service
                }
            }
            return pending
        }
    }

    /// Retry only on return to the specific service. Never use its display name
    /// as a substitute for identity, and never poll a refused write repeatedly.
    private func resumeDeferredRestore() async {
        guard !editing, !deferred.isEmpty else { return }
        await beginEdit()
        defer { endEdit() }
        guard !deferred.isEmpty else { return }
        guard let service = environment.primary(), service != lease?.service,
              deferred.values.contains(service) else { deferredFailure = nil; return }
        guard deferredFailure != service else { return }
        let environment = self.environment
        let directory = self.directory
        do {
            let lock = try control ?? RuntimeLock(directory)
            defer { withExtendedLifetime(lock) {} }
            let matchingIDs = deferred.compactMap { $0.value == service ? $0.key : nil }
            for id in matchingIDs {
                let file = ProxyRecovery.parked(id, in: directory)
                if !FileManager.default.fileExists(atPath: file.path) { deferred[id] = nil; continue }
                let saved = try ProxyRecovery.read(file)
                guard saved.service == service else { throw MeridianError.proxyRestore }
                if try await Self.runBlocking({
                    try ProxyRecovery.restore(saved, file: file, environment: environment)
                }) {
                    deferred[id] = nil
                }
            }
            if lease == nil && interruption == .releaseFailed { interruption = nil }
        } catch MeridianError.anotherInstance { return }
        catch {
            deferredFailure = service
            if lease == nil { interruption = .releaseFailed }
        }
    }

    private func disarm() {
        lease = nil
        control = nil
        observer?.close()
        observer = nil
        monitor = ProxyMonitor()
        interruption = nil
        repairID = nil
        recovered = false
    }

    /// Check the public mixed listener, not the private geolocation channel.
    /// No changes are made while the selected route is still unverified.
    public func enable(using session: LiveSession, adoptingLocal: Bool = false) async throws -> SystemProxyStatus {
        try await enable(port: session.port, adoptingLocal: adoptingLocal) {
            try await session.checkForwarding()
            if adoptingLocal { try await PortInspector.verifyCore(session.port, runner: session.runnerPID) }
        }
    }

    /// Seamlessly move an active system-proxy lease to the current primary
    /// network service, parking or restoring the previous service's baseline
    /// before enabling the listener on the new service.
    public func handover(using session: LiveSession) async throws -> SystemProxyStatus {
        try await handover(port: session.port) {
            try await session.checkForwarding()
            try await PortInspector.verifyCore(session.port, runner: session.runnerPID)
        }
    }

    private func releaseForHandover(_ previousLease: ProxyLease, targetService: String) async throws {
        await beginEdit()
        defer { endEdit() }
        guard lease?.id == previousLease.id, environment.primary() == targetService else {
            throw MeridianError.proxyConflict
        }
        try await releaseUnlocked(previousLease)
    }

    func handover(port: UInt16,
                  probe: @Sendable () async throws -> Void) async throws -> SystemProxyStatus {
        guard let previousLease = lease, LocalEndpoint.allowed(port) else {
            throw MeridianError.proxyConflict
        }
        guard let targetService = environment.primary() else {
            throw MeridianError.unavailable
        }
        if targetService == previousLease.service {
            return await observe()
        }
        guard let configured = environment.configured(targetService),
              let applied = environment.applied() else {
            throw MeridianError.unavailable
        }
        let adopting = ProxyLease.canAdopt(applied, port: port) &&
            ProxyLease.protocols.allSatisfy {
                (ProxyLease.endpoint($0, in: applied).enabled == 1) ==
                (ProxyLease.endpoint($0, in: configured).enabled == 1)
            }
        if !adopting {
            _ = try ProxyLease(id: UUID(), service: targetService, values: configured,
                               port: port, adoptingLocal: false)
        }
        try await probe()
        try Task.checkCancellation()
        try await releaseForHandover(previousLease, targetService: targetService)
        return try await enable(port: port, adoptingLocal: adopting) {}
    }

    private func installLease(service: String, port: UInt16,
                              adoptingLocal: Bool) async throws -> (UUID, ProxyLease) {
        await beginEdit()
        defer { endEdit() }
        guard lease == nil, environment.primary() == service else {
            throw MeridianError.proxyConflict
        }
        try PrivateFiles.directory(directory)
        try await recoverUnlocked()
        guard lease == nil, environment.primary() == service else {
            throw MeridianError.proxyConflict
        }
        let id = UUID()
        let file = directory.appendingPathComponent("previous.json")
        control = try RuntimeLock(directory)
        var rollback: ProxyLease?
        do {
            guard !FileManager.default.fileExists(atPath: file.path) else { throw MeridianError.proxyRestore }
            let watch = try environment.watch(id)
            observer = watch
            let environment = self.environment
            let result = await Self.runBlockingValue { () -> EnableEditResult in
                var created: (original: ProxyLease, saved: ProxyLease)?
                do {
                    try environment.edit(service, false) { values in
                        guard environment.primary() == service else { throw MeridianError.proxyConflict }
                        if adoptingLocal {
                            guard let applied = environment.applied(), ProxyLease.canAdopt(applied, port: port),
                                  ProxyLease.protocols.allSatisfy({
                                      (ProxyLease.endpoint($0, in: applied).enabled == 1) ==
                                      (ProxyLease.endpoint($0, in: values).enabled == 1)
                                  }) else { throw MeridianError.proxyConflict }
                        }
                        let original = try ProxyLease(id: id, service: service, values: values,
                                                      port: port, adoptingLocal: adoptingLocal)
                        let saved = original.onShutdown
                        guard watch.running() else { throw MeridianError.missingHelper }
                        try PrivateFiles.write(JSONEncoder().encode(saved), to: file)
                        created = (original, saved)
                        return saved.installing(in: values)
                    }
                    guard let created else {
                        return .failed(error: MeridianError.proxyWrite, original: nil, saved: nil)
                    }
                    return .succeeded(original: created.original, saved: created.saved)
                } catch {
                    return .failed(error: error, original: created?.original, saved: created?.saved)
                }
            }
            switch result {
            case let .succeeded(original, saved):
                lease = saved
                interruption = nil
                return (id, original)
            case let .failed(error, original, saved):
                if let original, let saved {
                    rollback = original
                    lease = saved
                    interruption = nil
                }
                throw error
            }
        } catch {
            if lease?.id == id, let rollback { try await releaseUnlocked(rollback) }
            else if lease == nil { disarm() }
            throw error
        }
    }

    func enable(port: UInt16, adoptingLocal: Bool = false,
                probe: @Sendable () async throws -> Void) async throws -> SystemProxyStatus {
        guard lease == nil, LocalEndpoint.allowed(port) else { throw MeridianError.proxyConflict }
        guard let service = environment.primary() else { throw MeridianError.proxyConflict }
        try await probe()
        try Task.checkCancellation()
        let (id, rollback) = try await installLease(service: service, port: port, adoptingLocal: adoptingLocal)
        do {
            return try await verify(id)
        } catch {
            await beginEdit()
            defer { endEdit() }
            if lease?.id == id { try await releaseUnlocked(rollback) }
            throw error
        }
    }

    /// Release any fields still owned by this session. Keep the journal,
    /// the helper and the running core if a settings write was refused.
    public func disable() async throws {
        await beginEdit()
        defer { endEdit() }
        guard let lease else { interruption = nil; return }
        try await releaseUnlocked(lease)
    }

    private func releaseUnlocked(_ lease: ProxyLease) async throws {
        let file = directory.appendingPathComponent("previous.json")
        let environment = self.environment
        do {
            let restored = try await Self.runBlocking {
                try ProxyRecovery.restore(lease, file: file, environment: environment)
            }
            if !restored {
                deferred[lease.id] = lease.service
            }
            disarm()
        } catch {
            interruption = .releaseFailed
            throw MeridianError.proxyRestore
        }
    }

    private func verify(_ id: UUID) async throws -> SystemProxyStatus {
        for _ in 0..<25 {
            try Task.checkCancellation()
            guard lease?.id == id, observer?.running() == true else { throw MeridianError.proxyWrite }
            let current = status()
            if current.connected { interruption = nil; return current }
            try await Task.sleep(for: .milliseconds(80))
        }
        throw MeridianError.proxyWrite
    }

    public func refresh(recoveringWith session: LiveSession? = nil,
                        permitted: @escaping @Sendable () -> Bool = { true }) async -> SystemProxyStatus {
        if let session, session.port == lease?.port {
            return await observe {
                try await session.checkForwarding()
                guard permitted() else { throw CancellationError() }
            }
        }
        return await observe()
    }

    private func wait(_ reason: ProxyInterruption) -> SystemProxyStatus {
        monitor.reset(connected: false)
        recovered = false
        interruption = reason
        return status()
    }

    private func finish(_ reason: ProxyInterruption) async -> SystemProxyStatus {
        do {
            try await disable()
            interruption = reason
        } catch { interruption = .releaseFailed }
        return status()
    }

    func observe(probe: (@Sendable () async throws -> Void)? = nil) async -> SystemProxyStatus {
        guard !editing else { return status() }
        if !Task.isCancelled, repairID == nil { await resumeDeferredRestore() }
        guard !editing, let saved = lease, repairID == nil, !Task.isCancelled else { return status() }
        // A refused restore must not prompt or rewrite settings on every poll.
        // Leave its journal and helper intact for the user's next explicit retry.
        guard interruption != .releaseFailed else { return status() }
        if observer?.running() != true {
            observer?.close()
            observer = try? environment.watch(saved.id)
            guard observer?.running() == true else { return await finish(.watchdogFailed) }
        }
        guard let service = environment.primary() else { return wait(.noNetwork) }
        guard service == saved.service else { return wait(.differentNetwork) }
        guard let applied = environment.applied() else { return wait(.unavailable) }
        if ProxyLease.routed(applied, port: saved.port) {
            monitor.reset(connected: true)
            interruption = nil
            return SystemProxyStatus(lease: saved, service: service, settings: applied, autoRecovered: recovered,
                                     hasDeferredRestore: !deferred.isEmpty)
        }
        guard let stored = environment.configured(service), environment.primary() == service,
              !ProxyLease.routed(stored, port: saved.port) else { return wait(.unavailable) }
        let change = ProxyChange(stored: ProxySnapshot(stored), applied: ProxySnapshot(applied))
        guard !change.stored.ambiguous, !change.applied.ambiguous,
              change.stored.automatic || change.stored.endpoints.allSatisfy({ $0.enabled != nil })
        else { return wait(.unavailable) }
        recovered = false
        interruption = .verifying
        guard monitor.confirm(change) else { return status() }
        if let probe, monitor.beginRecovery(change, lease: saved) {
            return await repair(saved, change: change, probe: probe)
        }
        return await relinquish(saved, change: change)
    }

    /// Re-read at the actual write boundary. A service switch, another client
    /// or a newly valid dynamic store cancels the pending decision.
    private static func matches(_ change: ProxyChange, saved: ProxyLease, values: [String: Any],
                                environment: ProxyEnvironment) -> Bool {
        guard environment.primary() == saved.service,
              let applied = environment.applied() else { return false }
        return ProxySnapshot(values) == change.stored && ProxySnapshot(applied) == change.applied
    }

    private func relinquish(_ saved: ProxyLease, change: ProxyChange,
                            reason: ProxyInterruption? = nil) async -> SystemProxyStatus {
        await beginEdit()
        defer { endEdit() }
        guard lease?.id == saved.id else { return status() }
        let environment = self.environment
        let directory = self.directory
        do {
            try await Self.runBlocking {
                try environment.edit(saved.service, true) { values in
                    guard Self.matches(change, saved: saved, values: values, environment: environment) else {
                        throw CancellationError()
                    }
                    return saved.restoring(in: values)
                }
                try FileManager.default.removeItem(at: directory.appendingPathComponent("previous.json"))
            }
            guard lease?.id == saved.id else { return status() }
            disarm()
            interruption = reason ?? change.reason
        } catch is CancellationError {
            guard lease?.id == saved.id else { return status() }
            return wait(.unavailable)
        } catch ProxyLocationError.inactive {
            guard lease?.id == saved.id else { return status() }
            return wait(.differentNetwork)
        } catch {
            guard lease?.id == saved.id else { return status() }
            interruption = .releaseFailed
        }
        return status()
    }

    private func applyRepair(_ saved: ProxyLease, change: ProxyChange) async -> RepairEditResult? {
        await beginEdit()
        defer { endEdit() }
        guard lease?.id == saved.id else { return nil }
        let watch = observer
        let environment = self.environment
        return await Self.runBlockingValue { () -> RepairEditResult in
            var started = false
            do {
                try environment.edit(saved.service, false) { values in
                    guard Self.matches(change, saved: saved, values: values, environment: environment),
                          watch?.running() == true else { throw CancellationError() }
                    started = true
                    return saved.installing(in: values)
                }
                return .succeeded
            } catch {
                return .failed(error: error, started: started)
            }
        }
    }

    private func repair(_ saved: ProxyLease, change: ProxyChange,
                        probe: @Sendable () async throws -> Void) async -> SystemProxyStatus {
        repairID = saved.id
        defer { if repairID == saved.id { repairID = nil } }
        var writing = false
        do {
            try await probe()
            try Task.checkCancellation()
            guard let outcome = await applyRepair(saved, change: change) else { return status() }
            switch outcome {
            case .succeeded:
                writing = true
            case let .failed(error, started):
                writing = started
                throw error
            }
            guard lease?.id == saved.id else { return status() }
            _ = try await verify(saved.id)
            guard lease?.id == saved.id else { return status() }
            recovered = true
            return status()
        } catch {
            // A manual stop or new lease during the asynchronous probe wins.
            guard lease?.id == saved.id else { return status() }
            if writing { return await finish(.recoveryFailed) }
            if error is CancellationError { return wait(.unavailable) }
            return await relinquish(saved, change: change, reason: .recoveryFailed)
        }
    }
}

extension LiveSession {
    func checkForwarding() async throws {
        let config = try await client.configuration()
        guard try config.ready(port: port) else { throw MeridianError.unavailable }
        let probe = try ExitProbe(port: port)
        defer { probe.close() }
        let passed = await withTaskGroup(of: Bool.self) { group in
            for endpoint in ["https://www.gstatic.com/generate_204", "https://cp.cloudflare.com/generate_204"] {
                group.addTask {
                    guard let url = URL(string: endpoint),
                          let (_, response) = try? await probe.request(url, timeout: 5) else { return false }
                    return response.statusCode == 204 && response.url?.host == url.host
                }
            }
            for await success in group where success {
                group.cancelAll()
                return true
            }
            return false
        }
        try Task.checkCancellation()
        guard passed else { throw MeridianError.proxyPreflight }
        guard try await client.configuration().ready(port: port) else { throw MeridianError.unavailable }
    }
}
