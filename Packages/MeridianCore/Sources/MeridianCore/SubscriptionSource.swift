import Darwin
import Foundation
import Network
import os

struct RemoteDocument: Sendable {
    let yaml: String
    let info: String?
}

protocol SubscriptionSource: Sendable {
    func download(_ url: URL) async throws -> RemoteDocument
}

struct NetworkTransactionSummary: Sendable {
    let resourceFetchType: URLSessionTaskMetrics.ResourceFetchType
    let isProxyConnection: Bool
    let remoteAddress: String?
}

final class SubscriptionFetchDelegate: NSObject, URLSessionDataDelegate, Sendable {
    private struct State {
        var data = Data()
        var response: URLResponse?
        var redirects = 0
        var failure: (any Error)?
        var continuation: CheckedContinuation<(Data, URLResponse), Error>?
    }

    private let limit: Int
    private let direct: Bool
    private let resolveHost: SecureSubscriptionSource.HostResolver
    private let hasProxy: SecureSubscriptionSource.ProxyDetector
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(
        limit: Int,
        direct: Bool,
        resolveHost: @escaping SecureSubscriptionSource.HostResolver = SecureSubscriptionSource.resolveAddresses(for:),
        hasProxy: @escaping SecureSubscriptionSource.ProxyDetector = SecureSubscriptionSource.hasSystemProxy(for:)
    ) {
        self.limit = limit
        self.direct = direct
        self.resolveHost = resolveHost
        self.hasProxy = hasProxy
        super.init()
    }

    var recordedFailure: MeridianError? {
        state.withLock { $0.failure as? MeridianError }
    }

    func perform(with session: URLSession, request: URLRequest) async throws -> (Data, URLResponse) {
        let task = session.dataTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                state.withLock { $0.continuation = continuation }
                task.resume()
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
        guard [301, 302, 303, 307, 308].contains(response.statusCode),
              let rawURL = request.url,
              var components = URLComponents(url: rawURL, resolvingAgainstBaseURL: true) else {
            state.withLock { $0.failure = MeridianError.invalidURL }
            completionHandler(nil)
            return
        }
        components.fragment = nil
        guard let targetText = components.string,
              let safeURL = try? SecureSubscriptionSource.parse(targetText) else {
            state.withLock { $0.failure = MeridianError.invalidURL }
            completionHandler(nil)
            return
        }
        if direct || !hasProxy(safeURL) {
            do {
                try SecureSubscriptionSource.validateResolvedHostSync(for: safeURL, resolveHost: resolveHost)
            } catch {
                state.withLock { if $0.failure == nil { $0.failure = error } }
                completionHandler(nil)
                return
            }
        }
        let withinLimit = state.withLock { current -> Bool in
            current.redirects += 1
            if current.redirects > 5 {
                current.failure = MeridianError.invalidURL
                return false
            }
            return true
        }
        guard withinLimit else {
            completionHandler(nil)
            return
        }
        var next = request
        next.url = safeURL
        next.httpMethod = "GET"
        next.httpBody = nil
        if safeURL.host?.caseInsensitiveCompare(response.url?.host ?? "") != .orderedSame {
            next.setValue(nil, forHTTPHeaderField: "Authorization")
            next.setValue(nil, forHTTPHeaderField: "Cookie")
            next.setValue(nil, forHTTPHeaderField: "Proxy-Authorization")
        }
        completionHandler(next)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if response.expectedContentLength > Int64(limit) {
            state.withLock { $0.failure = MeridianError.oversized }
            completionHandler(.cancel)
            return
        }
        state.withLock { $0.response = response }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let exceeded = state.withLock { current -> Bool in
            guard current.data.count + data.count <= limit else {
                current.failure = MeridianError.oversized
                return true
            }
            current.data.append(data)
            return false
        }
        if exceeded { dataTask.cancel() }
    }

