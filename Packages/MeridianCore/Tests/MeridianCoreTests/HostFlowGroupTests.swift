import Foundation
import Testing
@testable import MeridianCore

struct HostFlowGroupTests {
    private static func referenceAggregate(_ links: [Flow]) -> [HostFlowGroup] {
        var buckets: [String: (chain: String, process: String, count: Int, speed: Double, bytes: Int64)] = [:]
        for item in links {
            let key = item.host.lowercased()
            if var existing = buckets[key] {
                if item.speed > existing.speed {
                    existing.chain = item.displayChain
                    existing.process = item.process
                }
                existing.count += 1
                existing.speed += item.speed
                existing.bytes += item.totalBytes
                buckets[key] = existing
            } else {
                buckets[key] = (item.displayChain, item.process, 1, item.speed, item.totalBytes)
            }
        }
        let items = buckets.map { key, v in
            HostFlowGroup(
                id: key,
                host: links.first { $0.host.lowercased() == key }?.host ?? key,
                chain: v.chain,
                processSummary: v.process,
                count: v.count,
                speed: v.speed,
                totalBytes: v.bytes
            )
        }
        return items.sorted { a, b in
            let qa = a.speed >= 4096 ? Int64(a.speed / 2048) : 0
            let qb = b.speed >= 4096 ? Int64(b.speed / 2048) : 0
            if qa != qb { return qa > qb }
            if (a.speed > 64) != (b.speed > 64) { return a.speed > 64 }
            if a.totalBytes != b.totalBytes { return a.totalBytes > b.totalBytes }
            return a.id < b.id
        }
    }

    @Test func emptyInputReturnsEmptyGroups() {
        #expect(HostFlowGroup.aggregate([]).isEmpty)
    }

    @Test func preservesFirstSeenHostCasingForASCIIAndUnicode() throws {
        let flows = [
            Flow(id: "1", host: "Api.GitHub.COM", process: "git", rule: "MATCH", chain: "PROXY · US", speed: 100, udp: false, totalBytes: 500),
            Flow(id: "2", host: "api.github.com", process: "Safari", rule: "MATCH", chain: "PROXY · JP", speed: 200, udp: false, totalBytes: 700),
            Flow(id: "3", host: "ÜBER.Example.ORG", process: "curl", rule: "MATCH", chain: "DIRECT", speed: 50, udp: false, totalBytes: 100),
            Flow(id: "4", host: "über.example.org", process: "Safari", rule: "MATCH", chain: "PROXY · SG", speed: 20, udp: false, totalBytes: 250)
        ]

        let groups = HostFlowGroup.aggregate(flows)
        #expect(groups.count == 2)

        let github = try #require(groups.first { $0.id == "api.github.com" })
        #expect(github.host == "Api.GitHub.COM")
        #expect(github.count == 2)
        #expect(github.speed == 300)
        #expect(github.totalBytes == 1200)

        let unicode = try #require(groups.first { $0.id == "über.example.org" })
        #expect(unicode.host == "ÜBER.Example.ORG")
        #expect(unicode.count == 2)
        #expect(unicode.speed == 70)
        #expect(unicode.totalBytes == 350)
    }

    @Test func updatesChainAndProcessOnlyWhenItemSpeedExceedsCumulativeSpeed() throws {
        let flows = [
            Flow(id: "1", host: "cdn.example.com", process: "Safari", rule: "MATCH", chain: "DIRECT", speed: 100, udp: false, totalBytes: 1000),
            Flow(id: "2", host: "CDN.example.com", process: "EqualSpeed", rule: "MATCH", chain: "PROXY · JP", speed: 100, udp: false, totalBytes: 2000),
            Flow(id: "3", host: "cdn.EXAMPLE.com", process: "Winner", rule: "MATCH", chain: "PROXY · 🇺🇸 US-01", speed: 250, udp: false, totalBytes: 3000),
            Flow(id: "4", host: "cdn.example.com", process: "BelowCumulative", rule: "MATCH", chain: "PROXY · HK", speed: 400, udp: false, totalBytes: 4000)
        ]

        let groups = HostFlowGroup.aggregate(flows)
        #expect(groups.count == 1)

        let group = try #require(groups.first)
        #expect(group.id == "cdn.example.com")
        #expect(group.host == "cdn.example.com")
        #expect(group.count == 4)
        #expect(group.speed == 850)
        #expect(group.totalBytes == 10_000)
        #expect(group.processSummary == "Winner")
        #expect(group.chain == flows[2].displayChain)
    }

