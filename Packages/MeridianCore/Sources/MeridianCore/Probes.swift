import Foundation
import Network
import os

public enum MediaService: String, Identifiable, CaseIterable, Sendable {
    case chatgpt = "ChatGPT", claude = "Claude", gemini = "Gemini", netflix = "Netflix"
    case youtube = "YouTube", tiktok = "TikTok", disney = "Disney+", spotify = "Spotify"
    public var id: String { rawValue }
    var url: URL {
        let value: String = switch self {
        case .chatgpt: "https://api.openai.com/compliance/cookie_requirements"
        case .claude: "https://claude.ai/"
        case .gemini: "https://gemini.google.com/"
        case .netflix: "https://www.netflix.com/title/80018499"
        case .youtube: "https://www.youtube.com/premium?hl=en"
        case .tiktok: "https://www.tiktok.com/"
        case .disney: "https://www.disneyplus.com/"
        case .spotify: "https://www.spotify.com/api/content/v1/country-selector?platform=web&format=json"
        }
        return URL(string: value)!
    }
}

public struct ProbeResult: Equatable, Sendable {
    public enum Status: Sendable { case available, restricted, inconclusive, error }
    public let status: Status
    public let detail: String
    public init(_ status: Status,_ detail: String) {
        self.status = status
        self.detail = detail
    }
}

private final class ProbeSessionDelegate: NSObject, URLSessionDataDelegate, Sendable {
    private struct TaskEntry {
        let limit: Int
        var data = Data()
        var response: HTTPURLResponse?
        var redirects = 0
        var truncated = false
        var continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>?
    }

    private let allowHTTPSRedirects: Bool
    private let tasks = OSAllocatedUnfairLock(initialState: [Int: TaskEntry]())

    init(allowHTTPSRedirects: Bool) {
        self.allowHTTPSRedirects = allowHTTPSRedirects
        super.init()
    }

    func run(with session: URLSession, request: URLRequest, limit: Int) async throws -> (Data, HTTPURLResponse) {
        let task = session.dataTask(with: request)
        let id = task.taskIdentifier
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // Cancellation may have already completed the URL task before
                // registration. Do not leave the lane waiting for a lost reply.
                let registered = tasks.withLock { entries in
                    guard !Task.isCancelled else { return false }
                    entries[id] = TaskEntry(limit: limit, continuation: continuation)
                    return true
                }
                if registered { task.resume() }
                else { continuation.resume(throwing:CancellationError()) }
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.performDefaultHandling, nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard allowHTTPSRedirects,
              let url = request.url,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              components.scheme?.lowercased() == "https",
              components.user == nil, components.password == nil,
              let host = components.host, !host.isEmpty,
              !SecureSubscriptionSource.isBlockedHost(host) else {
            completionHandler(nil)
            return
        }
        let withinLimit = tasks.withLock { entries -> Bool in
            guard var entry = entries[task.taskIdentifier] else { return false }
            entry.redirects += 1
            entries[task.taskIdentifier] = entry
            return entry.redirects <= 5
        }
        guard withinLimit else {
            completionHandler(nil)
            return
        }
        var clean = request
        if clean.url?.host?.caseInsensitiveCompare(response.url?.host ?? "") != .orderedSame {
            clean.setValue(nil, forHTTPHeaderField: "Authorization")
            clean.setValue(nil, forHTTPHeaderField: "Cookie")
        }
        completionHandler(clean)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            return
        }
        tasks.withLock { entries in
            guard var entry = entries[dataTask.taskIdentifier] else { return }
            entry.response = http
            let hint = Int(min(max(http.expectedContentLength, 0), Int64(min(entry.limit, 16_384))))
            if hint > 0 { entry.data.reserveCapacity(hint) }
            entries[dataTask.taskIdentifier] = entry
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        let shouldCancel = tasks.withLock { entries -> Bool in
            guard var entry = entries[dataTask.taskIdentifier] else { return false }
            let remaining = entry.limit - entry.data.count
            if remaining <= 0 {
                entry.truncated = true
                entries[dataTask.taskIdentifier] = entry
                return true
            }
            if chunk.count >= remaining {
                entry.data.append(chunk.prefix(remaining))
                entry.truncated = true
                entries[dataTask.taskIdentifier] = entry
                return true
            }
            entry.data.append(chunk)
            entries[dataTask.taskIdentifier] = entry
            return false
        }
        if shouldCancel { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let result = tasks.withLock { entries -> (CheckedContinuation<(Data, HTTPURLResponse), Error>?, Result<(Data, HTTPURLResponse), Error>)? in
            guard let entry = entries.removeValue(forKey: task.taskIdentifier) else { return nil }
            if entry.truncated, let response = entry.response {
                return (entry.continuation, .success((entry.data, response)))
            }
            if let error {
                return (entry.continuation, .failure(error))
            }
            guard let response = entry.response else {
                return (entry.continuation, .failure(MeridianError.invalidResponse))
            }
            return (entry.continuation, .success((entry.data, response)))
        }
        result?.0?.resume(with: result!.1)
    }
}

public final class ExitProbe: Sendable {
    private let session: URLSession
    private let delegate: ProbeSessionDelegate

