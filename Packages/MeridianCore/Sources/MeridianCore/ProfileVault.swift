import Foundation

public struct ProfileRecord: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public let name: String
    public var remote: Bool
    public var count: Int
    public var updated: Date
    public var upload: Int64?
    public var download: Int64?
    public var total: Int64?
    public var expires: Date?
    public var hasOverrides: Bool = false
    /// Computed from the private document at read time. Never expose the
    /// address (which may contain a token) in UI metadata or the runtime YAML.
    public fileprivate(set) var needsLink = false

    private enum CodingKeys: String, CodingKey {
        case id, name, remote, count, updated, upload, download, total, expires, hasOverrides
    }

    public var quota: (Double,Double)? {
        guard let total, total > 0 else { return nil }
        return ((Double(download ?? 0)+Double(upload ?? 0))/1073741824,Double(total)/1073741824)
    }

    mutating func updateQuota(_ header: String?) {
        upload = nil
        download = nil
        total = nil
        expires = nil
        guard let header else { return }
        func parseNumber(_ raw: Substring) -> Int64? {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"")))
            if let intVal = Int64(trimmed), intVal >= 0 { return intVal }
            if let uintVal = UInt64(trimmed) { return Int64(min(uintVal, UInt64(Int64.max))) }
            if let dblVal = Double(trimmed), dblVal.isFinite, dblVal >= 0 {
                return dblVal >= Double(Int64.max) ? Int64.max : Int64(dblVal.rounded(.towardZero))
            }
            return nil
        }
        for entry in header.split(whereSeparator: { $0 == ";" || $0 == "," }) {
            let parts = entry.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            let key = parts[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard let value = parseNumber(parts[1]) else { continue }
            switch key {
            case "upload": upload = value
            case "download": download = value
            case "total": total = value
            case "expire":
                let seconds = value > 10_000_000_000 ? Double(value) / 1000 : Double(value)
                expires = seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil
            default: break
            }
        }
    }
}

public struct ProfileSessionState: Sendable, Equatable {
    public let content: ProfileContent
    public let selections: [String: String]
    public let mode: RouteMode?
}

public struct ProfileRefreshResult: Sendable {
    public let updatedIDs: Set<UUID>
    public let firstError: (any Error)?

    public init(updatedIDs: Set<UUID>, firstError: (any Error)?) {
        self.updatedIDs = updatedIDs
        self.firstError = firstError
    }
}