    @Test func sortAppliesAllFourTieBreakersInOrder() {
        let flows = [
            // Tier 1: quantized speed (>= 4096 ? Int64(speed / 2048) : 0)
            // q = 3 (6144 / 2048 = 3)
            Flow(id: "q3", host: "z-fast.example", process: "p", rule: "r", chain: "DIRECT", speed: 6144, udp: false, totalBytes: 1),
            // q = 2 (both 4096 and 6143 quantize to 2; higher totalBytes wins)
            Flow(id: "q2-low-bytes", host: "a-mid.example", process: "p", rule: "r", chain: "DIRECT", speed: 6143, udp: false, totalBytes: 100),
            Flow(id: "q2-high-bytes", host: "b-mid.example", process: "p", rule: "r", chain: "DIRECT", speed: 4096, udp: false, totalBytes: 500),
            // Tier 2: speed > 64 beats speed <= 64 when quantized speed is 0 (speed < 4096)
            Flow(id: "active-small", host: "z-active.example", process: "p", rule: "r", chain: "DIRECT", speed: 65, udp: false, totalBytes: 10),
            Flow(id: "idle-huge", host: "a-idle.example", process: "p", rule: "r", chain: "DIRECT", speed: 64, udp: false, totalBytes: 999_999),
            // Tier 3: totalBytes descending when both q == 0 and speed > 64
            Flow(id: "active-bytes-high", host: "m-active.example", process: "p", rule: "r", chain: "DIRECT", speed: 120, udp: false, totalBytes: 5_000),
            // Tier 4: id ascending when quantized speed, active flag, and totalBytes all tie
            Flow(id: "tie-b", host: "Beta.Tie.example", process: "p", rule: "r", chain: "DIRECT", speed: 10, udp: false, totalBytes: 50),
            Flow(id: "tie-a", host: "Alpha.Tie.example", process: "p", rule: "r", chain: "DIRECT", speed: 20, udp: false, totalBytes: 50)
        ]

        let sortedIDs = HostFlowGroup.aggregate(flows).map(\.id)
        #expect(sortedIDs == [
            "z-fast.example",
            "b-mid.example",
            "a-mid.example",
            "m-active.example",
            "z-active.example",
            "a-idle.example",
            "alpha.tie.example",
            "beta.tie.example"
        ])
    }

    @Test func scalesLinearlyAndMatchesReferenceOn1000FlowsAcross800Hosts() {
        let hostCount = 800
        let flowCount = 1_000
        let chains = ["DIRECT", "PROXY · 🇯🇵 JP-01", "GLOBAL · 🇺🇸 US-02", "PROXY · 🇸🇬 SG-03"]
        let processes = ["Safari", "Cursor", "git-remote-https", "cloudd", "Mail"]

        let flows: [Flow] = (0..<flowCount).map { i in
            let hostIndex = i < hostCount ? i : (i * 7) % hostCount
            let baseHost = "host-\(String(format: "%04d", hostIndex)).example.com"
            let host = (i % 3 == 0) ? baseHost.uppercased() : ((i % 3 == 1) ? baseHost.capitalized : baseHost)
            let speed = Double((i * 137) % 12_000)
            let totalBytes = Int64(((i * 977) % 50_000) + 1)
            return Flow(
                id: "flow-\(i)",
                host: host,
                process: processes[i % processes.count],
                rule: "MATCH",
                chain: chains[i % chains.count],
                speed: speed,
                udp: i % 5 == 0,
                totalBytes: totalBytes
            )
        }

        let expected = Self.referenceAggregate(flows)

        let clock = ContinuousClock()
        var actual: [HostFlowGroup] = []
        let elapsed = clock.measure {
            actual = HostFlowGroup.aggregate(flows)
        }

        #expect(actual.count == hostCount)
        #expect(actual == expected)
        #expect(elapsed < .seconds(2))
    }
}