    public convenience init(port: UInt16, allowRedirects: Bool = false) throws {
        try self.init(port:port,channel:nil,allowRedirects:allowRedirects)
    }

    convenience init(channel: ExitChannel) throws {
        try self.init(port:channel.port,channel:channel,allowRedirects:false)
    }

    private init(port: UInt16, channel: ExitChannel?, allowRedirects: Bool) throws {
        guard LocalEndpoint.allowed(port),
              let endpoint = NWEndpoint.Port(rawValue: port) else { throw MeridianError.unsafeConfiguration }
        let config = URLSessionConfiguration.ephemeral
        var proxy = ProxyConfiguration(httpCONNECTProxy: .hostPort(host: .ipv4(.loopback), port: endpoint))
        proxy.allowFailover = false
        if let channel { proxy.applyCredential(username:channel.user,password:channel.password) }
        config.proxyConfigurations = [proxy]
        config.httpMaximumConnectionsPerHost = 8
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = false
        let allowHTTPS = channel == nil && allowRedirects
        let probeDelegate = ProbeSessionDelegate(allowHTTPSRedirects: allowHTTPS)
        delegate = probeDelegate
        session = URLSession(configuration: config, delegate: probeDelegate, delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }
    public func close() { session.invalidateAndCancel() }

    func request(_ url: URL, timeout: TimeInterval = 10, limit: Int = 65_536) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        var request = URLRequest(url:url,timeoutInterval:timeout)
        request.setValue("en-US,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 14_4) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        return try await delegate.run(with: session, request: request, limit: limit)
    }

    public func media(_ service: MediaService) async -> ProbeResult {
        do {
            let (data,response) = try await request(service.url, timeout: 10, limit: 524_288)
            let text = String(decoding:data,as:UTF8.self)
            return Self.evaluate(service, status: response.statusCode, body: text, location: response.url?.absoluteString ?? "")
        } catch { return ProbeResult(.error,"检测失败") }
    }

    /// Separate redirect URL geo-block destinations from in-page error copy so
    /// normal footer help links (e.g. support.google.com/gemini) or SPA router
    /// tables (e.g. "/unavailable") never trigger false restrictions.
    static func evaluate(_ service: MediaService, status: Int, body: String, location: String) -> ProbeResult {
        let loc = location.lowercased()
        let text = body.lowercased()
        let redirectBlock = [
            "supported-countries",
            "support.google.com/gemini",
            "gemini.google.com/faq",
            "/unavailable",
            "app-unavailable-in-region",
            "region-unavailable",
            "unavailable-in-your-region"
        ]
        let bodyBlock = [
            "unsupported_country",
            "unsupported_country_region_territory",
            "forbidden-location",
            "not available in your country",
            "not available in your region",
            "not available in your location",
            "isn't currently supported in your country",
            "is not currently supported in your country"
        ]
        if status == 451 || redirectBlock.contains(where: loc.contains) || bodyBlock.contains(where: text.contains) {
            return .init(.restricted, "地区受限")
        }
        if service == .netflix && (status == 404 || loc.contains("nses-404") || text.contains("nses-404")) {
            return .init(.restricted, "自制剧或片目受限")
        }
        if status == 403 || status == 429 || text.contains("cf-chl-") || text.contains("just a moment...") || text.contains("captcha required") {
            return .init(.inconclusive, "需浏览器验证")
        }
        if status == 401 || loc.contains("/login") || loc.contains("/signin") {
            return .init(.inconclusive, "需登录验证")
        }
        guard (200...299).contains(status), !body.isEmpty else { return .init(.error, "HTTP \(status)") }
        if service == .youtube && text.contains("youtube premium is not available") {
            return .init(.restricted,"Premium 受限")
        }
        if service == .netflix && text.contains("title not available") { return .init(.restricted,"片目受限") }
        if service == .netflix && text.contains("og:video") { return .init(.available,"测试片目可见") }
        if service == .chatgpt && text.contains("cookie") { return .init(.available,"地区检查通过") }
        return .init(.available,"服务可达")
    }

    private func pure(timeout: TimeInterval = 8) async throws -> Data {
        let (data, http) = try await request(URL(string:"https://my.ippure.com/v1/info")!, timeout: timeout)
        guard http.statusCode == 200 else { throw MeridianError.status(http.statusCode) }
        return data
    }

    private func ipsb(timeout: TimeInterval = 3.5) async throws -> Data {
        let (data, http) = try await request(URL(string:"https://api.ip.sb/geoip")!, timeout: timeout)
        guard http.statusCode == 200 else { throw MeridianError.status(http.statusCode) }
        return data
    }

    private func coffee(timeout: TimeInterval = 5.5) async throws -> Data {
        let (trace, response) = try await request(URL(string:"https://ip.net.coffee/cdn-cgi/trace")!, timeout: timeout)
        guard response.statusCode == 200,
              let line = String(decoding:trace,as:UTF8.self).split(whereSeparator:\.isNewline).first(where: { $0.hasPrefix("ip=") })
        else { throw MeridianError.invalidResponse }
        let address = String(line.dropFirst(3))
        guard Self.isAddress(address) else { throw MeridianError.invalidResponse }
        let url = URL(string:"https://ip.net.coffee/api/ip/lookup/")!.appendingPathComponent(address)
        let (data, result) = try await request(url, timeout: timeout)
        guard result.statusCode == 200 else { throw MeridianError.status(result.statusCode) }
        let decoded = try JSONDecoder().decode(Coffee.self,from:data)
        guard decoded.ip == address else { throw MeridianError.invalidResponse }
        return data
    }

    private struct Pure: Decodable {
        let ip: String
        let asn: Int?
        let asOrganization: String?
        let isResidential: Bool?
        let isBroadcast: Bool?
        let fraudScore: Int?
    }

    // Geolocation is optional and decoded separately so a malformed city or
    // coordinate never discards an otherwise usable quality score.
    private struct Location: Decodable {
        let city: String?
        let countryCode: String?
        let latitude: Double?
        let longitude: Double?
        enum Key: String, CodingKey { case city, countryCode, country_code, latitude, longitude }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Key.self)
            func number(_ key: Key) -> Double? {
                if let value = try? c.decode(Double.self, forKey: key) { return value }
                return (try? c.decode(String.self, forKey: key)).flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            }
            city = try? c.decode(String.self, forKey: .city)
            countryCode = (try? c.decode(String.self, forKey: .countryCode))
                ?? (try? c.decode(String.self, forKey: .country_code))
            latitude = number(.latitude)
            longitude = number(.longitude)
        }
        var place: NodePlace? {
            NodeGeography.exit(city: city, code: countryCode, latitude: latitude, longitude: longitude)
        }
    }

