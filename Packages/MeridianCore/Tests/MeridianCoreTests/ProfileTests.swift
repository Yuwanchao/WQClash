import CryptoKit
import Foundation
import os
import Testing
import Yams
@testable import MeridianCore

private actor TestSource: SubscriptionSource {
    var valid = true
    func fail() { valid = false }
    func download(_ url: URL) async throws -> RemoteDocument {
        latestURL = url.absoluteString
        return RemoteDocument(yaml:valid ? ProfileTests.sample : "proxies: [",
                       info:"upload=1073741824; download=2147483648; total=10737418240; expire=2000000000")
    }
    private(set) var latestURL: String?
}

struct ProfileTests {
    @Test func doesNotTrustLocationsWrittenBySharedTunnels() async throws {
        let root = Fixtures.directory
        defer { try? FileManager.default.removeItem(at:root) }
        let id = UUID(), session = UUID()
        let node = FlightNode.live("测试线路",type:"Vless",latency:nil)
        let profile = ProfileContent(yaml:Self.sample)
        let store = ExitLocationCache(root:root)
        _ = await store.restore(profile:id,session:session,content:profile,nodes:[node])
        let value = try ExitProbe.combine(pure:Data(#"{"ip":"192.0.2.5","countryCode":"JP","city":"Osaka"}"#.utf8),coffee:nil)
        await store.record(value,for:node,session:session)
        let file = root.appendingPathComponent(id.uuidString+".json")
        var old = try #require(JSONSerialization.jsonObject(with:Data(contentsOf:file)) as? [String:Any])
        let bytes = Data((profile.yaml + "\0" + profile.overrides).utf8)
        old["revision"] = Data(SHA256.hash(data:bytes)).base64EncodedString()
        try PrivateFiles.write(JSONSerialization.data(withJSONObject:old),to:file)
        let restored = await store.restore(profile:id,session:UUID(),content:profile,nodes:[node])
        #expect(restored.isEmpty)
        #expect(!FileManager.default.fileExists(atPath:file.path))
    }

    @Test func exitCacheSeparatesNodesProfilesAndLifetimes() async throws {
        let root = Fixtures.directory
        defer { try? FileManager.default.removeItem(at:root) }
        let id = UUID(), session = UUID()
        let store = ExitLocationCache(root:root)
        let profile = ProfileContent(yaml:Self.sample)
        let node = FlightNode.live("secret-node-01",type:"Vless",latency:nil)
        let other = FlightNode.live("secret-node-02",type:"Vmess",latency:nil)
        let value = try ExitProbe.combine(pure:Data(#"{"ip":"192.0.2.5","countryCode":"US","city":"San Jose","fraudScore":22}"#.utf8),coffee:nil)
        let date = try #require(value.checkedAt)
        let first = await store.restore(profile:id,session:session,content:profile,nodes:[node])
        #expect(first.isEmpty)
        await store.record(value,for:node,session:session)
        let path = root.appendingPathComponent(id.uuidString+".json")
        let file = try String(contentsOf:path,encoding:.utf8)
        #expect(!file.contains("192.0.2.5") && !file.contains(node.name) && !file.contains("fraudScore"))
        #expect(try FileManager.default.attributesOfItem(atPath:path.path)[.posixPermissions] as? Int == 0o600)
        let reload = ExitLocationCache(root:root)
        let changed = await reload.restore(profile:UUID(),session:UUID(),content:profile,nodes:[node])
        #expect(changed.isEmpty)
        let next = UUID()
        let saved = await reload.restore(profile:id,session:next,content:profile,nodes:[node,other])
        #expect(saved.count == 1 && saved[node.id]?.label == "圣何塞" && saved[node.id]?.source == .previous)
        var running = node
        running.lastExit = saved[node.id]
        running.prepareExit(isCurrent:true,changed:true,now:date.addingTimeInterval(86_399))
        #expect(running.place?.source == .previous && running.quality.ip == nil)
        running.prepareExit(isCurrent:true,changed:false,now:date.addingTimeInterval(86_400))
        #expect(running.place == nil)
        await reload.record(value,for:other,session:session)
        let unchanged = await reload.restore(profile:id,session:next,content:profile,nodes:[node,other])
        #expect(unchanged == saved)
        let expired = await reload.restore(profile:id,session:next,content:profile,nodes:[node],now:date.addingTimeInterval(86400))
        #expect(expired.isEmpty)
        await reload.record(value,for:node,session:next)
        let fresh = await reload.restore(profile:id,session:next,content:.init(yaml:profile.yaml,overrides:"mode: global"),nodes:[node])
        #expect(fresh.isEmpty)
        await reload.record(value,for:node,session:next)
        await reload.record(Quality(ip:"192.0.2.6",checkedAt:.now),for:node,session:next)
        #expect(!FileManager.default.fileExists(atPath:path.path))
        await reload.record(value,for:node,session:next)
        await reload.remove(profile:id)
        #expect(!FileManager.default.fileExists(atPath:path.path))
    }

    static let sample = """
    mixed-port: 7897
    external-controller: 0.0.0.0:9097
    external-controller-unix: /tmp/unwanted.sock
    secret: unwanted
    allow-lan: true
    tun: {enable: true}
    dns: {enable: true}
    listeners:
      - {name: unwanted, type: mixed, port: 7895}
    hosts:
      example.test: 127.0.0.1
    proxies:
      - {name: 测试 A, type: http, server: 127.0.0.1, port: 43801}
      - {name: 测试 B, type: http, server: 127.0.0.1, port: 43802}
    """

    @Test func safeOverlay() throws {
        let overlay = """
        mode: global
        hosts:
          example2.test: 127.0.0.2
        rules:
          - DOMAIN-SUFFIX,example.test,DIRECT
          - MATCH,节点选择
        """
        let profile = ProfileContent(yaml:Self.sample,overrides:overlay)
        let output = try ConfigBuilder.build(profile:profile,mixedPort:7907,controller:55916,secret:"private")
        let root = try #require(try Yams.compose(yaml:output))
        #expect(root["mixed-port"]?.int == 7907)
        #expect(root["external-controller"]?.string == "127.0.0.1:55916")
        #expect(root["secret"]?.string == "private")
        #expect(root["mode"]?.string == "global")
        #expect(root["allow-lan"]?.bool == false)
        #expect(root["tun"]?["enable"]?.bool == false)
        #expect(root["dns"]?["enable"]?.bool == false)
        #expect(root["listeners"] == nil)
        let channel = ExitChannel(port:56191)
        let generated = try ConfigBuilder.build(profile:profile,mixedPort:7907,controller:55916,
                                                secret:"private",exitChannel:channel)
        let tree = try #require(try Yams.compose(yaml:generated))
        let listeners = try #require(tree["listeners"]?.sequence)
        #expect(listeners.count == 1)
        let local = try #require(listeners.first)
        #expect(local["listen"]?.string == "127.0.0.1" && local["port"]?.int == 56191)
        #expect(local["proxy"]?.string == channel.selector && local["users"]?.sequence?.count == 1)
        #expect(!generated.contains("unwanted"))
        #expect(tree["rules"] == root["rules"])
        let custom = try ConfigBuilder.build(profile:profile,mixedPort:7897,controller:9097,
                                             secret:"private",exitChannel:ExitChannel(port:7895))
        let customRoot = try #require(try Yams.compose(yaml:custom))
        #expect(customRoot["mixed-port"]?.int == 7897)
        #expect(customRoot["external-controller"]?.string == "127.0.0.1:9097")
        #expect(customRoot["listeners"]?.sequence?.first?["port"]?.int == 7895)
        for port in [UInt16(7907),55916,0] {
            #expect(throws:MeridianError.unsafeConfiguration) {
                _ = try ConfigBuilder.build(profile:profile,mixedPort:7907,controller:55916,
                                            secret:"private",exitChannel:ExitChannel(port:port))
            }
        }
        #expect(root["hosts"]?.mapping?.count == 2)
        #expect(root["rules"]?.sequence?.count == 2)
        #expect(!output.contains("unwanted"))
        for invalid in ["allow-lan: true","mode: unsupported","tun: {enable: true}","dns: {enable: true}","listeners: []",
                        "external-controller: localhost:9000","secret: x","[]","proxies: [", "mode: rule\nmode: global"] {
            #expect(throws:MeridianError.invalidOverride) { try ConfigBuilder.checkOverride(invalid) }
        }
        try ConfigBuilder.checkOverride("")
        try ConfigBuilder.checkOverride("# local override")
        #expect(try ConfigBuilder.modeOverride("mode: GLOBAL") == .global)
        #expect(throws:MeridianError.unsupportedProfile) {
            _ = try ConfigBuilder.count(.init(yaml:"proxy-providers: {a: {type: file, path: example.yml}}"))
        }
        #expect(throws:MeridianError.invalidSubscription) { _ = try ConfigBuilder.count(.init(yaml:"rules: []")) }
    }

    @Test func vaultRollbackRefreshAndDeletion() async throws {
        let root = Fixtures.directory
        defer { try? FileManager.default.removeItem(at:root) }
        let source = TestSource()
        let vault = ProfileVault(root:root,executable:Fixtures.helper,source:source)
        let link = "https://example.invalid/unique-test-key?v=1"
        let item = try await vault.addRemote(name:"远程",address:link)
        let quota = try #require(item.quota)
        #expect(quota.0 == 3 && quota.1 == 10)
        #expect(item.count == 2)
        #expect(item.expires == Date(timeIntervalSince1970:2_000_000_000))
        #expect(!item.needsLink)
        #expect(try !String(decoding:JSONEncoder().encode(item),as:UTF8.self).contains("unique-test-key"))
        let path = root.appendingPathComponent(item.id.uuidString+".json")
        let persisted = try String(contentsOf:path,encoding:.utf8)
        #expect(persisted.contains("unique-test-key"))
        for (url,permissions) in [(path,0o600),(root,0o700)] {
            let attributes = try FileManager.default.attributesOfItem(atPath:url.path)
            #expect(attributes[.posixPermissions] as? Int == permissions)
        }
        let local = try await vault.addLocal(name:"本地",yaml:Self.sample)
        try await vault.setOverrides("mode: global",for:item.id)
        try await vault.refresh(item.id)
        #expect(try await vault.content(item.id).overrides == "mode: global")
        #expect(try await vault.content(local.id).overrides.isEmpty)
        await #expect(throws:MeridianError.invalidYAML) {
            try await vault.setOverrides("rules: [MATCH]",for:item.id)
        }
        await source.fail()
        await #expect(throws:MeridianError.invalidYAML) { try await vault.refresh(item.id) }
        let recovered = try await vault.content(item.id)
        #expect(recovered.yaml == Self.sample && recovered.overrides == "mode: global")
        try await vault.delete(item.id)
        #expect(!FileManager.default.fileExists(atPath:path.path))
        #expect(try await vault.list().map(\.id) == [local.id])
        try await vault.delete(local.id)
        #expect(try await vault.list().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath:root.path).isEmpty)
    }

    @Test func profileActivationUsesPrivateRuntime() async throws {
        let root = Fixtures.directory
        defer { try? FileManager.default.removeItem(at:root) }
        let port = try LocalEndpoint.freePort()
        let manager = CoreManager(root:root,executable:Fixtures.helper,port:port)
        do {
            let profile = ProfileContent(yaml:Self.sample,overrides:"mode: global")
            let live = try await manager.start(profile:profile)
            let config = try await live.client.configuration()
            #expect(!config.allowLAN && !config.tun.enable)
            #expect(config.mode == .global && config.mixedPort == port)
            let graph = try await live.client.select(node:"测试 B",group:"GLOBAL")
            #expect(graph.selected(in:"GLOBAL") == "测试 B")
            #expect(try await live.client.setMode(.rule) == .rule)
            let paths = try FileManager.default.subpathsOfDirectory(atPath:root.path)
            #expect(!paths.contains(where:{ $0.hasSuffix("runtime.yaml") }))
            await manager.stop()
            try LocalEndpoint.available(port)
        } catch { await manager.stop(); throw error }
    }

    @Test func oldProfilesKeepNodesUntilAReplacementLinkValidates() async throws {
        let root = Fixtures.directory
        defer { try? FileManager.default.removeItem(at:root) }
        let source = TestSource()
        let vault = ProfileVault(root:root, executable:Fixtures.helper, source:source)
        let item = try await vault.addRemote(name:"远程",address:"https://example.invalid/original")
        try await vault.setOverrides("mode: global",for:item.id)
        let file = root.appendingPathComponent(item.id.uuidString + ".json")
        var old = try #require(try JSONSerialization.jsonObject(with:Data(contentsOf:file)) as? [String:Any])
        old.removeValue(forKey:"subscriptionURL")
        let original = try JSONSerialization.data(withJSONObject:old)
        try PrivateFiles.write(original,to:file)
        #expect(try await vault.list().first?.needsLink == true)
        #expect(try await vault.content(item.id).yaml == Self.sample)
        await #expect(throws:MeridianError.missingSubscriptionLink) { try await vault.refresh(item.id) }
        await #expect(throws:MeridianError.invalidURL) {
            try await vault.refresh(item.id,address:"http://bad.invalid/")
        }
        #expect(try Data(contentsOf:file) == original)
        let next = "https://example.invalid/new?a=sample%20value"
        try await vault.refresh(item.id,address:next)
        let reopened = ProfileVault(root:root,executable:Fixtures.helper,source:source)
        try await reopened.refresh(item.id)
        #expect(await source.latestURL == next)
        #expect(try await reopened.list().first?.needsLink == false)
        #expect(try await reopened.content(item.id).overrides == "mode: global")
        let valid = try Data(contentsOf:file)
        await source.fail()
        await #expect(throws:MeridianError.invalidYAML) {
            try await reopened.refresh(item.id,address:"https://example.invalid/bad")
        }
        #expect(try Data(contentsOf:file) == valid)
        try await reopened.delete(item.id)
        #expect(try await reopened.list().isEmpty)
    }

    @Test func urlValidation() throws {
        for value in ["http://example.com","file:///etc/hosts","https://","https://bad URL.test","https://e.test/#bad"] {
            #expect(throws:MeridianError.invalidURL) { _ = try SecureSubscriptionSource.parse(value) }
        }
        #expect(try SecureSubscriptionSource.parse(" https://example.test/a?key=one%20two ").host == "example.test")
    }

    @Test func preparedBuildMatchesProfileBuildAndErrorPrecedence() throws {
        let overlay = """
        mode: global
        hosts:
          example2.test: 127.0.0.2
        rules:
          - DOMAIN-SUFFIX,example.test,DIRECT
          - MATCH,节点选择
        """
        let profile = ProfileContent(yaml: Self.sample, overrides: overlay)
        let prepared = try ConfigBuilder.prepare(profile)
        let expectedCount = try ConfigBuilder.count(profile)
        #expect(prepared.count == expectedCount)

        let direct = try ConfigBuilder.build(profile: profile, mixedPort: 7907, controller: 55916, secret: "private")
        let fromPrepared = try ConfigBuilder.build(prepared: prepared, mixedPort: 7907, controller: 55916, secret: "private")
        #expect(fromPrepared == direct)

        // Reusing the same Prepared with different runtime parameters must not mutate prepared.node
        let channel = ExitChannel(port: 56191)
        let directChannel = try ConfigBuilder.build(profile: profile, mixedPort: 7907, controller: 55916,
                                                    secret: "private", mode: .rule, exitChannel: channel)
        let preparedChannel = try ConfigBuilder.build(prepared: prepared, mixedPort: 7907, controller: 55916,
                                                      secret: "private", mode: .rule, exitChannel: channel)
        #expect(preparedChannel == directChannel)
        let rebuilt = try ConfigBuilder.build(prepared: prepared, mixedPort: 7907, controller: 55916, secret: "private")
        #expect(rebuilt == direct)

        // Endpoint and secret guards must run before YAML parsing in build(profile:...)
        let invalidProfile = ProfileContent(yaml: "proxies: [")
        let parseCount = OSAllocatedUnfairLock(initialState: 0)
        ConfigBuilder.$parseObserver.withValue({ parseCount.withLock { $0 += 1 } }) {
            #expect(throws: MeridianError.unsafeConfiguration) {
                _ = try ConfigBuilder.build(profile: invalidProfile, mixedPort: 0, controller: 55916, secret: "private")
            }
            #expect(throws: MeridianError.unsafeConfiguration) {
                _ = try ConfigBuilder.build(profile: invalidProfile, mixedPort: 7907, controller: 7907, secret: "private")
            }
            #expect(throws: MeridianError.unsafeConfiguration) {
                _ = try ConfigBuilder.build(profile: invalidProfile, mixedPort: 7907, controller: 55916, secret: "")
            }
        }
        #expect(parseCount.withLock { $0 } == 0)

        for port in [UInt16(7907), 55916, 0] {
            #expect(throws: MeridianError.unsafeConfiguration) {
                _ = try ConfigBuilder.build(prepared: prepared, mixedPort: 7907, controller: 55916,
                                            secret: "private", exitChannel: ExitChannel(port: port))
            }
        }
        #expect(throws: MeridianError.unsafeConfiguration) {
            _ = try ConfigBuilder.build(prepared: prepared, mixedPort: 0, controller: 55916, secret: "private")
        }
        #expect(throws: MeridianError.unsafeConfiguration) {
            _ = try ConfigBuilder.build(prepared: prepared, mixedPort: 7907, controller: 55916, secret: "")
        }
    }

    @Test func vaultValidationParsesSubscriptionYAMLOnce() async throws {
        let root = Fixtures.directory
        defer { try? FileManager.default.removeItem(at: root) }
        let source = TestSource()
        let vault = ProfileVault(root: root, executable: Fixtures.helper, source: source)

        let parseCount = OSAllocatedUnfairLock(initialState: 0)
        let record = try await ConfigBuilder.$parseObserver.withValue({ parseCount.withLock { $0 += 1 } }) {
            try await vault.addLocal(name: "单次解析", yaml: Self.sample)
        }
        #expect(record.count == 2)
        #expect(parseCount.withLock { $0 } == 1)

        parseCount.withLock { $0 = 0 }
        try await ConfigBuilder.$parseObserver.withValue({ parseCount.withLock { $0 += 1 } }) {
            try await vault.setOverrides("mode: global", for: record.id)
        }
        // Once for base subscription YAML and once for non-empty overrides (2 total, not 4)
        #expect(parseCount.withLock { $0 } == 2)

        parseCount.withLock { $0 = 0 }
        try await ConfigBuilder.$parseObserver.withValue({ parseCount.withLock { $0 += 1 } }) {
            try await vault.refresh(record.id, address: "https://example.invalid/once")
        }
        #expect(parseCount.withLock { $0 } == 2)

        // Invalid YAML must fail during prepare(_:) before touching disk
        let invalidRoot = Fixtures.directory
        defer { try? FileManager.default.removeItem(at: invalidRoot) }
        let invalidVault = ProfileVault(root: invalidRoot, executable: Fixtures.helper, source: source)
        await #expect(throws: MeridianError.invalidYAML) {
            _ = try await invalidVault.addLocal(name: "无效配置", yaml: "proxies: [")
        }
        #expect(!FileManager.default.fileExists(atPath: invalidRoot.path))
    }

    @Test func benchmarkLargeSubscriptionValidationBuild() throws {
        let proxyTotal = 500
        var lines = ["proxies:"]
        lines.reserveCapacity(proxyTotal + 4)
        for i in 1...proxyTotal {
            lines.append("  - {name: 节点-\(i), type: http, server: 127.0.0.1, port: \(20000 + i)}")
        }
        lines.append("rules:")
        lines.append("  - MATCH,节点选择")
        let profile = ProfileContent(yaml: lines.joined(separator: "\n"))
        let clock = ContinuousClock()

        let singleParseCount = OSAllocatedUnfairLock(initialState: 0)
        var singleOutput = ""
        var singleCount = 0
        let singleDuration = try clock.measure {
            try ConfigBuilder.$parseObserver.withValue({ singleParseCount.withLock { $0 += 1 } }) {
                let prepared = try ConfigBuilder.prepare(profile)
                singleCount = prepared.count
                singleOutput = try ConfigBuilder.build(prepared: prepared, mixedPort: 7907,
                                                       controller: 55916, secret: "bench-secret")
            }
        }

        let doubleParseCount = OSAllocatedUnfairLock(initialState: 0)
        var doubleOutput = ""
        var doubleCount = 0
        let doubleDuration = try clock.measure {
            try ConfigBuilder.$parseObserver.withValue({ doubleParseCount.withLock { $0 += 1 } }) {
                doubleCount = try ConfigBuilder.count(profile)
                doubleOutput = try ConfigBuilder.build(profile: profile, mixedPort: 7907,
                                                       controller: 55916, secret: "bench-secret")
            }
        }

        #expect(singleCount == proxyTotal && doubleCount == proxyTotal)
        #expect(singleOutput == doubleOutput)
        #expect(singleParseCount.withLock { $0 } == 1)
        #expect(doubleParseCount.withLock { $0 } == 2)
        #expect(singleDuration >= .zero && doubleDuration >= .zero)
    }
}
