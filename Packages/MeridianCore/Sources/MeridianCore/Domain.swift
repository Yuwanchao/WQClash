import Foundation
import Network

public enum RouteMode: String, Codable, Sendable, CaseIterable {
    case rule, global, direct
    public var title: String {
        switch self { case .rule: "规则"; case .global: "全局"; case .direct: "直连" }
    }
}

public enum Region: String, Sendable, CaseIterable, Codable {
    case all, jp, hk, sg, us, tw, kr, gb, de, nl, fr, au, ca, br, cn
    case my, vn, ph, th, id, kh, india = "in", nz, kz, tr, az, iq, eg, ng, tg
    case ch, it, pl, at, cz, ro, dk, lt, si, mk, no, pe, mx, cl, local, other

    private static func names(_ identifier: String) -> [Region:String] {
        let locale = Locale(identifier:identifier)
        return Dictionary(uniqueKeysWithValues:allCases.filter { $0.rawValue.count == 2 }.map { region in
            let code = region.rawValue.uppercased()
            return (region,locale.localizedString(forRegionCode:code) ?? code)
        })
    }
    private static let chinese = names("zh_Hans_CN")
    private static let english = names("en_US")
    var englishName: String { Self.english[self] ?? "" }

    public var label: String {
        switch self {
        case .all: "全部地区"
        case .hk: "香港"
        case .tw: "台湾"
        case .cn: "中国大陆"
        case .local: "本机"
        case .other: "其他"
        default: Self.chinese[self] ?? rawValue.uppercased()
        }
    }

    public var flag: String {
        switch self {
        case .all: "🌐"
        case .tw: "TW"
        case .local: "◉"
        case .other: "◎"
        default: Self.flags[self] ?? rawValue.uppercased()
        }
    }

    private static let flags = Dictionary(uniqueKeysWithValues:allCases.filter { $0.rawValue.count == 2 }.map { region in
        let scalars = region.rawValue.unicodeScalars.compactMap { UnicodeScalar(0x1F1E6 + $0.value - 97) }
        return (region,String(String.UnicodeScalarView(scalars)))
    })
    static func region(forFlag flag: Character) -> Region? {
        flags.first { $0.value == String(flag) }?.key
    }
}

