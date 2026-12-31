import Foundation
import Network
import os
import Testing
@testable import MeridianCore

private struct MockProxyEntry: Encodable, Sendable {
    struct DelaySample: Encodable, Sendable {
        let delay: Int
    }
    let type: String
    let all: [String]?
    var now: String?
    let history: [DelaySample]?

    init(type: String, all: [String]? = nil, now: String? = nil, delay: Int? = nil) {
        self.type = type
        self.all = all
        self.now = now
        self.history = delay.map { [DelaySample(delay: $0)] }
    }
}

/// Loopback-only mock Mihomo controller for verifying HTTP request counts and
/// route selection behavior without spawning an external binary.
private final class MockMihomoController: Sendable {
    struct PutCall: Equatable, Sendable {
        let group: String
        let member: String
    }

    private struct State: Sendable {
        var proxies: [String: MockProxyEntry]
        var proxiesGetCount = 0
        var putCalls: [PutCall] = []
    }

    private let listener: NWListener
    private let state: OSAllocatedUnfairLock<State>
    let port: UInt16

    private init(listener: NWListener, port: UInt16, state: OSAllocatedUnfairLock<State>) {
        self.listener = listener
        self.port = port
        self.state = state
    }

    static func start(proxies: [String: MockProxyEntry]) async throws -> MockMihomoController {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        let state = OSAllocatedUnfairLock(initialState: State(proxies: proxies))
        let states = AsyncStream<UInt16?>.makeStream()
        listener.stateUpdateHandler = { [weak listener] newState in
            switch newState {
            case .ready: states.continuation.yield(listener?.port?.rawValue)
            case .failed, .cancelled: states.continuation.yield(nil)
            default: return
            }
            states.continuation.finish()
        }
        listener.newConnectionHandler = { conn in
            conn.start(queue: .global(qos: .utility))
            Task {
                defer { conn.cancel() }
                do {
                    let (method, path, body) = try await readHTTPRequest(from: conn)
                    if method == "GET", path == "/proxies" {
                        let payload: Data = state.withLock { current in
                            current.proxiesGetCount += 1
                            return (try? JSONEncoder().encode(["proxies": current.proxies])) ?? Data("{}".utf8)
                        }
                        let header = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(payload.count)\r\nConnection: close\r\n\r\n"
                        var response = Data(header.utf8)
                        response.append(payload)
                        try await Self.writeFinal(response, to: conn)
                    } else if method == "PUT", path.hasPrefix("/proxies/") {
                        let rawGroup = String(path.dropFirst("/proxies/".count))
                        let groupName = rawGroup.removingPercentEncoding ?? rawGroup
                        struct SelectBody: Decodable { let name: String }
                        if let decoded = try? JSONDecoder().decode(SelectBody.self, from: body) {
                            let ok: Bool = state.withLock { current in
                                current.putCalls.append(PutCall(group: groupName, member: decoded.name))
                                guard var entry = current.proxies[groupName],
                                      entry.all?.contains(decoded.name) == true else {
                                    return false
                                }
                                entry.now = decoded.name
                                current.proxies[groupName] = entry
                                return true
                            }
                            let status = ok ? "204 No Content" : "400 Bad Request"
                            try await Self.writeFinal(Data("HTTP/1.1 \(status)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8), to: conn)
                        } else {
                            try await Self.writeFinal(Data("HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8), to: conn)
                        }
                    } else {
                        try await Self.writeFinal(Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8), to: conn)
                    }
                    _ = try? await conn.readBytes()
                } catch {
                    return
                }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 20) { [weak conn] in conn?.cancel() }
        }
        listener.start(queue: .global(qos: .utility))
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) { states.continuation.finish() }
        for await port in states.stream {
            if let port, !Task.isCancelled {
                return MockMihomoController(listener: listener, port: port, state: state)
            }
        }
        listener.cancel()
        throw MeridianError.unavailable
    }

    var proxiesGetCount: Int {
        state.withLock { $0.proxiesGetCount }
    }

    var putCalls: [PutCall] {
        state.withLock { $0.putCalls }
    }

    func updateProxies(_ mutate: @Sendable (inout [String: MockProxyEntry]) -> Void) {
        state.withLock { mutate(&$0.proxies) }
    }

    func stop() { listener.cancel() }
    deinit { listener.cancel() }

    private static func writeFinal(_ data: Data, to conn: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            conn.send(content: data, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            })
        }
    }

