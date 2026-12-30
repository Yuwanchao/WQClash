import Darwin
import Foundation
import Network
import Testing
@testable import MeridianCore

enum Fixtures {
    static var project: URL {
        var url = URL(fileURLWithPath:#filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url
    }
    static var helper: URL { project.appendingPathComponent("Vendor/mihomo") }
    static var directory: URL { project.appendingPathComponent("work/tests/\(UUID().uuidString)") }

    static func limit<T: Sendable>(seconds:Int = 8,_ operation:@escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of:T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for:.seconds(seconds))
                throw MeridianError.timedOut
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw MeridianError.unavailable }
            return result
        }
    }
}

struct IntegrationTests {
    /// Hold just one transport. Even the wildcard fixture never calls listen.
    private static func hold(_ port: UInt16, kind: Int32, host: in_addr_t) throws -> Int32 {
        let fd = Darwin.socket(AF_INET,kind,0)
        guard fd >= 0 else { throw MeridianError.portCheckFailed }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_addr.s_addr = host.bigEndian
        addr.sin_port = port.bigEndian
        let size = socklen_t(addr.sin_len)
        let result = withUnsafePointer(to:&addr) {
            $0.withMemoryRebound(to:sockaddr.self,capacity:1) { Darwin.bind(fd,$0,size) }
        }
        guard result == 0 else { Darwin.close(fd); throw MeridianError.portCheckFailed }
        return fd
    }

    @Test func identifyTCPPortDuringBindBeforeListenAndAfterClose() async throws {
        let port = try LocalEndpoint.freePort()
        do {
            let fd = try Self.hold(port,kind:SOCK_STREAM,host:INADDR_LOOPBACK)
            defer { Darwin.close(fd) }
            let report = try await PortInspector.inspect(port)
            let process = try #require(report.owners.first { $0.pid == getpid() })
            #expect(process.transports == [.tcp] && process.protection != nil)
            #expect(!report.waitingForRelease && !report.isFree)
            let args = PortInspector.lsofArguments(port,transport:.tcp,pid:getpid())
            let files = try #require(PortInspector.output("/usr/sbin/lsof",args))
            #expect(PortInspector.openFiles(in:files,port:port,transport:.tcp).map(\.pid) == [getpid()])
        }
        let released = try await PortInspector.inspect(port)
        #expect(released.isFree)
    }

    /// Keep the peer open after the server sends FIN. A closing socket
    /// must not delay a new listener when Darwin permits address reuse.
    @Test func closingConnectionsAreNotPortOwnersWhenRebindingIsAllowed() async throws {
        let port = try LocalEndpoint.freePort()
        let peer = Darwin.socket(AF_INET,SOCK_STREAM,0)
        try #require(peer >= 0)
        defer { Darwin.close(peer) }
        do {
            let server = try Self.hold(port,kind:SOCK_STREAM,host:INADDR_LOOPBACK)
            defer { Darwin.close(server) }
            try #require(Darwin.listen(server,1) == 0)
            var address = sockaddr_in()
            var size = socklen_t(MemoryLayout<sockaddr_in>.size)
            let connected = withUnsafeMutablePointer(to:&address) {
                $0.withMemoryRebound(to:sockaddr.self,capacity:1) {
                    Darwin.getsockname(server,$0,&size) == 0 && Darwin.connect(peer,$0,size) == 0
                }
            }
            try #require(connected)
            let accepted = Darwin.accept(server,nil,nil)
            try #require(accepted >= 0)
            Darwin.close(accepted)
        }
        var count = 0
        for _ in 0..<6 {
            try await Task.sleep(for:.milliseconds(40))
            let sample = PortInspector.output("/usr/bin/nettop",["-n","-L","1","-J","state"]) ?? ""
            let table = PortInspector.output("/usr/sbin/netstat",["-anv","-f","inet"]) ?? ""
            count = PortInspector.closingConnections(sample:sample,table:table,port:port)
            if count > 0 { break }
        }
        #expect(count == 1)
        #expect(try await PortInspector.inspect(port).isFree)
        try LocalEndpoint.available(port)
    }