public struct FlightNode: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let short: String
    private let listedRegion: Region
    private let sample: NodePlace?
    private var estimatedPlace: NodePlace?
    public let displayTitle: String
    public let isInformational: Bool
    public let rateMultiplier: Double?
    public var lastExit: NodePlace?
    public let transport: String
    public var latency: Int?
    public var latencyFailed = false
    public var exitLookupFailed = false
    public var quality: Quality
    public var region: Region {
        if let code = quality.exitCountryCode { return Region(rawValue:code.lowercased()) ?? .other }
        return place?.region ?? listedRegion
    }
    public var flag: String { region.flag }
    /// A name-derived marker is never an exit observation. An IP response
    /// without a city also supersedes any previously cached location.
    public var verifiedPlace: NodePlace? {
        if let sample { return sample }
        if let detected = quality.exitPlace, detected.source == .exit { return detected }
        guard quality.ip == nil, let lastExit, lastExit.source == .previous else { return nil }
        return lastExit
    }

    /// Current routes can show this route's last measured city, never a
    /// name-derived estimate or an IP left over from the previous selection.
    public mutating func prepareExit(isCurrent: Bool, changed: Bool, now: Date = .now) {
        if isCurrent {
            estimatedPlace = nil
            if changed { clearExit(failed:false) }
        }
        let valid = 0..<ExitLocationCache.lifetime
        if let date = lastExit?.observedAt, !valid.contains(now.timeIntervalSince(date)) {
            lastExit = nil
        }
        if let date = quality.checkedAt, !valid.contains(now.timeIntervalSince(date)) {
            quality = Quality()
        }
    }

    public mutating func clearExit(failed: Bool) {
        if let measured = quality.exitPlace, measured.source == .exit {
            lastExit = measured.previous(at:quality.checkedAt)
        } else if quality.ip != nil {
            lastExit = nil
        }
        quality = Quality()
        exitLookupFailed = failed
    }

    public mutating func acceptExit(_ value: Quality) {
        var merged = value
        if merged.trust == nil, merged.ip != nil, merged.ip == quality.ip {
            merged.trust = quality.trust
            merged.native = merged.native ?? quality.native
            merged.ai = quality.ai
            merged.tiktok = quality.tiktok
        }
        quality = merged
        exitLookupFailed = false
        lastExit = merged.exitPlace?.previous(at:merged.checkedAt)
    }
    public var hasVerifiedLocation: Bool { verifiedPlace != nil }
    public var place: NodePlace? {
        if let verifiedPlace { return verifiedPlace }
        return isInformational || exitLookupFailed || quality.ip != nil ? nil : estimatedPlace
    }
    public var placeSummary: String {
        if isInformational { return "订阅信息" }
        if region == .local { return "直连" }
        if let place {
            switch place.source {
            case .estimated: return "预估 " + place.label
            case .previous: return "上次 " + place.label
            case .exit: return place.label + (quality.locationDisputed ? " · 有分歧" : "")
            case .sample: return place.label
            }
        }
        if exitLookupFailed { return "定位失败" }
        return quality.ip == nil ? "待定位" : "无坐标"
    }
    public var displayMeta: String { protocolLabel + " · " + placeSummary }
    public var locationHelp: String {
        guard let place else { return placeSummary }
        guard place.source == .exit, !quality.exitReports.isEmpty else { return place.explanation }
        return [place.explanation, quality.locationDetails].joined(separator:"\n")
    }
    public var stripLabel: String { flag + " " + displayTitle }
    public var compactStripLabel: String { stripLabel }
    public var location: GeoCoord? { place?.point }
    /// Only explicitly failed attempts or measured IPs without a position.
    /// Unchecked nodes are left alone when the user retries a group.
    public var needsExitRetry: Bool {
        !isInformational && region != .local && sample == nil && (exitLookupFailed || (quality.ip != nil && !hasVerifiedLocation))
    }
    public var mapLabel: String { place?.label ?? short }
    public var title: String { id == name ? short : name }
    public var latencyLabel: String { latency.map { "\($0) ms" } ?? (latencyFailed ? "失败" : "未测") }
    public var protocolLabel: String {
        switch transport.lowercased() {
        case "vless", "ss", "ssr", "tuic", "http", "socks5": transport.uppercased()
        case "vmess": "VMess"
        case "hysteria2", "hy2": "HY2"
        case "anytls": "AnyTLS"
        case "wireguard": "WireGuard"
        case "trojan": "Trojan"
        default: transport
        }
    }
    public var summary: String { displayTitle }

    public var multiplierBadge: String? {
        guard let rate = rateMultiplier, abs(rate - 1.0) >= 0.05 else { return nil }
        if rate.rounded() == rate { return "\(Int(rate))x" }
        return String(format: "%.1fx", rate)
    }

    public init(id: String, name: String, short: String, region: Region, location: GeoCoord?,
                transport: String, latency: Int? = nil, quality: Quality = .init(), place: NodePlace? = nil) {
        self.id = id
        self.name = name
        self.short = short
        self.listedRegion = region
        let rawTitle = id == name ? short : name
        self.displayTitle = NodeGeography.displayTitle(rawTitle)
        self.isInformational = NodeGeography.isInformational(name)
        self.rateMultiplier = NodeGeography.rateMultiplier(name)
        self.estimatedPlace = self.isInformational ? nil : (place?.source == .estimated ? place : nil)
        self.sample = place?.isVerified == true ? place : location.map { NodePlace(point:$0,label:short,source:.sample) }
        self.transport = transport
        self.latency = latency
        self.quality = quality
    }

    init(name: String, transport: String, latency: Int?, metadata: NodeGeography.Metadata, quality: Quality = .init()) {
        self.id = name
        self.name = name
        self.short = metadata.short
        self.listedRegion = metadata.listedRegion
        self.sample = nil
        self.estimatedPlace = metadata.isInformational ? nil : metadata.estimatedPlace
        self.displayTitle = metadata.displayTitle
        self.isInformational = metadata.isInformational
        self.rateMultiplier = metadata.rateMultiplier
        self.transport = transport
        self.latency = latency
        self.quality = quality
    }

    public static func live(_ name: String, type: String, latency: Int?) -> Self {
        Self(name: name, transport: type, latency: latency, metadata: NodeGeography.classify(name: name, type: type))
    }

    public static func best(in nodes: [Self], region: Region) -> Self? {
        let candidates = nodes.filter {
            (region == .all || $0.region == region) &&
            !$0.isInformational &&
            $0.region != .local &&
            !$0.latencyFailed &&
            ($0.latency != nil || $0.quality.score != nil)
        }
        guard !candidates.isEmpty else { return nil }
        let affordable = candidates.filter { ($0.rateMultiplier ?? 1.0) <= 1.5 }
        let pool = affordable.isEmpty ? candidates : affordable
        return pool.max { $0.weight < $1.weight }
    }
    private var weight: Double {
        let scorePart = Double(quality.score ?? 82) * 0.6
        let rttPart = Double(latency ?? 2000) * 0.35
        let ratePenalty = max(0, (rateMultiplier ?? 1.0) - 1.0) * 18
        return scorePart - rttPart - ratePenalty
    }
}