    private static func readHTTPRequest(from conn: NWConnection) async throws -> (method: String, path: String, body: Data) {
        let separator = Data("\r\n\r\n".utf8)
        var buffer = Data()
        var headerEnd: Range<Data.Index>?
        while buffer.count < 65_536 {
            buffer.append(try await conn.readBytes())
            if let range = buffer.range(of: separator) {
                headerEnd = range
                break
            }
        }
        guard let headerEnd else { throw MeridianError.invalidResponse }
        let headerText = String(decoding: buffer[..<headerEnd.lowerBound], as: UTF8.self)
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { throw MeridianError.invalidResponse }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { throw MeridianError.invalidResponse }
        let method = String(parts[0])
        let path = String(parts[1])
        var contentLength = 0
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                if key == "content-length" {
                    let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    contentLength = Int(val) ?? 0
                }
            }
        }
        var body = Data(buffer[headerEnd.upperBound...])
        while body.count < contentLength {
            body.append(try await conn.readBytes())
        }
        if body.count > contentLength {
            body = Data(body.prefix(contentLength))
        }
        return (method, path, body)
    }
}

struct CatalogueCacheTests {
    private static func legacyLive(_ name: String, type: String, latency: Int?) -> FlightNode {
        let informational = NodeGeography.isInformational(name)
        let estimate = informational ? nil : NodeGeography.estimate(name: name, type: type)
        let region = estimate?.region ?? (type.lowercased() == "direct" ? .local : .other)
        let display = NodeGeography.clean(name, region: region)
        return FlightNode(
            id: name,
            name: name,
            short: display,
            region: region,
            location: nil,
            transport: type,
            latency: latency,
            place: estimate
        )
    }

    private static func makeSyntheticProxies(count: Int) -> (proxies: [String: MockProxyEntry], leafNames: [String]) {
        let templates = [
            ("🇺🇸 美国 CN2 GIA · 家宽", "Vless"),
            ("🇯🇵 日本东京 · IEPL 专线 x2", "Hysteria2"),
            ("🇭🇰 香港 专线 · 1.5x", "Trojan"),
            ("🇸🇬 新加坡 · 极速 · 96.126 [虾]", "Vless"),
            ("🇹🇼 ⚡ 台湾彰化 · GCP HY2 · 34.81", "Hysteria2"),
            ("🇬🇧 英国伦敦 LHR", "VMess"),
            ("🇩🇪 法兰克福 FRA 0.5x", "SS"),
            ("🇳🇱 阿姆斯特丹 AMS", "AnyTLS"),
            ("🇫🇷 巴黎 CDG", "Vless"),
            ("🇦🇺 悉尼 SYD", "Trojan"),
            ("🇨🇦 温哥华 YVR", "Vless"),
            ("🇰🇷 首尔 ICN", "Hysteria2"),
            ("未命名节点 · PLUS", "Http"),
            ("剩余流量：120 GB", "Vless"),
            ("套餐到期：2027-01-01", "SS")
        ]
        var proxies = [String: MockProxyEntry]()
        var leafNames = [String]()
        leafNames.reserveCapacity(count)
        for index in 0..<count {
            let (prefix, transport) = templates[index % templates.count]
            let name = "\(prefix) #\(String(format: "%03d", index + 1))"
            leafNames.append(name)
            proxies[name] = MockProxyEntry(type: transport, delay: 20 + (index % 180))
        }
        proxies["Proxy"] = MockProxyEntry(type: "Selector", all: leafNames, now: leafNames.first)
        proxies["Auto"] = MockProxyEntry(type: "URLTest", all: leafNames, now: leafNames.first)
        return (proxies, leafNames)
    }

