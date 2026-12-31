import CryptoKit
import Darwin
import Foundation
import Network
import os

public struct AppVersion: Comparable, Hashable, Codable, Sendable, CustomStringConvertible {
    public let raw: String
    public let components: [Int]

    public var description: String { raw }

    public init?(_ text: String) {
        var cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("v") || cleaned.hasPrefix("V") {
            cleaned.removeFirst()
        }
        if let dash = cleaned.firstIndex(of: "-") {
            cleaned = String(cleaned[..<dash])
        }
        if let plus = cleaned.firstIndex(of: "+") {
            cleaned = String(cleaned[..<plus])
        }
        guard !cleaned.isEmpty, cleaned.count <= 32 else { return nil }
        let parts = cleaned.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.count <= 5 else { return nil }
        var nums: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.count <= 6, part.allSatisfy(\.isASCII),
                  let val = Int(part), val >= 0 else {
                return nil
            }
            nums.append(val)
        }
        while nums.count > 1 && nums.last == 0 {
            nums.removeLast()
        }
        self.raw = cleaned
        self.components = nums
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.components == rhs.components
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        let count = max(lhs.components.count, rhs.components.count)
        for idx in 0..<count {
            let a = idx < lhs.components.count ? lhs.components[idx] : 0
            let b = idx < rhs.components.count ? rhs.components[idx] : 0
            if a != b { return a < b }
        }
        return false
    }

    public static func isNewer(
        remoteVersion: String,
        remoteBuild: Int,
        thanCurrentVersion currentVersion: String,
        currentBuild: Int
    ) -> Bool {
        guard let remote = Self(remoteVersion), let current = Self(currentVersion) else {
            return false
        }
        if remote != current { return remote > current }
        return remoteBuild > currentBuild
    }

    public static func isSystemCompatible(
        minimumSystemVersion: String,
        currentOS: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
    ) -> Bool {
        guard let required = Self(minimumSystemVersion) else { return false }
        let currentText = "\(currentOS.majorVersion).\(currentOS.minorVersion).\(currentOS.patchVersion)"
        guard let active = Self(currentText) else { return true }
        return active >= required
    }
}

public enum AppUpdateError: Error, Equatable, LocalizedError, Sendable {
    case invalidRepository
    case networkFailed
    case invalidManifest
    case signatureMismatch
    case checksumMismatch
    case incompatibleSystem(String)
    case invalidAppBundle
    case readOnlyInstallLocation(URL)
    case swapFailed

    public var errorDescription: String? {
        switch self {
        case .invalidRepository:
            "更新源仓库配置无效。"
        case .networkFailed:
            "暂时无法连接 GitHub 更新源，请检查网络或代理节点后重试。"
        case .invalidManifest:
            "云端更新清单格式无效或已损坏。"
        case .signatureMismatch:
            "更新包数字签名校验未通过，已拦截安装。"
        case .checksumMismatch:
            "更新包完整性（SHA-256）校验不一致，已丢弃文件。"
        case .incompatibleSystem(let minOS):
            "新版本需要 macOS \(minOS) 或更高系统。"
        case .invalidAppBundle:
            "解压后的应用包签名或标识校验未通过，已拦截替换。"
        case .readOnlyInstallLocation(let stagedApp):
            "当前应用所在目录只读或无写入权限。已验签的新版位于 \(stagedApp.lastPathComponent)，可拖入“应用程序”文件夹手动覆盖。"
        case .swapFailed:
            "准备替换应用包时遇到文件权限问题，当前运行未受影响。"
        }
    }
}

public enum AppUpdateSecurity {
    public static let defaultRepository = "Yuwanchao/WQClash"
    public static let defaultPublicKeyBase64 = "udBmFkX6eM9DHqqT+C8coq7eeszFlaMVMU5LhdzJXTc="
    public static let maxManifestBytes = 256 * 1024
    public static let maxArchiveBytes = 250 * 1024 * 1024

    private static let allowedGitHubHosts: Set<String> = [
        "github.com",
        "api.github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
        "codeload.github.com"
    ]

    public static func isValidRepository(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        return parts.allSatisfy { segment in
            !segment.isEmpty &&
            segment.count <= 100 &&
            segment != "." &&
            segment != ".." &&
            segment.allSatisfy { ch in
                ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-" || ch == "_" || ch == ".")
            }
        }
    }

    public static func manifestURL(repository: String) throws -> URL {
        let trimmed = repository.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidRepository(trimmed),
              let url = URL(string: "https://github.com/\(trimmed)/releases/latest/download/appcast.json") else {
            throw AppUpdateError.invalidRepository
        }
        return url
    }