/// All reports in one measurement refer to the same observed address.
/// Provider details are transient and never enter the on-disk city cache.
public struct ExitLocationReport: Equatable, Sendable {
    public enum Provider: String, Sendable {
        case pure = "IPPure", ipsb = "IP.SB", coffee = "Net.Coffee"
    }
    public let provider: Provider
    public let countryCode: String?
    public let place: NodePlace?
    public let hasCity: Bool

    public var label: String {
        let country = countryCode.map { Region(rawValue:$0.lowercased())?.label ?? $0 }
        guard let place, hasCity else { return country ?? place?.label ?? "无城市信息" }
        guard let country, country != place.label else { return place.label }
        return country + " · " + place.label
    }
}

public struct Quality: Equatable, Sendable {
    public var ip: String?
    public var isp: String?
    public var score: Int?
    public var trust: Int?
    public var residential: Bool?
    public var native: Bool?
    public var ai: Int?
    public var tiktok: Int?
    public var checkedAt: Date?
    public var exitPlace: NodePlace?
    public var exitCountryCode: String?
    public internal(set) var exitReports: [ExitLocationReport] = []
    public var mapProvider: ExitLocationReport.Provider? {
        guard let exitPlace else { return nil }
        return exitReports.first { $0.place == exitPlace }?.provider
    }
    public var locationDisputed: Bool {
        let countries = Set(exitReports.compactMap(\.countryCode))
        let cities = Set(exitReports.filter(\.hasCity).compactMap { $0.place?.label.lowercased() })
        return countries.count > 1 || cities.count > 1
    }
    public var locationDetails: String {
        exitReports.map { report in
            report.provider.rawValue + "   " + report.label + (report.provider == mapProvider ? "（地图）" : "")
        }.joined(separator:"\n")
    }
    public init(ip: String? = nil, isp: String? = nil, score: Int? = nil, trust: Int? = nil,
                residential: Bool? = nil, native: Bool? = nil, ai: Int? = nil,
                tiktok: Int? = nil, checkedAt: Date? = nil) {
        self.ip = ip
        self.isp = isp
        self.score = score
        self.trust = trust
        self.residential = residential
        self.native = native
        self.ai = ai
        self.tiktok = tiktok
        self.checkedAt = checkedAt
    }
    public func address(masked: Bool) -> String {
        guard let ip else { return "未检测" }
        if !masked { return ip }
        let parts = ip.split(separator: ".")
        if parts.count == 4 { return parts.prefix(2).joined(separator: ".") + ".•••.•••" }
        return "••••:••••:••••"
    }
}

public struct FlightGroup: Equatable, Identifiable, Sendable {
    public var id: String { name }
    public let name: String
    public var selected: String?
    public let members: [String]
    public var automatic: Bool
    public init(_ name: String, selected: String?, members: [String], automatic: Bool = false) {
        self.name = name
        self.selected = selected
        self.members = members
        self.automatic = automatic
    }
}

