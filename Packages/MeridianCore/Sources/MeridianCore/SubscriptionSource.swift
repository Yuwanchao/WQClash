import Foundation
import Network
import os

struct RemoteDocument: Sendable {
    let yaml: String
    let info: String?
}

protocol SubscriptionSource: Sendable {
    func download(_ url: URL) async throws -> RemoteDocument
    func downloadProvider(_ url: URL) async throws -> Data
}

extension SubscriptionSource {
    func downloadProvider(_ url: URL) async throws -> Data {
        let document = try await download(url)
        return Data(document.yaml.utf8)
    }
}

private final class SubscriptionFetchDelegate: NSObject, URLSessionDataDelegate, Sendable {
    private struct State {
        var data = Data()
        var response: URLResponse?
        var redirects = 0
        var failure: MeridianError?
        var continuation: CheckedContinuation<(Data, URLResponse), Error>?
    }

    private let limit: Int
    private let direct: Bool
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(limit: Int, direct: Bool) {
        self.limit = limit
        self.direct = direct
        super.init()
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
            state.withLock { $0.failure = .invalidURL }
            completionHandler(nil)
            return
        }
        components.fragment = nil
        guard let targetText = components.string,
              let safeURL = try? SecureSubscriptionSource.parse(targetText) else {
            state.withLock { $0.failure = .invalidURL }
            completionHandler(nil)
            return
        }
        let withinLimit = state.withLock { current -> Bool in
            current.redirects += 1
            if current.redirects > 5 {
                current.failure = .invalidURL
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
            state.withLock { $0.failure = .oversized }
            completionHandler(.cancel)
            return
        }
        state.withLock { $0.response = response }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let exceeded = state.withLock { current -> Bool in
            guard current.data.count + data.count <= limit else {
                current.failure = .oversized
                return true
            }
            current.data.append(data)
            return false
        }
        if exceeded { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        guard direct else { return }
        let blocked = metrics.transactionMetrics.contains { metric in
            guard metric.resourceFetchType == .networkLoad,
                  !metric.isProxyConnection,
                  let remote = metric.remoteAddress else { return false }
            return SecureSubscriptionSource.isLoopbackOrLinkLocal(remote)
        }
        if blocked {
            state.withLock { if $0.failure == nil { $0.failure = .invalidURL } }
        }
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
    static let invisibleCharacters = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "\u{200B}\u{200C}\u{200D}\u{FEFF}"))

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

    static func isLoopbackOrLinkLocal(_ raw: String) -> Bool {
        var host = raw.trimmingCharacters(in: invisibleCharacters).lowercased()
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        if let zone = host.firstIndex(of: "%") {
            host = String(host[..<zone])
        }
        host = host.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !host.isEmpty else { return true }
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") {
            return true
        }
        if let v4 = IPv4Address(host) {
            let b = Array(v4.rawValue)
            return b.count != 4 || b[0] == 0 || b[0] == 127 || b[0] >= 224 || (b[0] == 169 && b[1] == 254)
        }
        if let v6 = IPv6Address(host) {
            let bytes = Array(v6.rawValue)
            if bytes.allSatisfy({ $0 == 0 }) { return true }
            if bytes.dropLast().allSatisfy({ $0 == 0 }) && bytes[15] == 1 { return true }
            if bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80 { return true }
            if bytes[0] == 0xff { return true }
            if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xff && bytes[11] == 0xff {
                let b = Array(bytes[12..<16])
                return b[0] == 0 || b[0] == 127 || b[0] >= 224 || (b[0] == 169 && b[1] == 254)
            }
        }
        return false
    }

    static func isBlockedHost(_ raw: String) -> Bool {
        var host = raw.trimmingCharacters(in: invisibleCharacters).lowercased()
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        if let zone = host.firstIndex(of: "%") {
            host = String(host[..<zone])
        }
        host = host.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !host.isEmpty else { return true }
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") {
            return true
        }
        if let v4 = IPv4Address(host) {
            return isBlockedIPv4(Array(v4.rawValue))
        }
        if let v6 = IPv6Address(host) {
            let bytes = Array(v6.rawValue)
            if bytes.allSatisfy({ $0 == 0 }) { return true }
            if bytes.dropLast().allSatisfy({ $0 == 0 }) && bytes[15] == 1 { return true }
            if (bytes[0] & 0xfe) == 0xfc { return true }
            if bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80 { return true }
            if bytes[0] == 0xff { return true }
            if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xff && bytes[11] == 0xff {
                return isBlockedIPv4(Array(bytes[12..<16]))
            }
        }
        return false
    }

    private static func isBlockedIPv4(_ b: [UInt8]) -> Bool {
        guard b.count == 4 else { return true }
        if b[0] == 0 || b[0] == 10 || b[0] == 127 || b[0] >= 224 { return true }
        if b[0] == 169 && b[1] == 254 { return true }
        if b[0] == 172 && (16...31).contains(b[1]) { return true }
        if b[0] == 192 && b[1] == 168 { return true }
        if b[0] == 100 && (64...127).contains(b[1]) { return true }
        return false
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
        let (data, http) = try await downloadRaw(url)
        guard let raw = String(data: data, encoding: .utf8) else { throw MeridianError.invalidYAML }
        let yaml = try Self.decodePayload(raw)
        return RemoteDocument(yaml: yaml, info: http.value(forHTTPHeaderField: "subscription-userinfo"))
    }

    func downloadProvider(_ url: URL) async throws -> Data {
        let (data, _) = try await downloadRaw(url)
        return data
    }

    private func downloadRaw(_ url: URL) async throws -> (Data, HTTPURLResponse) {
        let safe = try Self.parse(url.absoluteString)
        do {
            return try await fetchRaw(safe, direct: false)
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
                return try await fetchRaw(safe, direct: true)
            } catch {
                if case MeridianError.status = firstError, error is URLError {
                    throw firstError
                }
                throw error
            }
        }
    }

    private func fetchRaw(_ url: URL, direct: Bool) async throws -> (Data, HTTPURLResponse) {
        let config = URLSessionConfiguration.ephemeral
        if direct { config.connectionProxyDictionary = [:] }
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForResource = 35
        let delegate = SubscriptionFetchDelegate(limit: ConfigBuilder.maximumBytes, direct: direct)
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url, timeoutInterval: 18)
        request.setValue("clash-verge/v2.2.3 Clash.Meta/v1.19.31 Meridian/1.3", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await delegate.perform(with: session, request: request)
        guard let http = response as? HTTPURLResponse else { throw MeridianError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw MeridianError.status(http.statusCode) }
        return (data, http)
    }
}
