import Foundation
import os
import SystemConfiguration

/// Only these nine fields belong to Meridian. Never persist the complete
/// service configuration (it may contain a private PAC URL or a username).
struct ProxyLease: Codable, Equatable, Sendable {
    static let protocols = ["HTTP", "HTTPS", "SOCKS"]
    // A journal created before 1.1 has no port and always used 7907.
    let managedPort: UInt16?
    var port: UInt16 { managedPort ?? LocalEndpoint.defaultPort }
    private var local: Endpoint { Self.local(port) }
    private static func local(_ port: UInt16) -> Endpoint {
        Endpoint(enabled: 1, host: "127.0.0.1", port: Int(port))
    }

    struct Endpoint: Codable, Equatable, Sendable {
        let enabled: Int?
        let host: String?
        let port: Int?
    }

    let id: UUID
    let service: String
    private(set) var previous: [String: Endpoint]

    static func endpoint(_ name: String, in values: [String: Any]) -> Endpoint {
        Endpoint(enabled: values[name + "Enable"] as? Int,
                 host: values[name + "Proxy"] as? String,
                 port: values[name + "Port"] as? Int)
    }

    static func automatic(_ values: [String: Any]) -> Bool {
        ["ProxyAutoConfigEnable", "ProxyAutoDiscoveryEnable"].contains { (values[$0] as? Int ?? 0) != 0 }
    }

    static func routed(_ values: [String: Any], port: UInt16 = LocalEndpoint.defaultPort) -> Bool {
        !automatic(values) && protocols.allSatisfy { endpoint($0, in: values) == local(port) }
    }

    /// A manual takeover may complete a partial setup on our verified listener.
    /// It must never fold an unrelated active proxy into that setup.
    static func canAdopt(_ values: [String: Any], port: UInt16) -> Bool {
        let snapshot = ProxySnapshot(values)
        return !snapshot.automatic && !snapshot.ambiguous && snapshot.endpoints.contains(local(port))
            && snapshot.endpoints.allSatisfy { ($0.enabled ?? 0) == 0 || $0 == local(port) }
    }

    init(id: UUID, service: String, values: [String: Any], port: UInt16 = LocalEndpoint.defaultPort,
         adoptingLocal: Bool = false) throws {
        guard LocalEndpoint.allowed(port) else { throw MeridianError.invalidPort }
        managedPort = port
        guard !Self.automatic(values) else { throw MeridianError.proxyConflict }
        if adoptingLocal && !Self.canAdopt(values, port: port) { throw MeridianError.proxyConflict }
        var previous = [String: Endpoint]()
        for name in Self.protocols {
            let entry = Self.endpoint(name, in: values)
            // SOCKS/HTTP credentials and unknown field types cannot be
            // round-tripped by a host/port switch. Leave them untouched.
            guard !values.keys.contains(where: {
                $0.hasPrefix(name) && ($0.contains("User") || $0.contains("Password") || $0.contains("Auth"))
            }), (entry.enabled != nil || values[name + "Enable"] == nil),
                (entry.port != nil || values[name + "Port"] == nil),
                (entry.host != nil || values[name + "Proxy"] == nil),
                entry.host?.contains("@") != true, entry.host?.contains("/") != true,
                adoptingLocal || entry != Self.local(port) else { throw MeridianError.proxyConflict }
            previous[name] = entry
        }
        self.id = id
        self.service = service
        self.previous = previous
    }

    /// Keep an exact snapshot until setup succeeds. A normal stop or a crash
    /// must not leave an adopted endpoint enabled after our listener exits.
    var onShutdown: ProxyLease {
        var saved = self
        for name in Self.protocols where previous[name] == local {
            saved.previous[name] = Endpoint(enabled: 0, host: local.host, port: local.port)
        }
        return saved
    }

    func installing(in current: [String: Any]) -> [String: Any] {
        var updated = current
        for name in Self.protocols {
            updated[name + "Enable"] = local.enabled
            updated[name + "Proxy"] = local.host
            updated[name + "Port"] = local.port
        }
        return updated
    }

    func restoring(in current: [String: Any]) -> [String: Any] {
        var updated = current
        for name in Self.protocols {
            // A later edit in System Settings or another client wins.
            guard Self.endpoint(name, in: current) == local, let old = previous[name] else { continue }
            updated[name + "Enable"] = old.enabled
            updated[name + "Proxy"] = old.host
            updated[name + "Port"] = old.port
        }
        return updated
    }
}

/// networksetup accepts a name in the *current* macOS network location.
/// Never pass it a name resolved in a different location.
enum ProxyLocationError: Error { case inactive }

