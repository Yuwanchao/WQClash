import Foundation
import os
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

    @Test func locateReturnsEarlyWhenIPPureResolvesCityAndCancelsSlowIPSB() async throws {
        let tokyo = Data(#"{"ip":"192.0.2.10","countryCode":"JP","city":"Tokyo"}"#.utf8)
        let delhi = Data(#"{"ip":"192.0.2.10","country_code":"IN","city":"Delhi","latitude":28.61,"longitude":77.21}"#.utf8)
        let ipsbCancelled = OSAllocatedUnfairLock(initialState: false)
        let coffeeCalled = OSAllocatedUnfairLock(initialState: false)

        let singleStart = ContinuousClock.now
        let single = try await ExitProbe.locate(
            timeout: 5,
            current: false,
            pure: { _ in
                try await Task.sleep(for: .milliseconds(20))
                return tokyo
            },
            ipsb: { _ in
                do {
                    try await Task.sleep(for: .milliseconds(1500))
                } catch {
                    ipsbCancelled.withLock { $0 = true }
                    throw error
                }
                return delhi
            },
            coffee: { _ in
                coffeeCalled.withLock { $0 = true }
                throw MeridianError.noMeasurement
            }
        )
        let singleElapsed = ContinuousClock.now - singleStart

        #expect(single.exitPlace?.label == "东京")
        #expect(single.mapProvider == .pure)
        #expect(single.exitCountryCode == "JP")
        #expect(singleElapsed < .milliseconds(500))
        #expect(ipsbCancelled.withLock { $0 })
        #expect(!coffeeCalled.withLock { $0 })

        // Simulate 12 nodes across 6 concurrent exit lanes; without early return
        // two waves would stall for ~3000 ms on the 1500 ms IP.SB straggler.
        let batchStart = ContinuousClock.now
        let batchResults = try await withThrowingTaskGroup(of: Quality.self) { group in
            let totalNodes = 12
            let lanes = 6
            var nextIndex = 0

            func addNode(_ index: Int) {
                let ip = "192.0.2.\(20 + index)"
                let purePayload = Data("{\"ip\":\"\(ip)\",\"countryCode\":\"JP\",\"city\":\"Tokyo\"}".utf8)
                let ipsbPayload = Data("{\"ip\":\"\(ip)\",\"country_code\":\"IN\",\"city\":\"Delhi\",\"latitude\":28.61,\"longitude\":77.21}".utf8)
                group.addTask {
                    try await ExitProbe.locate(
                        timeout: 5,
                        current: false,
                        pure: { _ in
                            try await Task.sleep(for: .milliseconds(20))
                            return purePayload
                        },
                        ipsb: { _ in
                            try await Task.sleep(for: .milliseconds(1500))
                            return ipsbPayload
                        },
                        coffee: { _ in
                            throw MeridianError.noMeasurement
                        }
                    )
                }
            }

            while nextIndex < min(lanes, totalNodes) {
                addNode(nextIndex)
                nextIndex += 1
            }

            var collected: [Quality] = []
            collected.reserveCapacity(totalNodes)
            for try await quality in group {
                collected.append(quality)
                if nextIndex < totalNodes {
                    addNode(nextIndex)
                    nextIndex += 1
                }
            }
            return collected
        }
        let batchElapsed = ContinuousClock.now - batchStart

        #expect(batchResults.count == 12)
        #expect(batchResults.allSatisfy { $0.exitPlace?.label == "东京" && $0.mapProvider == .pure })
        #expect(batchElapsed < .milliseconds(1000))
    }

    @Test func locatePreservesDisputeWhenIPSBFinishesFirstOrCurrentNodeIsMeasured() async throws {
        let tokyo = Data(#"{"ip":"192.0.2.40","countryCode":"JP","city":"Tokyo"}"#.utf8)
        let delhi = Data(#"{"ip":"192.0.2.40","country_code":"IN","city":"Delhi","latitude":28.61,"longitude":77.21}"#.utf8)

        let fastIPSB = try await ExitProbe.locate(
            timeout: 5,
            current: false,
            pure: { _ in
                try await Task.sleep(for: .milliseconds(40))
                return tokyo
            },
            ipsb: { _ in
                try await Task.sleep(for: .milliseconds(10))
                return delhi
            },
            coffee: { _ in
                throw MeridianError.noMeasurement
            }
        )
        #expect(fastIPSB.mapProvider == .pure)
        #expect(fastIPSB.exitPlace?.label == "东京")
        #expect(fastIPSB.locationDisputed)
        #expect(fastIPSB.exitReports.map(\.provider) == [.pure, .ipsb])

        let currentNode = try await ExitProbe.locate(
            timeout: 5,
            current: true,
            pure: { _ in
                try await Task.sleep(for: .milliseconds(15))
                return tokyo
            },
            ipsb: { _ in
                try await Task.sleep(for: .milliseconds(80))
                return delhi
            },
            coffee: { _ in
                throw MeridianError.noMeasurement
            }
        )
        #expect(currentNode.mapProvider == .pure)
        #expect(currentNode.exitPlace?.label == "东京")
        #expect(currentNode.locationDisputed)
        #expect(currentNode.exitReports.map(\.provider) == [.pure, .ipsb])
    }

    @Test func locateFallsBackToIPSBAndCoffeeWhenIPPureOmitsCityOrFails() async throws {
        let countryOnlyPure = Data(#"{"ip":"192.0.2.50","countryCode":"US"}"#.utf8)
        let sanJoseIPSB = Data(#"{"ip":"192.0.2.50","country_code":"US","city":"San Jose"}"#.utf8)
        let newYorkCoffee = Data(#"{"ip":"192.0.2.50","countryCode":"US","city":"New York","latitude":40.712,"longitude":-74.006}"#.utf8)

        let coffeeCallsForIPSB = OSAllocatedUnfairLock(initialState: 0)
        let fromIPSB = try await ExitProbe.locate(
            timeout: 5,
            current: false,
            pure: { _ in countryOnlyPure },
            ipsb: { _ in
                try await Task.sleep(for: .milliseconds(30))
                return sanJoseIPSB
            },
            coffee: { _ in
                coffeeCallsForIPSB.withLock { $0 += 1 }
                return newYorkCoffee
            }
        )
        #expect(fromIPSB.mapProvider == .ipsb)
        #expect(fromIPSB.exitPlace?.label == "圣何塞")
        #expect(coffeeCallsForIPSB.withLock { $0 } == 0)

        let fromCoffeeAfterPartialPure = try await ExitProbe.locate(
            timeout: 5,
            current: false,
            pure: { _ in countryOnlyPure },
            ipsb: { _ in throw MeridianError.noMeasurement },
            coffee: { _ in newYorkCoffee }
        )
        #expect(fromCoffeeAfterPartialPure.mapProvider == .coffee)
        #expect(fromCoffeeAfterPartialPure.exitPlace?.label == "纽约")

        let coffeeCallsForDeadScan = OSAllocatedUnfairLock(initialState: 0)
        await #expect(throws: MeridianError.noMeasurement) {
            _ = try await ExitProbe.locate(
                timeout: 5,
                current: false,
                pure: { _ in throw MeridianError.noMeasurement },
                ipsb: { _ in throw MeridianError.noMeasurement },
                coffee: { _ in
                    coffeeCallsForDeadScan.withLock { $0 += 1 }
                    return newYorkCoffee
                }
            )
        }
        #expect(coffeeCallsForDeadScan.withLock { $0 } == 0)

        let fromCoffeeForCurrent = try await ExitProbe.locate(
            timeout: 5,
            current: true,
            pure: { _ in throw MeridianError.noMeasurement },
            ipsb: { _ in throw MeridianError.noMeasurement },
            coffee: { _ in newYorkCoffee }
        )
        #expect(fromCoffeeForCurrent.mapProvider == .coffee)
        #expect(fromCoffeeForCurrent.exitPlace?.label == "纽约")
    }
}