    public static func isAllowedGitHubURL(_ raw: String, allowLoopback: Bool = false) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 2048,
              let components = URLComponents(string: trimmed),
              components.user == nil,
              components.password == nil,
              components.fragment == nil,
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              components.url != nil else {
            return false
        }
        if allowLoopback && (host == "127.0.0.1" || host == "localhost") && (scheme == "http" || scheme == "https") {
            return true
        }
        guard scheme == "https",
              !SecureSubscriptionSource.isLoopbackOrLinkLocal(host),
              allowedGitHubHosts.contains(host) else {
            return false
        }
        if let port = components.port, port != 443 {
            return false
        }
        return true
    }

    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256Hex(fileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while autoreleasepool(invoking: {
            guard let chunk = try? handle.read(upToCount: 256 * 1024), !chunk.isEmpty else {
                return false
            }
            hasher.update(data: chunk)
            return true
        }) {}
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

public struct AppUpdateManifest: Codable, Equatable, Sendable {
    public let version: String
    public let build: Int
    public let publishedAt: String
    public let minimumSystemVersion: String
    public let downloadURL: String
    public let sha256: String
    public let size: Int
    public let signature: String
    public let signatureV2: String?
    public let notes: String

    public init(
        version: String,
        build: Int,
        publishedAt: String,
        minimumSystemVersion: String = "14.0",
        downloadURL: String,
        sha256: String,
        size: Int,
        signature: String,
        signatureV2: String? = nil,
        notes: String = ""
    ) {
        self.version = version
        self.build = build
        self.publishedAt = publishedAt
        self.minimumSystemVersion = minimumSystemVersion
        self.downloadURL = downloadURL
        self.sha256 = sha256.lowercased()
        self.size = size
        self.signature = signature
        self.signatureV2 = signatureV2
        self.notes = notes
    }

    public static func normalizeNotes(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var canonicalPayload: Data {
        let text = [
            "wqclash-update-v1",
            version.trimmingCharacters(in: .whitespacesAndNewlines),
            String(build),
            minimumSystemVersion.trimmingCharacters(in: .whitespacesAndNewlines),
            downloadURL.trimmingCharacters(in: .whitespacesAndNewlines),
            sha256.lowercased().trimmingCharacters(in: .whitespacesAndNewlines),
            String(size)
        ].joined(separator: "\n")
        return Data(text.utf8)
    }

    public var canonicalPayloadV2: Data {
        let notesDigest = AppUpdateSecurity.sha256Hex(Data(Self.normalizeNotes(notes).utf8))
        let text = [
            "wqclash-update-v2",
            version.trimmingCharacters(in: .whitespacesAndNewlines),
            String(build),
            publishedAt.trimmingCharacters(in: .whitespacesAndNewlines),
            minimumSystemVersion.trimmingCharacters(in: .whitespacesAndNewlines),
            downloadURL.trimmingCharacters(in: .whitespacesAndNewlines),
            sha256.lowercased().trimmingCharacters(in: .whitespacesAndNewlines),
            String(size),
            notesDigest
        ].joined(separator: "\n")
        return Data(text.utf8)
    }

    public static func sign(
        version: String,
        build: Int,
        publishedAt: String,
        minimumSystemVersion: String = "14.0",
        downloadURL: String,
        sha256: String,
        size: Int,
        notes: String = "",
        privateKeyBase64: String
    ) throws -> Self {
        let keyTrimmed = privateKeyBase64.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let rawKey = Data(base64Encoded: keyTrimmed),
              let privateKey = try? Curve25519.Signing.PrivateKey(rawRepresentation: rawKey) else {
            throw AppUpdateError.signatureMismatch
        }
        let unsigned = Self(
            version: version,
            build: build,
            publishedAt: publishedAt,
            minimumSystemVersion: minimumSystemVersion,
            downloadURL: downloadURL,
            sha256: sha256,
            size: size,
            signature: "",
            signatureV2: nil,
            notes: notes
        )
        let sig = try privateKey.signature(for: unsigned.canonicalPayload).base64EncodedString()
        let sigV2 = try privateKey.signature(for: unsigned.canonicalPayloadV2).base64EncodedString()
        return Self(
            version: version,
            build: build,
            publishedAt: publishedAt,
            minimumSystemVersion: minimumSystemVersion,
            downloadURL: downloadURL,
            sha256: sha256,
            size: size,
            signature: sig,
            signatureV2: sigV2,
            notes: notes
        )
    }

    public func validateStructure(allowLoopbackURL: Bool = false) throws {
        guard AppVersion(version) != nil,
              build > 0,
              AppVersion(minimumSystemVersion) != nil,
              size > 0,
              size <= AppUpdateSecurity.maxArchiveBytes,
              AppUpdateSecurity.isAllowedGitHubURL(downloadURL, allowLoopback: allowLoopbackURL) else {
            throw AppUpdateError.invalidManifest
        }
        let cleanSHA = sha256.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanSHA.count == 64, cleanSHA.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
            throw AppUpdateError.invalidManifest
        }
    }

    @discardableResult
    public func verify(publicKeyBase64: String, allowLoopbackURL: Bool = false) throws -> AppUpdateManifest {
        try validateStructure(allowLoopbackURL: allowLoopbackURL)
        let cleanKey = publicKeyBase64.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSig = signature.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let keyData = Data(base64Encoded: cleanKey),
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData),
              let sigData = Data(base64Encoded: cleanSig),
              publicKey.isValidSignature(sigData, for: canonicalPayload) else {
            throw AppUpdateError.signatureMismatch
        }
        if let signatureV2 {
            let cleanSigV2 = signatureV2.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let sigV2Data = Data(base64Encoded: cleanSigV2),
                  publicKey.isValidSignature(sigV2Data, for: canonicalPayloadV2) else {
                throw AppUpdateError.signatureMismatch
            }
            return self
        }
        return AppUpdateManifest(
            version: version,
            build: build,
            publishedAt: publishedAt,
            minimumSystemVersion: minimumSystemVersion,
            downloadURL: downloadURL,
            sha256: sha256,
            size: size,
            signature: signature,
            signatureV2: nil,
            notes: ""
        )
    }
}

public struct StagedAppUpdate: Equatable, Sendable {
    public let manifest: AppUpdateManifest
    public let stageDirectory: URL
    public let appURL: URL

    public init(manifest: AppUpdateManifest, stageDirectory: URL, appURL: URL) {
        self.manifest = manifest
        self.stageDirectory = URL(fileURLWithPath: stageDirectory.resolvingSymlinksInPath().path, isDirectory: true)
        self.appURL = URL(fileURLWithPath: appURL.resolvingSymlinksInPath().path, isDirectory: true)
    }
}