/// Operate on the primary service by ID, independent of its localized name.
/// Re-read each proxy before changing it and verify the result afterwards.
enum NetworkPreferences {
    static var primaryService: String? {
        for family in ["IPv4", "IPv6"] {
            let key = "State:/Network/Global/\(family)" as CFString
            if let item = SCDynamicStoreCopyValue(nil, key) as? [String: Any],
               let id = item["PrimaryService"] as? String { return id }
        }
        return nil
    }

    static var applied: [String: Any]? { SCDynamicStoreCopyProxies(nil) as? [String: Any] }
    static var effective: [String: Any] { applied ?? [:] }

    /// A missing dynamic store or service is not proof that the proxy was removed.
    /// Read the saved settings independently, including an externally enabled PAC.
    static func configured(_ id: String) -> [String: Any]? {
        try? read(id, restoring: false, inspecting: true).values
    }

    private struct Service {
        let location: String
        let name: String
        let values: [String: Any]
    }

    // A failed enumeration is not evidence that a service was deleted.
    static func isCurrent(_ id: String, current: Set<String>, restoring: Bool,
                          all: () -> Set<String>?) throws -> Bool {
        if current.contains(id) { return true }
        guard restoring else { throw MeridianError.proxyConflict }
        guard let known = all() else { throw MeridianError.proxyWrite }
        if known.contains(id) { throw ProxyLocationError.inactive }
        return false
    }

    private static func read(_ id: String, restoring: Bool, inspecting: Bool = false) throws -> Service {
        guard let prefs = SCPreferencesCreate(nil, "Meridian" as CFString, nil),
              let current = SCNetworkSetCopyCurrent(prefs),
              let location = SCNetworkSetGetSetID(current) as String?,
              let services = SCNetworkSetCopyServices(current) as? [SCNetworkService]
        else { throw MeridianError.proxyWrite }
        let ids = Set(services.compactMap { SCNetworkServiceGetServiceID($0) as String? })
        let present = try isCurrent(id, current: ids, restoring: restoring) {
            guard let all = SCNetworkServiceCopyAll(prefs) as? [SCNetworkService] else { return nil }
            let ids = all.compactMap { SCNetworkServiceGetServiceID($0) as String? }
            return ids.count == all.count ? Set(ids) : nil
        }
        if !present { return Service(location: location, name: "", values: [:]) }
        guard let service = services.first(where: { SCNetworkServiceGetServiceID($0) as String? == id }),
              let name = SCNetworkServiceGetName(service) as String?,
              !name.isEmpty, !name.hasPrefix("-"),
              services.filter({ (SCNetworkServiceGetName($0) as String?)?.caseInsensitiveCompare(name) == .orderedSame }).count == 1,
              let proxies = SCNetworkServiceCopyProtocol(service, kSCNetworkProtocolTypeProxies)
        else { throw MeridianError.proxyWrite }
        if !restoring {
            guard SCNetworkServiceGetEnabled(service), SCNetworkProtocolGetEnabled(proxies),
                  primaryService == id, inspecting || !ProxyLease.automatic(effective) else {
                throw MeridianError.proxyConflict
            }
        }
        let values = SCNetworkProtocolGetConfiguration(proxies) as? [String: Any]
        if inspecting && values == nil { throw MeridianError.proxyWrite }
        return Service(location: location, name: name, values: values ?? [:])
    }