    @Test func eitherTransportBlocksThePortUntilReleased() throws {
        for host in [INADDR_LOOPBACK,INADDR_ANY] {
            for kind in [SOCK_STREAM,SOCK_DGRAM] {
                let port = try LocalEndpoint.freePort()
                do {
                    let held = try Self.hold(port,kind:kind,host:host)
                    defer { Darwin.close(held) }
                    #expect(throws: MeridianError.occupied(port)) { try LocalEndpoint.available(port) }
                    #expect(try !LocalEndpoint.mixedPortBound(port))
                }
                try LocalEndpoint.available(port)
                #expect(try !LocalEndpoint.mixedPortBound(port))
            }
        }
    }

    @Test func portErrorsIdentifyThePortAndSeparatePermissions() {
        let busy = MeridianError.occupied(7897).localizedDescription
        let denied = MeridianError.portPermission(7897).localizedDescription
        #expect(busy.contains("7897") && busy.contains("已被占用"))
        #expect(denied.contains("7897") && !denied.contains("已被占用"))
        #expect(!MeridianError.invalidPort.localizedDescription.contains("7897"))
    }

    /// Never exercise missing proxy credentials via URLSession. CFNetwork can
    /// put a system-wide password prompt on screen even for a test process.
    private static func unauthenticatedReply(_ port: UInt16) async throws -> String {
        let endpoint = try #require(NWEndpoint.Port(rawValue:port))
        let socket = NWConnection(host:.ipv4(.loopback),port:endpoint,using:.tcp)
        socket.start(queue:.global(qos:.utility))
        defer { socket.cancel() }
        return try await withTaskCancellationHandler {
            try await socket.write(Data("CONNECT exit-probe.invalid:443 HTTP/1.1\r\nHost: exit-probe.invalid:443\r\n\r\n".utf8))
            return try await socket.readHeader()
        } onCancel: { socket.cancel() }
    }

