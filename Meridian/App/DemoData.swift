import Foundation
import MeridianCore

enum DemoData {
    static let nodes: [FlightNode] = [
        node("us-02", "美国 · 洛杉矶 02", "洛杉矶 02", .us, 34.05, -118.24, "VLESS", 166, 91, 92, "198.51.100.24", "AS64500 · Example ISP"),
        node("us-05", "美国 · 硅谷 05", "硅谷 05", .us, 37.55, -122.25, "Trojan", 152, 89, 91, "198.51.100.142", "AS46375 · Sonic.net"),
        node("jp-01", "日本 · 东京 01", "东京 01", .jp, 35.68, 139.69, "Hysteria2", 48, 96, 95, "203.0.113.48", "AS2497 · IIJ Corp"),
        node("jp-04", "日本 · 大阪 04", "大阪 04", .jp, 34.69, 135.50, "Hysteria2", 54, 93, 94, "203.0.113.104", "AS4713 · NTT Comm"),
        node("hk-03", "香港 · 03", "香港 03", .hk, 22.32, 114.17, "Trojan", 72, 94, 90, "192.0.2.88", "AS4760 · HKT Limited"),
        node("sg-02", "新加坡 · 02", "新加坡 02", .sg, 1.35, 103.82, "VLESS", 88, 68, 78, "198.51.100.91", "AS7473 · Singtel")
    ]

    private static func node(_ id: String, _ name: String, _ short: String, _ region: Region,
                             _ lat: Double, _ lon: Double, _ type: String, _ lag: Int, _ score: Int,
                             _ trust: Int, _ ip: String, _ isp: String) -> FlightNode {
        FlightNode(id: id, name: name, short: short, region: region, location: GeoCoord(lat, lon),
                   transport: type, latency: lag,
                   quality: Quality(ip: ip, isp: isp, score: score, trust: trust, residential: score > 80,
                                    native: trust >= 88, ai: min(10, score / 10 + 1),
                                    tiktok: min(10, trust / 10 + 1), checkedAt: Date.now.addingTimeInterval(-240)))
    }

    static let counts: [Region: Int] = [.all: 28, .us: 9, .jp: 8, .hk: 6, .sg: 5]
    static var groups: [FlightGroup] {
        let ids = nodes.map(\.id)
        return [FlightGroup("节点选择", selected: "us-02", members: ids),
                FlightGroup("AI 服务", selected: "us-02", members: ids),
                FlightGroup("流媒体", selected: "jp-01", members: ids),
                FlightGroup("自动优选", selected: "jp-01", members: ids, automatic: true)]
    }
    static let rules = [
        Policy(0, "DOMAIN-SUFFIX", "openai.com / anthropic.com / claude.ai / chatgpt.com", "AI 服务"),
        Policy(1, "DOMAIN-SUFFIX", "googlevideo.com / youtube.com / netflix.com", "流媒体"),
        Policy(2, "GEOSITE", "apple-cn / icloud", "DIRECT"),
        Policy(3, "MATCH", "默认兜底流量", "节点选择")
    ]
    static let links: [Flow] = {
        let primary: [(String, String, String, String, Double)] = [
            ("objects.githubusercontent.com", "git-remote-https", "RuleSet(Dev)", "节点选择 · 美国", 8.42),
            ("rr3---sn-n4v7sney.googlevideo.com", "Safari", "GeoSite(youtube)", "流媒体 · 日本", 3.10),
            ("api.openai.com", "Cursor", "RuleSet(AI)", "AI 服务 · 美国", 412/1024),
            ("gateway.icloud.com", "cloudd", "GeoSite(apple-cn)", "直连放行", 96/1024),
            ("api.linear.app", "Linear", "MATCH", "节点选择 · 美国", 18/1024)
        ]
        let others = ["cdn.example.org", "api.example.com", "assets.example.net", "sync.example.com",
                      "images.example.org", "status.example.net", "docs.example.com", "app.example.org"]
        return (0..<43).map { i in
            let row = primary[min(i, primary.count - 1)]
            if i < primary.count {
                return Flow(id: "sample-\(i)", host: row.0, process: row.1, rule: row.2, chain: row.3, speed: row.4 * 1048576, udp: false)
            }
            return Flow(id: "sample-\(i)", host: others[i%others.count],
                        process: ["Safari", "WQClash", "Mail", "Finder"][i%4], rule: "MATCH",
                        chain: "节点选择 · 美国", speed: Double(43-i)*395, udp: i >= 38)
        }
    }()

    static var logs: [LogItem] {
        [
            LogItem("INFO", "[TCP] api.openai.com:443 → RuleSet(AI) → 美国 · 洛杉矶 02", time: .now.addingTimeInterval(-10)),
            LogItem("DNS", "objects.githubusercontent.com → Fake-IP 198.18.0.42 (0.4ms)", time: .now.addingTimeInterval(-7)),
            LogItem("WARN", "[UDP] 新加坡 · 02 延迟轻微波动 (112ms)，保持当前航线", time: .now.addingTimeInterval(-4)),
            LogItem("INFO", "[TCP] gateway.icloud.com:443 → DIRECT")
        ]
    }

    static let down = [4.2,6.1,7.4,6.8,7.2,5.4,10.6,18.4,15.8,9.2,3.8,2.6,4.9,13.4,24.8,28.7,23.1,14.5,6.2,4.8,12.4]
    static let up = [1.1,1.3,1.5,1.4,1.2,1.6,2.2,3.1,2.4,1.9,1.5,1.4,1.8,2.6,2.9,3.2,2.8,2.1,1.7,1.6,1.86]
    static func history() -> RateHistory {
        var chart = RateHistory()
        let now = Date()
        for i in 0...120 {
            let index = i < 100 ? ((i * 3 + i/6) % 21) : i - 100
            chart.append(.init(at: now.addingTimeInterval(Double(i-120)*30),
                               down: down[index]*1048576, up: up[index]*1048576))
        }
        return chart
    }
}
