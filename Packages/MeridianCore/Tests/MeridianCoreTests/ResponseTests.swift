import Foundation
import Testing
@testable import MeridianCore

struct ResponseTests {
    @Test func providerDifferencesForOneIPAreVisibleAndMapChoiceIsStable() throws {
        let pure = Data(#"{"ip":"192.0.2.7","countryCode":"JP","city":"Tokyo"}"#.utf8)
        let sb = Data(#"{"ip":"192.0.2.7","country_code":"IN","city":"Delhi","latitude":28.61,"longitude":77.21}"#.utf8)
        let coffee = Data(#"{"ip":"192.0.2.7","countryCode":"IN","city":"Delhi","latitude":28.61,"longitude":77.21}"#.utf8)
        let automatic = try ExitProbe.combine(pure:pure,coffee:nil,ipsb:sb)
        let manual = try ExitProbe.combine(pure:pure,coffee:coffee,ipsb:sb)
        #expect(automatic.locationDisputed && manual.locationDisputed)
        #expect(automatic.exitPlace == manual.exitPlace && manual.exitPlace?.label == "东京")
        #expect(manual.mapProvider == .pure && manual.exitCountryCode == "JP")
        #expect(manual.exitReports.map(\.provider) == [.pure,.ipsb,.coffee])
        #expect(manual.locationDetails.contains("东京") && manual.locationDetails.contains("德里"))
        #expect(!manual.locationDetails.contains("192.0.2.7"))
        var node = FlightNode.live("无城市线路",type:"HTTP",latency:nil)
        node.acceptExit(manual)
        #expect(node.displayMeta.contains("有分歧") && node.region == .jp)
        #expect(node.locationHelp.contains("IPPure") && node.locationHelp.contains("IP.SB"))
        let fallback = try ExitProbe.combine(pure:nil,coffee:coffee,ipsb:sb)
        #expect(!fallback.locationDisputed && fallback.mapProvider == .ipsb && fallback.exitCountryCode == "IN")
    }

    @Test func sameCountryDifferentCitiesAndUnavailableLocationAreDistinct() throws {
        let pure = Data(#"{"ip":"192.0.2.8","countryCode":"US","city":"San Jose"}"#.utf8)
        let sb = Data(#"{"ip":"192.0.2.8","country_code":"US","city":"San José"}"#.utf8)
        let coffee = Data(#"{"ip":"192.0.2.8","countryCode":"US","city":"New York"}"#.utf8)
        let fromTwo = try ExitProbe.combine(pure:pure,coffee:nil,ipsb:sb)
        let fromThree = try ExitProbe.combine(pure:pure,coffee:coffee,ipsb:sb)
        #expect(!fromTwo.locationDisputed && fromThree.locationDisputed)
        #expect(fromThree.exitPlace == fromTwo.exitPlace && fromThree.mapProvider == .pure)
        let partial = Data(#"{"ip":"192.0.2.8","countryCode":"US"}"#.utf8)
        let fallback = try ExitProbe.combine(pure:partial,coffee:nil,ipsb:sb)
        #expect(fallback.mapProvider == .ipsb && !fallback.locationDisputed)
        let otherIP = Data(#"{"ip":"192.0.2.9","country_code":"SG","city":"Singapore"}"#.utf8)
        let one = try ExitProbe.combine(pure:pure,coffee:nil,ipsb:otherIP)
        #expect(!one.locationDisputed && one.exitReports.map(\.provider) == [.pure])
    }

    @Test func switchingBackHidesEvenARecentIPAndKeepsOnlyLabeledHistory() throws {
        var node = FlightNode.live("美国洛杉矶",type:"Vless",latency:nil)
        #expect(node.place?.source == .estimated)
        node.prepareExit(isCurrent:true,changed:true)
        #expect(node.location == nil && node.quality.ip == nil)
        let first = try ExitProbe.combine(pure:Data(#"{"ip":"203.0.113.1","countryCode":"US","city":"San Jose","fraudScore":18}"#.utf8),coffee:nil)
        let t = try #require(first.checkedAt)
        node.acceptExit(first)
        node.prepareExit(isCurrent:true,changed:false,now:t.addingTimeInterval(1))
        #expect(node.quality == first)
        node.prepareExit(isCurrent:true,changed:true,now:t.addingTimeInterval(2))
        #expect(node.quality.ip == nil && node.quality.score == nil)
        #expect(node.placeSummary == "上次 圣何塞" && node.place?.source == .previous)
        node.clearExit(failed:true)
        #expect(node.needsExitRetry && node.placeSummary == "上次 圣何塞")
        #expect(node.quality.ip == nil && node.quality.checkedAt == nil)
        let next = try ExitProbe.combine(pure:nil,coffee:nil,ipsb:Data(#"{"ip":"203.0.113.2","country_code":"TW","city":"Taipei"}"#.utf8))
        node.acceptExit(next)
        #expect(node.region == .tw && node.mapLabel == "台北" && node.quality.ip == "203.0.113.2")
        #expect(!node.exitLookupFailed && node.quality.score == nil)
        node.clearExit(failed:true)
        #expect(node.placeSummary == "上次 台北" && node.quality.ip == nil)
        node.prepareExit(isCurrent:true,changed:false,now:try #require(next.checkedAt).addingTimeInterval(86_400))
        #expect(node.location == nil && node.needsExitRetry)
    }

    @Test func ipWithoutACityInvalidatesHistoryAndCannotBorrowAnotherIPsLocation() throws {
        var node = FlightNode.live("东京",type:"Vless",latency:nil)
        node.acceptExit(try ExitProbe.combine(pure:Data(#"{"ip":"192.0.2.1","city":"Tokyo"}"#.utf8),coffee:nil))
        let next = Data(#"{"ip":"192.0.2.2","countryCode":"US"}"#.utf8)
        let foreign = Data(#"{"ip":"192.0.2.1","country_code":"JP","city":"Tokyo"}"#.utf8)
        node.acceptExit(try ExitProbe.combine(pure:next,coffee:nil,ipsb:foreign))
        #expect(node.quality.ip == "192.0.2.2" && node.region == .us)
        #expect(node.location == nil && node.lastExit == nil)
        node.clearExit(failed:true)
        #expect(node.location == nil && node.lastExit == nil && node.needsExitRetry)
    }

    @Test func onlyMeasuredLocationCanProvideCoordinates() throws {
        var node = FlightNode.live("美国 02",type:"Vless",latency:107)
        let original = node.id
        let p = Data(#"{"ip":"192.0.2.6","countryCode":"US","city":"Los Angeles","latitude":"34.05223","longitude":"-118.24368","fraudScore":35}"#.utf8)
        node.quality = try ExitProbe.combine(pure:p,coffee:nil)
        #expect(node.quality.score == 65 && node.id == original)
        #expect(node.place?.source == .exit && node.mapLabel == "洛杉矶")
        #expect(node.location == GeoCoord(34.05223,-118.24368))
        let c = Data(#"{"ip":"192.0.2.6","city":"New York","latitude":40.712,"longitude":-74.006}"#.utf8)
        node.quality = try ExitProbe.combine(pure:nil,coffee:c)
        #expect(node.location == GeoCoord(40.712,-74.006))
        let malformed = Data(#"{"ip":"192.0.2.6","latitude":900,"longitude":"bad","fraudScore":22}"#.utf8)
        node.quality = try ExitProbe.combine(pure:malformed,coffee:nil)
        #expect(node.quality.score == 78 && node.place == nil)
        let coarse = Data(#"{"ip":"192.0.2.6","countryCode":"US","latitude":"0","longitude":"0"}"#.utf8)
        var city = FlightNode.live("美国圣何塞",type:"Vless",latency:nil)
        city.quality = try ExitProbe.combine(pure:coarse,coffee:nil)
        #expect(city.place == nil && city.quality.exitCountryCode == "US")
        var unknown = FlightNode.live("节点 1",type:"Vless",latency:nil)
        unknown.quality = city.quality
        #expect(unknown.region == .us && unknown.location == nil)
    }

    @Test func actualExitOverridesContradictoryNameAndPreviousResult() throws {
        var line = FlightNode.live("🇯🇵 日本东京01",type:"Vless",latency:nil)
        line.lastExit = NodeGeography.exit(city:"Singapore",code:"SG",latitude:nil,longitude:nil)?.previous
        #expect(line.place?.source == .previous && line.region == .sg)
        #expect(RouteSelection(members:[line],selectedID:line.id)?.title == "上次 · 新加坡")
        line.quality = try ExitProbe.combine(pure:Data(#"{"ip":"203.0.113.1","countryCode":"US","city":"San Jose"}"#.utf8),coffee:nil)
        #expect(line.mapLabel == "圣何塞" && line.region == .us && line.flag == "🇺🇸")
        #expect(line.id == "🇯🇵 日本东京01" && line.place?.source == .exit)
        line.quality = try ExitProbe.combine(pure:Data(#"{"ip":"203.0.113.2","countryCode":"JP"}"#.utf8),coffee:nil)
        #expect(line.location == nil && line.region == .jp)
        #expect(RouteSelection(members:[line],selectedID:line.id) == nil)
        #expect(NodeGeography.exit(city:"San José",code:"CR",latitude:nil,longitude:nil) == nil)
        #expect(NodeGeography.exit(city:nil,code:"SG",latitude:nil,longitude:nil) == nil)
    }

    @Test func failedDelayDiffersFromUnmeasured() throws {
        let data = Data(#"{"A":{"type":"Vless","history":[{"delay":31},{"delay":0}]},"B":{"type":"Http"},"C":{"type":"AnyTLS","history":[{"delay":155}]}}"#.utf8)
        let graph = NodeCatalogue(try JSONDecoder().decode([String:RemoteProxy].self, from:data))
        #expect(graph.nodes.map(\.latencyLabel) == ["失败","未测","155 ms"])
        #expect(graph.nodes.map(\.latencyFailed) == [true,false,false])
    }

    @Test func qualityMergingAndRiskDirection() throws {
        let pure = Data(#"{"ip":"192.0.2.1","asn":64500,"asOrganization":"Test ISP","fraudScore":9,"isResidential":true,"isBroadcast":false}"#.utf8)
        let coffee = Data(#"{"ip":"192.0.2.1","trust_score":92,"countryCode":"US","registered_country_code":"US","is_vpn":false}"#.utf8)
        let result = try ExitProbe.combine(pure:pure,coffee:coffee)
        #expect(result.score == 91 && result.trust == 92)
        #expect(result.ai == 9 && result.tiktok == 9)
        #expect(result.isp == "AS64500 · Test ISP")
        #expect(result.residential == true && result.native == true)
        let incomplete = try ExitProbe.combine(pure:pure,coffee:nil)
        #expect(incomplete.trust == nil && incomplete.tiktok == nil)
        let different = Data(#"{"ip":"192.0.2.2","trust_score":99}"#.utf8)
        #expect(throws:MeridianError.noMeasurement) { _ = try ExitProbe.combine(pure:pure,coffee:different) }
        #expect(throws:MeridianError.noMeasurement) { _ = try ExitProbe.combine(pure:nil,coffee:nil) }
        #expect(throws:MeridianError.unsafeConfiguration) { _ = try ExitProbe(port:0) }
        _ = try ExitProbe(port:7897)
        #expect(!ExitProbe.isAddress("192.0.2.1/path"))
    }

    @Test func mediaDistinguishesLoginAndRestrictions() {
        #expect(ExitProbe.evaluate(.netflix,status:200,body:"og:video",location:"").status == .available)
        #expect(ExitProbe.evaluate(.claude,status:200,body:"hi",location:"/login").status == .inconclusive)
        #expect(ExitProbe.evaluate(.gemini,status:200,body:"not available in your region",location:"").status == .restricted)
        #expect(ExitProbe.evaluate(.youtube,status:200,body:"YouTube Premium is not available",location:"").status == .restricted)
        #expect(ExitProbe.evaluate(.chatgpt,status:403,body:"challenge",location:"").status == .inconclusive)
        #expect(ExitProbe.evaluate(.chatgpt,status:403,body:"unsupported_country",location:"").status == .restricted)
        #expect(ExitProbe.evaluate(.tiktok,status:503,body:"error",location:"").status == .error)
    }

    @Test func nestedSelectorAndCycle() throws {
        let raw = Data(#"""
        {
          "Main":{"type":"Selector","all":["Auto","A","B"],"now":"Auto"},
          "A":{"type":"Selector","all":["Main","east","west"],"now":"east"},
          "Auto":{"type":"URLTest","all":["east","west"],"now":"east"},
          "B":{"type":"Selector","all":["A","west"],"now":"east"},
          "east":{"type":"Vmess","history":[{"delay":31}]},
          "west":{"type":"Http"},
          "loop":{"type":"Selector","all":["loop"],"now":"loop"}
        }
        """#.utf8)
        let graph = NodeCatalogue(try JSONDecoder().decode([String:RemoteProxy].self,from:raw))
        #expect(graph.nodes.count == 2)
        #expect(graph.groups.count == 4)
        #expect(graph.selected(in:"Main") == "east")
        #expect(graph.selected(in:"loop") == nil)
        #expect(graph.route(to:"west",in:"Auto") == nil)
        #expect(graph.route(to:"missing",in:"Main") == nil)
        let writes = try #require(graph.route(to:"west",in:"Main"))
        #expect(writes.map(\.0) == ["Main","A"])
        #expect(writes.map(\.1) == ["A","west"])
    }

    @Test func sanitizedLogs() throws {
        let item = try JSONDecoder().decode(LiveLog.self,from:Data(#"{"type":"info","payload":"connect https://example.invalid/path?v=SECRET 192.0.2.1 token:SECRET"}"#.utf8))
        #expect(!item.sanitized.contains("SECRET"))
        #expect(!item.sanitized.contains("192.0.2.1"))
        #expect(!item.sanitized.contains("example.invalid"))
    }
}
