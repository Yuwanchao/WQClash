import Foundation
import os

public struct CoreConfiguration: Decodable, Sendable {
    public struct Tunnel: Decodable, Sendable { public let enable: Bool }
    public let mode: RouteMode
    public let mixedPort: UInt16
    public let allowLAN: Bool
    public let tun: Tunnel
    enum CodingKeys: String, CodingKey {
        case mixedPort = "mixed-port", allowLAN = "allow-lan", mode, tun
    }
    func ready(port: UInt16) throws -> Bool {
        guard !allowLAN, !tun.enable else { throw MeridianError.unsafeConfiguration }
        if mixedPort == 0 { return false }
        guard mixedPort == port else { throw MeridianError.unsafeConfiguration }
        return true
    }
}

struct RemoteProxy: Decodable, Sendable {
    struct Sample: Decodable, Sendable { let delay: Int }
    let name: String?
    let type: String
    let all: [String]?
    let now: String?
    let history: [Sample]?
    let hidden: Bool?
    var delay: Int? { history?.last.flatMap { $0.delay > 0 ? $0.delay : nil } }
}

public struct LiveTraffic: Decodable, Sendable {
    public let up: Int64
    public let down: Int64
}

public struct LiveMemory: Decodable, Sendable {
    public let inuse: Int64
}

public struct LiveConnections: Decodable, Sendable {
    struct Item: Decodable, Sendable {
        struct Meta: Decodable, Sendable {
            let host: String?
            let process: String?
            let destinationIP: String?
            let network: String?
        }
        let id: String
        let metadata: Meta
        let chains: [String]?
        let rule: String?
        let rulePayload: String?
        let upload: Int64
        let download: Int64
    }
    let connections: [Item]?
    let downloadTotal: Int64
    let uploadTotal: Int64
    public let memory: Int64?
    public var total: Int64 { downloadTotal + uploadTotal }
    public var count: Int { connections?.count ?? 0 }
}

public struct FlowReducer: Sendable {
    private var totals: [String:Int64] = [:]
    private var previous: Date?
    private var hasBaseline = false
    public init() {}
    public mutating func update(_ frame: LiveConnections, at time: Date = Date()) -> [Flow] {
        let dt = max(0.02,time.timeIntervalSince(previous ?? time))
        previous = time
        var next: [String:Int64] = [:]
        let initial = !hasBaseline
        hasBaseline = true
        let rows = (frame.connections ?? []).map { item in
            let metadata = item.metadata
            let total = item.upload + item.download
            next[item.id] = total
            let baseline = initial ? (totals[item.id] ?? total) : (totals[item.id] ?? 0)
            let delta = max(0,total - baseline)
            let host = metadata.host.flatMap { $0.isEmpty ? nil : $0 } ?? metadata.destinationIP ?? "—"
            let process = metadata.process.flatMap { $0.isEmpty ? nil : $0 } ?? (metadata.network?.uppercased() ?? "—")
            let chain = item.chains?.reversed().joined(separator:" · ") ?? "—"
            let ruleText: String
            if let rule = item.rule, !rule.isEmpty {
                if let payload = item.rulePayload, !payload.isEmpty {
                    ruleText = "\(rule)(\(payload))"
                } else {
                    ruleText = rule
                }
            } else {
                ruleText = "—"
            }
            return Flow(id:item.id,host:host,process:process,rule:ruleText,chain:chain,
                        speed:Double(delta)/dt,udp:metadata.network?.lowercased() == "udp",totalBytes:total)
        }
        totals = next
        return rows.sorted { a, b in
            if a.speed != b.speed { return a.speed > b.speed }
            if a.totalBytes != b.totalBytes { return a.totalBytes > b.totalBytes }
            return a.id < b.id
        }
    }
}

public struct LiveLog: Decodable, Sendable {
    public let type: String
    public let sanitized: String

    private enum CodingKeys: String, CodingKey {
        case type
        case payload
    }

