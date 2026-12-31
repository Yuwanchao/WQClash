import Foundation

/// Only the running app knows these credentials. This channel never inherits
/// listeners or authentication settings from a subscription.
struct ExitChannel: Sendable {
    let port: UInt16
    let selector = "Meridian-Exit-" + UUID().uuidString
    let user = "exit"
    let password = UUID().uuidString
}

public struct LiveSession: Sendable, Identifiable {
    public let id = UUID()
    public let client: MihomoClient
    public private(set) var port: UInt16
    public let version: String
    public let pingTarget: URL
    let runnerPID: Int32

    /// Rebind the public listener without restarting the core or losing the
    /// selected node. The private controller and measurement port stay fixed.
    public func moving(to newPort: UInt16) async throws -> LiveSession {
        if port == newPort { return self }
        try LocalEndpoint.available(newPort)
        guard try await client.configuration().ready(port: port) else { throw MeridianError.unavailable }
        try Task.checkCancellation()
        do {
            try await client.changeMixedPort(to: newPort)
            try await PortInspector.verifyCore(newPort,runner:runnerPID)
            var moved = self
            moved.port = newPort
            return moved
        } catch {
            // A cancelled request may already have reached Mihomo.
            let rollback = Task.detached {
                try await client.changeMixedPort(to: port)
                try await PortInspector.verifyCore(port,runner:runnerPID)
            }
            do { try await rollback.value } catch { throw MeridianError.portRecovery }
            throw error
        }
    }

    public var exitLaneCount: Int { max(1, client.exitChannels.count) }

    /// The auxiliary selector is pinned to the target without touching the
    /// active selector. Check both sides of the request in case a controller
    /// update or an automatic policy changed the selected route mid-flight.
    public func measureExit(node: String, group: String, selected: String,
                            mode: RouteMode, full: Bool = true, slot: Int = 0,
                            timeout: TimeInterval = 6.5,
                            onPartial: (@Sendable (Quality) async -> Void)? = nil) async throws -> Quality {
        guard mode != .direct else { throw MeridianError.direct }
        func validate() async throws {
            try Task.checkCancellation()
            async let configTask = client.configuration()
            async let graphTask = client.catalogue()
            let (config, graph) = try await (configTask, graphTask)
            guard try config.ready(port:port), config.mode == mode,
                  graph.selected(in:group) == selected,
                  graph.nodes.contains(where:{ $0.id == node && $0.region != .local })
            else { throw MeridianError.staleSelection }
            try Task.checkCancellation()
        }
        try await validate()
        let value = try await client.withPinnedExit(node, slot:slot) { probe in
            full
                ? try await probe.quality(timeout: timeout, onPartial: onPartial)
                : try await probe.locate(timeout: timeout, current: true)
        }
        try await validate()
        return value
    }

    public func measureGroupExit(node: String, slot: Int, timeout: TimeInterval = 5) async throws -> Quality {
        try await client.withPinnedExit(node, slot:slot) { probe in
            try await probe.locate(timeout:timeout)
        }
    }
}