public enum AppUpdateCheckOutcome: Equatable, Sendable {
    case upToDate
    case skipped(AppUpdateManifest)
    case ready(StagedAppUpdate)
}

public protocol AppUpdateTransport: Sendable {
    func fetchManifest(from url: URL, proxyPort: UInt16?) async throws -> Data?
    func downloadArchive(
        from url: URL,
        to destination: URL,
        expectedBytes: Int,
        proxyPort: UInt16?,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws
}

private final class GitHubUpdateSessionDelegate: NSObject, URLSessionDataDelegate, Sendable {
    private struct Entry {
        let maxBytes: Int
        let fileHandle: FileHandle?
        let expectedBytes: Int
        let onProgress: (@Sendable (Double) -> Void)?
        var buffer = Data()
        var receivedBytes = 0
        var lastReportedStep = -1
        var response: HTTPURLResponse?
        var redirects = 0
        var failure: AppUpdateError?
        var continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>?
    }

    private let allowLoopback: Bool
    private let tasks = OSAllocatedUnfairLock(initialState: [Int: Entry]())

    init(allowLoopback: Bool) {
        self.allowLoopback = allowLoopback
        super.init()
    }

    func execute(
        with session: URLSession,
        request: URLRequest,
        maxBytes: Int,
        fileHandle: FileHandle? = nil,
        expectedBytes: Int = 0,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        let task = session.dataTask(with: request)
        let id = task.taskIdentifier
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let registered = tasks.withLock { map -> Bool in
                    guard !Task.isCancelled else { return false }
                    map[id] = Entry(
                        maxBytes: maxBytes,
                        fileHandle: fileHandle,
                        expectedBytes: expectedBytes,
                        onProgress: onProgress,
                        continuation: continuation
                    )
                    return true
                }
                if registered {
                    task.resume()
                } else {
                    continuation.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.performDefaultHandling, nil)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard [301, 302, 303, 307, 308].contains(response.statusCode),
              let targetURL = request.url,
              AppUpdateSecurity.isAllowedGitHubURL(targetURL.absoluteString, allowLoopback: allowLoopback) else {
            tasks.withLock { map in
                map[task.taskIdentifier]?.failure = .invalidManifest
            }
            completionHandler(nil)
            return
        }
        let allowed = tasks.withLock { map -> Bool in
            guard var entry = map[task.taskIdentifier] else { return false }
            entry.redirects += 1
            if entry.redirects > 6 {
                entry.failure = .networkFailed
                map[task.taskIdentifier] = entry
                return false
            }
            map[task.taskIdentifier] = entry
            return true
        }
        guard allowed else {
            completionHandler(nil)
            return
        }
        var clean = request
        clean.httpMethod = "GET"
        clean.httpBody = nil
        clean.setValue(nil, forHTTPHeaderField: "Authorization")
        clean.setValue(nil, forHTTPHeaderField: "Cookie")
        clean.setValue(nil, forHTTPHeaderField: "Proxy-Authorization")
        completionHandler(clean)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            tasks.withLock { $0[dataTask.taskIdentifier]?.failure = .networkFailed }
            completionHandler(.cancel)
            return
        }
        if http.expectedContentLength > 0 && http.expectedContentLength > Int64(AppUpdateSecurity.maxArchiveBytes) {
            tasks.withLock { $0[dataTask.taskIdentifier]?.failure = .invalidManifest }
            completionHandler(.cancel)
            return
        }
        let exceeded = tasks.withLock { map -> Bool in
            guard var entry = map[dataTask.taskIdentifier] else { return true }
            if http.expectedContentLength > Int64(entry.maxBytes) {
                entry.failure = .invalidManifest
                map[dataTask.taskIdentifier] = entry
                return true
            }
            entry.response = http
            map[dataTask.taskIdentifier] = entry
            return false
        }
        completionHandler(exceeded ? .cancel : .allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        let result = tasks.withLock { map -> (cancel: Bool, progressCallback: (@Sendable (Double) -> Void)?, progress: Double?) in
            guard var entry = map[dataTask.taskIdentifier] else { return (true, nil, nil) }
            guard entry.receivedBytes + chunk.count <= entry.maxBytes else {
                entry.failure = .invalidManifest
                map[dataTask.taskIdentifier] = entry
                return (true, nil, nil)
            }
            if let handle = entry.fileHandle {
                do {
                    try handle.write(contentsOf: chunk)
                } catch {
                    entry.failure = .swapFailed
                    map[dataTask.taskIdentifier] = entry
                    return (true, nil, nil)
                }
            } else {
                entry.buffer.append(chunk)
            }
            entry.receivedBytes += chunk.count
            var reportValue: Double? = nil
            let denom = entry.expectedBytes > 0 ? entry.expectedBytes : Int(entry.response?.expectedContentLength ?? 0)
            if denom > 0 {
                let fraction = min(1.0, max(0.0, Double(entry.receivedBytes) / Double(denom)))
                let step = Int((fraction * 25.0).rounded(.down))
                if step > entry.lastReportedStep {
                    entry.lastReportedStep = step
                    reportValue = fraction
                }
            }
            let cb = entry.onProgress
            map[dataTask.taskIdentifier] = entry
            return (false, cb, reportValue)
        }
        if result.cancel {
            dataTask.cancel()
        } else if let cb = result.progressCallback, let val = result.progress {
            cb(val)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        guard !allowLoopback else { return }
        let blocked = metrics.transactionMetrics.contains { metric in
            guard metric.resourceFetchType == .networkLoad,
                  !metric.isProxyConnection,
                  let remote = metric.remoteAddress else { return false }
            return SecureSubscriptionSource.isBlockedResolvedAddress(remote)
        }
        if blocked {
            tasks.withLock { map in
                if map[task.taskIdentifier]?.failure == nil {
                    map[task.taskIdentifier]?.failure = .invalidManifest
                }
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let outcome = tasks.withLock { map -> (CheckedContinuation<(Data, HTTPURLResponse), Error>?, Result<(Data, HTTPURLResponse), Error>)? in
            guard let entry = map.removeValue(forKey: task.taskIdentifier) else { return nil }
            if let failure = entry.failure {
                return (entry.continuation, .failure(failure))
            }
            if let error {
                return (entry.continuation, .failure(error))
            }
            guard let response = entry.response else {
                return (entry.continuation, .failure(AppUpdateError.networkFailed))
            }
            return (entry.continuation, .success((entry.buffer, response)))
        }
        outcome?.0?.resume(with: outcome!.1)
    }
}

public struct GitHubUpdateTransport: AppUpdateTransport {
    private let allowLoopback: Bool

    public init(allowLoopback: Bool = false) {
        self.allowLoopback = allowLoopback
    }

    private func makeSession(proxyPort: UInt16?, requestTimeout: TimeInterval, resourceTimeout: TimeInterval) throws -> (URLSession, GitHubUpdateSessionDelegate) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = requestTimeout
        config.timeoutIntervalForResource = resourceTimeout
        config.waitsForConnectivity = false
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil

        if let port = proxyPort, LocalEndpoint.allowed(port), let endpoint = NWEndpoint.Port(rawValue: port) {
            var proxy = ProxyConfiguration(httpCONNECTProxy: .hostPort(host: .ipv4(.loopback), port: endpoint))
            proxy.allowFailover = false
            config.proxyConfigurations = [proxy]
        }
        let delegate = GitHubUpdateSessionDelegate(allowLoopback: allowLoopback)
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        return (session, delegate)
    }

    private func candidatePorts(primary proxyPort: UInt16?) -> [UInt16?] {
        if let port = proxyPort, LocalEndpoint.allowed(port) {
            return [port, nil]
        }
        return [nil]
    }

    public func fetchManifest(from url: URL, proxyPort: UInt16?) async throws -> Data? {
        guard AppUpdateSecurity.isAllowedGitHubURL(url.absoluteString, allowLoopback: allowLoopback) else {
            throw AppUpdateError.invalidRepository
        }
        var lastError: Error = AppUpdateError.networkFailed
        for candidate in candidatePorts(primary: proxyPort) {
            try Task.checkCancellation()
            do {
                let (session, delegate) = try makeSession(proxyPort: candidate, requestTimeout: 12, resourceTimeout: 25)
                defer { session.finishTasksAndInvalidate() }
                var request = URLRequest(url: url)
                request.cachePolicy = .reloadIgnoringLocalCacheData
                request.setValue("application/json", forHTTPHeaderField: "Accept")
                request.setValue("WQClash-Updater", forHTTPHeaderField: "User-Agent")
                let (data, response) = try await delegate.execute(
                    with: session,
                    request: request,
                    maxBytes: AppUpdateSecurity.maxManifestBytes
                )
                if response.statusCode == 404 {
                    return nil
                }
                guard (200...299).contains(response.statusCode) else {
                    throw AppUpdateError.networkFailed
                }
                return data
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }
        if let updateError = lastError as? AppUpdateError {
            throw updateError
        }
        throw AppUpdateError.networkFailed
    }

    public func downloadArchive(
        from url: URL,
        to destination: URL,
        expectedBytes: Int,
        proxyPort: UInt16?,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        guard AppUpdateSecurity.isAllowedGitHubURL(url.absoluteString, allowLoopback: allowLoopback),
              expectedBytes > 0,
              expectedBytes <= AppUpdateSecurity.maxArchiveBytes else {
            throw AppUpdateError.invalidManifest
        }
        let fm = FileManager.default
        var lastError: Error = AppUpdateError.networkFailed
        for candidate in candidatePorts(primary: proxyPort) {
            try Task.checkCancellation()
            try? fm.removeItem(at: destination)
            let fd = open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw AppUpdateError.swapFailed }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            do {
                let (session, delegate) = try makeSession(proxyPort: candidate, requestTimeout: 30, resourceTimeout: 600)
                defer { session.finishTasksAndInvalidate() }
                var request = URLRequest(url: url)
                request.cachePolicy = .reloadIgnoringLocalCacheData
                request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
                request.setValue("WQClash-Updater", forHTTPHeaderField: "User-Agent")
                let (_, response) = try await delegate.execute(
                    with: session,
                    request: request,
                    maxBytes: expectedBytes,
                    fileHandle: handle,
                    expectedBytes: expectedBytes,
                    onProgress: onProgress
                )
                try handle.synchronize()
                try handle.close()
                guard (200...299).contains(response.statusCode) else {
                    try? fm.removeItem(at: destination)
                    throw AppUpdateError.networkFailed
                }
                onProgress(1.0)
                return
            } catch is CancellationError {
                try? handle.close()
                try? fm.removeItem(at: destination)
                throw CancellationError()
            } catch {
                try? handle.close()
                try? fm.removeItem(at: destination)
                lastError = error
            }
        }
        if let updateError = lastError as? AppUpdateError {
            throw updateError
        }
        throw AppUpdateError.networkFailed
    }
}

public enum AppUpdateBundleValidator {
    private struct ToolRunState: Sendable {
        var resumed = false
        var cancelled = false
        var watchdog: Task<Void, Never>?
    }

    public static func runSystemTool(_ executablePath: String, arguments: [String], timeoutSeconds: Double = 30) async throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        process.environment = ["PATH": "/usr/bin:/bin"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return try await runSystemToolProcess(process, timeoutSeconds: timeoutSeconds)
    }

    internal static func runSystemToolProcess(_ process: Process, timeoutSeconds: Double = 30) async throws -> Int32 {
        let runner = Task.detached(priority: .utility) { [process] in
            let state = OSAllocatedUnfairLock(initialState: ToolRunState())
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32, Error>) in
                    if Task.isCancelled {
                        let shouldResume = state.withLock { current -> Bool in
                            current.cancelled = true
                            if current.resumed { return false }
                            current.resumed = true
                            return true
                        }
                        if shouldResume {
                            continuation.resume(throwing: CancellationError())
                        }
                        return
                    }

                    process.terminationHandler = { finished in
                        let (shouldResume, watchdog) = state.withLock { current -> (Bool, Task<Void, Never>?) in
                            let task = current.watchdog
                            current.watchdog = nil
                            if current.resumed { return (false, task) }
                            current.resumed = true
                            return (true, task)
                        }
                        watchdog?.cancel()
                        if shouldResume {
                            continuation.resume(returning: finished.terminationStatus)
                        }
                    }

                    do {
                        try process.run()
                    } catch {
                        let (shouldResume, watchdog) = state.withLock { current -> (Bool, Task<Void, Never>?) in
                            let task = current.watchdog
                            current.watchdog = nil
                            if current.resumed { return (false, task) }
                            current.resumed = true
                            return (true, task)
                        }
                        watchdog?.cancel()
                        if shouldResume {
                            continuation.resume(throwing: error)
                        }
                        return
                    }

                    let shouldStartWatchdog = state.withLock { !$0.resumed && !$0.cancelled }
                    if shouldStartWatchdog {
                        let timeoutMs = max(1, Int(timeoutSeconds * 1000))
                        let watchdog = Task.detached(priority: .utility) { [weak weakProcess = process] in
                            do {
                                try await Task.sleep(for: .milliseconds(timeoutMs))
                            } catch {
                                return
                            }
                            guard !Task.isCancelled, let proc = weakProcess, proc.isRunning else { return }
                            proc.terminate()
                            do {
                                try await Task.sleep(for: .milliseconds(300))
                            } catch {
                                return
                            }
                            guard !Task.isCancelled, proc.isRunning else { return }
                            Darwin.kill(proc.processIdentifier, SIGKILL)
                        }
                        let shouldCancelImmediately = state.withLock { current -> Bool in
                            if current.resumed || current.cancelled {
                                return true
                            }
                            current.watchdog = watchdog
                            return false
                        }
                        if shouldCancelImmediately {
                            watchdog.cancel()
                        }
                    }
                }
            } onCancel: {
                let watchdog = state.withLock { current -> Task<Void, Never>? in
                    current.cancelled = true
                    let task = current.watchdog
                    current.watchdog = nil
                    return task
                }
                watchdog?.cancel()
                if process.isRunning {
                    process.terminate()
                }
            }
        }
        return try await withTaskCancellationHandler {
            try await runner.value
        } onCancel: {
            runner.cancel()
        }
    }