    @Test func classifyMatchesLegacyLiveOutputAcrossAllFixtures() {
        let fixtures: [(String, String, Int?)] = [
            // GeometryTests fixtures
            ("🇺🇸 美国 CN2 GIA · NTT家宽 · 192.0", "Vless", 155),
            ("⚡ 🇺🇸 美国圣何塞 (直连) [公益]", "Vmess", nil),
            ("新加坡 · 普通(直连) [公益]", "SS", nil),
            ("美国 CN2 GIA · NTT家宽 · 192.0", "Vless", 168),
            ("美国圣何塞 (直连) [新源]", "Vmess", nil),
            ("美国圣何塞 · 专线 · 192.1", "Vless", nil),
            ("美国圣何塞 · 专线 · 192.2", "VMess", nil),
            ("美国圣何塞 · 专线 · B", "Vless", nil),
            ("未检测", "VLESS", nil),
            ("直连", "Direct", nil),
            ("已检测", "VMess", nil),
            ("失败", "VLESS", nil),
            ("只有国家", "VLESS", nil),
            ("合肥 01", "VLESS", nil),
            ("CN2 GIA", "VLESS", nil),
            ("🇺🇸 🖥️ 美国 CN2 GIA · 家宽 · 192.0", "Vless", 155),
            ("US01", "Vless", nil),
            ("US-West", "Vless", nil),
            ("🇺🇸", "Vless", nil),
            ("美国 1", "Vless", nil),
            ("美國 家寬", "Vless", nil),
            ("United States", "Vless", nil),
            ("PLUS 1", "Http", nil),
            ("本地节点 01", "Http", nil),
            ("未命名节点", "Http", nil),
            ("DEFAULT", "Http", nil),
            ("美国", "Direct", nil),
            ("🇺🇸 🗽 纽约 HY2", "AnyTLS", nil),
            ("US NYC-01", "AnyTLS", nil),
            ("New York 02", "AnyTLS", nil),
            ("⚡ 🇺🇸 美国圣何塞 (直连)", "AnyTLS", nil),
            ("🇺🇸 美国旧金山", "AnyTLS", nil),
            ("⚡ 🏝️ 台湾溪湖 · 01", "AnyTLS", nil),
            ("TW 彰化", "AnyTLS", nil),
            ("台湾台北 03", "AnyTLS", nil),
            ("New Taipei", "AnyTLS", nil),
            ("🏠 🇯🇵 日本东京", "AnyTLS", nil),
            ("⚡ 🇸🇬 新加坡", "AnyTLS", nil),
            ("HK03", "AnyTLS", nil),
            ("SG-02", "AnyTLS", nil),
            ("Tokyo NRT", "AnyTLS", nil),
            ("JP01", "Vless", nil),
            ("台湾", "Vless", nil),
            ("KR-02", "Vless", nil),
            ("英国 01", "Vless", nil),
            ("德国 02", "Vless", nil),
            ("荷兰", "Vless", nil),
            ("法国 03", "Vless", nil),
            ("Australia", "Vless", nil),
            ("加拿大", "Vless", nil),
            ("巴西", "Vless", nil),
            ("香港 01", "Vless", nil),
            ("新加坡 03", "Vless", nil),
            ("🇺🇸 纽约 HY2", "Hysteria2", nil),
            ("🇨🇦 CA 01 · 100GB", "Vless", nil),
            ("100GB", "Vless", nil),
            ("LHR02", "Vless", nil),
            ("FRA02", "Vless", nil),
            ("AMS02", "Vless", nil),
            ("CDG02", "Vless", nil),
            ("SYD02", "Vless", nil),
            ("YVR02", "Vless", nil),
            ("GRU02", "Vless", nil),
            // ResponseTests fixtures
            ("无城市线路", "HTTP", nil),
            ("美国洛杉矶", "Vless", nil),
            ("东京", "Vless", nil),
            ("美国 02", "Vless", 107),
            ("美国圣何塞", "Vless", nil),
            ("节点 1", "Vless", nil),
            ("🇯🇵 日本东京01", "Vless", nil),
            // Informational, multipliers, and trailing IP fixtures
            ("剩余流量：88.5 GB", "SS", nil),
            ("套餐到期：2026-12-31", "Vless", 12),
            ("官网：https://example.invalid/us", "Vless", nil),
            ("🇭🇰 香港 IEPL 专线 x5", "Vless", 18),
            ("🇭🇰 香港 家宽 · 1.5x", "Trojan", 46),
            ("🇩🇪 德国 x86 专线", "Vless", 160),
            ("🇯🇵 日本大阪 · GCP HY2 · 34.97", "hysteria2", 132),
            ("🇹🇼 ⚡ 台湾彰化 · GCP HY2 · 34.81", "hysteria2", 215),
            ("🇸🇬 新加坡 · 极速 · 96.126 [虾]", "vless", 166),
            ("🇯🇵 日本东京 · 4.239 [虾]", "vless", 235)
        ]

        for (name, type, latency) in fixtures {
            let expected = Self.legacyLive(name, type: type, latency: latency)
            let actual = FlightNode.live(name, type: type, latency: latency)
            #expect(actual == expected, "Mismatch for \(name) (\(type))")
            #expect(actual.isInformational == expected.isInformational)
            #expect(actual.region == expected.region)
            #expect(actual.place == expected.place)
            #expect(actual.short == expected.short)
            #expect(actual.displayTitle == expected.displayTitle)
            #expect(actual.rateMultiplier == expected.rateMultiplier)
        }
    }