public struct Policy: Equatable, Sendable, Identifiable {
    public let id: Int
    public let type: String
    public let pattern: String
    public let target: String
    public init(_ id: Int, _ type: String, _ pattern: String, _ target: String) {
        self.id = id
        self.type = type
        self.pattern = pattern
        self.target = target
    }
}

public struct RuleMatch: Equatable, Sendable {
    public let policy: Policy
    public let approximate: Bool
}

public enum RuleEngine {
    public static func domain(_ raw: String) -> String? {
        let text = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count < 2048, !text.contains(" ") else { return nil }
        if IPv6Address(text) != nil { return text }
        let normalized = text.contains("://") ? text : "https://" + text
        guard let host = URLComponents(string: normalized)?.host, !host.isEmpty else { return nil }
        let stripped = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
        return stripped.trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }

    private static func matchesCIDR(_ ipText: String, pattern: String) -> Bool {
        let parts = pattern.split(separator: "/", maxSplits: 1)
        guard parts.count == 2, let prefix = Int(parts[1].filter(\.isNumber)) else { return false }
        let networkText = String(parts[0]).trimmingCharacters(in: .whitespaces)
        if let ip = IPv4Address(ipText), let net = IPv4Address(networkText), (0...32).contains(prefix) {
            if prefix == 0 { return true }
            let a = ip.rawValue.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            let b = net.rawValue.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            let mask = UInt32.max << (32 - prefix)
            return (a & mask) == (b & mask)
        }
        if let ip = IPv6Address(ipText), let net = IPv6Address(networkText), (0...128).contains(prefix) {
            if prefix == 0 { return true }
            let a = Array(ip.rawValue), b = Array(net.rawValue)
            let fullBytes = prefix / 8, remBits = prefix % 8
            if a.prefix(fullBytes) != b.prefix(fullBytes) { return false }
            if remBits == 0 { return true }
            let mask = UInt8(0xFF) << (8 - remBits)
            return (a[fullBytes] & mask) == (b[fullBytes] & mask)
        }
        return false
    }

    public static func match(_ raw: String, policies: [Policy], demo: Bool = false) -> RuleMatch? {
        guard let host = domain(raw), !host.isEmpty else { return nil }
        let isIPLiteral = IPv4Address(host) != nil || IPv6Address(host) != nil
        var approximate = false
        func suffix(_ domain: String) -> Bool {
            let clean = domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))
            guard !clean.isEmpty else { return false }
            return host == clean || host.hasSuffix("." + clean)
        }
        for rule in policies {
            let patterns = rule.pattern.lowercased().components(separatedBy: " / ")
            let matches: Bool
            switch rule.type.uppercased().replacingOccurrences(of: "-", with: "") {
            case "DOMAIN": matches = patterns.contains(host)
            case "DOMAINSUFFIX": matches = !isIPLiteral && patterns.contains(where: suffix)
            case "DOMAINKEYWORD": matches = patterns.contains(where: host.contains)
            case "IPCIDR", "IPCIDR6":
                if isIPLiteral {
                    matches = patterns.contains { matchesCIDR(host, pattern: $0) }
                } else {
                    approximate = true
                    continue
                }
            case "MATCH", "FINAL": matches = true
            case "GEOSITE" where demo:
                matches = ["icloud.com", "apple.com", "icloud.cn", "cn"].contains(where: suffix)
            default:
                approximate = true
                continue
            }
            if matches { return RuleMatch(policy: rule, approximate: approximate) }
        }
        return nil
    }
}

public struct Flow: Identifiable, Sendable, Equatable {
    public let id: String
    public let host: String
    public let process: String
    public let rule: String
    public let chain: String
    public let speed: Double
    public let udp: Bool
    public let totalBytes: Int64