    @Test func exitChannelIsAuthenticatedAndIsolatedFromRoutingRules() async throws {
        let root = Fixtures.directory
        defer { try? FileManager.default.removeItem(at:root) }
        let lab = try await HTTPFixture.start()
        defer { lab.stop() }
        let profile = ProfileContent(yaml:"""
        proxies:
          - { name: 主线路, type: http, server: 127.0.0.1, port: 1 }
          - { name: 待检测, type: http, server: 127.0.0.1, port: \(lab.port) }
        rules:
          - MATCH,REJECT
        """)
        let port = try LocalEndpoint.freePort()
        let manager = CoreManager(root:root,executable:Fixtures.helper,port:port)
        do {
            let live = try await manager.start(profile:profile)
            let client = live.client
            let channel = try #require(client.exitChannel)
            let graph = try await client.catalogue()
            #expect(graph.groups.map(\.name) == ["节点选择","GLOBAL"])
            #expect(graph.selected(in:"节点选择") == "主线路")
            #expect(graph.nodes.count == 2)
            await #expect(throws:MeridianError.direct) {
                _ = try await live.measureExit(node:"待检测",group:"节点选择",selected:"主线路",mode:.direct)
            }
            await #expect(throws:MeridianError.staleSelection) {
                _ = try await live.measureExit(node:"待检测",group:"节点选择",selected:"待检测",mode:.rule)
            }
            #expect(throws:MeridianError.occupied(channel.port)) { try LocalEndpoint.available(channel.port) }
            // CFNetwork bypasses proxies for literal loopback destinations.
            // Only our local HTTP proxy knows how to respond to this reserved host.
            let url = try #require(URL(string:"http://exit-probe.invalid/only-via-our-loopback-responder"))
            let probe = try await client.pinExit("待检测")
            let result = try await probe.request(url)
            #expect(result.1.statusCode == 204)
            try await client.verifyExit("待检测")
            let denied = try await Fixtures.limit(seconds:3) { try await Self.unauthenticatedReply(channel.port) }
            #expect(denied.hasPrefix("HTTP/1.1 407"))
            let normal = try ExitProbe(port:live.port)
            let normalStatus = try? await normal.request(url,timeout:1).1.statusCode
            #expect(normalStatus != 204)
            // An available private measurement listener is not evidence
            // that the public port can route requests. MATCH,REJECT must
            // fail preflight locally, without touching any macOS settings.
            await #expect(throws: MeridianError.proxyPreflight) {
                try await live.checkForwarding()
            }
            #expect(try await client.catalogue().selected(in:"节点选择") == "主线路")
            await #expect(throws:MeridianError.staleSelection) { _ = try await client.pinExit("REJECT") }
            await #expect(throws:MeridianError.staleSelection) { try await client.verifyExit("主线路") }
            await manager.stop()
            try LocalEndpoint.available(channel.port)
        } catch {
            await manager.stop()
            throw error
        }
    }

    @Test func repinningAnExitLaneDiscardsOpenTunnels() async throws {
        let root = Fixtures.directory
        defer { try? FileManager.default.removeItem(at:root) }
        let first = try await HTTPFixture.start(exitTag:"A")
        defer { first.stop() }
        let second = try await HTTPFixture.start(exitTag:"B")
        defer { second.stop() }
        let profile = ProfileContent(yaml:"""
        proxies:
          - { name: A, type: http, server: 127.0.0.1, port: \(first.port) }
          - { name: B, type: http, server: 127.0.0.1, port: \(second.port) }
        rules:
          - MATCH,REJECT
        """)
        let manager = CoreManager(root:root,executable:Fixtures.helper,port:try LocalEndpoint.freePort())
        do {
            let live = try await manager.start(profile:profile)
            let target = try #require(URL(string:"http://exit-probe.invalid/identity"))
            for slot in [0, live.exitLaneCount - 1] {
                var previous: ExitProbe?
                for node in ["A", "B", "A", "A"] {
                    let probe = try await live.client.pinExit(node,slot:slot)
                    #expect(previous !== probe)
                    let reply = try await probe.request(target,timeout:2)
                    try await live.client.verifyExit(node,slot:slot)
                    #expect(String(decoding:reply.0,as:UTF8.self) == node)
                    previous = probe
                }
            }
            // Overlapping callers, including a superseded scan, must not
            // repin a lane during another caller's measurement.
            try await Fixtures.limit {
                let started = AsyncStream<Void>.makeStream()
                let scan = Task {
                    defer { started.continuation.finish() }
                    try await live.client.withPinnedExit("A",slot:0) { _ in
                        started.continuation.yield()
                        try await Task.sleep(for:.seconds(10))
                    }
                }
                defer { scan.cancel() }
                for await _ in started.stream { break }
                let replacement = Task {
                    try await live.client.withPinnedExit("B",slot:0) { probe in
                        try await probe.request(target,timeout:2).0
                    }
                }
                scan.cancel()
                await #expect(throws:CancellationError.self) { try await scan.value }
                #expect(try await replacement.value == Data("B".utf8))
                try await withThrowingTaskGroup(of:Void.self) { group in
                    for node in ["A","B","B","A","B","A"] {
                        group.addTask {
                            let response = try await live.client.withPinnedExit(node,slot:0) { probe in
                                try await Task.sleep(for:.milliseconds(10))
                                return try await probe.request(target,timeout:2).0
                            }
                            #expect(String(decoding:response,as:UTF8.self) == node)
                        }
                    }
                    try await group.waitForAll()
                }
            }
            #expect(try await live.client.catalogue().selected(in:"节点选择") == "A")
            await manager.stop()
        } catch {
            await manager.stop()
            throw error
        }
    }

    @Test func exitChannelCanPinProviderNodesWithoutChangingGroup() async throws {
        let root = Fixtures.directory
        defer { try? FileManager.default.removeItem(at:root) }
        let lab = try await HTTPFixture.start()
        defer { lab.stop() }
        let profile = ProfileContent(yaml:"""
        proxy-providers:
          provider:
            type: inline
            payload:
              - { name: provider-a, type: http, server: 127.0.0.1, port: 1 }
              - { name: provider-b, type: http, server: 127.0.0.1, port: \(lab.port) }
        proxy-groups:
          - {name: group, type: select, use: [provider]}
        rules:
          - MATCH,group
        """)
        let manager = CoreManager(root:root,executable:Fixtures.helper,port:try LocalEndpoint.freePort())
        do {
            let live = try await manager.start(profile:profile)
            let graph = try await live.client.catalogue()
            #expect(graph.selected(in:"group") == "provider-a")
            #expect(graph.nodes.map(\.id) == ["provider-a","provider-b"])
            let appProbe = try await live.client.pinExit("provider-b")
            let url = try #require(URL(string:"http://exit-probe.invalid/inline"))
            #expect(try await appProbe.request(url,timeout:2).1.statusCode == 204)
            #expect(try await live.client.catalogue().selected(in:"group") == "provider-a")
            await manager.stop()
        } catch {
            await manager.stop()
            throw error
        }
    }

    @Test func profileRoutesTrafficAndReportsTelemetry() async throws {
        let root = Fixtures.directory
        defer { try? FileManager.default.removeItem(at:root) }
        let port = try LocalEndpoint.freePort()
        let manager = CoreManager(root:root, executable:Fixtures.helper, port:port)
        let lab = try await HTTPFixture.start()
        defer { lab.stop() }
        do {
            let live = try await manager.start(profile:lab.profile)
            print("Mihomo version = \(live.version)")
            #expect(live.client.exitChannel != nil)
            #expect(await manager.isRunning)
            let api = live.client
            let config = try await api.configuration()
            #expect(config.mixedPort == port && !config.allowLAN && !config.tun.enable)
            let rules = try await api.rules()
            #expect(rules.last?.target == "节点选择")
            let proxies = try await api.catalogue()
            #expect(proxies.nodes.map(\.id) == ["Fixture-A", "Fixture-B"])
            let key = proxies.primary(mode:config.mode, rules:rules)
            #expect(key == "节点选择")
            #expect(proxies.selected(in:key) == "Fixture-A")
            let selection = try await api.select(node:"Fixture-B",group:key)
            #expect(selection.selected(in:key) == "Fixture-B")
            for mode in [RouteMode.global,.direct,.rule] {
                let actual = try await api.setMode(mode)
                #expect(actual == mode)
            }
            let target = try #require(URL(string:"http://127.0.0.1:\(lab.port)/check"))
            let times = await api.ping(nodes:proxies.nodes.map(\.id),target:target)
            #expect(times.count == 2)
            #expect(times.values.allSatisfy { $0 > 0 })
            let second = CoreManager(root:root,executable:Fixtures.helper,port:port)
            await #expect(throws:MeridianError.anotherInstance) { _ = try await second.start(profile:lab.profile) }
            let other = Fixtures.directory
            defer { try? FileManager.default.removeItem(at:other) }
            let occupied = CoreManager(root:other,executable:Fixtures.helper,port:port)
            await #expect(throws:MeridianError.occupied(port)) { _ = try await occupied.start(profile:lab.profile) }

            async let traffic = Fixtures.limit {
                for try await sample in api.traffic() where sample.down > 0 && sample.up > 0 { return true }
                return false
            }
            async let memory = Fixtures.limit {
                for try await sample in api.memory() where sample.inuse > 0 { return sample.inuse }
                throw MeridianError.invalidResponse
            }
            async let flows = Fixtures.limit {
                var reducer = FlowReducer()
                for try await frame in api.connectionsFeed() {
                    if let row = reducer.update(frame).first(where:{ $0.speed > 0 }) { return row }
                }
                throw MeridianError.invalidResponse
            }
            async let logs = Fixtures.limit {
                for try await row in api.logs() where !row.sanitized.isEmpty { return row.sanitized }
                throw MeridianError.invalidResponse
            }
            try await Task.sleep(for:.milliseconds(300))
            let transfer = Task { try await HTTPFixture.transfer(mixed:port,destination:lab.port,rounds:24) }
            defer { transfer.cancel() }
            let (positive, active, logLine) = try await (traffic,flows,logs)
            let bytes = try await memory
            #expect(bytes > 0)
            #expect(positive)
            #expect(active.chain.contains("Fixture-B"))
            #expect(!logLine.contains("127.0.0.1"))
            #expect(try await api.connections().total > 0)
            try await api.close(id:active.id)
            _ = try? await transfer.value
            try await Task.sleep(for:.milliseconds(100))
            #expect(try await api.connections().count == 0)
            await manager.stop()
            #expect(await !manager.isRunning)
            try LocalEndpoint.available(port)
            let remaining = try FileManager.default.contentsOfDirectory(atPath:root.path)
            #expect(remaining == [".running"])
        } catch {
            await manager.stop()
            throw error
        }
    }

    @Test func acceptsEveryExplicitPortAndKeepsControllerPathsPrivate() throws {
        #expect(!LocalEndpoint.allowed(0))
        #expect(throws:MeridianError.invalidPort) { try LocalEndpoint.available(0) }
        #expect(throws:MeridianError.unsafeConfiguration) { _ = try MihomoClient(port:0,token:"x") }
        #expect((UInt16(1)...UInt16.max).allSatisfy(LocalEndpoint.allowed))
        for port: UInt16 in [1, 22, 1023, 1024, 7895, 7896, 7897, 7898, 7899, 9097, 65535] {
            #expect(try LocalEndpoint.parse(String(port)) == port)
            let endpoint = try MihomoClient(port:port,token:"x")
            #expect(try endpoint.request(["version"]).url?.port == Int(port))
            endpoint.closeSession()
        }
        let client = try MihomoClient(port:51998,token:"token")
        let req = try client.request(["proxies","a/b ?#:% 日本"])
        #expect(req.url?.host == "127.0.0.1")
        #expect(req.url?.absoluteString.contains("a%2Fb%20%3F%23%3A%25") == true)
        #expect(req.value(forHTTPHeaderField:"Authorization") == "Bearer token")
        #expect(throws:MeridianError.invalidURL) { _ = try client.request(["proxies",".."]) }
    }

    @Test func cancelAndRestartWithoutLeaking() async throws {
        let root = Fixtures.directory
        defer { try? FileManager.default.removeItem(at:root) }
        let port = try LocalEndpoint.freePort()
        let manager = CoreManager(root:root, executable:Fixtures.helper, port:port)
        let profile = ProfileContent(yaml: ProfileTests.sample)
        let startup = Task { try await manager.start(profile:profile) }
        try await Task.sleep(for:.milliseconds(20))
        startup.cancel()
        async let a: Void = manager.stop()
        async let b: Void = manager.stop()
        _ = await (a,b)
        _ = try? await startup.value
        #expect(await !manager.isRunning)
        try LocalEndpoint.available(port)
        let live = try await manager.start(profile:profile)
        #expect(live.port == port)
        async let first: Void = manager.stop()
        async let second: Void = manager.stop()
        _ = await (first,second)
        #expect(await !manager.isRunning)
        try LocalEndpoint.available(port)
    }

    @Test func rebindingTheMixedPortKeepsTheControllerAndRejectsConflicts() async throws {
        for value in ["", "-1", "0", "000", "65536", "8080.0", "0xFF", "１２３４"] {
            #expect(throws: MeridianError.invalidPort) { _ = try LocalEndpoint.parse(value) }
        }
        #expect(try LocalEndpoint.parse(" 65535 ") == 65535)
        let root = Fixtures.directory
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = CoreManager(root: root, executable: Fixtures.helper)
        let original = try LocalEndpoint.freePort()
        let lab = try await HTTPFixture.start()
        defer { lab.stop() }
        let live = try await manager.start(profile:lab.profile, mixedPort: original)
        do {
            let next = try LocalEndpoint.freePort(excluding: [original])
            let moved = try await live.moving(to: next)
            #expect(moved.port == next && moved.id == live.id)
            let current = try await PortInspector.inspect(next)
            #expect(current.ownedByCore(runner:live.runnerPID))
            await #expect(throws:MeridianError.occupied(next)) {
                try await PortInspector.verifyCore(next,runner:live.runnerPID + 1)
            }
            #expect(try LocalEndpoint.mixedPortBound(next))
            #expect(try await live.client.configuration().mixedPort == next)
            try LocalEndpoint.available(original)
            await #expect(throws: MeridianError.occupied(lab.port)) { _ = try await moved.moving(to: lab.port) }
            do {
                let udp = try Self.hold(original,kind:SOCK_DGRAM,host:INADDR_LOOPBACK)
                defer { Darwin.close(udp) }
                await #expect(throws: MeridianError.occupied(original)) { _ = try await moved.moving(to: original) }
            }
            #expect(try await moved.client.configuration().mixedPort == next)
            try await HTTPFixture.transfer(mixed:next,destination:lab.port,rounds:1)
            let restored = try await moved.moving(to: original)
            #expect(restored.id == moved.id && restored.port == original)
            try await HTTPFixture.transfer(mixed:original,destination:lab.port,rounds:1)
            await manager.stop()
            try LocalEndpoint.available(next)
            try LocalEndpoint.available(original)
        } catch {
            await manager.stop()
            throw error
        }
    }
}