    private struct IPSB: Decodable {
        let ip: String
        let asn: Int?
        let organization: String?
        let isp: String?
    }

    private struct Coffee: Decodable {
        let ip: String
        let trust_score: Int?
        let asn: Int?
        let asOrganization: String?
        let countryCode: String?
        let registered_country_code: String?
        let isResidential: Bool?
        let is_proxy: Bool?
        let is_vpn: Bool?
        let is_tor: Bool?
        let is_abuser: Bool?
        let is_datacenter: Bool?
    }

    static func isAddress(_ text: String) -> Bool {
        !text.contains("%") && (IPv4Address(text) != nil || IPv6Address(text) != nil)
    }

    static func combine(pure: Data?, coffee: Data?, ipsb: Data? = nil) throws -> Quality {
        let p = pure.flatMap { try? JSONDecoder().decode(Pure.self,from:$0) }
        let c = coffee.flatMap { try? JSONDecoder().decode(Coffee.self,from:$0) }
        let sRaw = ipsb.flatMap { try? JSONDecoder().decode(IPSB.self, from: $0) }
        if let p, let c, p.ip != c.ip { throw MeridianError.noMeasurement }
        let anchorIP = p?.ip ?? c?.ip
        let s = sRaw.flatMap { anchorIP == nil || anchorIP == $0.ip ? $0 : nil }
        guard let ip = anchorIP ?? s?.ip, isAddress(ip) else { throw MeridianError.noMeasurement }
        let risk = p?.fraudScore.flatMap { (0...100).contains($0) ? $0 : nil }
        let trust = c?.trust_score.flatMap { (0...100).contains($0) ? $0 : nil }
        let asn = (p?.asn ?? c?.asn ?? s?.asn).map { "AS\($0)" }
        let orgName = p?.asOrganization ?? c?.asOrganization ?? s?.organization ?? s?.isp
        let org = [asn, orgName].compactMap { $0 }.joined(separator:" · ")
        let broadcast = p?.isBroadcast
        let residential = p?.isResidential ?? c?.isResidential
        let native: Bool?
        if let actual = c?.countryCode, let registered = c?.registered_country_code {
            native = actual == registered && broadcast != true
        } else { native = broadcast.map { !$0 } }
        let vpn = c?.is_vpn == true || c?.is_proxy == true || c?.is_tor == true
        // Local estimates on a ten-point scale, only when the trust score exists.
        let base = trust.map { Int(round(Double($0)/10)) }
        let ai = base.map { max(0,$0 - (vpn ? 2 : 0) - (c?.is_abuser == true ? 4 : 0)) }
        let tt = ai.map { max(0,$0 - (c?.is_datacenter == true ? 2 : 0) - (native == false ? 2 : 0)) }
        var result = Quality(ip:ip, isp:org.isEmpty ? nil : org, score:risk.map { 100-$0 }, trust:trust,
                             residential:residential, native:native, ai:ai, tiktok:tt, checkedAt:.now)
        // Keep the order independent of which provider finished first. Only
        // reports for this IP may contribute a point or a disagreement.
        let sources: [(ExitLocationReport.Provider, Data?)] = [
            (.pure, p == nil ? nil : pure), (.ipsb, s == nil ? nil : ipsb), (.coffee, c == nil ? nil : coffee)
        ]
        result.exitReports = sources.compactMap { provider, data in
            guard let data, let value = try? JSONDecoder().decode(Location.self,from:data) else { return nil }
            let place = value.place
            let country = NodeGeography.countryCode(value.countryCode)
            guard place != nil || country != nil else { return nil }
            let city = value.city?.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
            return ExitLocationReport(provider:provider,countryCode:country,place:place,
                                      hasCity:place != nil && !city.isEmpty)
        }
        let source = result.exitReports.first { $0.hasCity } ??
            result.exitReports.first { $0.place != nil } ?? result.exitReports.first
        result.exitPlace = source?.place
        result.exitCountryCode = source?.countryCode
        return result
    }