    @Test func metadataCacheHitsOnRepeatedCatalogueBuilds() async throws {
        let (proxies, _) = Self.makeSyntheticProxies(count: 300)
        let server = try await MockMihomoController.start(proxies: proxies)
        defer { server.stop() }

        let classifyCount = OSAllocatedUnfairLock(initialState: 0)
        let client = try MihomoClient(port: server.port, token: "test-token") { name, type in
            classifyCount.withLock { $0 += 1 }
            return NodeGeography.classify(name: name, type: type)
        }
        defer { client.closeSession() }

        let first = try await client.catalogue()
        #expect(first.nodes.count == 300)
        #expect(classifyCount.withLock { $0 } == 300)

        for _ in 0..<5 {
            let repeated = try await client.catalogue()
            #expect(repeated.nodes.count == 300)
            #expect(repeated.nodes == first.nodes)
        }
        #expect(classifyCount.withLock { $0 } == 300)

        // Adding one brand-new proxy only classifies the newly seen key.
        server.updateProxies { current in
            current["🇯🇵 新东京节点 301"] = MockProxyEntry(type: "Vless", delay: 42)
            current["Proxy"]?.now = "🇯🇵 新东京节点 301"
        }
        let updated = try await client.catalogue()
        #expect(updated.nodes.count == 301)
        #expect(classifyCount.withLock { $0 } == 301)

        // Closing the session clears cached metadata.
        client.closeSession()
    }