    func recordTransactionSummaries(_ transactions: [NetworkTransactionSummary]) {
        let blocked = transactions.contains { metric in
            guard metric.resourceFetchType == .networkLoad,
                  !metric.isProxyConnection,
                  let remote = metric.remoteAddress else { return false }
            return SecureSubscriptionSource.isBlockedResolvedAddress(remote)
        }
        if blocked {
            state.withLock { if $0.failure == nil { $0.failure = MeridianError.invalidURL } }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        let summaries = metrics.transactionMetrics.map {
            NetworkTransactionSummary(
                resourceFetchType: $0.resourceFetchType,
                isProxyConnection: $0.isProxyConnection,
                remoteAddress: $0.remoteAddress
            )
        }
        recordTransactionSummaries(summaries)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let outcome = state.withLock { current -> (CheckedContinuation<(Data, URLResponse), Error>?, Result<(Data, URLResponse), Error>) in
            let cont = current.continuation
            current.continuation = nil
            if let failure = current.failure {
                return (cont, .failure(failure))
            }
            if let error {
                return (cont, .failure(error))
            }
            guard let response = current.response else {
                return (cont, .failure(MeridianError.invalidResponse))
            }
            return (cont, .success((current.data, response)))
        }
        outcome.0?.resume(with: outcome.1)
    }
}

struct SecureSubscriptionSource: SubscriptionSource {
    typealias HostResolver = @Sendable (String) throws -> [String]
    typealias ProxyDetector = @Sendable (URL) -> Bool

