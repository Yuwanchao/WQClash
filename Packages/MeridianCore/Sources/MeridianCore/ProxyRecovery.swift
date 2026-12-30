import Foundation

/// There is one active journal and at most one unfinished restore per prior
/// session. All moves and replays happen while holding the SystemProxy lock.
enum ProxyRecovery {
    static func parked(_ id: UUID, in directory: URL) -> URL {
        directory.appendingPathComponent("deferred-\(id.uuidString).json")
    }

    static func parkedFiles(in directory: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("deferred-") && $0.pathExtension == "json" }
    }

    static func read(_ file: URL) throws -> ProxyLease {
        let bytes = try PrivateFiles.read(file, limit: 32 * 1024)
        let saved = try JSONDecoder().decode(ProxyLease.self, from: bytes)
        guard !saved.service.isEmpty, LocalEndpoint.allowed(saved.port),
              Set(saved.previous.keys) == Set(ProxyLease.protocols),
              file.lastPathComponent == "previous.json" ||
              file.lastPathComponent == parked(saved.id, in: file.deletingLastPathComponent()).lastPathComponent
        else { throw MeridianError.proxyRestore }
        return saved
    }

    /// False means the original network location is inactive. Keep the file
    /// intact without blocking use of a different Wi-Fi with the same name.
    static func restore(_ saved: ProxyLease, file: URL, environment: ProxyEnvironment) throws -> Bool {
        do {
            try environment.edit(saved.service, true, saved.restoring)
            try FileManager.default.removeItem(at: file)
            return true
        } catch ProxyLocationError.inactive {
            if file.lastPathComponent == "previous.json" {
                let destination = parked(saved.id, in: file.deletingLastPathComponent())
                try FileManager.default.moveItem(at: file, to: destination)
            }
            return false
        }
    }
}