    @Test func selectUsesCachedCatalogueAndFallsBackWhenStale() async throws {
        let initialProxies: [String: MockProxyEntry] = [
            "Main": MockProxyEntry(type: "Selector", all: ["Sub", "NodeA"], now: "NodeA"),
            "Sub": MockProxyEntry(type: "Selector", all: ["NodeB", "NodeC"], now: "NodeB"),
            "NodeA": MockProxyEntry(type: "Vless", delay: 30),
            "NodeB": MockProxyEntry(type: "Vless", delay: 40),
            "NodeC": MockProxyEntry(type: "Hysteria2", delay: 25)
        ]
        let server = try await MockMihomoController.start(proxies: initialProxies)
        defer { server.stop() }

        let client = try MihomoClient(port: server.port, token: "test-token")
        defer { client.closeSession() }

        // Warm the session catalogue (1 GET /proxies).
        let warmed = try await client.catalogue()
        #expect(warmed.selected(in: "Main") == "NodeA")
        #expect(server.proxiesGetCount == 1)

        // Warm switch across nested selectors: 0 pre-write GETs + 2 PUTs in reverse order + 1 post-write GET.
        let afterWarmSwitch = try await client.select(node: "NodeC", group: "Main")
        #expect(afterWarmSwitch.selected(in: "Main") == "NodeC")
        #expect(server.proxiesGetCount == 2)
        #expect(server.putCalls.count == 2)
        #expect(server.putCalls[0] == MockMihomoController.PutCall(group: "Sub", member: "NodeC"))
        #expect(server.putCalls[1] == MockMihomoController.PutCall(group: "Main", member: "Sub"))

        // External mutation adds a new node not present in the cached catalogue.
        server.updateProxies { current in
            current["NodeD"] = MockProxyEntry(type: "Trojan", delay: 18)
            current["Main"] = MockProxyEntry(type: "Selector", all: ["Sub", "NodeA", "NodeD"], now: "Sub")
        }

        // Stale cache cannot plan a route to NodeD, so select() falls back to 1 fresh GET, sends PUT, then 1 verification GET.
        let afterFallbackSwitch = try await client.select(node: "NodeD", group: "Main")
        #expect(afterFallbackSwitch.selected(in: "Main") == "NodeD")
        #expect(server.proxiesGetCount == 4)
        #expect(server.putCalls.last == MockMihomoController.PutCall(group: "Main", member: "NodeD"))

        // Selecting a nonexistent node falls back once and throws staleSelection.
        await #expect(throws: MeridianError.staleSelection) {
            _ = try await client.select(node: "MissingNode", group: "Main")
        }
        #expect(server.proxiesGetCount == 5)
    }

    @Test func benchmarkThreeHundredNodesCatalogueAndSelect() async throws {
        let (proxies, leafNames) = Self.makeSyntheticProxies(count: 300)
        let encoded = try JSONEncoder().encode(proxies)
        let decoded = try JSONDecoder().decode([String: RemoteProxy].self, from: encoded)

        let clock = ContinuousClock()

        // Uncached baseline: 20 full NodeCatalogue builds without metadata cache.
        let uncachedStart = clock.now
        for _ in 0..<20 {
            let graph = NodeCatalogue(decoded)
            #expect(graph.nodes.count == 300)
        }
        let uncachedDuration = uncachedStart.duration(to: clock.now)

        // Cached session through MihomoClient: 20 catalogue() calls + 10 select() calls.
        let server = try await MockMihomoController.start(proxies: proxies)
        defer { server.stop() }

        let classifyCount = OSAllocatedUnfairLock(initialState: 0)
        let client = try MihomoClient(port: server.port, token: "bench-token") { name, type in
            classifyCount.withLock { $0 += 1 }
            return NodeGeography.classify(name: name, type: type)
        }
        defer { client.closeSession() }

        let cachedCatalogueStart = clock.now
        for _ in 0..<20 {
            let graph = try await client.catalogue()
            #expect(graph.nodes.count == 300)
        }
        let cachedCatalogueDuration = cachedCatalogueStart.duration(to: clock.now)
        let getsBeforeSelect = server.proxiesGetCount

        let selectStart = clock.now
        for i in 1...10 {
            let target = leafNames[i]
            let after = try await client.select(node: target, group: "Proxy")
            #expect(after.selected(in: "Proxy") == target)
        }
        let selectDuration = selectStart.duration(to: clock.now)
        let getsDuringSelect = server.proxiesGetCount - getsBeforeSelect

        #expect(classifyCount.withLock { $0 } == 300)
        #expect(getsBeforeSelect == 20)
        #expect(getsDuringSelect == 10)

        print(
            "[Benchmark 300 nodes] uncached 20x NodeCatalogue=\(uncachedDuration), " +
            "cached 20x MihomoClient.catalogue()=\(cachedCatalogueDuration), " +
            "10x warm select()=\(selectDuration), " +
            "classifyCalls=\(classifyCount.withLock { $0 }), " +
            "selectGETs=\(getsDuringSelect) (vs 20 uncached)"
        )
    }
}
