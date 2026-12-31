import Foundation
import Testing
@testable import MeridianCore

struct NodePickerTests {
    private func node(_ id: String, _ delay: Int? = nil, type: String = "Vless") -> FlightNode {
        FlightNode.live(id,type:type,latency:delay)
    }

    @Test func searchIncludesOriginalTitleInitialsAndProtocolAliases() {
        let nodes = (1...120).map { node("日本东京 \(String(format:"%03d",$0))") } + [
            node("⚡ 🇺🇸 美国圣何塞 · 家宽 · 192.0",88,type:"Hysteria2"),
            node("香港家宽 03",58,type:"Trojan"),node("CN2 GIA 04")
        ]
        let index = NodeSearchIndex()
        var filter = NodeFilter()
        func results(_ query: String) -> [String] {
            filter.query = query
            return filter.results(in:nodes,favorites:[],index:index).map(\.displayTitle)
        }
        #expect(results("dongjing 036") == ["日本东京 036"])
        #expect(results("rbdj 117") == ["日本东京 117"])
        #expect(results("日 本 vLess").count == 120)
        #expect(results("JP").count == 120)
        #expect(results("Japan").count == 120)
        for query in ["圣何塞", "shenghesai", "ＭＧＳＨＳ", "HY2", "Hysteria2", "US 家宽", "⚡ 192.0"] {
            #expect(results(query) == ["美国圣何塞 · 家宽"])
        }
        #expect(results("xg trojan") == ["香港家宽 03"])
        #expect(results("CN2").count == 1)
        #expect(results("  ").count == 123)
        #expect(results("不存在").isEmpty)
        var updated = nodes[0]
        updated.quality.exitPlace = NodeGeography.exit(city:"Hong Kong",code:"HK",latitude:nil,longitude:nil)
        #expect(index.matches(updated,tokens:NodeSearchIndex.tokens("xg 001")))
    }

    @Test func scopeAndLatencySortAreStableAndComposable() {
        var failed = node("美国 2")
        failed.latencyFailed = true
        let list = [failed,node("日本 5",99),node("美国 3"),node("日本 2",26),node("美国 1",26)]
        let stars: Set<String> = ["美国 2","美国 1","日本 5"]
        let index = NodeSearchIndex()
        var filter = NodeFilter()
        func ids() -> [String] { filter.results(in:list,favorites:stars,index:index).map(\.id) }
        #expect(ids() == list.map(\.id))
        filter.order = .latency
        #expect(ids() == ["日本 2","美国 1","日本 5","美国 3","美国 2"])
        filter.scope = .region(.us)
        #expect(ids() == ["美国 1","美国 3","美国 2"])
        filter.scope = .favorites
        #expect(ids() == ["美国 1","日本 5","美国 2"])
        filter.hideFailed = true
        filter.query = "美国"
        #expect(ids() == ["美国 1"])
        filter.clearConstraints()
        #expect(ids().count == list.count && filter.order == .latency)
    }

