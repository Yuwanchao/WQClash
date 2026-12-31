import CryptoKit
import Foundation

/// A short-lived last-known position, never evidence of a current IP.
/// Plaintext IPs, proxy names, scores, credentials and URLs stay out of this file.
public actor ExitLocationCache {
    static let lifetime: TimeInterval = 86_400

    private struct Entry: Codable {
        let place: NodePlace
        let date: Date

        func valid(at now: Date) -> Bool {
            let age = now.timeIntervalSince(date)
            let point = place.point
            return age >= 0 && age < ExitLocationCache.lifetime && place.source == .previous &&
                (-90...90).contains(point.lat) && (-180...180).contains(point.lon) &&
                (point.lat != 0 || point.lon != 0) && (1...48).contains(place.label.count) &&
                !place.label.contains(where:\.isNewline) && !ExitProbe.isAddress(place.label)
        }
    }

    private struct File: Codable {
        let revision: Data
        var entries: [String:Entry]
    }

    private let root: URL
    private var profile: UUID?
    private var session: UUID?
    private var current: File?
    private var dirty = false
    private(set) var writeCount = 0

    public init(root: URL) { self.root = root }

    private func url(_ id: UUID) -> URL {
        root.appendingPathComponent(id.uuidString + ".json")
    }

    private func key(_ node: FlightNode) -> String {
        let name = node.transport + "\0" + node.id
        return Data(SHA256.hash(data:Data(name.utf8))).base64EncodedString()
    }

    public func restore(profile id: UUID, session: UUID, content: ProfileContent,
                        nodes: [FlightNode], now: Date = .now) -> [String:NodePlace] {
        var digest = SHA256()
        // Earlier builds could store another node's city through a reused
        // CONNECT tunnel. Do not restore any of those entries as history.
        digest.update(data:Data("isolated-exit-v3\0".utf8))
        digest.update(data:Data(content.yaml.utf8))
        digest.update(data:Data([0]))
        digest.update(data:Data(content.overrides.utf8))
        let revision = Data(digest.finalize())
        profile = id
        self.session = session
        current = File(revision:revision,entries:[:])
        dirty = false
        guard let bytes = try? PrivateFiles.read(url(id),limit:1_048_576),
              let file = try? JSONDecoder().decode(File.self,from:bytes),
              file.revision == revision else {
            try? FileManager.default.removeItem(at:url(id))
            return [:]
        }
        var restored = [String:NodePlace]()
        var entries = [String:Entry]()
        for node in nodes {
            let k = key(node)
            guard let entry = file.entries[k], entry.valid(at:now) else { continue }
            entries[k] = entry
            restored[node.id] = entry.place.previous(at:entry.date)
        }
        current = File(revision:revision,entries:entries)
        if entries.count != file.entries.count { persist() }
        return restored
    }

    public func record(_ value: Quality, for node: FlightNode, session: UUID, persist shouldPersist: Bool = true) {
        guard session == self.session, let ip = value.ip, ExitProbe.isAddress(ip),
              let date = value.checkedAt else { return }
        guard value.exitPlace == nil || value.exitPlace?.source == .exit else { return }
        let k = key(node)
        if let place = value.exitPlace {
            let entry = Entry(place:place.previous,date:date)
            guard entry.valid(at:date) else { return }
            current?.entries[k] = entry
        } else {
            // A successful IP check with no location invalidates older coordinates.
            current?.entries[k] = nil
        }
        dirty = true
        if shouldPersist { persist() }
    }

    public func flush(session: UUID? = nil) {
        guard dirty else { return }
        if let session, session != self.session { return }
        persist()
    }

    private func persist() {
        dirty = false
        guard let profile, var file = current else { return }
        if file.entries.isEmpty {
            try? FileManager.default.removeItem(at:url(profile))
            return
        }
        if file.entries.count > 1024 {
            file.entries = Dictionary(uniqueKeysWithValues:file.entries.sorted { $0.value.date > $1.value.date }
                .prefix(1024).map { ($0.key,$0.value) })
            current = file
        }
        do {
            try PrivateFiles.directory(root)
            try PrivateFiles.write(JSONEncoder().encode(file),to:url(profile))
            writeCount += 1
        } catch {
            // Persistence is optional. A failed write cannot invalidate a live result.
            try? FileManager.default.removeItem(at:url(profile))
        }
    }

    public func remove(profile id: UUID) {
        if profile == id { profile = nil; session = nil; current = nil; dirty = false }
        try? FileManager.default.removeItem(at:url(id))
    }
}