    /// The two services can report different cities for the very same IP.
    /// Query concurrently without letting network timing override IPPure's map
    /// preference, and return early during batch scans once IPPure resolves a
    /// city so a slow IP.SB response cannot stall the scan wave.
    static func locate(
        timeout: TimeInterval = 5,
        current: Bool = false,
        pure: @escaping @Sendable (TimeInterval) async throws -> Data,
        ipsb: @escaping @Sendable (TimeInterval) async throws -> Data,
        coffee: @escaping @Sendable (TimeInterval) async throws -> Data
    ) async throws -> Quality {
        let (early, pureData, ipsbData) = await withTaskGroup(of: (Int, Data?).self) { group -> (Quality?, Data?, Data?) in
            group.addTask { (0, try? await pure(timeout)) }
            group.addTask { (1, try? await ipsb(min(timeout, 4))) }

            var pureData: Data?
            var ipsbData: Data?

            for await (index, payload) in group {
                if index == 0 {
                    pureData = payload
                    if !current,
                       let merged = try? Self.combine(pure: pureData, coffee: nil, ipsb: ipsbData),
                       merged.exitPlace != nil,
                       merged.exitReports.contains(where: { $0.provider == .pure && $0.hasCity }) {
                        group.cancelAll()
                        return (merged, pureData, ipsbData)
                    }
                } else {
                    ipsbData = payload
                }
            }
            return (nil, pureData, ipsbData)
        }
        try Task.checkCancellation()
        if let early {
            return early
        }
        if let merged = try? Self.combine(pure: pureData, coffee: nil, ipsb: ipsbData),
           merged.exitPlace != nil {
            return merged
        }
        // A single chosen route deserves a fallback even if both first
        // providers timed out. Avoid tripling waits on dead nodes in a scan.
        guard current || pureData != nil || ipsbData != nil else {
            throw MeridianError.noMeasurement
        }
        let other = try? await coffee(min(timeout, 4))
        try Task.checkCancellation()
        return try Self.combine(pure: pureData, coffee: other, ipsb: ipsbData)
    }

