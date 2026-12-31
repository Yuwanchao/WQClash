import CryptoKit
import Darwin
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

    @Test func preparedBuildParsesYAMLOnceAndMatchesProfileBuild() async throws {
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
        #expect(prepared.count == 2)

        let direct = try ConfigBuilder.build(profile: profile, mixedPort: 7907, controller: 55916, secret: "private")
        let fromPrepared = try ConfigBuilder.build(prepared: prepared, mixedPort: 7907, controller: 55916, secret: "private")
        #expect(fromPrepared == direct)

        let invalidProfile = ProfileContent(yaml: "proxies: [")
        let parseCount = OSAllocatedUnfairLock(initialState: 0)
        ConfigBuilder.$parseObserver.withValue({ parseCount.withLock { $0 += 1 } }) {
            #expect(throws: MeridianError.unsafeConfiguration) {
                _ = try ConfigBuilder.build(profile: invalidProfile, mixedPort: 0, controller: 55916, secret: "private")
            }
        }
        #expect(parseCount.withLock { $0 } == 0)

        let root = Fixtures.directory
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = ProfileVault(root: root, executable: Fixtures.helper, source: TestSource())
        let record = try await ConfigBuilder.$parseObserver.withValue({ parseCount.withLock { $0 += 1 } }) {
            try await vault.addLocal(name: "单次解析", yaml: Self.sample)
        }
        #expect(record.count == 2)
        #expect(parseCount.withLock { $0 } == 1)
    }

    @Test func providerKeyUniquenessAllowlistAndProbeSSRFHardening() throws {
        let inlineProxyWithCapitalPath = ProfileContent(yaml: """
        proxy-providers:
          evil:
            type: inline
            Path: ../../canary.yaml
            payload:
              - { name: A, type: http, server: 127.0.0.1, port: 43801 }
        """)
        #expect(throws: MeridianError.unsupportedProfile) {
            _ = try ConfigBuilder.build(profile: inlineProxyWithCapitalPath, mixedPort: 7907, controller: 55920, secret: "s")
        }

        let duplicateCaseKeys = ProfileContent(yaml: """
        proxy-providers:
          evil:
            type: http
            url: https://cdn.example.test/sub.yaml
            path: ./safe.yaml
            Path: ../../canary.yaml
        """)
        #expect(throws: MeridianError.invalidYAML) {
            _ = try ConfigBuilder.build(profile: duplicateCaseKeys, mixedPort: 7907, controller: 55920, secret: "s")
        }

        let capitalHTTP = ProfileContent(yaml: """
        proxy-providers:
          remote:
            Type: http
            URL: https://cdn.example.test/nodes.yaml
            Path: ../../canary.yaml
            unlisted-field: dropped
            health-check:
              enable: true
              url: http://www.gstatic.com/generate_204
        proxy-groups:
          - { name: Auto, type: url-test, use: [remote], url: http://cp.cloudflare.com/generate_204, interval: 300 }
        """)
        let normalizedBuilt = try ConfigBuilder.build(profile: capitalHTTP, mixedPort: 7907, controller: 55920, secret: "s")
        #expect(!normalizedBuilt.contains("Path:"))
        #expect(!normalizedBuilt.contains("canary.yaml"))
        #expect(!normalizedBuilt.contains("unlisted-field"))
        let tree = try #require(try Yams.compose(yaml: normalizedBuilt))
        #expect(tree["proxy-providers"]?["remote"]?["path"]?.string == "./providers/proxy-providers-0.yaml")
        #expect(tree["proxy-providers"]?["remote"]?["health-check"]?["url"]?.string == "https://www.gstatic.com/generate_204")
        #expect(tree["proxy-groups"]?.sequence?.first?["url"]?.string == "https://cp.cloudflare.com/generate_204")

        for badProbe in ["http://127.0.0.1:8080/check", "https://192.168.1.1/check", "https://169.254.169.254/latest/meta-data"] {
            let groupProbe = ProfileContent(yaml: """
            proxies:
              - { name: A, type: http, server: 127.0.0.1, port: 43801 }
            proxy-groups:
              - { name: Auto, type: url-test, proxies: [A], url: "\(badProbe)", interval: 300 }
            """)
            #expect(throws: MeridianError.unsupportedProfile) {
                _ = try ConfigBuilder.count(groupProbe)
            }
        }
    }

    @Test func v2ProfileStorageLayoutPermissionsAndCleanup() async throws {
        let root = Fixtures.directory
        defer { try? FileManager.default.removeItem(at: root) }
        let source = TestSource()
        let vault = ProfileVault(root: root, executable: Fixtures.helper, source: source)
        let item = try await vault.addRemote(name: "v2布局", address: "https://example.invalid/v2-secret")

        let jsonURL = root.appendingPathComponent(item.id.uuidString + ".json")
        let yamlURL = root.appendingPathComponent(item.id.uuidString + ".yaml")
        let overridesURL = root.appendingPathComponent(item.id.uuidString + ".overrides.yaml")

        #expect(FileManager.default.fileExists(atPath: jsonURL.path))
        #expect(FileManager.default.fileExists(atPath: yamlURL.path))
        #expect(!FileManager.default.fileExists(atPath: overridesURL.path))

        for (url, perms) in [(root, 0o700), (jsonURL, 0o600), (yamlURL, 0o600)] {
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            #expect(attrs[.posixPermissions] as? Int == perms)
        }

        let jsonText = try String(contentsOf: jsonURL, encoding: .utf8)
        let jsonObj = try #require(try JSONSerialization.jsonObject(with: Data(jsonText.utf8)) as? [String: Any])
        #expect(jsonObj["formatVersion"] as? Int == 2)
        #expect(jsonObj["yaml"] == nil && jsonObj["overrides"] == nil)
        #expect(jsonText.contains("v2-secret"))
        #expect(!jsonText.contains("proxies:") && !jsonText.contains("测试 A"))
        #expect(try String(contentsOf: yamlURL, encoding: .utf8) == Self.sample)

        try await vault.setOverrides("mode: global", for: item.id)
        #expect(FileManager.default.fileExists(atPath: overridesURL.path))
        #expect(try FileManager.default.attributesOfItem(atPath: overridesURL.path)[.posixPermissions] as? Int == 0o600)
        #expect(try String(contentsOf: overridesURL, encoding: .utf8) == "mode: global")
        let updatedJSON = try String(contentsOf: jsonURL, encoding: .utf8)
        #expect(!updatedJSON.contains("mode: global") && !updatedJSON.contains("测试 A"))

        try await vault.setOverrides("", for: item.id)
        #expect(!FileManager.default.fileExists(atPath: overridesURL.path))
        #expect(try await vault.content(item.id).overrides.isEmpty)

        try await vault.delete(item.id)
        #expect(!FileManager.default.fileExists(atPath: jsonURL.path))
        #expect(!FileManager.default.fileExists(atPath: yamlURL.path))
        #expect(!FileManager.default.fileExists(atPath: overridesURL.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    @Test func legacyV1ProfileReadOnlyAndAtomicMigrationOnWrite() async throws {
        let root = Fixtures.directory
        defer { try? FileManager.default.removeItem(at: root) }
        let source = TestSource()
        let vault = ProfileVault(root: root, executable: Fixtures.helper, source: source)
        let link = "https://example.invalid/legacy-token"
        let seeded = try await vault.addRemote(name: "旧版订阅", address: link)
        try await vault.setOverrides("hosts:\n  legacy.test: 127.0.0.1", for: seeded.id)
        let record = try #require(try await vault.list().first(where: { $0.id == seeded.id }))
        try await vault.delete(seeded.id)

        let id = record.id
        let jsonURL = root.appendingPathComponent(id.uuidString + ".json")
        let yamlURL = root.appendingPathComponent(id.uuidString + ".yaml")
        let overridesURL = root.appendingPathComponent(id.uuidString + ".overrides.yaml")

        let recordObj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(record))
        let legacyOverrides = "hosts:\n  legacy.test: 127.0.0.1"
        let legacyDoc: [String: Any] = [
            "record": recordObj,
            "yaml": Self.sample,
            "overrides": legacyOverrides,
            "subscriptionURL": link,
            "selections": ["节点选择": "测试 A"],
            "selectedMode": "rule"
        ]
        let legacyBytes = try JSONSerialization.data(withJSONObject: legacyDoc)
        try PrivateFiles.write(legacyBytes, to: jsonURL)

        let listed = try await vault.list()
        #expect(listed.count == 1 && listed[0] == record && !listed[0].needsLink)
        let content = try await vault.content(id)
        #expect(content.yaml == Self.sample && content.overrides == legacyOverrides)
        let session = try await vault.sessionState(id)
        #expect(session.content == content && session.selections == ["节点选择": "测试 A"] && session.mode == .rule)
        #expect(try Data(contentsOf: jsonURL) == legacyBytes)
        #expect(!FileManager.default.fileExists(atPath: yamlURL.path))
        #expect(!FileManager.default.fileExists(atPath: overridesURL.path))

        try await vault.saveSelectionState(selections: ["节点选择": "测试 B"], mode: .global, for: id)

        #expect(FileManager.default.fileExists(atPath: yamlURL.path))
        #expect(FileManager.default.fileExists(atPath: overridesURL.path))
        for url in [jsonURL, yamlURL, overridesURL] {
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            #expect(attrs[.posixPermissions] as? Int == 0o600)
        }
        let migratedObj = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: jsonURL)) as? [String: Any])
        #expect(migratedObj["formatVersion"] as? Int == 2)
        #expect(migratedObj["yaml"] == nil && migratedObj["overrides"] == nil)
        #expect(migratedObj["subscriptionURL"] as? String == link)
        #expect(try String(contentsOf: yamlURL, encoding: .utf8) == Self.sample)
        #expect(try String(contentsOf: overridesURL, encoding: .utf8) == legacyOverrides)

        let afterList = try await vault.list()
        #expect(afterList.count == 1 && afterList[0] == record && !afterList[0].needsLink)
        let afterContent = try await vault.content(id)
        #expect(afterContent.yaml == Self.sample && afterContent.overrides == legacyOverrides)
        let afterSession = try await vault.sessionState(id)
        #expect(afterSession.selections == ["节点选择": "测试 B"] && afterSession.mode == .global)
    }

    @Test func selectionSavesAndListingDoNotTouchLargeYAML() async throws {
        let root = Fixtures.directory
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = ProfileVault(root: root, executable: Fixtures.helper, source: TestSource())
        let padding = String(repeating: "# " + String(repeating: "x", count: 100) + "\n", count: 21_000)
        let largeYAML = Self.sample + "\n" + padding
        #expect(largeYAML.utf8.count > 2 * 1024 * 1024)

        let item = try await vault.addLocal(name: "大订阅", yaml: largeYAML)
        let jsonURL = root.appendingPathComponent(item.id.uuidString + ".json")
        let yamlURL = root.appendingPathComponent(item.id.uuidString + ".yaml")

        var beforeStat = stat()
        #expect(stat(yamlURL.path, &beforeStat) == 0)

        try await vault.saveSelectionState(selections: ["节点选择": "测试 B"], mode: .global, for: item.id)
        let listed = try await vault.list()
        #expect(listed.map(\.id) == [item.id])

        var afterStat = stat()
        #expect(stat(yamlURL.path, &afterStat) == 0)
        #expect(beforeStat.st_ino == afterStat.st_ino)
        #expect(beforeStat.st_mtimespec.tv_sec == afterStat.st_mtimespec.tv_sec)
        #expect(beforeStat.st_mtimespec.tv_nsec == afterStat.st_mtimespec.tv_nsec)

        let jsonSize = try Data(contentsOf: jsonURL).count
        #expect(jsonSize < 4096)
        #expect(try await vault.content(item.id).yaml == largeYAML)
        let state = try await vault.sessionState(item.id)
        #expect(state.selections == ["节点选择": "测试 B"] && state.mode == .global)
    }

    @Test func profileVaultMetadataSplitBenchmark() async throws {
        let root = Fixtures.directory
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = ProfileVault(root: root, executable: Fixtures.helper, source: TestSource())
        let padding = String(repeating: "# " + String(repeating: "a", count: 100) + "\n", count: 20_500)
        let twoMiBYAML = Self.sample + "\n" + padding
        #expect(twoMiBYAML.utf8.count >= 2 * 1024 * 1024)

        var ids: [UUID] = []
        var initialStats: [UUID: stat] = [:]
        for i in 0..<5 {
            let record = try await vault.addLocal(name: "基准订阅 \(i + 1)", yaml: twoMiBYAML)
            ids.append(record.id)
            var st = stat()
            let yamlURL = root.appendingPathComponent(record.id.uuidString + ".yaml")
            #expect(stat(yamlURL.path, &st) == 0)
            initialStats[record.id] = st
        }

        var totalBytesWritten = 0
        let saveStart = ContinuousClock.now
        for i in 0..<20 {
            let id = ids[i % ids.count]
            let mode: RouteMode = i.isMultiple(of: 2) ? .global : .rule
            try await vault.saveSelectionState(selections: ["节点选择": i.isMultiple(of: 2) ? "测试 A" : "测试 B"],
                                               mode: mode, for: id)
            let jsonSize = try Data(contentsOf: root.appendingPathComponent(id.uuidString + ".json")).count
            #expect(jsonSize < 4096)
            totalBytesWritten += jsonSize
        }
        let saveElapsed = ContinuousClock.now - saveStart

        let listStart = ContinuousClock.now
        for _ in 0..<20 {
            let records = try await vault.list()
            #expect(records.count == 5)
        }
        let listElapsed = ContinuousClock.now - listStart

        for id in ids {
            let yamlURL = root.appendingPathComponent(id.uuidString + ".yaml")
            var st = stat()
            #expect(stat(yamlURL.path, &st) == 0)
            let before = try #require(initialStats[id])
            #expect(before.st_ino == st.st_ino)
            #expect(before.st_mtimespec.tv_sec == st.st_mtimespec.tv_sec)
            #expect(before.st_mtimespec.tv_nsec == st.st_mtimespec.tv_nsec)
        }
        #expect(totalBytesWritten < 20 * 4096)
        print("[ProfileVault Benchmark] 5x2MiB profiles: 20x saveSelectionState=\(saveElapsed) (\(totalBytesWritten) B written), 20x list=\(listElapsed)")
    }
}
