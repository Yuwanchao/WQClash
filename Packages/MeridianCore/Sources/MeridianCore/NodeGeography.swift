import Foundation

/// Keep the subscription's exact name as the controller key. Geography and
/// presentation are derived independently and never written back to the file.
public struct NodePlace: Sendable, Equatable, Codable {
    public enum Source: String, Sendable, Codable {
        case sample, exit, previous, estimated
        public var isVerified: Bool { self != .estimated }
    }
    public let point: GeoCoord
    public let label: String
    public let source: Source
    public let region: Region?
    private(set) var observedAt: Date?

    init(point: GeoCoord, label: String, source: Source, region: Region? = nil) {
        self.point = point
        self.label = label
        self.source = source
        self.region = region
    }

    public var isVerified: Bool { source.isVerified }

    public var previous: NodePlace {
        guard source == .exit else { return self }
        return NodePlace(point:point,label:label,source:.previous,region:region)
    }

    func previous(at date: Date?) -> NodePlace {
        var value = previous
        if value.source == .previous { value.observedAt = date }
        return value
    }

    public var explanation: String {
        switch source {
        case .sample: "演示航线"
        case .previous: "上次出口 · " + label
        case .exit: "出口 IP 定位 · " + label
        case .estimated: "按名称预估 · \(label)（切换后实测校准）"
        }
    }
}

enum NodeGeography {
    private struct Landmark: Sendable {
        let name: String
        let region: Region
        let point: GeoCoord
        let pattern: NSRegularExpression