public actor ProfileVault {
    private struct Saved: Codable {
        var record: ProfileRecord
        var yaml: String
        var overrides: String
        var subscriptionURL: String?
        var selections: [String: String]
        var selectedMode: RouteMode?
        var content: ProfileContent { ProfileContent(yaml:yaml, overrides:overrides) }

        enum CodingKeys: String, CodingKey {
            case record, yaml, overrides, subscriptionURL, selections, selectedMode
        }

        init(record: ProfileRecord, yaml: String, overrides: String, subscriptionURL: String?,
             selections: [String: String] = [:], selectedMode: RouteMode? = nil) {
            self.record = record
            self.yaml = yaml
            self.overrides = overrides
            self.subscriptionURL = subscriptionURL
            self.selections = selections
            self.selectedMode = selectedMode
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            record = try c.decode(ProfileRecord.self, forKey: .record)
            yaml = try c.decode(String.self, forKey: .yaml)
            overrides = try c.decode(String.self, forKey: .overrides)
            subscriptionURL = try c.decodeIfPresent(String.self, forKey: .subscriptionURL)
            selections = try c.decodeIfPresent([String: String].self, forKey: .selections) ?? [:]
            selectedMode = try c.decodeIfPresent(RouteMode.self, forKey: .selectedMode)
        }
    }

    private let root: URL
    private let executable: URL
    private let source: any SubscriptionSource
    private var writing: Set<UUID> = []
    var activeWriteCount: Int { writing.count }

    public init(root: URL, executable: URL) {
        self.init(root:root, executable:executable, source:SecureSubscriptionSource())
    }

    init(root: URL, executable: URL, source: any SubscriptionSource) {
        self.root = root
        self.executable = executable
        self.source = source
    }

    private func file(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString+".json") }

    private func read(_ id: UUID) throws -> Saved {
        let data = try PrivateFiles.read(file(id),limit:ConfigBuilder.maximumBytes*12+32768)
        var saved = try JSONDecoder().decode(Saved.self,from:data)
        guard saved.record.id == id else { throw MeridianError.fileAccess }
        saved.record.needsLink = saved.record.remote &&
            (try? SecureSubscriptionSource.parse(saved.subscriptionURL ?? "")) == nil
        return saved
    }

    private func save(_ item: Saved) throws {
        let bytes = try JSONEncoder().encode(item)
        try PrivateFiles.write(bytes,to:file(item.record.id))
    }

    public func list() throws -> [ProfileRecord] {
        guard FileManager.default.fileExists(atPath:root.path) else { return [] }
        try PrivateFiles.directory(root)
        if writing.isEmpty { PrivateFiles.sweepStaleRuntimes(in: root) }
        let urls = try FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil)
        return try urls.compactMap { url -> ProfileRecord? in
            guard url.pathExtension == "json",
                  let id = UUID(uuidString:url.deletingPathExtension().lastPathComponent) else { return nil }
            return try read(id).record
        }.sorted { $0.updated > $1.updated }
    }

    public func content(_ id: UUID) throws -> ProfileContent { try read(id).content }

    public func sessionState(_ id: UUID) throws -> ProfileSessionState {
        let saved = try read(id)
        let explicitMode = try? ConfigBuilder.modeOverride(saved.overrides)
        return ProfileSessionState(content: saved.content,
                                   selections: saved.selections,
                                   mode: explicitMode ?? saved.selectedMode)
    }

    public func saveSelectionState(selections: [String: String]? = nil, mode: RouteMode? = nil, for id: UUID) throws {
        guard !writing.contains(id) else { return }
        var item = try read(id)
        if let selections { item.selections = selections }
        if let mode { item.selectedMode = mode }
        try save(item)
    }

    /// Match the real executable before the new profile/overlay can replace the last good copy.
    private func validate(_ item: Saved) async throws -> Saved {
        try Task.checkCancellation()
        var item = item
        let prepared = try ConfigBuilder.prepare(item.content)
        item.record.count = prepared.count
        item.record.hasOverrides = ConfigBuilder.hasEffectiveOverrides(item.overrides)
        try PrivateFiles.directory(root)
        let runtime = try CoreRuntime(root:root,executable:executable,geo:true)
        defer { runtime.discard() }
        let port = try LocalEndpoint.freePort()
        let controller = try LocalEndpoint.freePort(excluding:[port])
        let yaml = try ConfigBuilder.build(prepared:prepared, mixedPort:port, controller:controller,
                                           secret:UUID().uuidString)
        try PrivateFiles.write(Data(yaml.utf8),to:runtime.file)
        try await runtime.validate()
        try Task.checkCancellation()
        return item
    }

    private static func cleanProfileName(_ name: String) throws -> String {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.contains("://"), !cleaned.contains(where: \.isNewline) else {
            throw MeridianError.invalidProfileName
        }
        return cleaned
    }

    private func insert(_ document: RemoteDocument, name: String, url: URL?) async throws -> ProfileRecord {
        let id = UUID()
        let cleaned = try Self.cleanProfileName(name)
        var record = ProfileRecord(id:id, name:cleaned.isEmpty ? (url == nil ? "本地配置" : "新订阅") : String(cleaned.prefix(80)),
                                   remote:url != nil, count:0, updated:.now)
        record.updateQuota(document.info)
        let item = try await validate(Saved(record:record, yaml:document.yaml, overrides:"",
                                            subscriptionURL:url?.absoluteString))
        try save(item)
        return item.record
    }

    public func addLocal(name: String, yaml: String) async throws -> ProfileRecord {
        try await insert(RemoteDocument(yaml:yaml,info:nil),name:name,url:nil)
    }

    public func addFile(name: String, url: URL) async throws -> ProfileRecord {
        guard url.isFileURL else { throw MeridianError.fileAccess }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try PrivateFiles.read(url,limit:ConfigBuilder.maximumBytes)
        guard let text = String(data:data,encoding:.utf8) else { throw MeridianError.invalidYAML }
        return try await addLocal(name:name.isEmpty ? url.deletingPathExtension().lastPathComponent : name,yaml:text)
    }

    public func addRemote(name: String, address: String) async throws -> ProfileRecord {
        let trimmedName = try Self.cleanProfileName(name)
        let sanitized = SecureSubscriptionSource.sanitizeUserInput(address)
        let finalName = trimmedName.isEmpty ? (sanitized.fragmentName ?? "") : trimmedName
        let url = try SecureSubscriptionSource.parse(sanitized.address)
        let document = try await source.download(url)
        return try await insert(document,name:finalName,url:url)
    }

    /// Legacy or local records without a link stay usable offline and can bind
    /// an HTTPS link later. Replace the link and content atomically after validation.
    public func refresh(_ id: UUID, address: String? = nil) async throws {
        guard writing.insert(id).inserted else { throw MeridianError.staleSelection }
        defer { writing.remove(id) }
        var item = try read(id)
        if let address {
            let sanitized = SecureSubscriptionSource.sanitizeUserInput(address)
            let url = try SecureSubscriptionSource.parse(sanitized.address)
            let fresh = try await source.download(url)
            item.record.remote = true
            item.subscriptionURL = url.absoluteString
            item.yaml = fresh.yaml
            item.record.updateQuota(fresh.info)
        } else if item.record.remote {
            guard let link = item.subscriptionURL else { throw MeridianError.missingSubscriptionLink }
            let url = try SecureSubscriptionSource.parse(link)
            let fresh = try await source.download(url)
            item.subscriptionURL = url.absoluteString
            item.yaml = fresh.yaml
            item.record.updateQuota(fresh.info)
        }
        item.record.updated = .now
        try save(try await validate(item))
    }

    public func refreshAll(_ ids: [UUID], maxConcurrency: Int = 4) async -> ProfileRefreshResult {
        var uniqueIDs: [UUID] = []
        var seen = Set<UUID>()
        uniqueIDs.reserveCapacity(ids.count)
        for id in ids where seen.insert(id).inserted {
            uniqueIDs.append(id)
        }
        guard !uniqueIDs.isEmpty else {
            return ProfileRefreshResult(updatedIDs: [], firstError: nil)
        }

        let limit = max(1, maxConcurrency)
        var updatedIDs = Set<UUID>()
        var firstFailure: (index: Int, error: any Error)?

        await withTaskGroup(of: (Int, UUID, (any Error)?).self) { group in
            var nextIndex = 0
            let initialCount = min(limit, uniqueIDs.count)
            while nextIndex < initialCount {
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                let currentIndex = nextIndex
                let id = uniqueIDs[currentIndex]
                group.addTask {
                    do {
                        try Task.checkCancellation()
                        try await self.refresh(id)
                        return (currentIndex, id, nil)
                    } catch {
                        return (currentIndex, id, error)
                    }
                }
                nextIndex += 1
            }

            while let (index, id, error) = await group.next() {
                if let error {
                    if firstFailure.map({ index < $0.index }) ?? true {
                        firstFailure = (index, error)
                    }
                } else {
                    updatedIDs.insert(id)
                }
                if Task.isCancelled {
                    group.cancelAll()
                    continue
                }
                if nextIndex < uniqueIDs.count {
                    let currentIndex = nextIndex
                    let nextID = uniqueIDs[currentIndex]
                    group.addTask {
                        do {
                            try Task.checkCancellation()
                            try await self.refresh(nextID)
                            return (currentIndex, nextID, nil)
                        } catch {
                            return (currentIndex, nextID, error)
                        }
                    }
                    nextIndex += 1
                }
            }
        }

        return ProfileRefreshResult(updatedIDs: updatedIDs, firstError: firstFailure?.error)
    }

    public func setOverrides(_ text: String, for id: UUID) async throws {
        guard writing.insert(id).inserted else { throw MeridianError.staleSelection }
        defer { writing.remove(id) }
        var item = try read(id)
        item.overrides = text
        try save(try await validate(item))
    }

    public func delete(_ id: UUID) throws {
        guard !writing.contains(id) else { throw MeridianError.staleSelection }
        _ = try read(id)
        do { try FileManager.default.removeItem(at:file(id)) }
        catch { throw MeridianError.fileAccess }
    }
}