    private static let redactions: [(NSRegularExpression, String)] = [
        (try! NSRegularExpression(pattern: #"(?i)\b[a-z][a-z0-9+.-]*://\S+"#), "[链接]"),
        (try! NSRegularExpression(pattern: #"\b(?:[0-9]{1,3}\.){3}[0-9]{1,3}\b"#), "[IP]"),
        (try! NSRegularExpression(pattern: #"(?i)(?:[a-f0-9]{0,4}:){3,}[a-f0-9:]+"#), "[IP]"),
        (try! NSRegularExpression(pattern: #"(?i)(secret|bearer|token|password|uuid|authorization)[\s:=]+[^\s,]+"#), "[凭据]")
    ]

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try container.decode(String.self, forKey: .type)
        let payload = try container.decode(String.self, forKey: .payload)
        self.sanitized = Self.redact(payload)
    }

    public init(type: String, payload: String) {
        self.type = type
        self.sanitized = Self.redact(payload)
    }

    public static func redact(_ payload: String) -> String {
        var result = payload
        for (regex, replacement) in Self.redactions {
            let range = NSRange(location: 0, length: result.utf16.count)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: replacement)
        }
        return result
    }

    public var normalizedLevel: String {
        type == "warning" ? "WARN" : type
    }
}

/// A selector belongs to one measurement until its last response has been
/// checked. A cancelled group scan can still be unwinding when a new active
/// route starts measuring on slot zero. Other slots remain independent.
private actor ExitLane {
    private var busy = false
    private var queued: [CheckedContinuation<Void, Never>] = []

    func run<T: Sendable>(_ operation: @Sendable () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        if busy {
            await withCheckedContinuation { queued.append($0) }
        }
        busy = true
        defer {
            if queued.isEmpty { busy = false }
            else { queued.removeFirst().resume() }
        }
        try Task.checkCancellation()
        return try await operation()
    }
}

/// One controller session per child. A controller request cannot change the destination,
/// inherit the system proxy, follow a redirect or leave credentials on disk.
public final class MihomoClient: Sendable {
    struct MetadataKey: Hashable, Sendable {
        let name: String
        let isDirect: Bool
    }

    private struct SessionCache: Sendable {
        var metadata: [MetadataKey: NodeGeography.Metadata] = [:]
        var latestCatalogue: NodeCatalogue?
        var closed = false
    }

    private let port: UInt16
    private let token: String
    private let session: URLSession
    let exitChannels: [ExitChannel]
    private let exitLanes: [ExitLane]
    private let cache = OSAllocatedUnfairLock(initialState: SessionCache())
    private let classifyNode: @Sendable (String, String) -> NodeGeography.Metadata
    var exitChannel: ExitChannel? { exitChannels.first }

    init(port: UInt16, token: String, exitChannel: ExitChannel? = nil, exitChannels: [ExitChannel] = [],
         classifier: @escaping @Sendable (String, String) -> NodeGeography.Metadata = { NodeGeography.classify(name: $0, type: $1) }) throws {
        guard LocalEndpoint.allowed(port), !token.isEmpty else { throw MeridianError.unsafeConfiguration }
        self.port = port
        self.token = token
        let channels = exitChannels.isEmpty ? (exitChannel.map { [$0] } ?? []) : exitChannels
        self.exitChannels = channels
        self.exitLanes = channels.map { _ in ExitLane() }
        self.classifyNode = classifier
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.httpMaximumConnectionsPerHost = 48
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration:config, delegate:RejectRedirect(), delegateQueue:nil)
    }
    deinit {
        session.invalidateAndCancel()
        cache.withLock {
            $0.closed = true
            $0.metadata.removeAll()
            $0.latestCatalogue = nil
        }
    }
    func closeSession() {
        session.invalidateAndCancel()
        cache.withLock {
            $0.closed = true
            $0.metadata.removeAll()
            $0.latestCatalogue = nil
        }
    }

    func request(_ path: [String], verb: String = "GET", query: [URLQueryItem] = [],
                 payload: [String:String]? = nil, socket: Bool = false, timeout: Double = 5) throws -> URLRequest {
        let allowed = CharacterSet.alphanumerics.union(.init(charactersIn:"-._~"))
        var address = URLComponents()
        address.scheme = socket ? "ws" : "http"
        address.host = "127.0.0.1"
        address.port = Int(port)
        let safe = try path.map { segment in
            guard !segment.isEmpty, ![".",".."].contains(segment),
                  let encoded = segment.addingPercentEncoding(withAllowedCharacters:allowed)
            else { throw MeridianError.invalidURL }
            return encoded
        }
        address.percentEncodedPath = "/" + safe.joined(separator:"/")
        if !query.isEmpty { address.queryItems = query }
        guard let url = address.url else { throw MeridianError.invalidURL }
        var result = URLRequest(url:url,timeoutInterval:timeout)
        result.httpMethod = verb
        result.setValue("Bearer " + token,forHTTPHeaderField:"Authorization")
        if let payload {
            result.httpBody = try JSONEncoder().encode(payload)
            result.setValue("application/json",forHTTPHeaderField:"Content-Type")
        }
        return result
    }

    private func data(_ request: URLRequest) async throws -> Data {
        let (data,response) = try await session.data(for:request)
        guard let http = response as? HTTPURLResponse else { throw MeridianError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw MeridianError.status(http.statusCode) }
        return data
    }
    private func get<T: Decodable>(_ path: [String], query: [URLQueryItem] = [],timeout: Double = 5) async throws -> T {
        let bytes = try await data(request(path,query:query,timeout:timeout))
        return try JSONDecoder().decode(T.self,from:bytes)
    }

    public func version() async throws -> String {
        struct Version: Decodable { let version: String }
        let value: Version = try await get(["version"],timeout:0.7)
        return value.version
    }
    public func configuration() async throws -> CoreConfiguration { try await get(["configs"]) }
    func changeMixedPort(to port: UInt16) async throws {
        guard LocalEndpoint.allowed(port) else { throw MeridianError.invalidPort }
        var update = try request(["configs"], verb: "PATCH")
        update.httpBody = try JSONEncoder().encode(["mixed-port": Int(port)])
        update.setValue("application/json", forHTTPHeaderField: "Content-Type")
        _ = try await data(update)
        for _ in 0..<15 {
            let config = try await configuration()
            if config.mixedPort == port, try config.ready(port: port),
               try LocalEndpoint.mixedPortBound(port) { return }
            try await Task.sleep(for: .milliseconds(60))
        }
        throw MeridianError.unavailable
    }
    public func setMode(_ mode: RouteMode) async throws -> RouteMode {
        _ = try await data(request(["configs"],verb:"PATCH",payload:["mode":mode.rawValue]))
        let actual = try await configuration().mode
        guard actual == mode else { throw MeridianError.staleSelection }
        return actual
    }
    public func rules() async throws -> [Policy] {
        struct Entry: Decodable { let type: String; let payload: String?; let proxy: String }
        struct Response: Decodable { let rules: [Entry] }
        let list: Response = try await get(["rules"])
        return list.rules.enumerated().map { i,rule in
            Policy(i,rule.type,rule.payload.flatMap { $0.isEmpty ? nil : $0 } ?? "默认兜底流量",rule.proxy)
        }
    }

    public func catalogue() async throws -> NodeCatalogue {
        struct Response: Decodable { let proxies: [String:RemoteProxy] }
        struct Providers: Decodable {
            struct Provider: Decodable { let proxies: [RemoteProxy]? }
            let providers: [String:Provider]
        }
        let result: Response = try await get(["proxies"])
        var values = result.proxies
        // Some cores list a provider's members in "all" and "now", but expose
        // the corresponding leaf records only under /providers/proxies.
        let missing = Set(values.values.flatMap { $0.all ?? [] }).subtracting(values.keys)
        if !missing.isEmpty {
            let response: Providers = try await get(["providers","proxies"])
            for provider in response.providers.values {
                for member in provider.proxies ?? [] {
                    if let key = member.name, missing.contains(key), values[key] == nil { values[key] = member }
                }
            }
        }
        for channel in exitChannels { values[channel.selector] = nil }
        let existing = cache.withLock { $0.metadata }
        var additions = [MetadataKey: NodeGeography.Metadata]()
        let graph = NodeCatalogue(values) { name, type in
            let key = MetadataKey(name: name, isDirect: type.lowercased() == "direct")
            if let hit = existing[key] ?? additions[key] {
                return hit
            }
            let computed = classifyNode(name, type)
            additions[key] = computed
            return computed
        }
        let newEntries = additions
        cache.withLock { state in
            guard !state.closed else { return }
            if !newEntries.isEmpty {
                state.metadata.merge(newEntries) { _, new in new }
            }
            state.latestCatalogue = graph
        }
        return graph
    }

    func withPinnedExit<T: Sendable>(_ name: String, slot: Int,
                                     operation: @Sendable (ExitProbe) async throws -> T) async throws -> T {
        guard exitLanes.indices.contains(slot) else { throw MeridianError.direct }
        return try await exitLanes[slot].run {
            let probe = try await self.pinExit(name, slot:slot)
            defer { probe.close() }
            let result = try await operation(probe)
            try Task.checkCancellation()
            try await self.verifyExit(name, slot:slot)
            return result
        }
    }

    /// Never change the user's traffic selector to discover an exit address.
    func pinExit(_ name: String, slot: Int = 0) async throws -> ExitProbe {
        guard exitChannels.indices.contains(slot) else { throw MeridianError.direct }
        guard !["DIRECT","REJECT","COMPATIBLE","PASS","REJECT-DROP"].contains(name.uppercased()) else {
            throw MeridianError.staleSelection
        }
        let channel = exitChannels[slot]
        let path = ["proxies", channel.selector]
        try Task.checkCancellation()
        do {
            _ = try await data(request(path, verb: "PUT", payload: ["name": name]))
        } catch MeridianError.status(let code) where code == 400 || code == 404 {
            throw MeridianError.staleSelection
        }
        try await verifyExit(name, slot: slot)
        // A CONNECT tunnel keeps the route selected when it was opened.
        // Changing the selector only affects NEW connections. Never share a
        // session (even an ephemeral one) across two measurements.
        return try ExitProbe(channel:channel)
    }

    func verifyExit(_ name: String, slot: Int = 0) async throws {
        guard exitChannels.indices.contains(slot) else { throw MeridianError.direct }
        let state: RemoteProxy = try await get(["proxies", exitChannels[slot].selector])
        guard state.now == name else { throw MeridianError.staleSelection }
        try Task.checkCancellation()
    }

    public func select(node: String, group: String) async throws -> NodeCatalogue {
        let cached = cache.withLock { $0.latestCatalogue }
        let operations: [(String, String)]
        if let planned = cached?.route(to: node, in: group) {
            operations = planned
        } else {
            let fresh = try await catalogue()
            guard let planned = fresh.route(to: node, in: group) else { throw MeridianError.staleSelection }
            operations = planned
        }
        for (targetGroup, member) in operations.reversed() {
            try Task.checkCancellation()
            _ = try await data(request(["proxies", targetGroup], verb: "PUT", payload: ["name": member]))
        }
        let after = try await catalogue()
        guard after.selected(in: group) == node else { throw MeridianError.staleSelection }
        return after
    }

    public func delay(name: String, target: URL, timeoutMs: Int = 2600) async throws -> Int {
        struct Ping: Decodable { let delay: Int }
        let clamped = max(800, min(timeoutMs, 10_000))
        let result: Ping = try await get(["proxies",name,"delay"],
                                         query:[.init(name:"url",value:target.absoluteString),
                                                .init(name:"timeout",value:String(clamped))],
                                         timeout:Double(clamped) / 1000.0 + 1.2)
        guard result.delay > 0 else { throw MeridianError.noMeasurement }
        return result.delay
    }

    public func pingStream(nodes: [String], target: URL, timeoutMs: Int = 2600, concurrency: Int = 32,
                           onUpdate: @Sendable (String, Int?) async -> Void) async {
        let limit = max(1, min(concurrency, 40))
        await withTaskGroup(of: (String, Int?).self) { group in
            var index = 0
            while index < nodes.count {
                if Task.isCancelled { group.cancelAll(); break }
                let name = nodes[index]
                group.addTask { (name, try? await self.delay(name: name, target: target, timeoutMs: timeoutMs)) }
                index += 1
                if index >= limit, let (key, value) = await group.next() {
                    if Task.isCancelled { group.cancelAll(); break }
                    await onUpdate(key, value)
                }
            }
            for await (key, value) in group {
                if Task.isCancelled { break }
                await onUpdate(key, value)
            }
        }
    }

    public func ping(nodes: [String], target: URL) async -> [String:Int] {
        var results = [String:Int]()
        await withTaskGroup(of:(String,Int?).self) { group in
            var index = 0
            while index < nodes.count {
                if Task.isCancelled { group.cancelAll(); break }
                let name = nodes[index]
                group.addTask { (name,try? await self.delay(name:name,target:target)) }
                index += 1
                if index >= 32, let (key, value) = await group.next() { results[key] = value }
            }
            for await (key,value) in group { results[key] = value }
        }
        return results
    }

    public func restoreSelections(_ saved: [String: String]) async {
        struct Response: Decodable { let proxies: [String: RemoteProxy] }
        guard !saved.isEmpty, let result: Response = try? await get(["proxies"]) else { return }
        for (group, choice) in saved.sorted(by: { $0.key < $1.key }) {
            if Task.isCancelled { return }
            guard !exitChannels.contains(where: { $0.selector == group }),
                  let proxy = result.proxies[group],
                  proxy.type.lowercased() == "selector",
                  proxy.all?.contains(choice) == true,
                  proxy.now != choice else { continue }
            _ = try? await data(request(["proxies", group], verb: "PUT", payload: ["name": choice]))
        }
    }

    public func connections() async throws -> LiveConnections { try await get(["connections"]) }
    public func close(id: String) async throws {
        _ = try await data(request(["connections",id],verb:"DELETE"))
    }
    public func closeAllConnections() async throws {
        _ = try await data(request(["connections"],verb:"DELETE"))
    }

    public func traffic() -> AsyncThrowingStream<LiveTraffic,Error> { subscribe("traffic") }
    public func memory() -> AsyncThrowingStream<LiveMemory,Error> { subscribe("memory") }
    public func connectionsFeed() -> AsyncThrowingStream<LiveConnections,Error> {
        subscribe("connections",query:[.init(name:"interval",value:"1000")])
    }
    public func logs() -> AsyncThrowingStream<LiveLog,Error> {
        subscribe("logs",query:[.init(name:"level",value:"info")],capacity:256)
    }
    private func subscribe<T: Decodable & Sendable>(_ endpoint:String,query:[URLQueryItem] = [],capacity:Int = 1) -> AsyncThrowingStream<T,Error> {
        AsyncThrowingStream(bufferingPolicy:.bufferingNewest(capacity)) { stream in
            do {
                let ws = session.webSocketTask(with:try request([endpoint],query:query,socket:true,timeout:30))
                ws.maximumMessageSize = 16*1024*1024
                ws.resume()
                let keepalive = Task {
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(15))
                        guard !Task.isCancelled else { break }
                        ws.sendPing { error in
                            if error != nil { ws.cancel(with: .goingAway, reason: nil) }
                        }
                    }
                }
                let reader = Task {
                    defer {
                        keepalive.cancel()
                        ws.cancel(with:.goingAway,reason:nil)
                    }
                    do {
                        let decoder = JSONDecoder()
                        while !Task.isCancelled {
                            let bytes: Data
                            switch try await ws.receive() {
                            case .data(let data): bytes = data
                            case .string(let string): bytes = Data(string.utf8)
                            @unknown default: throw MeridianError.invalidResponse
                            }
                            let value = try decoder.decode(T.self,from:bytes)
                            if case .terminated = stream.yield(value) { break }
                        }
                        stream.finish()
                    } catch { stream.finish(throwing:error) }
                }
                stream.onTermination = { @Sendable _ in
                    keepalive.cancel()
                    ws.cancel(with:.goingAway,reason:nil)
                    reader.cancel()
                }
            } catch { stream.finish(throwing:error) }
        }
    }
}
