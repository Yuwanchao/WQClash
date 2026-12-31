import Darwin
import Foundation
import Network
import Testing
import Yams
@testable import MeridianCore

private actor SimulatedRemoteSource: SubscriptionSource {
    var payload: String
    var header: String?
    private(set) var downloads = 0

    init(payload: String, header: String? = nil) {
        self.payload = payload
        self.header = header
    }

    func update(payload: String, header: String?) {
        self.payload = payload
        self.header = header
    }

    func download(_ url: URL) async throws -> RemoteDocument {
        downloads += 1
        return RemoteDocument(yaml: payload, info: header)
    }
}

@Suite(.serialized)
struct UserSimulationTests {
    // Round 1: SSRF & private/loopback host rejection on subscriptions and HTTP providers
    @Test func round01_ssrfAndPrivateAddressesRejectedEverywhere() throws {
        let blocked = [
            "https://localhost/sub",
            "https://sub.localhost/clash.yaml",
            "https://nas.local/clash.yaml",
            "https://127.0.0.1/sub",
            "https://10.0.0.1/sub",
            "https://172.16.5.4/sub",
            "https://172.31.255.1/sub",
            "https://192.168.1.1/sub",
            "https://169.254.169.254/latest/meta-data",
            "https://100.64.0.1/sub",
            "https://0.0.0.0/sub",
            "https://[::1]/sub",
            "https://[fe80::1]/sub",
            "https://[fc00::1]/sub",
            "https://[::ffff:127.0.0.1]/sub",
            "https://user:secret@example.com/sub"
        ]
        for url in blocked {
            #expect(throws: MeridianError.invalidURL, "Expected invalidURL for \(url)") {
                _ = try SecureSubscriptionSource.parse(url)
            }
        }
        #expect(try SecureSubscriptionSource.parse("https://172.32.0.1/sub").host == "172.32.0.1")