    // Use Apple's admin tool under the signed-in user's own privileges.
    // No shell, AppleScript, sudo, password input or privileged daemon.
    @discardableResult
    private static func run(_ arguments: [String]) throws -> String {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
        process.arguments = arguments
        process.environment = ["PATH": "/usr/sbin:/usr/bin:/bin", "LC_ALL": "C", "LANG": "C"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = output
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do { try process.run() } catch { throw MeridianError.proxyPermission }
        let collected = OSAllocatedUnfairLock(initialState: Data())
        let readDone = DispatchSemaphore(value: 0)
        let handle = output.fileHandleForReading
        DispatchQueue.global(qos: .utility).async {
            while true {
                let chunk = (try? handle.read(upToCount: 16_384)) ?? nil
                guard let chunk, !chunk.isEmpty else { break }
                collected.withLock { data in
                    if data.count < 262_144 { data.append(chunk) }
                }
            }
            readDone.signal()
        }
        if finished.wait(timeout: .now() + 4) == .timedOut {
            if process.isRunning { process.terminate() }
            if finished.wait(timeout: .now() + 0.15) == .timedOut, process.isRunning {
                Darwin.kill(process.processIdentifier, SIGKILL)
            }
            try? handle.close()
            _ = readDone.wait(timeout: .now() + 0.2)
            throw MeridianError.proxyWrite
        }
        guard readDone.wait(timeout: .now() + 0.3) == .success else {
            try? handle.close()
            _ = readDone.wait(timeout: .now() + 0.2)
            throw MeridianError.proxyWrite
        }
        let response = collected.withLock { String(decoding: $0, as: UTF8.self) }
        guard process.terminationStatus == 0, !response.contains("** Error"),
              !response.localizedCaseInsensitiveContains("administrator privileges") else {
            throw MeridianError.proxyPermission
        }
        return response
    }

    static func arguments(command: String, name: String, target: ProxyLease.Endpoint) throws -> [[String]] {
        var result: [[String]] = []
        if let host = target.host, !host.isEmpty, let port = target.port, (1...65535).contains(port) {
            guard !host.hasPrefix("-"), host.utf8.count < 1024,
                  host.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
                  !host.contains("@"), !host.contains("/") else { throw MeridianError.proxyConflict }
            result.append(["-set" + command, name, host, String(port), "off"])
        } else if target.enabled == 1 {
            throw MeridianError.proxyConflict
        }
        if target.enabled != 1 { result.append(["-set" + command + "state", name, "off"]) }
        return result
    }

    static func edit(service id: String, restoring: Bool,
                     change: ([String: Any]) throws -> [String: Any]) throws {
        let service = try read(id, restoring: restoring)
        if restoring && service.name.isEmpty { return }
        let keys = [("HTTP", "webproxy"), ("HTTPS", "securewebproxy"), ("SOCKS", "socksfirewallproxy")]
        // Authenticated proxies can store credentials outside the preferences.
        // Validate all three endpoints before starting the first write.
        if !restoring {
            for (key, command) in keys {
                _ = try arguments(command: command, name: service.name,
                                  target: ProxyLease.endpoint(key, in: service.values))
                guard try run(["-get" + command, service.name]).contains("Authenticated Proxy Enabled: 0")
                else { throw MeridianError.proxyConflict }
            }
        }
        let updated = try change(service.values)
        var expected = service.values
        for (key, command) in keys {
            let old = ProxyLease.endpoint(key, in: service.values)
            let desired = ProxyLease.endpoint(key, in: updated)
            guard old != desired else { continue }
            let latest = try read(id, restoring: restoring)
            if restoring && latest.name.isEmpty { return }
            guard latest.location == service.location, latest.name == service.name else {
                if restoring { throw ProxyLocationError.inactive }
                throw MeridianError.proxyConflict
            }
            guard ProxyLease.endpoint(key, in: latest.values) == old,
                  restoring || (!ProxyLease.automatic(latest.values) && ProxyLease.protocols.allSatisfy {
                      ProxyLease.endpoint($0, in: latest.values) == ProxyLease.endpoint($0, in: expected)
                  }) else {
                if restoring { continue }
                throw MeridianError.proxyConflict
            }
            // When only the flag changed, never turn the same proxy back on
            // before switching it off. This also avoids a second network write.
            let onlyDisable = desired.enabled != 1 && old.host == desired.host && old.port == desired.port
            let commands = try onlyDisable ? [["-set" + command + "state", latest.name, "off"]]
                                           : arguments(command: command, name: latest.name, target: desired)
            for (index, args) in commands.enumerated() {
                if index > 0 {
                    let check = try read(id, restoring: restoring)
                    let endpoint = ProxyLease.endpoint(key, in: check.values)
                    guard check.location == service.location, check.name == service.name,
                          endpoint.host == desired.host, endpoint.port == desired.port
                    else { throw MeridianError.proxyConflict }
                }
                try run(args)
            }
            let result = try read(id, restoring: restoring)
            guard result.location == service.location, result.name == service.name else {
                throw MeridianError.proxyConflict
            }
            let actual = ProxyLease.endpoint(key, in: result.values)
            expected[key + "Enable"] = desired.enabled
            expected[key + "Proxy"] = desired.host
            expected[key + "Port"] = desired.port
            // With no prior address, networksetup can retain an inactive host.
            // The disabled flag is authoritative for a previously empty entry.
            if desired.enabled != 1 && (desired.host?.isEmpty != false || desired.port == nil || desired.port == 0) {
                guard actual.enabled != 1 else { throw MeridianError.proxyWrite }
            } else {
                guard actual.host == desired.host, actual.port == desired.port,
                      (actual.enabled == 1) == (desired.enabled == 1) else { throw MeridianError.proxyWrite }
            }
        }
    }
}