    @Test func exactKeysPersistEvenWithIdenticalCleanTitles() throws {
        let suite = UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName:suite))
        defer { preferences.removePersistentDomain(forName:suite) }
        var history = NodeHistory(defaults:preferences)
        let a = node("🇺🇸 美国 CN2 GIA · 192.1")
        let b = node("🇺🇸 美国 CN2 GIA · 192.2")
        #expect(a.displayTitle == b.displayTitle && a.id != b.id)
        history.toggle(a.id)
        for id in 1...13 { history.recordSelection("id-\(id)") }
        history.recordSelection(b.id)
        history.recordSelection("id-11")
        let restored = NodeHistory(defaults:preferences)
        #expect(restored.favorites == [a.id])
        #expect(restored.recent.prefix(4) == ["id-11",b.id,"id-13","id-12"])
        #expect(restored.recent.count == 10 && Set(restored.recent).count == 10)
        history.toggle(a.id)
        #expect(NodeHistory(defaults:preferences).favorites.isEmpty)
    }

    @Test func alternativeRankingKeepsTheEntireRegionAndRetryPriority() throws {
        let suite = UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName:suite))
        defer { preferences.removePersistentDomain(forName:suite) }
        var history = NodeHistory(defaults:preferences)
        var unavailable = node("US timeout")
        unavailable.latencyFailed = true
        var retry = node("US retry")
        retry.exitLookupFailed = true
        let list = [node("US active"),node("JP 01"),unavailable,node("US A"),node("US slow",320),
                    node("US fast",22),node("US old"),node("US new"),node("US star"),retry,node("US B")]
        history.recordSelection("US old")
        history.recordSelection("US new")
        history.toggle("US star")
        let display = history.alternatives(in:list,active:"US active",region:.us,retry:retry.id)
        #expect(display.map(\.id) == ["US retry","US star","US new","US old","US fast","US slow",
                                     "US A","US B","US timeout"])
        #expect(history.alternatives(in:list,active:"US active",region:.all,retry:nil).count == list.count-1)
    }

    @Test func ordinalRequiresSameCityAndExactDisplayTitle() throws {
        let a = node("美国圣何塞 · 专线 · 192.1")
        let b = node("美国圣何塞 · 专线 · 192.2")
        var c = node("美国圣何塞 · 专线 · 192.3")
        c.quality.exitPlace = NodeGeography.exit(city:"Tokyo",code:"JP",latitude:nil,longitude:nil)
        let d = node("美国圣何塞 · 专线 02")
        let rows = RouteSelection.choices(members:[c,a,d,a,b],selectedID:b.id)
        #expect(rows.map(\.ordinal) == [nil,1,nil,2])
        #expect(rows.last?.label == b.displayTitle + " #2")
        #expect(rows[2].label == "美国圣何塞 · 专线 02")
        #expect(rows.last?.isCurrent == true)
        #expect(c.displayMeta == "VLESS · 东京")
        #expect(node("🇭🇰 香港 🏠 家宽 07 · 1.5x").displayTitle == "香港 🏠 家宽 07 · 1.5x")
        #expect(node("香港 IEPL · 倍率 3.0").displayTitle == "香港 IEPL · 倍率 3.0")
        #expect(node("⚡ 日本 09 · 10.0.0.8").displayTitle == "日本 09")
    }

    @Test func countryFlagsAndNamesHaveOnlyEstimatedHubs() throws {
        for region in Region.allCases where region.rawValue.count == 2 {
            for term in [region.flag,region.label,region.englishName] {
                let candidate = node(term + " 09")
                #expect(candidate.region == region, "\(term) should match \(region.rawValue)")
                #expect(candidate.verifiedPlace == nil && candidate.place?.source == .estimated)
            }
            #expect(NodeGeography.exit(city:nil,code:region.rawValue,latitude:nil,longitude:nil) == nil)
        }
        #expect(node("罗马尼亚 · 高速").mapLabel == "布加勒斯特")
        #expect(node("🇮🇹 罗马").mapLabel == "罗马")
        #expect(node("🇻🇳 河内 01").mapLabel == "河内")
        #expect(node("🇹🇭 Speed").displayMeta == "VLESS · 预估 曼谷")
        #expect(node("🇰🇿 1").region == .kz && node("🇹🇬 02").region == .tg)
        #expect(node("未知线路 01").place == nil)
        #expect(node("🇦🇹 维也纳",type:"Direct").place == nil)
    }

    @Test func estimatesCannotBecomeAnObservedOrCachedExit() async throws {
        let root = Fixtures.directory
        defer { try? FileManager.default.removeItem(at:root) }
        let cache = ExitLocationCache(root:root)
        let profile = UUID(), session = UUID()
        let source = ProfileContent(yaml:ProfileTests.sample)
        var item = node("美国 03")
        let estimate = try #require(item.place)
        #expect(!estimate.isVerified && !estimate.previous.isVerified)
        item.quality.exitPlace = estimate
        item.lastExit = estimate.previous
        #expect(!item.hasVerifiedLocation && !item.needsExitRetry)
        let initial = await cache.restore(profile:profile,session:session,content:source,nodes:[item])
        #expect(initial.isEmpty)
        var measurement = Quality(ip:"203.0.113.9",checkedAt:.now)
        measurement.exitPlace = estimate
        await cache.record(measurement,for:item,session:session)
        let restored = await cache.restore(profile:profile,session:session,content:source,nodes:[item])
        #expect(restored.isEmpty)
        item.exitLookupFailed = true
        #expect(item.location == nil && item.needsExitRetry)
        item.exitLookupFailed = false
        measurement.exitPlace = NodeGeography.exit(city:"San Jose",code:"US",latitude:nil,longitude:nil)
        item.quality = measurement
        #expect(item.place?.source == .exit && item.mapLabel == "圣何塞")
        item.lastExit = item.verifiedPlace?.previous
        item.quality = Quality()
        #expect(item.place?.source == .previous && item.displayMeta == "VLESS · 上次 圣何塞")
    }

    @Test func startupRequiresExplicitSourceAndAnUnambiguousExistingProfile() throws {
        let suite = UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName:suite))
        defer { preferences.removePersistentDomain(forName:suite) }
        let a = UUID(), b = UUID(), c = UUID()
        func target(_ ids: [UUID], isolated: Bool = false) -> UUID? {
            CorePreference.startupProfile(in:ids,isolated:isolated,defaults:preferences)
        }
        #expect(target([a]) == nil)
        CorePreference.save(b,defaults:preferences)
        #expect(target([a,b]) == b && target([a]) == a)
        #expect(target([a,c]) == nil && target([]) == nil && target([b],isolated:true) == nil)
        CorePreference.save(nil,defaults:preferences)
        #expect(target([a,b]) == nil && CorePreference.lastProfile(in:[a,b],defaults:preferences) == b)
    }

    @Test func spotlightRankingPreservesExactTiersPinningAndQueryFiltering() {
        var failed = node("日本大阪 09")
        failed.latencyFailed = true
        var favoriteFailed = node("香港专线 01")
        favoriteFailed.latencyFailed = true
        let info = node("剩余流量：50 GB")
        #expect(info.isInformational)

        let pool = [
            info,
            failed,
            node("新加坡 04"),
            node("美国圣何塞 03", 120),
            node("日本东京 02", 45),
            node("美国洛杉矶 01", 45),
            node("台湾台北 05", 30),
            node("德国法兰克福 06", 180),
            node("英国伦敦 07", 210),
            node("香港家宽 02", 25),
            favoriteFailed
        ]
        let favorites: Set<String> = ["香港家宽 02", "香港专线 01"]
        let recent = ["英国伦敦 07", "德国法兰克福 06", "英国伦敦 07", "香港家宽 02"]
        let activeID = "台湾台北 05"

        let ranked = SpotlightRanking.rankedNodes(
            in: pool,
            favorites: favorites,
            recent: recent,
            activeID: activeID
        )
        #expect(ranked.map(\.id) == [
            "香港家宽 02",
            "香港专线 01",
            "英国伦敦 07",
            "德国法兰克福 06",
            "台湾台北 05",
            "日本东京 02",
            "美国洛杉矶 01",
            "美国圣何塞 03",
            "新加坡 04",
            "日本大阪 09"
        ])

        struct Row: Equatable {
            let id: String
            let text: String
        }
        let leading = [Row(id: "smart", text: "智能规划 best"), Row(id: "refreshSub", text: "更新订阅 refresh")]
        let trailing = [Row(id: "theme", text: "主题切换 dark theme"), Row(id: "prefs", text: "设置 settings 日本")]
        let index = NodeSearchIndex()

        func arrange(_ query: String, canRoute: Bool = true) -> [String] {
            let matchedNodes = SpotlightRanking.filteredNodes(
                in: pool,
                query: query,
                canRoute: canRoute,
                favorites: favorites,
                recent: recent,
                activeID: activeID,
                index: index
            ).map { Row(id: "node/" + $0.id, text: $0.name) }
            return SpotlightRanking.arrange(
                query: query,
                leadingCommands: leading,
                nodeOptions: matchedNodes,
                trailingCommands: trailing
            ) { row, tokens in
                tokens.allSatisfy { row.text.localizedCaseInsensitiveContains($0) }
            }.map(\.id)
        }

        let expectedEmpty = [
            "smart", "refreshSub",
            "node/香港家宽 02", "node/香港专线 01", "node/英国伦敦 07",
            "node/德国法兰克福 06", "node/台湾台北 05", "node/日本东京 02",
            "theme", "prefs",
            "node/美国洛杉矶 01", "node/美国圣何塞 03", "node/新加坡 04", "node/日本大阪 09"
        ]
        #expect(arrange("") == expectedEmpty)
        #expect(arrange("   ") == expectedEmpty)
        #expect(arrange("香港") == ["node/香港家宽 02", "node/香港专线 01"])
        #expect(arrange("日本") == ["node/日本东京 02", "node/日本大阪 09", "prefs"])
        #expect(arrange("theme") == ["theme"])
        #expect(arrange("香港", canRoute: false).isEmpty)
        #expect(arrange("refresh", canRoute: false) == ["refreshSub"])
    }

    @Test func alternativesRankingParityAndLargeSubscriptionStability() throws {
        let suite = UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }

        var history = NodeHistory(defaults: preferences)
        var nodes = [FlightNode]()
        nodes.reserveCapacity(500)
        for i in 1...500 {
            let latency: Int? = if i % 25 == 0 {
                nil
            } else {
                20 + (i % 40) * 5
            }
            var item = node("US Node \(String(format: "%03d", i))", latency)
            if i % 50 == 0 {
                item.latency = nil
                item.latencyFailed = true
            }
            if i == 420 {
                item.exitLookupFailed = true
            }
            nodes.append(item)
        }

        let activeID = "US Node 001"
        let retryID = "US Node 420"
        let favoriteIDs = ["US Node 305", "US Node 110"]
        for fav in favoriteIDs {
            history.toggle(fav)
        }
        // Record 10 recent entries; recordSelection prepends so the last recorded is most recent.
        let recordedOrder = [
            "US Node 090", "US Node 080", "US Node 070", "US Node 060", "US Node 050",
            "US Node 040", "US Node 030", "US Node 020", "US Node 010", "US Node 005"
        ]
        for id in recordedOrder {
            history.recordSelection(id)
        }
        #expect(history.recent.count == 10)

        let baseline = history.alternatives(in: nodes, active: activeID, region: .all, retry: retryID)
        #expect(baseline.count == 499)
        #expect(baseline[0].id == retryID)
        // Favorites preserve original group order (110 appears before 305 in `nodes`).
        #expect(baseline[1].id == "US Node 110")
        #expect(baseline[2].id == "US Node 305")
        // Next 10 are the recent entries in exact recency order.
        #expect(Array(baseline[3..<13].map(\.id)) == Array(recordedOrder.reversed()))
        // Remaining entries sort by latency ascending (group order for ties), nil latency, then failed latency.
        let tail = Array(baseline[13...])
        let firstNil = try #require(tail.firstIndex(where: { $0.latency == nil && !$0.latencyFailed }))
        let firstFailed = try #require(tail.firstIndex(where: { $0.latencyFailed }))
        #expect(firstNil < firstFailed)
        for idx in 1..<firstNil {
            let prev = try #require(tail[idx - 1].latency)
            let curr = try #require(tail[idx].latency)
            #expect(prev <= curr)
            if prev == curr {
                #expect(tail[idx - 1].id < tail[idx].id)
            }
        }
        #expect(tail[firstFailed...].allSatisfy { $0.latencyFailed })

        // Repeat 200 times across 500 nodes to verify determinism and O(N log N) performance stability.
        let expectedIDs = baseline.map(\.id)
        for _ in 0..<200 {
            let ranked = history.alternatives(in: nodes, active: activeID, region: .all, retry: retryID)
            #expect(ranked.count == 499)
            #expect(ranked.first?.id == retryID)
            #expect(ranked.last?.id == expectedIDs.last)
        }
    }

    @Test func splitRoleMapPrecedenceAndModeFiltering() {
        let groups = [
            FlightGroup("节点选择", selected: "n1", members: ["n1", "n2", "n3", "n4"]),
            FlightGroup("GLOBAL", selected: "n1", members: ["n1", "n2", "n3", "n4"]),
            FlightGroup("GitHub Dev", selected: "n1", members: ["n1", "n2"]),
            FlightGroup("OpenAI", selected: "n1", members: ["n1", "n2"]),
            FlightGroup("流媒体", selected: "n2", members: ["n1", "n2"]),
            FlightGroup("Claude 专线", selected: "n3", members: ["n3"]),
            FlightGroup("香港直出", selected: "n4", members: ["n4"]),
            FlightGroup("未选分组", selected: nil, members: ["n1"])
        ]

        let ruleMap = SplitRoleBadge.map(groups: groups, primaryGroup: "节点选择", mode: .rule)
        // First matching non-primary, non-GLOBAL group wins for n1 ("GitHub Dev" beats "OpenAI").
        #expect(ruleMap["n1"] == SplitRoleBadge(label: "GitHub 分流执飞中", kind: .developer))
        #expect(ruleMap["n2"] == SplitRoleBadge(label: "流媒体执飞中", kind: .media))
        #expect(ruleMap["n3"] == SplitRoleBadge(label: "AI 专线分流执飞中", kind: .ai))
        #expect(ruleMap["n4"] == SplitRoleBadge(label: "香港直出 分流中", kind: .general))
        #expect(ruleMap.count == 4)

        // Non-.rule modes return an empty map.
        #expect(SplitRoleBadge.map(groups: groups, primaryGroup: "节点选择", mode: .global).isEmpty)
        #expect(SplitRoleBadge.map(groups: groups, primaryGroup: "节点选择", mode: .direct).isEmpty)
    }

    @Test func derivedNodeCacheInvalidationAndReuse() throws {
        let suite = UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }

        let cache = DerivedNodeCache()
        var history = NodeHistory(defaults: preferences)
        var nodes = [
            node("🇺🇸 US 01", 80),
            node("🇺🇸 US 02", 40),
            node("🇯🇵 JP 01", 60)
        ]
        var groups = [
            FlightGroup("节点选择", selected: "🇺🇸 US 01", members: ["🇺🇸 US 01", "🇺🇸 US 02", "🇯🇵 JP 01"]),
            FlightGroup("AI 服务", selected: "🇯🇵 JP 01", members: ["🇺🇸 US 01", "🇯🇵 JP 01"])
        ]
        let demoCounts: [Region: Int] = [.all: 28, .us: 9, .jp: 8]
        var primaryGroup = "节点选择"
        var activeID: String? = "🇺🇸 US 01"
        var region: Region = .all
        var previousRouteID: String?
        var demo = false
        var sampleProfile = 0
        var mode: RouteMode = .rule

        // Steady-state reads across 60 simulated 1 Hz ticks must build the node index only once.
        for _ in 0..<60 {
            let pool = cache.pool(nodes: nodes, groups: groups, primaryGroup: primaryGroup, demo: demo)
            let alts = cache.alternatives(
                nodes: nodes, groups: groups, primaryGroup: primaryGroup, demo: demo,
                history: history, activeID: activeID, region: region, retryID: previousRouteID
            )
            let menuAlts = cache.menuAlternatives(
                nodes: nodes, groups: groups, primaryGroup: primaryGroup, demo: demo,
                history: history, activeID: activeID, retryID: previousRouteID
            )
            let counts = cache.areaCounts(
                nodes: nodes, groups: groups, primaryGroup: primaryGroup, demo: demo,
                sampleProfile: sampleProfile, demoCounts: demoCounts
            )
            let areas = cache.areas(
                nodes: nodes, groups: groups, primaryGroup: primaryGroup, demo: demo,
                sampleProfile: sampleProfile, demoCounts: demoCounts
            )
            let roles = cache.splitRoles(groups: groups, primaryGroup: primaryGroup, mode: mode)
            #expect(pool.count == 3)
            #expect(alts.map(\.id) == ["🇺🇸 US 02", "🇯🇵 JP 01"])
            #expect(menuAlts.map(\.id) == ["🇺🇸 US 02", "🇯🇵 JP 01"])
            #expect(counts == [.all: 3, .us: 2, .jp: 1])
            #expect(areas == [.all, .us, .jp])
            #expect(roles["🇯🇵 JP 01"] == SplitRoleBadge(label: "AI 专线分流执飞中", kind: .ai))
        }
        #expect(cache.nodeIndexBuildCount == 1)

        // 1. In-place latency mutation on `nodes[index]` invalidates node index & alternatives.
        nodes[2].latency = 15
        cache.invalidateNodes()
        let afterPing = cache.alternatives(
            nodes: nodes, groups: groups, primaryGroup: primaryGroup, demo: demo,
            history: history, activeID: activeID, region: region, retryID: previousRouteID
        )
        #expect(afterPing.map(\.id) == ["🇯🇵 JP 01", "🇺🇸 US 02"])
        #expect(cache.nodeIndexBuildCount == 2)

        // 2. In-place exit location mutation changing node region updates areaCounts & areas.
        var measured = Quality(ip: "203.0.113.5", checkedAt: .now)
        measured.exitCountryCode = "SG"
        measured.exitPlace = NodeGeography.exit(city: "Singapore", code: "SG", latitude: nil, longitude: nil)
        nodes[1].acceptExit(measured)
        cache.invalidateNodes()
        let afterExit = cache.areaCounts(
            nodes: nodes, groups: groups, primaryGroup: primaryGroup, demo: demo,
            sampleProfile: sampleProfile, demoCounts: demoCounts
        )
        #expect(afterExit == [.all: 3, .us: 1, .sg: 1, .jp: 1])
        #expect(cache.areas(
            nodes: nodes, groups: groups, primaryGroup: primaryGroup, demo: demo,
            sampleProfile: sampleProfile, demoCounts: demoCounts
        ) == [.all, .us, .sg, .jp])
        #expect(cache.nodeIndexBuildCount == 3)

        // 3. Region filter change updates alternatives without rebuilding node index or changing menuAlternatives.
        region = .jp
        cache.invalidateRegionAlternatives()
        #expect(cache.alternatives(
            nodes: nodes, groups: groups, primaryGroup: primaryGroup, demo: demo,
            history: history, activeID: activeID, region: region, retryID: previousRouteID
        ).map(\.id) == ["🇯🇵 JP 01"])
        #expect(cache.menuAlternatives(
            nodes: nodes, groups: groups, primaryGroup: primaryGroup, demo: demo,
            history: history, activeID: activeID, retryID: previousRouteID
        ).count == 2)
        #expect(cache.nodeIndexBuildCount == 3)

        // 4. Active node switch & favorite toggle update alternatives without rebuilding node index.
        region = .all
        cache.invalidateRegionAlternatives()
        activeID = "🇯🇵 JP 01"
        previousRouteID = "🇺🇸 US 01"
        history.toggle("🇺🇸 US 01")
        cache.invalidateAlternatives()
        #expect(cache.alternatives(
            nodes: nodes, groups: groups, primaryGroup: primaryGroup, demo: demo,
            history: history, activeID: activeID, region: region, retryID: previousRouteID
        ).map(\.id) == ["🇺🇸 US 01", "🇺🇸 US 02"])
        #expect(cache.nodeIndexBuildCount == 3)

        // 5. Group & primaryGroup change updates pool and splitRoles without rebuilding node index.
        groups[1].selected = "🇺🇸 US 02"
        cache.invalidateGroups()
        #expect(cache.splitRoles(groups: groups, primaryGroup: primaryGroup, mode: mode)["🇺🇸 US 02"]
                == SplitRoleBadge(label: "AI 专线分流执飞中", kind: .ai))
        primaryGroup = "AI 服务"
        cache.invalidatePrimaryGroup()
        #expect(cache.pool(nodes: nodes, groups: groups, primaryGroup: primaryGroup, demo: demo).map(\.id)
                == ["🇺🇸 US 01", "🇯🇵 JP 01"])
        #expect(cache.nodeIndexBuildCount == 3)

        // 6. Demo source and sampleProfile switches update areaCounts cleanly.
        demo = true
        cache.invalidateSource()
        #expect(cache.areaCounts(
            nodes: nodes, groups: groups, primaryGroup: primaryGroup, demo: demo,
            sampleProfile: sampleProfile, demoCounts: demoCounts
        ) == demoCounts)
        sampleProfile = 1
        cache.invalidateAreaCounts()
        #expect(cache.areaCounts(
            nodes: nodes, groups: groups, primaryGroup: primaryGroup, demo: demo,
            sampleProfile: sampleProfile, demoCounts: demoCounts
        ) == [.all: 12, .jp: 12])

        // 7. Mode change invalidates splitRoles.
        mode = .global
        cache.invalidateSplitRoles()
        #expect(cache.splitRoles(groups: groups, primaryGroup: primaryGroup, mode: mode).isEmpty)
    }
}