    private static func containsEscapingSymlink(in root: URL) -> Bool {
        let rootStd = root.standardizedFileURL.resolvingSymlinksInPath().path
        var rootStat = stat()
        guard lstat(root.path, &rootStat) == 0, (rootStat.st_mode & S_IFMT) == S_IFDIR else {
            return true
        }
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: []
        ) else {
            return true
        }
        for case let item as URL in enumerator {
            var info = stat()
            guard lstat(item.path, &info) == 0 else { return true }
            if (info.st_mode & S_IFMT) == S_IFLNK {
                let resolved = item.resolvingSymlinksInPath().standardizedFileURL.path
                if resolved != rootStd && !resolved.hasPrefix(rootStd + "/") {
                    return true
                }
            }
        }
        return false
    }

    public static func validateBundle(
        at appURL: URL,
        manifest: AppUpdateManifest,
        expectedBundleID: String = "local.meridian.client",
        verifyCodeSignature: Bool = true
    ) async throws {
        guard appURL.pathExtension == "app",
              !containsEscapingSymlink(in: appURL) else {
            throw AppUpdateError.invalidAppBundle
        }
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let plistData = try? Data(contentsOf: plistURL),
              plistData.count <= 256 * 1024,
              let rawPlist = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil),
              let dict = rawPlist as? [String: Any] else {
            throw AppUpdateError.invalidAppBundle
        }
        let bundleID = (dict["CFBundleIdentifier"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let shortVersion = (dict["CFBundleShortVersionString"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let buildString = (dict["CFBundleVersion"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let execName = (dict["CFBundleExecutable"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "WQClash"

        guard bundleID == expectedBundleID,
              shortVersion == manifest.version,
              buildString == String(manifest.build),
              !execName.isEmpty,
              !execName.contains("/"),
              !execName.contains("..") else {
            throw AppUpdateError.invalidAppBundle
        }

        let executableURL = appURL.appendingPathComponent("Contents/MacOS").appendingPathComponent(execName)
        guard FileManager.default.isExecutableFile(atPath: executableURL.path) else {
            throw AppUpdateError.invalidAppBundle
        }

        if verifyCodeSignature {
            let status = try await runSystemTool(
                "/usr/bin/codesign",
                arguments: ["--verify", "--deep", "--strict", "--all-architectures", appURL.path],
                timeoutSeconds: 25
            )
            guard status == 0 else {
                throw AppUpdateError.invalidAppBundle
            }
        }
    }
}

public actor AppUpdateCoordinator {
    private let updatesRoot: URL
    private let transport: any AppUpdateTransport
    private var isOperationInFlight = false
    private var operationWaiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []

    public init(root: URL, transport: any AppUpdateTransport = GitHubUpdateTransport()) {
        self.updatesRoot = root.appendingPathComponent("Updates", isDirectory: true)
        self.transport = transport
    }

    private func acquireOperationSlot() async -> Bool {
        if Task.isCancelled { return false }
        if !isOperationInFlight {
            isOperationInFlight = true
            return true
        }
        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                    return
                }
                if !isOperationInFlight {
                    isOperationInFlight = true
                    continuation.resume(returning: true)
                    return
                }
                operationWaiters.append((id: waiterID, continuation: continuation))
            }
        } onCancel: {
            Task { await self.cancelOperationWaiter(id: waiterID) }
        }
    }

    private func cancelOperationWaiter(id: UUID) {
        guard let index = operationWaiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = operationWaiters.remove(at: index)
        waiter.continuation.resume(returning: false)
    }

    private func releaseOperationSlot() {
        if operationWaiters.isEmpty {
            isOperationInFlight = false
        } else {
            let next = operationWaiters.removeFirst()
            next.continuation.resume(returning: true)
        }
    }

    private static func stageFolderName(for manifest: AppUpdateManifest) -> String {
        let safeVersion = manifest.version.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == ".") }
        return "v\(safeVersion)-b\(manifest.build)"
    }

    private func sweepStages(keeping keptFolderName: String?) {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: updatesRoot,
            includingPropertiesForKeys: nil
        ) else {
            return
        }
        for item in entries {
            if item.lastPathComponent == keptFolderName { continue }
            try? FileManager.default.removeItem(at: item)
        }
    }

    public func restoreCachedStage(
        currentVersion: String,
        currentBuild: Int,
        publicKeyBase64: String,
        expectedBundleID: String = "local.meridian.client",
        verifyCodeSignature: Bool = true,
        allowLoopbackURL: Bool = false
    ) async -> StagedAppUpdate? {
        guard await acquireOperationSlot() else { return nil }
        defer { releaseOperationSlot() }
        guard !Task.isCancelled else { return nil }

        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: updatesRoot,
            includingPropertiesForKeys: nil
        ) else {
            return nil
        }
        var best: StagedAppUpdate?
        for folder in entries {
            guard !Task.isCancelled else { return nil }
            if folder.lastPathComponent.hasPrefix("tmp-") {
                try? FileManager.default.removeItem(at: folder)
                continue
            }
            let manifestFile = folder.appendingPathComponent("manifest.json")
            let appURL = folder.appendingPathComponent("WQClash.app")
            guard let data = try? Data(contentsOf: manifestFile),
                  data.count <= AppUpdateSecurity.maxManifestBytes,
                  let decodedManifest = try? JSONDecoder().decode(AppUpdateManifest.self, from: data),
                  let manifest = try? decodedManifest.verify(publicKeyBase64: publicKeyBase64, allowLoopbackURL: allowLoopbackURL),
                  AppVersion.isNewer(
                      remoteVersion: manifest.version,
                      remoteBuild: manifest.build,
                      thanCurrentVersion: currentVersion,
                      currentBuild: currentBuild
                  ),
                  AppVersion.isSystemCompatible(minimumSystemVersion: manifest.minimumSystemVersion),
                  (try? await AppUpdateBundleValidator.validateBundle(
                      at: appURL,
                      manifest: manifest,
                      expectedBundleID: expectedBundleID,
                      verifyCodeSignature: verifyCodeSignature
                  )) != nil else {
                if Task.isCancelled { return nil }
                try? FileManager.default.removeItem(at: folder)
                continue
            }
            if let existing = best {
                if AppVersion.isNewer(
                    remoteVersion: manifest.version,
                    remoteBuild: manifest.build,
                    thanCurrentVersion: existing.manifest.version,
                    currentBuild: existing.manifest.build
                ) {
                    try? FileManager.default.removeItem(at: existing.stageDirectory)
                    best = StagedAppUpdate(manifest: manifest, stageDirectory: folder, appURL: appURL)
                } else {
                    try? FileManager.default.removeItem(at: folder)
                }
            } else {
                best = StagedAppUpdate(manifest: manifest, stageDirectory: folder, appURL: appURL)
            }
        }
        return best
    }

    public func checkAndStage(
        repository: String = AppUpdateSecurity.defaultRepository,
        manifestURLOverride: URL? = nil,
        publicKeyBase64: String = AppUpdateSecurity.defaultPublicKeyBase64,
        currentVersion: String,
        currentBuild: Int,
        expectedBundleID: String = "local.meridian.client",
        skippedVersion: String? = nil,
        manual: Bool = false,
        proxyPort: UInt16? = nil,
        verifyCodeSignature: Bool = true,
        allowLoopbackURL: Bool = false,
        onDownloading: @escaping @Sendable (AppUpdateManifest, Double) -> Void = { _, _ in }
    ) async throws -> AppUpdateCheckOutcome {
        guard await acquireOperationSlot() else {
            throw CancellationError()
        }
        defer { releaseOperationSlot() }
        try Task.checkCancellation()

        let feedURL: URL
        if let manifestURLOverride {
            feedURL = manifestURLOverride
        } else {
            feedURL = try AppUpdateSecurity.manifestURL(repository: repository)
        }

        guard let manifestBytes = try await transport.fetchManifest(from: feedURL, proxyPort: proxyPort) else {
            return .upToDate
        }
        guard let decodedManifest = try? JSONDecoder().decode(AppUpdateManifest.self, from: manifestBytes) else {
            throw AppUpdateError.invalidManifest
        }
        let manifest = try decodedManifest.verify(publicKeyBase64: publicKeyBase64, allowLoopbackURL: allowLoopbackURL)

        guard AppVersion.isNewer(
            remoteVersion: manifest.version,
            remoteBuild: manifest.build,
            thanCurrentVersion: currentVersion,
            currentBuild: currentBuild
        ) else {
            sweepStages(keeping: nil)
            return .upToDate
        }

        if !manual, let skippedVersion, !skippedVersion.isEmpty,
           AppVersion(skippedVersion) == AppVersion(manifest.version) {
            return .skipped(manifest)
        }

        guard AppVersion.isSystemCompatible(minimumSystemVersion: manifest.minimumSystemVersion) else {
            throw AppUpdateError.incompatibleSystem(manifest.minimumSystemVersion)
        }

        try PrivateFiles.directory(updatesRoot)
        let folderName = Self.stageFolderName(for: manifest)
        let targetStage = updatesRoot.appendingPathComponent(folderName, isDirectory: true)
        let targetApp = targetStage.appendingPathComponent("WQClash.app", isDirectory: true)
        let receiptURL = targetStage.appendingPathComponent("manifest.json")

        if let receiptData = try? Data(contentsOf: receiptURL),
           let cachedManifest = try? JSONDecoder().decode(AppUpdateManifest.self, from: receiptData),
           cachedManifest == manifest,
           (try? await AppUpdateBundleValidator.validateBundle(
               at: targetApp,
               manifest: manifest,
               expectedBundleID: expectedBundleID,
               verifyCodeSignature: verifyCodeSignature
           )) != nil {
            sweepStages(keeping: folderName)
            return .ready(StagedAppUpdate(manifest: manifest, stageDirectory: targetStage, appURL: targetApp))
        }

        guard let archiveURL = URL(string: manifest.downloadURL) else {
            throw AppUpdateError.invalidManifest
        }

        let workDir = updatesRoot.appendingPathComponent("tmp-\(UUID().uuidString)", isDirectory: true)
        try PrivateFiles.directory(workDir)
        defer { try? FileManager.default.removeItem(at: workDir) }

        let zipFile = workDir.appendingPathComponent("update.zip")
        onDownloading(manifest, 0.0)
        try await transport.downloadArchive(
            from: archiveURL,
            to: zipFile,
            expectedBytes: manifest.size,
            proxyPort: proxyPort
        ) { progress in
            onDownloading(manifest, progress)
        }

        try Task.checkCancellation()
        let attrs = try? FileManager.default.attributesOfItem(atPath: zipFile.path)
        let downloadedBytes = (attrs?[.size] as? NSNumber)?.intValue ?? -1
        guard downloadedBytes == manifest.size else {
            throw AppUpdateError.checksumMismatch
        }
        let actualSHA = try AppUpdateSecurity.sha256Hex(fileAt: zipFile)
        guard actualSHA == manifest.sha256.lowercased() else {
            throw AppUpdateError.checksumMismatch
        }

        let unpackDir = workDir.appendingPathComponent("unpacked", isDirectory: true)
        try PrivateFiles.directory(unpackDir)
        let dittoStatus = try await AppUpdateBundleValidator.runSystemTool(
            "/usr/bin/ditto",
            arguments: ["-x", "-k", zipFile.path, unpackDir.path],
            timeoutSeconds: 60
        )
        try? FileManager.default.removeItem(at: zipFile)
        guard dittoStatus == 0 else {
            throw AppUpdateError.invalidAppBundle
        }

        let unpackedApp = unpackDir.appendingPathComponent("WQClash.app", isDirectory: true)
        try await AppUpdateBundleValidator.validateBundle(
            at: unpackedApp,
            manifest: manifest,
            expectedBundleID: expectedBundleID,
            verifyCodeSignature: verifyCodeSignature
        )

        let stagingFinalTmp = workDir.appendingPathComponent("final", isDirectory: true)
        try PrivateFiles.directory(stagingFinalTmp)
        let finalAppTmp = stagingFinalTmp.appendingPathComponent("WQClash.app", isDirectory: true)
        try FileManager.default.moveItem(at: unpackedApp, to: finalAppTmp)
        let encodedManifest = try JSONEncoder().encode(manifest)
        try PrivateFiles.write(encodedManifest, to: stagingFinalTmp.appendingPathComponent("manifest.json"))

        try? FileManager.default.removeItem(at: targetStage)
        try FileManager.default.moveItem(at: stagingFinalTmp, to: targetStage)
        sweepStages(keeping: folderName)

        return .ready(StagedAppUpdate(manifest: manifest, stageDirectory: targetStage, appURL: targetApp))
    }
}