    public init(id: String, host: String, process: String, rule: String, chain: String, speed: Double, udp: Bool, totalBytes: Int64 = 0) {
        self.id = id
        self.host = host
        self.process = process
        self.rule = rule
        self.chain = chain
        self.speed = speed
        self.udp = udp
        self.totalBytes = totalBytes
    }
    public func matches(_ query: String) -> Bool {
        let transport = udp ? "UDP" : "TCP"
        return query.isEmpty || [host, process, chain, displayChain, rule, transport].contains(where: { $0.localizedCaseInsensitiveContains(query) })
    }

    public var displayChain: String {
        var text = chain.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.uppercased() == "DIRECT" { return "直连放行" }
        for prefix in ["PROXY · ", "GLOBAL · ", "Proxy · ", "Global · "] where text.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
            break
        }
        let filtered = String(text.unicodeScalars.filter { scalar in
            !(0x1F1E6...0x1F1FF).contains(scalar.value) &&
            ![0x26A1, 0x1F525, 0x2728, 0xFE0F].contains(scalar.value)
        })
        let collapsed = filtered.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .replacingOccurrences(of: "· ·", with: "·")
            .trimmingCharacters(in: CharacterSet(charactersIn: " -|·•/｜"))
        let cleaned = NodeGeography.displayTitle(collapsed)
        return cleaned.isEmpty ? text : cleaned
    }
}

public struct HostFlowGroup: Identifiable, Sendable, Equatable {
    public let id: String
    public let host: String
    public let chain: String
    public let processSummary: String
    public let count: Int
    public let speed: Double
    public let totalBytes: Int64

    public init(
        id: String,
        host: String,
        chain: String,
        processSummary: String,
        count: Int,
        speed: Double,
        totalBytes: Int64
    ) {
        self.id = id
        self.host = host
        self.chain = chain
        self.processSummary = processSummary
        self.count = count
        self.speed = speed
        self.totalBytes = totalBytes
    }

    public static func aggregate(_ links: [Flow]) -> [HostFlowGroup] {
        var buckets: [String: (host: String, chain: String, process: String, count: Int, speed: Double, bytes: Int64)] = [:]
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
                buckets[key] = (item.host, item.displayChain, item.process, 1, item.speed, item.totalBytes)
            }
        }
        let items = buckets.map { key, v in
            HostFlowGroup(
                id: key,
                host: v.host,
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
}

public struct LogItem: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let time: Date
    public let level: String
    public let text: String
    public init(_ level: String, _ text: String, time: Date = .now) {
        self.id = UUID()
        self.level = level.uppercased()
        self.text = text
        self.time = time
    }
}

public struct RatePoint: Sendable, Equatable {
    public let time: Date
    public let down: Double
    public let up: Double
    public init(at time: Date = .now, down: Double, up: Double) {
        self.time = time
        self.down = max(down, 0)
        self.up = max(up, 0)
    }
}

public struct RateHistory: Sendable {
    public private(set) var points: [RatePoint] = []
    public init() {}
    public mutating func append(_ point: RatePoint) {
        if let last = points.last, point.time < last.time { points.removeAll() }
        if points.last?.time == point.time { points.removeLast() }
        points.append(point)
        if let first = points.firstIndex(where: { point.time.timeIntervalSince($0.time) <= 3600 }), first > 0 {
            points.removeFirst(first)
        }
        if points.count > 3601 { points.removeFirst(points.count - 3601) }
    }

    /// Reduce to visible peaks while retaining actual sample timestamps for hover readouts.
    public func window(minutes: Int, limit: Int = 160) -> [RatePoint] {
        guard let last = points.last else { return [] }
        let visible = points.filter { last.time.timeIntervalSince($0.time) <= Double(minutes * 60) }
        guard limit > 2, visible.count > limit, let first = visible.first else { return visible }
        let stride = Double(visible.count - 2) / Double(limit - 2)
        var bucketed = [first]
        for index in 0..<(limit - 2) {
            let a = 1 + Int(Double(index) * stride)
            let b = min(visible.count - 1, 1 + Int(Double(index + 1) * stride))
            if let peak = visible[a..<b].max(by: { $0.up + $0.down < $1.up + $1.down }) {
                bucketed.append(peak)
            }
        }
        bucketed.append(last)
        return bucketed
    }
}