        init(_ name: String, _ region: Region, _ lat: Double, _ lon: Double, _ aliases: String) {
            self.name = name
            self.region = region
            self.point = GeoCoord(lat, lon)
            // Codes work next to digits and CJK text, but not inside words like "PLUS".
            let title = name == "罗马" ? "罗马(?!尼)" : name
            pattern = try! NSRegularExpression(pattern: "(?:\(title)|\(aliases))", options: .caseInsensitive)
        }
        func matches(_ text: String) -> Bool {
            pattern.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) != nil
        }
    }

    private static let cities: [Landmark] = [
        .init("上海", .cn, GeoCoord.shanghai.lat, GeoCoord.shanghai.lon, #"Shanghai|(?<![a-z])PVG(?![a-z])"#),
        .init("北京", .cn, 39.90, 116.41, #"Beijing|(?<![a-z])PEK(?![a-z])"#),
        .init("广州", .cn, 23.13, 113.26, "廣州|Guangzhou"),
        .init("深圳", .cn, 22.54, 114.06, "Shenzhen"),
        .init(OriginCity.hefei.name, .cn, OriginCity.hefei.coord.lat, OriginCity.hefei.coord.lon,
              #"(?<![a-z])Hefei(?![a-z])"#),
        .init("伦敦", .gb, 51.51, -0.13, #"倫敦|London|(?<![a-z])(LON|LHR|LGW)(?![a-z])"#),
        .init("曼彻斯特", .gb, 53.48, -2.24, "曼徹斯特|Manchester"),
        .init("法兰克福", .de, 50.11, 8.68, #"法蘭克福|Frankfurt|(?<![a-z])FRA(?![a-z])"#),
        .init("柏林", .de, 52.52, 13.41, #"Berlin|(?<![a-z])BER(?![a-z])"#),
        .init("阿姆斯特丹", .nl, 52.37, 4.90, #"阿姆斯特丹|Amsterdam|(?<![a-z])AMS(?![a-z])"#),
        .init("巴黎", .fr, 48.86, 2.35, #"Paris|(?<![a-z])(CDG|PAR|ORY)(?![a-z])"#),
        .init("悉尼", .au, -33.87, 151.21, #"雪梨|Sydney|(?<![a-z])SYD(?![a-z])"#),
        .init("墨尔本", .au, -37.81, 144.96, #"墨爾本|Melbourne|(?<![a-z])MEL(?![a-z])"#),
        .init("布里斯班", .au, -27.47, 153.03, #"布里斯本|Brisbane|(?<![a-z])BNE(?![a-z])"#),
        .init("温哥华", .ca, 49.28, -123.12, #"溫哥華|Vancouver|(?<![a-z])YVR(?![a-z])"#),
        .init("多伦多", .ca, 43.65, -79.38, #"多倫多|Toronto|(?<![a-z])YYZ(?![a-z])"#),
        .init("蒙特利尔", .ca, 45.50, -73.57, #"蒙特利爾|Montreal|Montréal|(?<![a-z])YUL(?![a-z])"#),
        .init("圣保罗", .br, -23.55, -46.63, #"聖保羅|S[aã]o *Paulo|(?<![a-z])(GRU|SAO)(?![a-z])"#),
        .init("洛杉矶", .us, 34.05, -118.24, #"洛杉磯|洛城|Los *Angeles|(?<![a-z])LA(?:X)?(?![a-z])"#),
        .init("圣何塞", .us, 37.34, -121.89, #"聖何塞|圣荷西|聖荷西|San *Jos[eé]|(?<![a-z])SJC(?![a-z])"#),
        .init("旧金山", .us, 37.77, -122.42, #"舊金山|三藩市|San *Francisco|(?<![a-z])SFO(?![a-z])"#),
        .init("硅谷", .us, 37.39, -122.08, "矽谷|Silicon *Valley"),
        .init("西雅图", .us, 47.61, -122.33, #"西雅圖|Seattle|(?<![a-z])SEA(?![a-z])"#),
        .init("纽约", .us, 40.71, -74.01, #"紐約|New *York|(?<![a-z])NYC?(?![a-z])|🗽"#),
        .init("芝加哥", .us, 41.88, -87.63, #"Chicago|(?<![a-z])ORD(?![a-z])"#),
        .init("达拉斯", .us, 32.78, -96.80, #"達拉斯|Dallas|(?<![a-z])DFW(?![a-z])"#),
        .init("迈阿密", .us, 25.76, -80.19, "邁阿密|Miami"),
        .init("檀香山", .us, 21.31, -157.86, "Honolulu"),
        .init("大阪", .jp, 34.69, 135.50, #"Osaka|(?<![a-z])KIX(?![a-z])"#),
        .init("东京", .jp, 35.68, 139.69, #"東京|Tokyo|(?<![a-z])(NRT|HND|TYO)(?![a-z])"#),
        .init("福冈", .jp, 33.59, 130.40, "福岡|Fukuoka"),
        .init("新北", .tw, 25.01, 121.46, "New *Taipei"),
        .init("台北", .tw, 25.03, 121.56, #"臺北|Taipei|(?<![a-z])TPE(?![a-z])"#),
        .init("溪湖", .tw, 23.95, 120.48, "Xihu *Township"),
        .init("彰化", .tw, 24.08, 120.54, "Changhua"),
        .init("高雄", .tw, 22.63, 120.30, "Kaohsiung"),
        .init("台中", .tw, 24.15, 120.67, "臺中|Taichung"),
        .init("台南", .tw, 23.00, 120.21, "臺南|Tainan"),
        .init("桃园", .tw, 24.99, 121.30, "桃園|Taoyuan"),
        .init("首尔", .kr, 37.56, 126.98, #"首爾|Seoul|(?<![a-z])ICN(?![a-z])"#),
        .init("香港", .hk, 22.32, 114.17, #"Hong *Kong|🇭🇰|(?<![a-z])HK[G]?(?![a-z])"#),
        .init("新加坡", .sg, 1.35, 103.82, #"Singapore|狮城|獅城|🇸🇬|(?<![a-z])(SG|SIN)(?![a-z])"#),
        .init("布法罗", .us, 42.88, -78.88, "水牛城|Buffalo"),
        // Natural Earth 1:10m Populated Places v5.1.2, rounded to 0.01°.
        // For regions without an override below, list the regional hub first.
        .init("吉隆坡", .my, 3.17, 101.70, "Kuala *Lumpur"),
        .init("新山", .my, 1.48, 103.73, "柔佛新山|Johor *Bahru"),
        .init("胡志明市", .vn, 10.78, 106.69, "胡志明|西贡|西貢|Ho *Chi *Minh|Saigon"),
        .init("河内", .vn, 21.04, 105.85, "河內|Ha *Noi"),
        .init("马尼拉", .ph, 14.61, 120.98, "馬尼拉|Manila"),
        .init("曼谷", .th, 13.75, 100.51, "Bangkok"),
        .init("清迈", .th, 18.80, 98.98, "清邁|Chiang *Mai"),
        .init("雅加达", .id, -6.17, 106.83, "雅加達|Jakarta"),
        .init("金边", .kh, 11.55, 104.91, "金邊|Phnom *Penh"),
        .init("孟买", .india, 19.02, 72.86, "孟買|Mumbai|Bombay"),
        .init("德里", .india, 28.67, 77.23, "Delhi"),
        .init("钦奈", .india, 13.09, 80.28, "欽奈|Chennai"),
        .init("奥克兰", .nz, -36.85, 174.76, "奧克蘭|Auckland"),
        .init("惠灵顿", .nz, -41.30, 174.78, "惠靈頓|Wellington"),
        .init("阿拉木图", .kz, 43.33, 76.91, "阿拉木圖|Almaty"),
        .init("阿斯塔纳", .kz, 51.18, 71.43, "阿斯塔納|Astana|Nur[- ]?Sultan"),
        .init("伊斯坦布尔", .tr, 41.11, 29.01, "伊斯坦堡|伊斯坦布爾|Istanbul"),
        .init("安卡拉", .tr, 39.93, 32.86, "Ankara"),
        .init("巴库", .az, 40.40, 49.86, "巴庫|Baku"),
        .init("巴格达", .iq, 33.34, 44.39, "巴格達|Baghdad"),
        .init("开罗", .eg, 30.05, 31.25, "開羅|Cairo"),
        .init("拉各斯", .ng, 6.45, 3.39, "Lagos"),
        .init("洛美", .tg, 6.13, 1.22, "Lom[eé]"),
        .init("苏黎世", .ch, 47.38, 8.55, "蘇黎世|Z[uü]rich"),
        .init("日内瓦", .ch, 46.21, 6.14, "日內瓦|Geneva"),
        .init("米兰", .it, 45.47, 9.20, "米蘭|Milan(?:o)?"),
        .init("罗马", .it, 41.90, 12.48, "羅馬(?!尼)|Rome"),
        .init("华沙", .pl, 52.25, 21.00, "華沙|Warsaw|Warszawa"),
        .init("维也纳", .at, 48.20, 16.36, "維也納|Vienna|Wien"),
        .init("布拉格", .cz, 50.09, 14.46, "Prague|Praha"),
        .init("布加勒斯特", .ro, 44.44, 26.10, "Bucharest"),
        .init("哥本哈根", .dk, 55.68, 12.56, "Copenhagen|K[oø]benhavn"),
        .init("维尔纽斯", .lt, 54.68, 25.32, "維爾紐斯|Vilnius"),
        .init("卢布尔雅那", .si, 46.06, 14.51, "盧布爾雅那|Ljubljana"),
        .init("斯科普里", .mk, 42.00, 21.43, "Skopje"),
        .init("奥斯陆", .no, 59.92, 10.75, "奧斯陸|Oslo"),
        .init("利马", .pe, -12.05, -77.05, "利馬|Lima"),
        .init("墨西哥城", .mx, 19.44, -99.13, "Mexico *City|Ciudad *de *M[eé]xico"),
        .init("圣地亚哥", .cl, -33.45, -70.67, "聖地亞哥|Santiago")
    ]

    // Regional hubs are used only for the map's hollow, unmeasured markers.
    private static let hubs: [Region:String] = [
        .us:"洛杉矶", .jp:"东京", .hk:"香港", .sg:"新加坡", .tw:"台北", .kr:"首尔",
        .gb:"伦敦", .de:"法兰克福", .nl:"阿姆斯特丹", .fr:"巴黎", .au:"悉尼",
        .ca:"温哥华", .br:"圣保罗", .cn:"上海"
    ]

    private static let areas: [(Region,NSRegularExpression)] = [
        (.gb, try! NSRegularExpression(pattern:#"英国|英國|英格兰|英格蘭|United *Kingdom|Britain|England|🇬🇧|(?<![a-z])UK(?![a-z])|(?<![a-z0-9])GBR?(?![a-z])"#,options:.caseInsensitive)),
        (.de, try! NSRegularExpression(pattern:#"德国|德國|Germany|Deutschland|🇩🇪|(?<![a-z])DEU?(?![a-z])"#,options:.caseInsensitive)),
        (.nl, try! NSRegularExpression(pattern:#"荷兰|荷蘭|Netherlands|Holland|🇳🇱|(?<![a-z])NLD?(?![a-z])"#,options:.caseInsensitive)),
        (.fr, try! NSRegularExpression(pattern:#"法国|法國|France|🇫🇷|(?<![a-z])FR(?![a-z])"#,options:.caseInsensitive)),
        (.au, try! NSRegularExpression(pattern:#"澳大利亚|澳大利亞|澳洲|Australia|🇦🇺|(?<![a-z])AUS?(?![a-z])"#,options:.caseInsensitive)),
        (.ca, try! NSRegularExpression(pattern:#"加拿大|Canada|🇨🇦|(?<![a-z])CAN?(?![a-z])"#,options:.caseInsensitive)),
        (.br, try! NSRegularExpression(pattern:#"巴西|Brazil|Brasil|🇧🇷|(?<![a-z])BRA?(?![a-z])"#,options:.caseInsensitive)),
        (.cn, try! NSRegularExpression(pattern:#"中国大陆|中國大陸|Mainland *China|🇨🇳"#,options:.caseInsensitive)),
        (.us, try! NSRegularExpression(pattern:#"美国|美國|美西|美东|美東|美中|United *States|🇺🇸|(?<![a-z])US(?:A|West|East)?(?![a-z])"#,options:.caseInsensitive)),
        (.jp, try! NSRegularExpression(pattern:#"日本|Japan|🇯🇵|(?<![a-z])JP[N]?(?![a-z])"#,options:.caseInsensitive)),
        (.tw, try! NSRegularExpression(pattern:#"台湾|台灣|臺灣|臺湾|Taiwan|🇹🇼|(?<![a-z])TW[N]?(?![a-z])"#,options:.caseInsensitive)),
        (.kr, try! NSRegularExpression(pattern:#"韩国|韓國|Korea|🇰🇷|(?<![a-z])KR(?![a-z])"#,options:.caseInsensitive)),
        (.tr, try! NSRegularExpression(pattern:#"土耳其|Turkey|Türkiye"#,options:.caseInsensitive)),
        (.cz, try! NSRegularExpression(pattern:#"Czech *Republic"#,options:.caseInsensitive))
    ]

    private static let infoPattern = try! NSRegularExpression(
        pattern: #"剩余流量|流量剩余|套餐到期|到期时间|距离下次重置|下次重置|流量重置|官方?网站?|最新网址|备用网址|官方?群组|频道公告|订阅更新|请更新订阅|(?:到期|流量|官网|网址)\s*[:：]"#,
        options: .caseInsensitive
    )
    private static let urlStripPattern = try! NSRegularExpression(pattern: #"https?://\S+"#, options: .caseInsensitive)
    private static let multiplierPatterns: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"(?<![a-z0-9.])(\d+(?:\.\d+)?)\s*(?:x|×|倍|倍率)(?![a-z0-9])"#, options: .caseInsensitive),
        try! NSRegularExpression(pattern: #"(?<![a-z0-9])(?:x|×|倍率\s*[:：]?)\s*(\d+(?:\.\d+)?)(?![a-z0-9.])"#, options: .caseInsensitive)
    ]
    private static let trailingIPPattern = try! NSRegularExpression(
        pattern: #"(?:(?:\s*[·•|｜/-]\s*)(?:\d{1,3}\.){1,3}\d{1,3}|(?:\s+)(?:(?:\d{1,3}\.){2,3}\d{1,3}|(?:10|127|169|172|192|198|203|\d{2,3})\.\d{1,3}))(?:\s*\[[^\d\]]{1,6}\])?\s*$"#
    )
    private static let twPrefixPattern = try! NSRegularExpression(
        pattern: #"^TW(?:N)?(?=[^a-z]|$)[\s|·•-]*"#,
        options: .caseInsensitive
    )

    struct Metadata: Sendable, Equatable {
        let isInformational: Bool
        let estimatedPlace: NodePlace?
        let listedRegion: Region
        let short: String
        let displayTitle: String
        let rateMultiplier: Double?
    }

    private static func isInformational(in normalized: String, range: NSRange) -> Bool {
        infoPattern.firstMatch(in: normalized, range: range) != nil
    }

    static func isInformational(_ raw: String) -> Bool {
        let text = raw.precomposedStringWithCompatibilityMapping
        return isInformational(in: text, range: NSRange(location: 0, length: text.utf16.count))
    }

    private static func rateMultiplier(in normalized: String, range: NSRange) -> Double? {
        for regex in multiplierPatterns {
            guard let match = regex.firstMatch(in: normalized, range: range),
                  match.numberOfRanges > 1,
                  let group = Range(match.range(at: 1), in: normalized),
                  let value = Double(normalized[group]),
                  value > 0, value <= 50 else { continue }
            return value
        }
        return nil
    }

    static func rateMultiplier(_ raw: String) -> Double? {
        let text = raw.precomposedStringWithCompatibilityMapping
        return rateMultiplier(in: text, range: NSRange(location: 0, length: text.utf16.count))
    }

    private static func estimate(in normalized: String, range: NSRange) -> NodePlace? {
        let text = urlStripPattern.stringByReplacingMatches(in: normalized, range: range, withTemplate: " ")
        let city = cities.first(where: { $0.matches(text) }) ?? hub(for: text)
        return city.map { NodePlace(point:$0.point,label:$0.name,source:.estimated,region:$0.region) }
    }

    static func estimate(name: String, type: String) -> NodePlace? {
        guard type.lowercased() != "direct" else { return nil }
        let normalized = name.precomposedStringWithCompatibilityMapping
        let range = NSRange(location: 0, length: normalized.utf16.count)
        guard !isInformational(in: normalized, range: range) else { return nil }
        return estimate(in: normalized, range: range)
    }

    static func classify(name: String, type: String) -> Metadata {
        let isDirect = type.lowercased() == "direct"
        let normalized = name.precomposedStringWithCompatibilityMapping
        let range = NSRange(location: 0, length: normalized.utf16.count)
        let informational = isInformational(in: normalized, range: range)
        let estimatedPlace: NodePlace? = (!isDirect && !informational) ? estimate(in: normalized, range: range) : nil
        let listedRegion: Region = estimatedPlace?.region ?? (isDirect ? .local : .other)
        let short = clean(name, region: listedRegion)
        let title = displayTitle(short)
        let multiplier = rateMultiplier(in: normalized, range: range)
        return Metadata(
            isInformational: informational,
            estimatedPlace: estimatedPlace,
            listedRegion: listedRegion,
            short: short,
            displayTitle: title,
            rateMultiplier: multiplier
        )
    }

    private static func hub(for text: String) -> Landmark? {
        var listed: Region?
        if let flag = text.first(where: { character in
            character.unicodeScalars.count == 2 &&
                character.unicodeScalars.allSatisfy { (0x1F1E6...0x1F1FF).contains($0.value) }
        }) {
            listed = Region.region(forFlag:flag)
        }
        let nsRange = NSRange(location: 0, length: text.utf16.count)
        let area = listed ?? areas.first(where: {
            $0.1.firstMatch(in: text, range: nsRange) != nil
        })?.0 ?? Region.allCases.first { region in
            region.rawValue.count == 2 && (text.contains(region.label) ||
                (!region.englishName.isEmpty && text.localizedCaseInsensitiveContains(region.englishName)))
        }
        guard let region = area else { return nil }
        if let name = hubs[region] { return cities.first { $0.name == name && $0.region == region } }
        return cities.first { $0.region == region }
    }

    static func displayTitle(_ title: String) -> String {
        // Keep route numbers, bandwidth and multipliers. Only remove a trailing
        // dotted IP fragment following a separator, never the controller key.
        let ipRange = NSRange(location: 0, length: title.utf16.count)
        let result = trailingIPPattern.stringByReplacingMatches(in: title, range: ipRange, withTemplate: "")
        return result.isEmpty ? title : result
    }

    static func clean(_ raw: String, region: Region) -> String {
        let text = raw.drop(while: { ch in
            ch.isWhitespace || ch.unicodeScalars.contains { scalar in
                (0x1F1E6...0x1F1FF).contains(scalar.value) || (0x1F300...0x1FAFF).contains(scalar.value)
                    || [0x26A1, 0x2708, 0x2728].contains(scalar.value)
            }
        })
        var name = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: "-|· ·•/｜"))
        if region == .tw {
            let range = NSRange(location: 0, length: name.utf16.count)
            name = twPrefixPattern.stringByReplacingMatches(in: name, range: range, withTemplate: "")
        }
        if !name.isEmpty { return name }
        return region == .other ? raw : region.label
    }

    static func countryCode(_ raw: String?) -> String? {
        guard let code = raw?.uppercased(), code.utf8.count == 2,
              code.utf8.allSatisfy({ (65...90).contains($0) }) else { return nil }
        return code == "UK" ? "GB" : code
    }

    /// Only use coordinates or a city returned for the observed exit IP.
    /// A country alone is not a point on the map.
    static func exit(city: String?, code: String?, latitude: Double?, longitude: Double?) -> NodePlace? {
        let name = String((city ?? "").split(whereSeparator: \.isWhitespace).joined(separator:" ").prefix(48))
        let country = countryCode(code)
        let match = name.isEmpty ? nil : cities.first {
            (country == nil || country == $0.region.rawValue.uppercased()) && $0.matches(name)
        }
        let region = country.map { Region(rawValue:$0.lowercased()) ?? .other } ?? match?.region
        if let y = latitude, let x = longitude, (-90...90).contains(y), (-180...180).contains(x),
           (y != 0 || x != 0) {
            // Translate the city returned by the IP service without supplying
            // an alternate location when its coordinate is absent.
            let translated: String? = switch (country, name.lowercased()) {
            case ("TW", "yuanlin"): "员林"
            default: nil
            }
            let label = match?.name ?? translated ?? (name.isEmpty ? (country ?? "出口位置") : name)
            return NodePlace(point: GeoCoord(y, x), label: label, source: .exit, region:region)
        }
        return match.map { NodePlace(point:$0.point,label:$0.name,source:.exit,region:$0.region) }
    }
}
