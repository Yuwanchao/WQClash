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

        let shortEmpty = SpotlightRanking.arrange(
            query: "",
            leadingCommands: leading,
            nodeOptions: [Row(id: "node/a", text: "a"), Row(id: "node/b", text: "b")],
            trailingCommands: trailing
        ) { _, _ in true }.map(\.id)
        #expect(shortEmpty == ["smart", "refreshSub", "node/a", "node/b", "theme", "prefs"])

        #expect(arrange("香港") == ["node/香港家宽 02", "node/香港专线 01"])
        #expect(arrange("日本") == ["node/日本东京 02", "node/日本大阪 09", "prefs"])
        #expect(arrange("theme") == ["theme"])
        #expect(arrange("香港", canRoute: false).isEmpty)
        #expect(arrange("refresh", canRoute: false) == ["refreshSub"])
    }

    @Test func spotlightCachedOptionsAvoidRebuildsAcrossHoverAndArrowTransitions() {
        let pool: [FlightNode] = (1...500).map { i in
            var item = node("日本东京 \(String(format: "%03d", i))", i % 17 == 0 ? nil : 20 + (i * 37) % 240)
            if i % 29 == 0 { item.latencyFailed = true }
            return item
        }
        let favorites: Set<String> = ["日本东京 412", "日本东京 088", "日本东京 255"]
        let recent = (1...10).map { "日本东京 \(String(format: "%03d", $0 * 41))" }
        let activeID = "日本东京 300"
        let index = NodeSearchIndex()

        struct Row {
            let id: String
            let text: String
        }
        let leading = [Row(id: "smart", text: "智能规划"), Row(id: "refreshSub", text: "更新订阅")]
        let trailing = [Row(id: "theme", text: "主题"), Row(id: "prefs", text: "设置")]

        func buildRows() -> [Row] {
            let nodeRows = SpotlightRanking.filteredNodes(
                in: pool,
                query: "",
                canRoute: true,
                favorites: favorites,
                recent: recent,
                activeID: activeID,
                index: index
            ).map { Row(id: "node/" + $0.id, text: $0.name) }
            return SpotlightRanking.arrange(
                query: "",
                leadingCommands: leading,
                nodeOptions: nodeRows,
                trailingCommands: trailing
            ) { row, tokens in
                tokens.allSatisfy { row.text.localizedCaseInsensitiveContains($0) }
            }
        }

        var uncachedRebuilds = 0
        var uncachedIndex = 0
        var uncachedSelectedID = ""
        let uncachedDuration = ContinuousClock().measure {
            for step in 0..<100 {
                if step % 2 == 0 {
                    // Simulated hover: body evaluates options once on index change.
                    uncachedIndex = (step * 7) % 504
                    uncachedRebuilds += 1
                    let rows = buildRows()
                    uncachedSelectedID = rows[uncachedIndex].id
                } else {
                    // Simulated arrow key: move(_:) reads options once, body reads options a second time.
                    uncachedRebuilds += 1
                    let moveRows = buildRows()
                    let count = moveRows.count
                    uncachedIndex = (uncachedIndex + 1 + count) % count
                    uncachedRebuilds += 1
                    let bodyRows = buildRows()
                    uncachedSelectedID = bodyRows[uncachedIndex].id
                }
            }
        }

        var cachedRebuilds = 0
        var cachedIndex = 0
        var cachedSelectedID = ""
        cachedRebuilds += 1
        let cachedRows = buildRows()
        let cachedDuration = ContinuousClock().measure {
            for step in 0..<100 {
                if step % 2 == 0 {
                    cachedIndex = (step * 7) % cachedRows.count
                    cachedSelectedID = cachedRows[cachedIndex].id
                } else {
                    let count = cachedRows.count
                    cachedIndex = (cachedIndex + 1 + count) % count
                    cachedSelectedID = cachedRows[cachedIndex].id
                }
            }
        }

        #expect(cachedRows.count == 504)
        #expect(uncachedRebuilds == 150)
        #expect(cachedRebuilds == 1)
        #expect(cachedIndex == uncachedIndex)
        #expect(cachedSelectedID == uncachedSelectedID)
        #expect(cachedDuration < uncachedDuration)
    }
}