    func locate(timeout: TimeInterval = 5, current: Bool = false) async throws -> Quality {
        try await Self.locate(
            timeout: timeout,
            current: current,
            pure: { try await self.pure(timeout: $0) },
            ipsb: { try await self.ipsb(timeout: $0) },
            coffee: { try await self.coffee(timeout: $0) }
        )
    }

    public func quality(
        timeout: TimeInterval = 6.5,
        onPartial: (@Sendable (Quality) async -> Void)? = nil
    ) async throws -> Quality {
        if let onPartial {
            return try await withThrowingTaskGroup(of: (Int, Data?).self) { group in
                group.addTask { (0, try? await self.pure(timeout: timeout)) }
                group.addTask { (1, try? await self.ipsb(timeout: min(timeout, 3.8))) }
                group.addTask { (2, try? await self.coffee(timeout: min(timeout, 5.5))) }

                var pureData: Data?
                var ipsbData: Data?
                var coffeeData: Data?
                var fastDone = 0
                var coffeeDone = false

                for try await (index, payload) in group {
                    switch index {
                    case 0: pureData = payload; fastDone += 1
                    case 1: ipsbData = payload; fastDone += 1
                    default: coffeeData = payload; coffeeDone = true
                    }
                    if fastDone == 2 && !coffeeDone,
                       let fast = try? Self.combine(pure: pureData, coffee: nil, ipsb: ipsbData) {
                        await onPartial(fast)
                    }
                }
                try Task.checkCancellation()
                if let full = try? Self.combine(pure: pureData, coffee: coffeeData, ipsb: ipsbData) {
                    return full
                }
                return try Self.combine(pure: pureData, coffee: nil, ipsb: ipsbData)
            }
        }
        async let primary = try? self.pure(timeout: timeout)
        async let alternate = try? self.ipsb(timeout: min(timeout, 3.8))
        async let secondary = try? self.coffee(timeout: min(timeout, 5.5))
        let (p, backup, c) = await (primary, alternate, secondary)
        try Task.checkCancellation()
        if let full = try? Self.combine(pure: p, coffee: c, ipsb: backup) {
            return full
        }
        return try Self.combine(pure: p, coffee: nil, ipsb: backup)
    }
}