        let ssrfProvider = ProfileContent(yaml: """
        proxy-providers:
          internal:
            type: http
            url: https://127.0.0.1/providers.yaml
        """)
        #expect(throws: MeridianError.unsupportedProfile) {
            _ = try ConfigBuilder.count(ssrfProvider)
        }
    }

    // Round 2: Base64-encoded Clash YAML decoding, URI list rejection & fast profile-name validation
    @Test func round02_base64SubscriptionAndFastNameValidation() async throws {
        let root = Fixtures.directory
        defer { try? FileManager.default.removeItem(at: root) }
        let rawYAML = "\u{feff}" + ProfileTests.sample
        let encoded = Data(rawYAML.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let source = SimulatedRemoteSource(payload: "  \n" + encoded + "\n ")
        let vault = ProfileVault(root: root, executable: Fixtures.helper, source: source)

        // Pasting a URL into the optional name field fails before downloading
        await #expect(throws: MeridianError.invalidProfileName) {
            _ = try await vault.addRemote(name: "https://accidentally-pasted.example/sub", address: "https://example.test/sub")
        }
        #expect(await source.downloads == 0)

        let imported = try await vault.addRemote(name: "Base64 机场", address: "https://example.test/sub")
        #expect(imported.count == 2 && imported.name == "Base64 机场")

        // Raw or Base64 proxy URI lists report a specific actionable error
        let uriList = Data("vless://uuid@example.com:443#HK01\ntrojan://pw@example.com:443#JP01".utf8).base64EncodedString()
        await source.update(payload: uriList, header: nil)
        await #expect(throws: MeridianError.uriSubscription) {
            _ = try await vault.addRemote(name: "URI 订阅", address: "https://example.test/uri")
        }
    }

    // Round 3: YAML `<<: *anchor` merge keys & path-injection prevention
    @Test func round03_yamlMergeAnchorsFlattenedAndPathBypassBlocked() throws {
        let anchored = ProfileContent(yaml: """
        p: &base
          type: http
          interval: 3600
        proxy-providers:
          hk-pool:
            <<: *base
            url: https://cdn.example.test/hk.yaml
        proxies:
          - { name: 香港 01, type: http, server: 127.0.0.1, port: 43801 }
        """)
        let built = try ConfigBuilder.build(profile: anchored, mixedPort: 7907, controller: 55100, secret: "sec")
        let composed = try #require(try Yams.compose(yaml: built))
        #expect(composed["proxy-providers"]?["hk-pool"]?["type"]?.string == "http")
        #expect(composed["proxy-providers"]?["hk-pool"]?["path"]?.string == "./providers/proxy-providers-0.yaml")
        #expect(composed["proxy-providers"]?["hk-pool"]?["<<"] == nil)

        // Inline provider attempting to smuggle `path` via `<<:` must be blocked
        let smuggled = ProfileContent(yaml: """
        sneaky: &sneaky
          path: /etc/hosts
        proxy-providers:
          evil:
            type: inline
            <<: *sneaky
            payload:
              - { name: A, type: http, server: 127.0.0.1, port: 43801 }
        """)
        #expect(throws: MeridianError.unsupportedProfile) {
            _ = try ConfigBuilder.count(smuggled)
        }
    }

    // Round 4: YAML alias bomb ("Billion Laughs") & deep nesting guard
    @Test func round04_yamlAliasBombAndDeepNestingBlockedQuickly() {
        var bomb = "a0: &a0 [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]\n"
        for i in 1...18 {
            bomb += "a\(i): &a\(i) [*a\(i-1), *a\(i-1), *a\(i-1), *a\(i-1)]\n"
        }
        bomb += "proxies:\n  - { name: A, type: http, server: 127.0.0.1, port: 8080 }\nrules: *a18\n"
        #expect(throws: MeridianError.oversized) {
            _ = try ConfigBuilder.build(profile: .init(yaml: bomb), mixedPort: 7907, controller: 55101, secret: "s")
        }

        let deep = String(repeating: "a: {", count: 55) + "x: 1" + String(repeating: "}", count: 55)
        #expect(throws: MeridianError.invalidOverride) {
            try ConfigBuilder.checkOverride(deep)
        }
    }

    // Round 5: Quota float headers, ms timestamps & clearing stale quota on refresh
    @Test func round05_quotaFloatHeadersAndStaleReset() async throws {
        let root = Fixtures.directory
        defer { try? FileManager.default.removeItem(at: root) }
        let source = SimulatedRemoteSource(
            payload: ProfileTests.sample,
            header: "upload=1073741824.0; download=2147483648.8, total=10737418240.0; expire=2000000000000"
        )
        let vault = ProfileVault(root: root, executable: Fixtures.helper, source: source)
        let record = try await vault.addRemote(name: "配额测试", address: "https://example.test/q")
        let quota = try #require(record.quota)
        #expect(abs(quota.0 - 3.0) < 0.01 && abs(quota.1 - 10.0) < 0.01)
        #expect(record.expires == Date(timeIntervalSince1970: 2_000_000_000))

        // Refreshing when provider removes quota headers must clear old stale values
        await source.update(payload: ProfileTests.sample, header: nil)
        try await vault.refresh(record.id)
        let refreshed = try #require(try await vault.list().first)
        #expect(refreshed.quota == nil && refreshed.expires == nil)
    }

    // Round 6: UTF-8 BOM comment-only overrides & Unicode YAML serialization
    @Test func round06_bomCommentOverrideAndUnicodeOutput() async throws {
        try ConfigBuilder.checkOverride("\u{feff}# 仅注释覆写\n  # 第二行\n")
        #expect(!ConfigBuilder.hasEffectiveOverrides("\u{feff}# 仅注释覆写\n"))
        #expect(ConfigBuilder.hasEffectiveOverrides("\u{feff}mode: global\n"))

        let built = try ConfigBuilder.build(profile: .init(yaml: ProfileTests.sample),
                                            mixedPort: 7907, controller: 55102, secret: "s")
        #expect(built.contains("测试 A") && !built.contains("\\u"))
    }

    // Round 7: Per-profile node & outbound mode persistence across restart and refresh (real Mihomo)
    @Test func round07_perProfileSelectionsAndModePersistAcrossRestartAndRefresh() async throws {
        let root = Fixtures.directory
        defer { try? FileManager.default.removeItem(at: root) }
        let initialYAML = """
        proxies:
          - { name: 默认首节点, type: http, server: 127.0.0.1, port: 43801 }
          - { name: 日本东京 01, type: http, server: 127.0.0.1, port: 43802 }
          - { name: 美国圣何塞 01, type: http, server: 127.0.0.1, port: 43803 }
        proxy-groups:
          - { name: 节点选择, type: select, proxies: [默认首节点, 日本东京 01, 美国圣何塞 01] }
          - { name: AI 服务, type: select, proxies: [节点选择, 美国圣何塞 01, 日本东京 01] }
        rules:
          - MATCH,节点选择
        """
        let source = SimulatedRemoteSource(payload: initialYAML)
        let vault = ProfileVault(root: root.appendingPathComponent("Profiles"), executable: Fixtures.helper, source: source)
        let profile = try await vault.addRemote(name: "持久化订阅", address: "https://example.test/persist")

        let port = try LocalEndpoint.freePort()
        let manager = CoreManager(root: root, executable: Fixtures.helper, port: port)
        do {
            let firstState = try await vault.sessionState(profile.id)
            let live1 = try await manager.start(profile: firstState.content, mode: firstState.mode)
            _ = try await live1.client.select(node: "日本东京 01", group: "节点选择")
            let afterSelect = try await live1.client.select(node: "美国圣何塞 01", group: "AI 服务")
            let newMode = try await live1.client.setMode(.global)
            try await vault.saveSelectionState(selections: afterSelect.directSelections, mode: newMode, for: profile.id)
            await manager.stop()

            // Refresh removes "美国圣何塞 01" while keeping "日本东京 01"
            let updatedYAML = """
            proxies:
              - { name: 默认首节点, type: http, server: 127.0.0.1, port: 43801 }
              - { name: 日本东京 01, type: http, server: 127.0.0.1, port: 43802 }
            proxy-groups:
              - { name: 节点选择, type: select, proxies: [默认首节点, 日本东京 01] }
              - { name: AI 服务, type: select, proxies: [节点选择, 日本东京 01] }
            rules:
              - MATCH,节点选择
            """
            await source.update(payload: updatedYAML, header: nil)
            try await vault.refresh(profile.id)

            let restoredState = try await vault.sessionState(profile.id)
            #expect(restoredState.mode == .global)
            let live2 = try await manager.start(profile: restoredState.content, mode: restoredState.mode)
            await live2.client.restoreSelections(restoredState.selections)
            let config2 = try await live2.client.configuration()
            let graph2 = try await live2.client.catalogue()
            #expect(config2.mode == .global)
            #expect(graph2.selected(in: "节点选择") == "日本东京 01")
            // "AI 服务" gracefully fell back to "节点选择" -> "日本东京 01" since "美国圣何塞 01" was removed
            #expect(graph2.selected(in: "AI 服务") == "日本东京 01")
            await manager.stop()
        } catch {
            await manager.stop()
            throw error
        }
    }

    // Round 8: Informational fake nodes & URL domain TLDs never plot bogus map cities
    @Test func round08_informationalNodesExcludedFromGeographyAndRetry() {
        let fakes = [
            "剩余流量：88.5 GB",
            "套餐到期：2027-12-31",
            "距离下次重置剩余：14 天",
            "官网：https://hk.airport.example",
            "最新网址：https://jp.portal.example"
        ]
        for title in fakes {
            let n = FlightNode.live(title, type: "Vless", latency: 35)
            #expect(n.isInformational, "\(title) should be informational")
            #expect(n.place == nil && n.location == nil, "\(title) must not plot on map")
            #expect(!n.needsExitRetry && n.placeSummary == "订阅信息")
        }
        #expect(FlightNode.live("剩余流量：88.5", type: "SS", latency: nil).displayTitle == "剩余流量：88.5")
    }

    // Round 9: Smart Pick billing multiplier protection & zero bias toward old slow probed node
    @Test func round09_smartPickSkipsHighMultipliersAndFakeNodes() {
        let infoNode = FlightNode.live("剩余流量：120 GB", type: "Vless", latency: 8)
        let expensive = FlightNode.live("🇭🇰 香港 IEPL 专线 x5", type: "Vless", latency: 18)
        var slowProbedUS = FlightNode.live("🇺🇸 美国 洛杉矶 01", type: "Vless", latency: 185)
        slowProbedUS.quality = Quality(ip: "198.51.100.8", score: 95, checkedAt: .now)
        let fastUnprobedJP = FlightNode.live("🇯🇵 日本 东京 01", type: "Hysteria2", latency: 40)
        let normalRateHK = FlightNode.live("🇭🇰 香港 家宽 · 1.5x", type: "Trojan", latency: 46)
        let x86Node = FlightNode.live("🇩🇪 德国 x86 专线", type: "Vless", latency: 160)

        #expect(expensive.rateMultiplier == 5.0 && expensive.multiplierBadge == "5x")
        #expect(normalRateHK.rateMultiplier == 1.5 && normalRateHK.multiplierBadge == "1.5x")
        #expect(x86Node.rateMultiplier == nil && x86Node.multiplierBadge == nil)

        let picked = FlightNode.best(in: [infoNode, expensive, slowProbedUS, fastUnprobedJP, normalRateHK], region: .all)
        #expect(picked?.id == fastUnprobedJP.id)

        // If ONLY high-multiplier nodes exist in a region, fallback still works
        let fallbackOnly = FlightNode.best(in: [infoNode, expensive], region: .hk)
        #expect(fallbackOnly?.id == expensive.id)
    }

    // Round 10: Exact-title `#1 / #2` numbering & pool consistency
    @Test func round10_exactTitleDisambiguationWithoutBogusSuffixes() {
        let distinctA = FlightNode.live("🇺🇸 美国圣何塞 · 专线 A", type: "Vless", latency: 120)
        let distinctB = FlightNode.live("🇺🇸 美国圣何塞 · 专线 B", type: "Vless", latency: 125)
        let dup1 = FlightNode.live("🇺🇸 美国圣何塞 · 家宽 · 192.1", type: "Vless", latency: 130)
        let dup2 = FlightNode.live("🇺🇸 美国圣何塞 · 家宽 · 192.2", type: "Vless", latency: 132)
        let pool = [distinctA, distinctB, dup1, dup2]

        let rows = RouteSelection.choices(members: pool, selectedID: dup2.id, in: pool)
        #expect(rows[0].ordinal == nil && rows[0].label == "美国圣何塞 · 专线 A")
        #expect(rows[1].ordinal == nil && rows[1].label == "美国圣何塞 · 专线 B")
        #expect(rows[2].ordinal == 1 && rows[2].label == "美国圣何塞 · 家宽 #1")
        #expect(rows[3].ordinal == 2 && rows[3].label == "美国圣何塞 · 家宽 #2")

        // Subset popover (e.g. edge routes containing only dup2) still shows #2 matching FlightStrip
        let subset = RouteSelection.choices(members: [dup2], selectedID: dup2.id, in: pool)
        #expect("🇺🇸 " + (subset.first?.label ?? "") == RouteSelection.stripLabel(for: dup2, in: pool, compact: false))
    }

    // Round 11: Chinese polyphones (`重庆`, `长沙`, `厦门`) & 500-node search throughput
    @Test func round11_polyphonePinyinAndLargeNodeSearchSpeed() {
        let nodes = (1...500).map { FlightNode.live("🇯🇵 日本东京专线 \(String(format: "%03d", $0))", type: "Hysteria2", latency: $0) } + [
            FlightNode.live("🇨🇳 重庆 BGP 入口", type: "Vless", latency: 22),
            FlightNode.live("🇨🇳 长沙 移动入口", type: "Vless", latency: 25),
            FlightNode.live("🇨🇳 厦门 电信入口", type: "Trojan", latency: 28)
        ]
        let index = NodeSearchIndex()
        var filter = NodeFilter()
        for (q, expected) in [("chongqing", "重庆 BGP 入口"), ("cq bgp", "重庆 BGP 入口"),
                              ("changsha", "长沙 移动入口"), ("cs", "长沙 移动入口"),
                              ("xiamen", "厦门 电信入口"), ("xm trojan", "厦门 电信入口")] {
            filter.query = q
            let matched = filter.results(in: nodes, favorites: [], index: index)
            #expect(matched.contains { $0.displayTitle == expected }, "Query \(q) should match \(expected)")
        }
        let start = ContinuousClock.now
        for q in ["rbdj 250", "hy2 499", "jp 001", "dongjing 128"] {
            filter.query = q
            #expect(filter.results(in: nodes, favorites: [], index: index).count == 1)
        }
        #expect(ContinuousClock.now - start < .seconds(1))
    }

    // Round 12: Direct controller bypass & concurrent ping without starving REST calls (real Mihomo)
    @Test func round12_concurrentPingNeverStarvesControllerREST() async throws {
        let root = Fixtures.directory
        defer { try? FileManager.default.removeItem(at: root) }
        let lab = try await HTTPFixture.start()
        defer { lab.stop() }
        let proxies = (1...18).map { i in
            "  - { name: 节点-\(i), type: http, server: 127.0.0.1, port: \(i <= 6 ? Int(lab.port) : 1) }"
        }.joined(separator: "\n")
        let profile = ProfileContent(yaml: "proxies:\n" + proxies)
        let port = try LocalEndpoint.freePort()
        let manager = CoreManager(root: root, executable: Fixtures.helper, port: port)
        do {
            let live = try await manager.start(profile: profile)
            let target = try #require(URL(string: "http://127.0.0.1:\(lab.port)/check"))
            let names = (1...18).map { "节点-\($0)" }
            async let pinging = live.client.ping(nodes: names, target: target)
            try await Task.sleep(for: .milliseconds(40))
            for _ in 0..<5 {
                let v = try await live.client.version()
                #expect(!v.isEmpty)
                let cfg = try await live.client.configuration()
                #expect(cfg.mixedPort == port)
            }
            let delays = await pinging
            #expect(delays.count == 6)
            await manager.stop()
        } catch {
            await manager.stop()
            throw error
        }
    }

    // Round 13: Rapid CoreManager start/stop reentrancy & stale runtime directory sweep (real Mihomo)
    @Test func round13_rapidConcurrentStopAndRestartNeverThrowsAnotherInstance() async throws {
        let root = Fixtures.directory
        defer { try? FileManager.default.removeItem(at: root) }
        try PrivateFiles.directory(root)
        let orphanDir = root.appendingPathComponent("runtime-stale-orphan")
        try PrivateFiles.directory(orphanDir)
        let port = try LocalEndpoint.freePort()
        let manager = CoreManager(root: root, executable: Fixtures.helper, port: port)
        let profile = ProfileContent(yaml: ProfileTests.sample)

        for _ in 0..<4 {
            let live = try await manager.start(profile: profile)
            #expect(!FileManager.default.fileExists(atPath: orphanDir.path))
            #expect(live.port == port)
            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<3 { group.addTask { await manager.stop() } }
            }
            #expect(await !manager.isRunning)
        }
        try LocalEndpoint.available(port)
    }

    // Round 14: Live connections `closeAllConnections` & `FlowReducer` rulePayload + totalBytes (real Mihomo)
    @Test func round14_closeAllConnectionsAndFlowTelemetryAccuracy() async throws {
        let root = Fixtures.directory
        defer { try? FileManager.default.removeItem(at: root) }
        let lab = try await HTTPFixture.start()
        defer { lab.stop() }
        let port = try LocalEndpoint.freePort()
        let manager = CoreManager(root: root, executable: Fixtures.helper, port: port)
        let profile = ProfileContent(yaml: """
        proxies:
          - { name: 主力专线, type: http, server: 127.0.0.1, port: \(lab.port) }
        rules:
          - IP-CIDR,127.0.0.0/8,主力专线,no-resolve
          - MATCH,主力专线
        """)
        do {
            let live = try await manager.start(profile: profile)
            let t1 = Task { try await HTTPFixture.transfer(mixed: port, destination: lab.port, rounds: 20) }
            let t2 = Task { try await HTTPFixture.transfer(mixed: port, destination: lab.port, rounds: 20) }
            defer { t1.cancel(); t2.cancel() }

            let baseline = try await live.client.connections()

            let activeFlows = try await Fixtures.limit(seconds: 6) {
                var reducer = FlowReducer()
                _ = reducer.update(baseline, at: Date(timeIntervalSince1970: 100))
                while true {
                    try await Task.sleep(for: .milliseconds(180))
                    let snap = try await live.client.connections()
                    let rows = reducer.update(snap, at: Date(timeIntervalSince1970: 101))
                    if rows.count >= 2, rows.contains(where: { $0.totalBytes > 0 && $0.speed > 0 }) {
                        return rows
                    }
                }
            }
            #expect(activeFlows.contains { $0.rule.contains("127.0.0.0/8") || $0.rule.contains("MATCH") })
            #expect(activeFlows.first?.matches("TCP") == true)

            try await live.client.closeAllConnections()
            _ = try? await t1.value
            _ = try? await t2.value
            try await Task.sleep(for: .milliseconds(120))
            #expect(try await live.client.connections().count == 0)
            await manager.stop()
        } catch {
            await manager.stop()
            throw error
        }
    }

    // Round 15: `ExitProbe.close()` & media geo-block redirect accuracy
    @Test func round15_mediaGeoBlockRedirectsAndExitProbeClose() throws {
        let probe = try ExitProbe(port: 7907, allowRedirects: true)
        probe.close()

        #expect(ExitProbe.evaluate(.claude, status: 200, body: "<html>ok</html>",
                                   location: "https://www.anthropic.com/supported-countries").status == .restricted)
        #expect(ExitProbe.evaluate(.gemini, status: 200, body: "<html>help</html>",
                                   location: "https://support.google.com/gemini/answer/13575153").status == .restricted)
        #expect(ExitProbe.evaluate(.disney, status: 200, body: "<html>preview</html>",
                                   location: "https://preview.disneyplus.com/unavailable").status == .restricted)
        #expect(ExitProbe.evaluate(.netflix, status: 404, body: "Not Found",
                                   location: "https://www.netflix.com/title/80018499").status == .restricted)
        #expect(ExitProbe.evaluate(.claude, status: 200, body: "<html>Claude</html>",
                                   location: "https://claude.ai/login").status == .inconclusive)
        #expect(ExitProbe.evaluate(.gemini, status: 200,
                                   body: #"<html><a href="https://support.google.com/gemini?p=privacy_notice">Help</a></html>"#,
                                   location: "https://gemini.google.com/").status == .available)
        #expect(ExitProbe.evaluate(.disney, status: 200,
                                   body: #"<html><script>const routes=["/home","/unavailable"];</script></html>"#,
                                   location: "https://www.disneyplus.com/").status == .available)
    }

    // Round 16: `RuleEngine` IPv4/IPv6 CIDR & leading-dot `DOMAIN-SUFFIX`
    @Test func round16_ruleEngineMatchesCIDRAndLeadingDotSuffixes() {
        let policies = [
            Policy(0, "DOMAIN-SUFFIX", ".openai.com / .claude.ai", "AI 服务"),
            Policy(1, "IP-CIDR", "192.168.0.0/16 / 10.0.0.0/8", "DIRECT"),
            Policy(2, "IP-CIDR6", "2606:4700::/32", "流媒体"),
            Policy(3, "MATCH", "默认兜底流量", "节点选择")
        ]
        #expect(RuleEngine.match("api.openai.com", policies: policies)?.policy.target == "AI 服务")
        #expect(RuleEngine.match("openai.com", policies: policies)?.policy.target == "AI 服务")
        let lan = RuleEngine.match("192.168.31.88", policies: policies)
        #expect(lan?.policy.target == "DIRECT" && lan?.approximate == false)
        let v6 = RuleEngine.match("2606:4700:4700::1111", policies: policies)
        #expect(v6?.policy.target == "流媒体" && v6?.approximate == false)
        let fallback = RuleEngine.match("github.com", policies: policies)
        #expect(fallback?.policy.target == "节点选择" && fallback?.approximate == true)
    }

    // Round 17: Binary-aligned `TrafficCurve.ceiling` Y-axis scaling
    @Test func round17_trafficCeilingUsesCleanBinarySteps() {
        let mb = 1_048_576.0
        let c1 = TrafficCurve.ceiling(2.1 * mb, demo: false)
        #expect(c1 == 2.5 * mb && (c1 / 2) / mb == 1.25)
        let c2 = TrafficCurve.ceiling(12.0 * mb, demo: false)
        #expect(c2 == 15.0 * mb && (c2 / 2) / mb == 7.5)
        let c3 = TrafficCurve.ceiling(80.0 * 1024, demo: false)
        #expect(c3 == 80.0 * 1024 && (c3 / 2) / 1024 == 40.0)
    }

    // Round 18: `PortInspector` Meridian protection, Clash Verge alpha/sidecar recognition & bounded subprocess timeout
    @Test func round18_clashVergeRecognitionProtectionAndSubprocessTimeout() {
        let meridianHelper = ProcessIdentity(pid: 88888, parent: 1, uid: 0, started: 1000,
                                             executable: "/Applications/Meridian.app/Contents/Helpers/mihomo")
        #expect(meridianHelper.protection != nil)

        let sidecarService = ProcessIdentity(pid: 500, parent: 1, uid: geteuid(), started: 900,
                                             executable: "/Applications/Clash Verge.app/Contents/MacOS/clash-verge")
        let sidecarCore = ProcessIdentity(pid: 501, parent: 500, uid: geteuid(), started: 905,
                                          executable: "/Applications/Clash Verge.app/Contents/MacOS/verge-mihomo-alpha")
        #expect(PortOwner.clashApplication(core: sidecarCore, service: sidecarService) == "io.github.clash-verge-rev.clash-verge-rev")
        #expect(sidecarCore.protection == nil)

        let start = ContinuousClock.now
        let timedOut = PortInspector.output("/bin/sleep", ["5"], timeout: 0.2)
        #expect(timedOut == nil && ContinuousClock.now - start < .seconds(2))
    }

    // Round 19: Full-day isolated SystemProxy simulation (Wi-Fi drop, Hotspot switch, restore 7897 & clean-baseline auto-recover)
    @Test func round19_isolatedSystemProxyFullDayResilienceWithoutTouchingHost() async throws {
        final class MockNet: @unchecked Sendable {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("MeridianSim-" + UUID().uuidString)
            var primary: String? = "wifi-0"
            var stored: [String: Any]
            var applied: [String: Any]?
            var watcherAlive = false
            init(initial: [String: Any]) {
                stored = initial
                applied = initial
            }
            deinit { try? FileManager.default.removeItem(at: root) }
        }
        let vergeBaseline: [String: Any] = [
            "HTTPEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPPort": 7897,
            "HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": 7897,
            "SOCKSEnable": 1, "SOCKSProxy": "127.0.0.1", "SOCKSPort": 7897,
            "ProxyAutoConfigEnable": 0
        ]
        let net = MockNet(initial: vergeBaseline)
        let env = ProxyEnvironment(
            primary: { net.primary },
            applied: { net.applied },
            configured: { id in id == "wifi-0" ? net.stored : [:] },
            edit: { _, _, transform in
                let next = try transform(net.stored)
                net.stored = next
                net.applied = next
            },
            watch: { _ in
                net.watcherAlive = true
                return ProxyWatch(running: { net.watcherAlive }, close: { net.watcherAlive = false })
            }
        )
        let proxy = SystemProxy(root: net.root, environment: env)
        let on = try await proxy.enable(port: 7907) {}
        #expect(on.connected && on.managed && net.stored["HTTPSPort"] as? Int == 7907)

        // Wi-Fi drops temporarily -> lease preserved
        net.primary = nil
        let noNet = await proxy.observe()
        #expect(noNet.managed && !noNet.connected && noNet.interruption == .noNetwork)

        // Joins iPhone Hotspot -> lease paused on original Wi-Fi
        net.primary = "hotspot-1"
        let diffNet = await proxy.observe()
        #expect(diffNet.managed && diffNet.interruption == .differentNetwork)

        // Returns to Wi-Fi -> seamlessly connected again
        net.primary = "wifi-0"
        let back = await proxy.observe()
        #expect(back.connected && back.interruption == nil)

        // User disables Meridian System Proxy -> restores exact 127.0.0.1:7897 Clash Verge baseline
        try await proxy.disable()
        #expect((net.stored as NSDictionary).isEqual(to: vergeBaseline))
        #expect(!net.watcherAlive)

        // Clean baseline (no prior proxy) -> external wipe triggers one-shot auto-recovery after 3 confirmations
        let cleared: [String: Any] = [
            "HTTPEnable": 0, "HTTPProxy": "", "HTTPPort": 0,
            "HTTPSEnable": 0, "HTTPSProxy": "", "HTTPSPort": 0,
            "SOCKSEnable": 0, "SOCKSProxy": "", "SOCKSPort": 0,
            "ProxyAutoConfigEnable": 0
        ]
        net.stored = cleared
        net.applied = cleared
        _ = try await proxy.enable(port: 7907) {}
        net.stored = cleared
        net.applied = cleared
        _ = await proxy.observe {}
        _ = await proxy.observe {}
        let recovered = await proxy.observe {}
        #expect(recovered.connected && recovered.autoRecovered)
        try await proxy.disable()
        #expect((net.stored as NSDictionary).isEqual(to: cleared))
    }

    // Round 20: Trans-polar GreatCircle & all-15-origins Mercator bounds + lens raster key stability
    @Test func round20_allOriginsTransPolarArcsAndLensRasterStability() {
        let targets = [
            GeoCoord(40.71, -74.01), // New York
            GeoCoord(45.50, -73.57), // Montreal
            GeoCoord(51.51, -0.13),  // London
            GeoCoord(-23.55, -46.63),// Sao Paulo
            GeoCoord(-33.87, 151.21) // Sydney
        ]
        for origin in OriginCity.presets {
            let e1 = MercatorViewport.Extent(origin: origin)
            #expect(e1.rasterExtent(rings: false) == MercatorViewport.Extent(origin: .shanghai).rasterExtent(rings: false))
            for target in targets {
                let extent = MercatorViewport.Extent(flyingTo: [target], origin: origin)
                for height in [280.0, 354.0, 490.0] {
                    let view = MercatorViewport(size: CGSize(width: 960, height: height), extent: extent)
                    let span = abs(abs(target.lon - origin.coord.lon) - 180)
                    let steps = (span < 34 && target.lat * origin.coord.lat > 0) ? 192 : 72
                    let points = GreatCircle(from: origin.coord, to: target, steps: steps).points.map(view.project)
                    #expect(points.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.y > 50 && $0.y < height - 54 })
                }
            }
        }
    }

    // Round 21: Public IPv4 subscription URL, `#fragment` sanitization, proxy/TUN metric safety & binding link to local profile
    @Test func round21_publicIPSubscriptionFragmentSanitizationAndLocalLinkUpgrade() async throws {
        let root = Fixtures.directory
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(SecureSubscriptionSource.isLoopbackOrLinkLocal("127.0.0.1"))
        #expect(SecureSubscriptionSource.isLoopbackOrLinkLocal("169.254.169.254"))
        #expect(!SecureSubscriptionSource.isLoopbackOrLinkLocal("8.136.105.197"))
        #expect(!SecureSubscriptionSource.isLoopbackOrLinkLocal("198.18.0.5"))
        #expect(!SecureSubscriptionSource.isLoopbackOrLinkLocal("fc00::1234"))

        let source = SimulatedRemoteSource(
            payload: ProfileTests.sample,
            header: "upload=0; download=5368709120; total=107374182400; expire=2000000000"
        )
        let vault = ProfileVault(root: root, executable: Fixtures.helper, source: source)

        // Public IPv4 HTTPS link with `#机场名称` fragment and zero-width characters imports cleanly
        let imported = try await vault.addRemote(
            name: "",
            address: "\u{200B}https://8.136.105.197/subscriptions/testToken123#%E4%B8%BB%E5%8A%9B%E6%9C%BA%E5%9C%BA\u{FEFF}"
        )
        #expect(imported.name == "主力机场" && imported.remote && !imported.needsLink)

        // A local YAML profile can bind an HTTPS subscription URL and become updatable
        let local = try await vault.addLocal(name: "离线导入", yaml: ProfileTests.sample)
        #expect(!local.remote)
        try await vault.refresh(local.id, address: "https://8.136.105.197/subscriptions/boundToken456#备用")
        let upgraded = try #require(try await vault.list().first(where: { $0.id == local.id }))
        #expect(upgraded.remote && !upgraded.needsLink && upgraded.quota != nil)
        try await vault.refresh(local.id)
        #expect(await source.downloads == 3)
    }

    // Round 22: 6 parallel `ExitChannel` lanes & live `pingStream` callbacks without touching active group (real Mihomo)
    @Test func round22_parallelExitLanesAndStreamingPingSpeedup() async throws {
        let root = Fixtures.directory
        defer { try? FileManager.default.removeItem(at: root) }
        let lab = try await HTTPFixture.start()
        defer { lab.stop() }
        let proxies = (1...12).map { i in
            "  - { name: 线路-\(i), type: http, server: 127.0.0.1, port: \(i <= 8 ? Int(lab.port) : 1) }"
        }.joined(separator: "\n")
        let profile = ProfileContent(yaml: "proxies:\n" + proxies)
        let port = try LocalEndpoint.freePort()
        let manager = CoreManager(root: root, executable: Fixtures.helper, port: port)
        do {
            let live = try await manager.start(profile: profile)
            #expect(live.exitLaneCount == 6)
            let target = try #require(URL(string: "http://127.0.0.1:\(lab.port)/check"))
            let streamed = LockedBox<[String: Int?]>([:])
            await live.client.pingStream(
                nodes: (1...12).map { "线路-\($0)" },
                target: target,
                timeoutMs: 1200,
                concurrency: 32
            ) { name, ms in
                streamed.withLock { $0[name] = ms }
            }
            let finalMap = streamed.withLock { $0 }
            #expect(finalMap.count == 12)
            #expect(finalMap.values.compactMap { $0 }.count == 8)

            // Simultaneously pin all 6 private exit channels to 6 distinct nodes and verify isolation
            let url = try #require(URL(string: "http://exit-probe.invalid/only-via-our-loopback-responder"))
            try await withThrowingTaskGroup(of: Int.self) { group in
                for slot in 0..<6 {
                    let nodeName = "线路-\(slot + 1)"
                    group.addTask {
                        let probe = try await live.client.pinExit(nodeName, slot: slot)
                        let status = try await probe.request(url, timeout: 3).1.statusCode
                        try await live.client.verifyExit(nodeName, slot: slot)
                        return status
                    }
                }
                for try await code in group {
                    #expect(code == 204)
                }
            }
            #expect(try await live.client.catalogue().selected(in: "节点选择") == "线路-1")
            await manager.stop()
        } catch {
            await manager.stop()
            throw error
        }
    }

    @Test func round23_nodeTitleAndFlowChainSanitizeTofuAndTrailingIPs() {
        #expect(FlightNode.live("🇯🇵 日本大阪 · GCP HY2 · 34.97", type: "hysteria2", latency: 132).displayTitle == "日本大阪 · GCP HY2")
        #expect(FlightNode.live("🇹🇼 ⚡ 台湾彰化 · GCP HY2 · 34.81", type: "hysteria2", latency: 215).displayTitle == "台湾彰化 · GCP HY2")
        #expect(FlightNode.live("🇸🇬 新加坡 · 极速 · 96.126 [虾]", type: "vless", latency: 166).displayTitle == "新加坡 · 极速")
        #expect(FlightNode.live("🇯🇵 日本东京 · 4.239 [虾]", type: "vless", latency: 235).displayTitle == "日本东京")

        let flow = Flow(
            id: "1",
            host: "chatgpt.com",
            process: "Safari",
            rule: "MATCH",
            chain: "PROXY · 🇹🇼 ⚡ 台湾彰化 · GCP HY2 · 34.81",
            speed: 4096,
            udp: false,
            totalBytes: 16_384
        )
        #expect(flow.displayChain == "台湾彰化 · GCP HY2")
        #expect(!flow.displayChain.unicodeScalars.contains { (0x1F1E6...0x1F1FF).contains($0.value) })
    }

    @Test func round24_canonicalizeIPLiteralsAndEmbeddedIPv4IPv6Prefixes() throws {
        let alternateIPv4AndIPv6 = [
            "https://127.1/sub",
            "https://2130706433/sub",
            "https://0x7f000001/sub",
            "https://0177.0.0.1/sub",
            "https://0x088869c5/sub",
            "https://134744072/sub",
            "https://[::127.0.0.1]/sub",
            "https://[64:ff9b::127.0.0.1]/sub",
            "https://[64:ff9b:1::127.0.0.1]/sub",
            "https://[2002:7f00:0001::1]/sub"
        ]
        for url in alternateIPv4AndIPv6 {
            #expect(throws: MeridianError.invalidURL, "Expected invalidURL for \(url)") {
                _ = try SecureSubscriptionSource.parse(url)
            }
        }

        // Canonical public IPv4 remains valid
        #expect(try SecureSubscriptionSource.parse("https://8.136.105.197/sub").host == "8.136.105.197")

        // isLoopbackOrLinkLocal also rejects non-canonical IPv4 and embedded-IPv4 IPv6 prefixes
        for host in ["127.1", "2130706433", "0x7f000001", "0177.0.0.1", "::127.0.0.1", "64:ff9b::127.0.0.1", "64:ff9b:1::127.0.0.1", "2002:7f00:0001::1"] {
            #expect(SecureSubscriptionSource.isLoopbackOrLinkLocal(host), "Expected loopback/non-canonical block for \(host)")
        }

        // ConfigBuilder.count rejects alternate IPv4 and embedded-IPv4 IPv6 in both proxy-providers and rule-providers
        let providerURLs = [
            "https://127.1/providers.yaml",
            "https://2130706433/providers.yaml",
            "https://0x7f000001/providers.yaml",
            "https://0177.0.0.1/providers.yaml",
            "https://[::127.0.0.1]/providers.yaml",
            "https://[64:ff9b::127.0.0.1]/providers.yaml",
            "https://[64:ff9b:1::127.0.0.1]/providers.yaml",
            "https://[2002:7f00:0001::1]/providers.yaml"
        ]
        for url in providerURLs {
            let proxyProviderProfile = ProfileContent(yaml: """
            proxy-providers:
              internal:
                type: http
                url: \(url)
            """)
            #expect(throws: MeridianError.unsupportedProfile, "Expected unsupportedProfile for proxy-provider \(url)") {
                _ = try ConfigBuilder.count(proxyProviderProfile)
            }

            let ruleProviderProfile = ProfileContent(yaml: """
            proxies:
              - { name: P1, type: http, server: 8.136.105.197, port: 443 }
            rule-providers:
              internal:
                type: http
                url: \(url)
            """)
            #expect(throws: MeridianError.unsupportedProfile, "Expected unsupportedProfile for rule-provider \(url)") {
                _ = try ConfigBuilder.count(ruleProviderProfile)
            }
        }
    }

    @Test func round25_postDNSDelegateEnforcesBlocklistForDirectAndNonDirectFetches() {
        let blockedAddresses = [
            "127.0.0.1",
            "169.254.169.254",
            "10.0.0.1",
            "172.16.0.1",
            "192.168.1.1",
            "100.64.0.1",
            "fc00::1",
            "::127.0.0.1",
            "64:ff9b::127.0.0.1"
        ]
        for direct in [false, true] {
            for address in blockedAddresses {
                let delegate = SubscriptionFetchDelegate(limit: ConfigBuilder.maximumBytes, direct: direct)
                delegate.recordTransactionSummaries([
                    NetworkTransactionSummary(
                        resourceFetchType: .networkLoad,
                        isProxyConnection: false,
                        remoteAddress: address
                    )
                ])
                #expect(delegate.recordedFailure == .invalidURL, "Expected block for \(address) when direct=\(direct)")
            }

            // Clash TUN fake-ip (198.18.0.0/15) and public IPv4 remain allowed
            for allowed in ["198.18.0.5", "198.19.255.1", "8.136.105.197"] {
                let delegate = SubscriptionFetchDelegate(limit: ConfigBuilder.maximumBytes, direct: direct)
                delegate.recordTransactionSummaries([
                    NetworkTransactionSummary(
                        resourceFetchType: .networkLoad,
                        isProxyConnection: false,
                        remoteAddress: allowed
                    )
                ])
                #expect(delegate.recordedFailure == nil, "Expected allow for \(allowed) when direct=\(direct)")
            }

            // Proxied connections (isProxyConnection == true) are exempt
            let proxiedDelegate = SubscriptionFetchDelegate(limit: ConfigBuilder.maximumBytes, direct: direct)
            proxiedDelegate.recordTransactionSummaries([
                NetworkTransactionSummary(
                    resourceFetchType: .networkLoad,
                    isProxyConnection: true,
                    remoteAddress: "127.0.0.1"
                )
            ])
            #expect(proxiedDelegate.recordedFailure == nil)
        }
    }

    @Test func round26_preConnectionDNSPreventsLoopbackConnection() async throws {
        // Real getaddrinfo resolution of localhost must resolve to blocked loopback address(es)
        let localhostAddresses = try SecureSubscriptionSource.resolveAddresses(for: "localhost")
        #expect(!localhostAddresses.isEmpty)
        #expect(localhostAddresses.allSatisfy { SecureSubscriptionSource.isBlockedResolvedAddress($0) })

        // Start a real loopback TCP listener and verify zero TCP connections are accepted
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        defer { listener.cancel() }

        let accepted = LockedBox(0)
        let readyPort = AsyncStream<UInt16?>.makeStream()
        listener.stateUpdateHandler = { [weak listener] state in
            switch state {
            case .ready: readyPort.continuation.yield(listener?.port?.rawValue)
            case .failed, .cancelled: readyPort.continuation.yield(nil)
            default: return
            }
            readyPort.continuation.finish()
        }
        listener.newConnectionHandler = { conn in
            accepted.withLock { $0 += 1 }
            conn.cancel()
        }
        listener.start(queue: .global(qos: .utility))

        var boundPort: UInt16?
        for await port in readyPort.stream {
            boundPort = port
            break
        }
        let port = try #require(boundPort)

        let source = SecureSubscriptionSource(
            resolveHost: { _ in ["127.0.0.1"] },
            hasProxy: { _ in false }
        )
        let target = try #require(URL(string: "https://rebind.example.test:\(port)/sub"))
        await #expect(throws: MeridianError.invalidURL) {
            _ = try await source.download(target)
        }
        #expect(accepted.withLock { $0 } == 0)
    }
}

private final class LockedBox<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()
    init(_ initial: Value) { value = initial }
    func withLock<R>(_ body: (inout Value) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}
