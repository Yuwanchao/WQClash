import Foundation
import os

public enum OriginLookup {
    static func directConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        // A nil dictionary inherits system proxies. On macOS a dictionary
        // of zero-valued enable flags also falls back to them. An explicitly
        // empty dictionary is the direct configuration, verified by metrics.
        config.connectionProxyDictionary = [:]
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.waitsForConnectivity = false
        config.timeoutIntervalForResource = 10
        return config
    }

    /// This is deliberately independent of the selected node and its IP cache.
    /// Only the settings action calls this method. Never store the returned IP.
    public static func detect() async throws -> OriginCity {
        let url = URL(string: "https://my.ippure.com/v1/info")!
        return try await city(from:directPayload(url))
    }

    static func directPayload(_ url: URL) async throws -> Data {
        final class DirectDelegate: NSObject, URLSessionDataDelegate, Sendable {
            struct State {
                var data = Data()
                var status = 0
                var verified = false
                var failed = false
                var continuation: CheckedContinuation<Data, Error>?
            }
            let state = OSAllocatedUnfairLock(initialState: State())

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
                completionHandler(nil)
            }

            func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard code == 200, response.expectedContentLength <= 32_768 else {
                    state.withLock { $0.failed = true }
                    completionHandler(.cancel)
                    return
                }
                state.withLock { $0.status = code }
                completionHandler(.allow)
            }

            func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
                let overflow = state.withLock { s -> Bool in
                    guard s.data.count + chunk.count <= 32_768 else { s.failed = true; return true }
                    s.data.append(chunk)
                    return false
                }
                if overflow { dataTask.cancel() }
            }

            func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
                let loads = metrics.transactionMetrics.filter { $0.resourceFetchType == .networkLoad }
                let allowed = !loads.isEmpty && loads.allSatisfy {
                    !$0.isProxyConnection && $0.remotePort == 443 &&
                    !SecureSubscriptionSource.isBlockedHost($0.remoteAddress ?? "")
                }
                state.withLock { $0.verified = allowed }
            }

            func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
                let outcome = state.withLock { s -> (CheckedContinuation<Data, Error>?, Result<Data, Error>) in
                    let cont = s.continuation
                    s.continuation = nil
                    guard error == nil, !s.failed, s.status == 200, s.verified else {
                        return (cont, .failure(MeridianError.originUnavailable))
                    }
                    return (cont, .success(s.data))
                }
                outcome.0?.resume(with: outcome.1)
            }
        }

        let delegate = DirectDelegate()
        let client = URLSession(configuration: directConfiguration(), delegate: delegate, delegateQueue: nil)
        defer { client.invalidateAndCancel() }
        let task = client.dataTask(with: url)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.state.withLock { $0.continuation = continuation }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    static func city(from data: Data) throws -> OriginCity {
        guard let fields = try JSONSerialization.jsonObject(with:data) as? [String:Any],
              let name = fields["city"] as? String else { throw MeridianError.originUnavailable }
        let text = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isNewline), text.count <= 48,
              !text.contains("://"), !ExitProbe.isAddress(text) else { throw MeridianError.originUnavailable }
        let compact = text.folding(options:[.diacriticInsensitive,.caseInsensitive],locale:Locale(identifier:"en_US_POSIX"))
            .filter { $0.isLetter }
        let country = NodeGeography.countryCode(fields["countryCode"] as? String)
        let areas = ["hongkong":"HK", "taipei":"TW", "singapore":"SG", "tokyo":"JP"]
        if let preset = OriginCity.presets.first(where: {
            ($0.name == text || $0.name + "市" == text || $0.id == compact || $0.id + "shi" == compact) &&
            (country == nil || country == (areas[$0.id] ?? "CN"))
        }) { return preset }
        func number(_ name: String) -> Double? {
            if let str = fields[name] as? String { return Double(str) }
            return fields[name] as? Double
        }
        guard let location = NodeGeography.exit(city:text, code:country,
                                               latitude:number("latitude"), longitude:number("longitude")) else {
            throw MeridianError.originUnavailable
        }
        let result = OriginCity(id:"detected", name:location.label, coord:location.point)
        guard result.isValid else { throw MeridianError.originUnavailable }
        return result
    }
}