public enum AppUpdateInstaller {
    public static func canReplaceInPlace(targetAppURL: URL) -> Bool {
        let standardized = targetAppURL.standardizedFileURL.path
        guard standardized.hasSuffix(".app"),
              !standardized.hasPrefix("/Volumes/"),
              !standardized.contains("/AppTranslocation/") else {
            return false
        }
        let fm = FileManager.default
        let parent = targetAppURL.deletingLastPathComponent().path
        return fm.isWritableFile(atPath: parent) && fm.isWritableFile(atPath: standardized)
    }

    /// Copies and verifies the staged bundle right next to the live `.app` BEFORE stopping
    /// the proxy or core, guaranteeing zero network interruption if permissions or disk space fail.
    public static func prestageSibling(
        from staged: StagedAppUpdate,
        alongside targetAppURL: URL,
        expectedBundleID: String = "local.meridian.client",
        verifyCodeSignature: Bool = true
    ) async throws -> URL {
        guard canReplaceInPlace(targetAppURL: targetAppURL) else {
            throw AppUpdateError.readOnlyInstallLocation(staged.appURL)
        }
        try await AppUpdateBundleValidator.validateBundle(
            at: staged.appURL,
            manifest: staged.manifest,
            expectedBundleID: expectedBundleID,
            verifyCodeSignature: verifyCodeSignature
        )
        let parent = targetAppURL.deletingLastPathComponent()
        let baseName = targetAppURL.deletingPathExtension().lastPathComponent
        let container = parent.appendingPathComponent(".\(baseName)-updating-\(getpid())", isDirectory: true)
        let sibling = container.appendingPathComponent(targetAppURL.lastPathComponent, isDirectory: true)
        try? FileManager.default.removeItem(at: container)
        do {
            try FileManager.default.createDirectory(
                at: container,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw AppUpdateError.readOnlyInstallLocation(staged.appURL)
        }

        let copyStatus = try await AppUpdateBundleValidator.runSystemTool(
            "/usr/bin/ditto",
            arguments: [staged.appURL.path, sibling.path],
            timeoutSeconds: 60
        )
        guard copyStatus == 0 else {
            try? FileManager.default.removeItem(at: container)
            throw AppUpdateError.readOnlyInstallLocation(staged.appURL)
        }
        _ = try? await AppUpdateBundleValidator.runSystemTool(
            "/usr/bin/xattr",
            arguments: ["-dr", "com.apple.quarantine", sibling.path],
            timeoutSeconds: 10
        )
        do {
            try await AppUpdateBundleValidator.validateBundle(
                at: sibling,
                manifest: staged.manifest,
                expectedBundleID: expectedBundleID,
                verifyCodeSignature: verifyCodeSignature
            )
        } catch {
            try? FileManager.default.removeItem(at: container)
            throw error
        }
        return sibling
    }

    public static func cleanPrestagedSibling(_ prestagedSiblingURL: URL) {
        let parent = prestagedSiblingURL.deletingLastPathComponent()
        if parent.lastPathComponent.hasPrefix(".") && parent.lastPathComponent.contains("-updating-") {
            try? FileManager.default.removeItem(at: parent)
        } else {
            try? FileManager.default.removeItem(at: prestagedSiblingURL)
        }
    }

    public static func spawnDetachedSwapper(
        currentPID: Int32 = getpid(),
        prestagedSiblingURL: URL,
        targetAppURL: URL,
        stageDirectoryToClean: URL,
        relaunch: Bool = true
    ) throws {
        let targetParent = targetAppURL.deletingLastPathComponent()
        let baseName = targetAppURL.deletingPathExtension().lastPathComponent
        let backupURL = targetParent.appendingPathComponent(".\(baseName)-backup-\(currentPID).app")
        let prestageContainer = prestagedSiblingURL.deletingLastPathComponent()
        let prestageDirPath = (prestageContainer.lastPathComponent.hasPrefix(".") && prestageContainer.lastPathComponent.contains("-updating-"))
            ? prestageContainer.path
            : ""
        let script = """
        /usr/bin/nohup /bin/sh -c '
          set -eu
          i=0
          while kill -0 "$WQ_PID" 2>/dev/null; do
            i=$((i + 1))
            if [ "$i" -ge 150 ]; then
              rm -rf "$WQ_NEW_APP" 2>/dev/null || true
              [ -n "$WQ_PRESTAGE_DIR" ] && rm -rf "$WQ_PRESTAGE_DIR" 2>/dev/null || true
              exit 1
            fi
            /bin/sleep 0.1
          done
          rm -rf "$WQ_BACKUP_APP" 2>/dev/null || true
          if mv "$WQ_TARGET_APP" "$WQ_BACKUP_APP"; then
            if mv "$WQ_NEW_APP" "$WQ_TARGET_APP"; then
              rm -rf "$WQ_BACKUP_APP" "$WQ_STAGE_DIR" 2>/dev/null || true
              [ -n "$WQ_PRESTAGE_DIR" ] && rm -rf "$WQ_PRESTAGE_DIR" 2>/dev/null || true
              /usr/bin/xattr -dr com.apple.quarantine "$WQ_TARGET_APP" 2>/dev/null || true
              if [ "$WQ_RELAUNCH" = "1" ]; then
                /bin/sleep 0.15
                /usr/bin/open "$WQ_TARGET_APP"
              fi
              exit 0
            else
              mv "$WQ_BACKUP_APP" "$WQ_TARGET_APP" 2>/dev/null || true
            fi
          fi
          rm -rf "$WQ_NEW_APP" 2>/dev/null || true
          [ -n "$WQ_PRESTAGE_DIR" ] && rm -rf "$WQ_PRESTAGE_DIR" 2>/dev/null || true
          if [ "$WQ_RELAUNCH" = "1" ]; then
            /usr/bin/open "$WQ_TARGET_APP"
          fi
          exit 1
        ' >/dev/null 2>&1 &
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        process.environment = [
            "PATH": "/usr/bin:/bin",
            "WQ_PID": String(currentPID),
            "WQ_NEW_APP": prestagedSiblingURL.path,
            "WQ_PRESTAGE_DIR": prestageDirPath,
            "WQ_TARGET_APP": targetAppURL.path,
            "WQ_BACKUP_APP": backupURL.path,
            "WQ_STAGE_DIR": stageDirectoryToClean.path,
            "WQ_RELAUNCH": relaunch ? "1" : "0"
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
    }
}