    private static let invisibleCharacters = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "\u{200B}\u{200C}\u{200D}\u{FEFF}"))

    private let resolveHost: HostResolver
    private let hasProxy: ProxyDetector

    init(
        resolveHost: @escaping HostResolver = SecureSubscriptionSource.resolveAddresses(for:),
        hasProxy: @escaping ProxyDetector = SecureSubscriptionSource.hasSystemProxy(for:)
    ) {
        self.resolveHost = resolveHost
        self.hasProxy = hasProxy
    }

    static func sanitizeUserInput(_ raw: String) -> (address: String, fragmentName: String?) {
        let cleaned = raw.trimmingCharacters(in: invisibleCharacters)
        guard let hash = cleaned.firstIndex(of: "#") else {
            return (cleaned, nil)
        }
        let base = String(cleaned[..<hash]).trimmingCharacters(in: invisibleCharacters)
        let rawFragment = String(cleaned[cleaned.index(after: hash)...])
        let decoded = (rawFragment.removingPercentEncoding ?? rawFragment)
            .trimmingCharacters(in: invisibleCharacters)
        let suggested = (decoded.isEmpty || decoded.contains("://") || decoded.contains(where: \.isNewline)) ? nil : decoded
        return (base, suggested)
    }

    private static func normalizeHost(_ raw: String) -> String {
        var host = raw.trimmingCharacters(in: invisibleCharacters).lowercased()
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        if let zone = host.firstIndex(of: "%") {
            host = String(host[..<zone])
        }
        return host.trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }

    /// Parse canonical and alternate IPv4 notations (1/2/3/4-part decimal, octal, hex)
    /// using Darwin `inet_aton` and report whether the input was already canonical dotted-quad.
    private static func parseIPv4Literal(_ host: String) -> (bytes: [UInt8], isCanonical: Bool)? {
        guard !host.isEmpty,
              host.utf8.allSatisfy({ ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) || $0 == 120 || $0 == 46 }) else {
            return nil
        }
        var addr = in_addr()
        guard inet_aton(host, &addr) != 0 else {
            return nil
        }
        let value = UInt32(bigEndian: addr.s_addr)
        let bytes: [UInt8] = [
            UInt8((value >> 24) & 0xff),
            UInt8((value >> 16) & 0xff),
            UInt8((value >> 8) & 0xff),
            UInt8(value & 0xff)
        ]
        let canonical = "\(bytes[0]).\(bytes[1]).\(bytes[2]).\(bytes[3])"
        return (bytes, host == canonical)
    }

    private static func isCanonicalIPLiteral(_ raw: String) -> Bool {
        let host = normalizeHost(raw)
        if let parsed = parseIPv4Literal(host) {
            return parsed.isCanonical
        }
        return IPv6Address(host) != nil
    }

    private static func embeddedIPv4Addresses(in bytes: [UInt8]) -> [[UInt8]] {
        guard bytes.count == 16 else { return [] }
        // IPv4-mapped (::ffff:0:0/96)
        if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xff && bytes[11] == 0xff {
            return [Array(bytes[12..<16])]
        }
        // IPv4-compatible (::/96)
        if bytes[0..<12].allSatisfy({ $0 == 0 }) {
            return [Array(bytes[12..<16])]
        }
        // NAT64 well-known prefix (64:ff9b::/96)
        if bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xff && bytes[3] == 0x9b &&
            bytes[4..<12].allSatisfy({ $0 == 0 }) {
            return [Array(bytes[12..<16])]
        }
        // NAT64 local-use prefix (64:ff9b:1::/48)
        if bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xff && bytes[3] == 0x9b &&
            bytes[4] == 0x00 && bytes[5] == 0x01 {
            if bytes[8] == 0 && bytes[11..<16].allSatisfy({ $0 == 0 }) && !bytes[6..<11].allSatisfy({ $0 == 0 }) {
                return [[bytes[6], bytes[7], bytes[9], bytes[10]]]
            }
            return [Array(bytes[12..<16])]
        }
        // 6to4 (2002::/16)
        if bytes[0] == 0x20 && bytes[1] == 0x02 {
            return [Array(bytes[2..<6])]
        }
        return []
    }

    private static func isClashFakeIPv4(_ b: [UInt8]) -> Bool {
        b.count == 4 && b[0] == 198 && (18...19).contains(b[1])
    }

    private static func isLoopbackOrLinkLocalIPv4(_ b: [UInt8]) -> Bool {
        b.count != 4 || b[0] == 0 || b[0] == 127 || b[0] >= 224 || (b[0] == 169 && b[1] == 254)
    }

    private static func isBlockedIPv4(_ b: [UInt8], allowFakeIP: Bool = false) -> Bool {
        guard b.count == 4 else { return true }
        if allowFakeIP && isClashFakeIPv4(b) { return false }
        if isClashFakeIPv4(b) { return true }
        if b[0] == 0 || b[0] == 10 || b[0] == 127 || b[0] >= 224 { return true }
        if b[0] == 169 && b[1] == 254 { return true }
        if b[0] == 172 && (16...31).contains(b[1]) { return true }
        if b[0] == 192 && b[1] == 168 { return true }
        if b[0] == 100 && (64...127).contains(b[1]) { return true }
        return false
    }

    static func isLoopbackOrLinkLocal(_ raw: String) -> Bool {
        let host = normalizeHost(raw)
        guard !host.isEmpty else { return true }
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") {
            return true
        }
        if let parsed = parseIPv4Literal(host) {
            return !parsed.isCanonical || isLoopbackOrLinkLocalIPv4(parsed.bytes)
        }
        if let v6 = IPv6Address(host) {
            let bytes = Array(v6.rawValue)
            if bytes.allSatisfy({ $0 == 0 }) { return true }
            if bytes.dropLast().allSatisfy({ $0 == 0 }) && bytes[15] == 1 { return true }
            if bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80 { return true }
            if bytes[0] == 0xff { return true }
            if embeddedIPv4Addresses(in: bytes).contains(where: { isLoopbackOrLinkLocalIPv4($0) }) {
                return true
            }
        }
        return false
    }

    static func isBlockedHost(_ raw: String) -> Bool {
        isBlockedAddress(raw, allowFakeIP: false)
    }

    /// Dedicated post-DNS policy for resolved remote addresses: blocks loopback,
    /// link-local, RFC1918, CGNAT, and IPv6 ULA while explicitly exempting only
    /// `198.18.0.0/15` (Clash TUN fake-ip) for TUN coexistence.
    static func isBlockedResolvedAddress(_ raw: String) -> Bool {
        isBlockedAddress(raw, allowFakeIP: true)
    }

    private static func isBlockedAddress(_ raw: String, allowFakeIP: Bool) -> Bool {
        let host = normalizeHost(raw)
        guard !host.isEmpty else { return true }
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") {
            return true
        }
        if let parsed = parseIPv4Literal(host) {
            return !parsed.isCanonical || isBlockedIPv4(parsed.bytes, allowFakeIP: allowFakeIP)
        }
        if let v6 = IPv6Address(host) {
            let bytes = Array(v6.rawValue)
            if bytes.allSatisfy({ $0 == 0 }) { return true }
            if bytes.dropLast().allSatisfy({ $0 == 0 }) && bytes[15] == 1 { return true }
            if (bytes[0] & 0xfe) == 0xfc { return true }
            if bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80 { return true }
            if bytes[0] == 0xff { return true }
            if embeddedIPv4Addresses(in: bytes).contains(where: { isBlockedIPv4($0, allowFakeIP: allowFakeIP) }) {
                return true
            }
        }
        return false
    }

    static func resolveAddresses(for host: String) throws -> [String] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        hints.ai_flags = AI_ADDRCONFIG

        var result: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, nil, &hints, &result)
        guard status == 0 else {
            throw URLError(.cannotFindHost)
        }
        defer { freeaddrinfo(result) }

        var addresses: [String] = []
        var cursor = result
        while let info = cursor {
            if let sa = info.pointee.ai_addr {
                var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let nameStatus = getnameinfo(
                    sa,
                    info.pointee.ai_addrlen,
                    &buffer,
                    socklen_t(buffer.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                )
                if nameStatus == 0 {
                    let text = String(decoding: buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
                    if !text.isEmpty {
                        addresses.append(text)
                    }
                }
            }
            cursor = info.pointee.ai_next
        }
        return addresses
    }

    static func hasSystemProxy(for url: URL) -> Bool {
        let settings = NetworkPreferences.effective
        if ProxyLease.automatic(settings) {
            return true
        }
        let httpsEnabled = (settings["HTTPSEnable"] as? Int ?? 0) != 0 &&
            !(settings["HTTPSProxy"] as? String ?? "").isEmpty
        let socksEnabled = (settings["SOCKSEnable"] as? Int ?? 0) != 0 &&
            !(settings["SOCKSProxy"] as? String ?? "").isEmpty
        guard httpsEnabled || socksEnabled else {
            return false
        }
        if let host = url.host?.lowercased(),
           let exceptions = settings["ExceptionsList"] as? [String] {
            for pattern in exceptions {
                let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if trimmed.isEmpty { continue }
                if trimmed == host { return false }
                if trimmed.hasPrefix("*."), host.hasSuffix(String(trimmed.dropFirst())) {
                    return false
                }
            }
        }
        return true
    }

    static func validateResolvedHostSync(for url: URL, resolveHost: HostResolver) throws {
        guard let host = url.host, !host.isEmpty, !isBlockedHost(host) else {
            throw MeridianError.invalidURL
        }
        if isCanonicalIPLiteral(host) {
            if isBlockedResolvedAddress(host) {
                throw MeridianError.invalidURL
            }
            return
        }
        let addresses = try resolveHost(host)
        guard !addresses.isEmpty else {
            throw URLError(.cannotFindHost)
        }
        if addresses.contains(where: { isBlockedResolvedAddress($0) }) {
            throw MeridianError.invalidURL
        }
    }

    private func validateResolvedHost(for url: URL) async throws {
        let resolver = resolveHost
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try Self.validateResolvedHostSync(for: url, resolveHost: resolver)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    static func parse(_ address: String) throws -> URL {
        let text = address.trimmingCharacters(in: invisibleCharacters)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace), !text.contains("#"),
              let parts = URLComponents(string: text, encodingInvalidCharacters: true),
              parts.scheme?.lowercased() == "https",
              parts.user == nil, parts.password == nil,
              let host = parts.host, !host.isEmpty, !isBlockedHost(host),
              parts.fragment == nil, let url = parts.url else { throw MeridianError.invalidURL }
        return url
    }

    static func decodePayload(_ raw: String) throws -> String {
        var text = raw
        if text.first == "\u{feff}" { text.removeFirst() }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw MeridianError.invalidYAML }
        if Self.looksLikeURIList(trimmed) { throw MeridianError.uriSubscription }
        if trimmed.contains("proxies:") || trimmed.contains("proxy-providers:") || trimmed.contains(":") {
            return text
        }
        let compact = trimmed.filter { !$0.isWhitespace }
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let padded = compact + String(repeating: "=", count: (4 - compact.count % 4) % 4)
        if let decodedData = Data(base64Encoded: padded),
           decodedData.count <= ConfigBuilder.maximumBytes,
           var decoded = String(data: decodedData, encoding: .utf8) {
            if decoded.first == "\u{feff}" { decoded.removeFirst() }
            let inner = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
            if Self.looksLikeURIList(inner) { throw MeridianError.uriSubscription }
            if inner.contains("proxies:") || inner.contains("proxy-providers:") {
                return decoded
            }
        }
        return text
    }

    private static func looksLikeURIList(_ text: String) -> Bool {
        let prefixes = ["vmess://", "vless://", "ss://", "ssr://", "trojan://",
                        "hysteria2://", "hy2://", "tuic://", "wireguard://", "anytls://"]
        let firstLine = text.split(whereSeparator: \.isNewline).first.map {
            $0.trimmingCharacters(in: .whitespaces).lowercased()
        } ?? ""
        return prefixes.contains { firstLine.hasPrefix($0) }
    }

    func download(_ url: URL) async throws -> RemoteDocument {
        let safe = try Self.parse(url.absoluteString)
        do {
            return try await fetch(safe, direct: false)
        } catch let firstError where !Task.isCancelled {
            let shouldRetryDirect: Bool
            if let urlError = firstError as? URLError {
                switch urlError.code {
                case .cancelled, .badURL, .unsupportedURL, .serverCertificateUntrusted,
                     .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
                    shouldRetryDirect = false
                default:
                    shouldRetryDirect = true
                }
            } else if case MeridianError.status(let code) = firstError {
                shouldRetryDirect = (code == 403 || code == 407 || code >= 500)
            } else {
                shouldRetryDirect = false
            }
            guard shouldRetryDirect else { throw firstError }
            do {
                return try await fetch(safe, direct: true)
            } catch {
                if case MeridianError.status = firstError, error is URLError {
                    throw firstError
                }
                throw error
            }
        }
    }

    private func fetch(_ url: URL, direct: Bool) async throws -> RemoteDocument {
        if direct || !hasProxy(url) {
            try await validateResolvedHost(for: url)
        }
        let config = URLSessionConfiguration.ephemeral
        if direct { config.connectionProxyDictionary = [:] }
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForResource = 35
        let delegate = SubscriptionFetchDelegate(
            limit: ConfigBuilder.maximumBytes,
            direct: direct,
            resolveHost: resolveHost,
            hasProxy: hasProxy
        )
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url, timeoutInterval: 18)
        request.setValue("clash-verge/v2.2.3 Clash.Meta/v1.19.31 Meridian/1.3", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await delegate.perform(with: session, request: request)
        guard let http = response as? HTTPURLResponse else { throw MeridianError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw MeridianError.status(http.statusCode) }
        guard let raw = String(data: data, encoding: .utf8) else { throw MeridianError.invalidYAML }
        let yaml = try Self.decodePayload(raw)
        return RemoteDocument(yaml: yaml, info: http.value(forHTTPHeaderField: "subscription-userinfo"))
    }
}