/// Owns a single child. No process lookup, system proxy changes, network
/// extensions, elevated helper, configuration reload on another core or shared ports.
public actor CoreManager {
    private let root: URL
    private let executable: URL
    private let port: UInt16
    private let source: any SubscriptionSource
    private var active: Running?
    private var starting = false
    private var waitingForStartup: [CheckedContinuation<Void,Never>] = []
    private var shutdown: Task<Void,Never>?
    private var generation: UInt = 0

    private struct Running {
        let process: Process
        let lock: RuntimeLock
        let runtime: CoreRuntime
        let client: MihomoClient

        func shutdown() async {
            client.closeSession()
            await CoreRuntime.terminate(process)
            runtime.discard()
        }
    }

        private static func allocateChannels(count: Int, excluding base: Set<UInt16>) throws -> [ExitChannel] {
            var excluded = base
            var result: [ExitChannel] = []
            result.reserveCapacity(count)
            for _ in 0..<count {
                let p = try LocalEndpoint.freePort(excluding: excluded)
                excluded.insert(p)
                result.append(ExitChannel(port: p))
            }
            return result
        }
    public init(root: URL, executable: URL, port: UInt16 = LocalEndpoint.defaultPort) {
        self.init(root: root, executable: executable, port: port, source: SecureSubscriptionSource())
    }

    init(root: URL, executable: URL, port: UInt16 = LocalEndpoint.defaultPort, source: any SubscriptionSource) {
        self.root = root
        self.executable = executable
        self.port = port
        self.source = source
    }

    public var isRunning: Bool { active?.process.isRunning == true }

    public func stop() async {
        generation &+= 1
        if starting { await withCheckedContinuation { waitingForStartup.append($0) } }
        if let existing = shutdown {
            await existing.value
            if shutdown == existing { shutdown = nil }
            return
        }
        guard let previous = active else { return }
        active = nil
        let task = Task { await previous.shutdown() }
        shutdown = task
        await task.value
        if shutdown == task { shutdown = nil }
    }

    public func start(profile: ProfileContent, mixedPort: UInt16? = nil, mode: RouteMode? = nil) async throws -> LiveSession {
        let port = mixedPort ?? self.port
        guard active == nil, !starting, shutdown == nil else { throw MeridianError.anotherInstance }
        starting = true
        defer {
            starting = false
            waitingForStartup.forEach { $0.resume() }
            waitingForStartup.removeAll()
        }
        let epoch = generation
        try check(epoch)
        try PrivateFiles.directory(root)
        let lock = try RuntimeLock(root)
        PrivateFiles.sweepStaleRuntimes(in: root)
        try LocalEndpoint.available(port)
        var controller = try LocalEndpoint.freePort(excluding:[port])
        var channels = try Self.allocateChannels(count: 6, excluding: [port, controller])
        let token = UUID().uuidString + UUID().uuidString
        var client = try MihomoClient(port:controller,token:token,exitChannels:channels)
        let runtime = try CoreRuntime(root:root, executable:executable, geo:true)
        var child: Process?
        do {
            try check(epoch)
            let resolved = try await ConfigBuilder.resolveProviders(for: profile, using: source, forceRefresh: false)
            try check(epoch)
            try runtime.writeProviders(resolved.providers)
            let yaml = try ConfigBuilder.build(profile:resolved, mixedPort:port, controller:controller, secret:token,
                                               mode:mode, exitChannels:channels, materializeProviders:true)
            try PrivateFiles.write(Data(yaml.utf8),to:runtime.file)
            try await runtime.validate()
            try check(epoch)
            try LocalEndpoint.available(port)
            let portsTaken = (try? LocalEndpoint.available(controller)) == nil ||
                channels.contains { (try? LocalEndpoint.available($0.port)) == nil }
            if portsTaken {
                client.closeSession()
                controller = try LocalEndpoint.freePort(excluding:[port])
                channels = try Self.allocateChannels(count: 6, excluding: [port, controller])
                client = try MihomoClient(port:controller,token:token,exitChannels:channels)
                let rebound = try ConfigBuilder.build(profile:resolved, mixedPort:port, controller:controller, secret:token,
                                                      mode:mode, exitChannels:channels, materializeProviders:true)
                try PrivateFiles.write(Data(rebound.utf8),to:runtime.file)
            }
            let process = try runtime.spawn(test:false)
            child = process
            let version = try await ready(process,client:client,epoch:epoch,port:port)
            try await PortInspector.verifyCore(port,runner:process.processIdentifier)
            guard let url = URL(string:"http://cp.cloudflare.com/generate_204") else { throw MeridianError.invalidURL }
            try check(epoch)
            try FileManager.default.removeItem(at:runtime.file)
            active = Running(process:process,lock:lock,runtime:runtime,client:client)
            return LiveSession(client:client,port:port,version:version,pingTarget:url,runnerPID:process.processIdentifier)
        } catch {
            client.closeSession()
            if let child { await CoreRuntime.terminate(child) }
            runtime.discard()
            throw error
        }
    }

    private func check(_ epoch: UInt) throws {
        try Task.checkCancellation()
        if epoch != generation { throw CancellationError() }
    }

    private func ready(_ process: Process, client: MihomoClient, epoch: UInt, port: UInt16) async throws -> String {
        let deadline = ContinuousClock.now + .seconds(12)
        while ContinuousClock.now < deadline {
            try check(epoch)
            guard process.isRunning else { throw MeridianError.coreExited }
            do {
                let version = try await client.version()
                let config = try await client.configuration()
                if try config.ready(port:port), try LocalEndpoint.mixedPortBound(port) {
                    return version
                }
            } catch let error as MeridianError {
                if case .unsafeConfiguration = error { throw error }
                if case .status(401) = error { throw error }
            } catch is URLError { /* The controller may still be binding. */ }
            try await Task.sleep(for:.milliseconds(50))
        }
        throw MeridianError.timedOut
    }
}
