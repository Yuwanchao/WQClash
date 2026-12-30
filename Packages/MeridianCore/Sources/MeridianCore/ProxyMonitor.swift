import Foundation

/// These describe observed settings, never the identity or intent of the writer.
public enum ProxyInterruption: String, Sendable {
    case noNetwork, differentNetwork, verifying, unavailable
    case cleared, disabled, otherProxy, automaticProxy
    case recoveryFailed, watchdogFailed, releaseFailed
}

/// A value comparison across polls. Do not retain a PAC URL, credentials or bypass list.
struct ProxySnapshot: Equatable, Sendable {
    let endpoints: [ProxyLease.Endpoint]
    let automatic: Bool
    let ambiguous: Bool

    init(_ values: [String: Any]) {
        endpoints = ProxyLease.protocols.map { ProxyLease.endpoint($0, in: values) }
        automatic = ProxyLease.automatic(values)
        ambiguous = ProxyLease.protocols.contains { key in
            values.keys.contains {
                $0.hasPrefix(key) && ($0.contains("User") || $0.contains("Password") || $0.contains("Auth"))
            } || (values[key + "Enable"] != nil && values[key + "Enable"] as? Int == nil)
                || (values[key + "Proxy"] != nil && values[key + "Proxy"] as? String == nil)
                || (values[key + "Port"] != nil && values[key + "Port"] as? Int == nil)
        } || ["ProxyAutoConfigEnable", "ProxyAutoDiscoveryEnable"].contains {
            values[$0] != nil && values[$0] as? Int == nil
        }
    }

    var inactive: Bool { !automatic && endpoints.allSatisfy { ($0.enabled ?? 0) == 0 } }

    // Require an explicit reset of all nine fields in the service preferences.
    // Turning switches off while retaining a server, or missing data, never qualifies.
    var cleared: Bool {
        !ambiguous && !automatic && endpoints.allSatisfy { $0.enabled == 0 && $0.host == "" && $0.port == 0 }
    }

    var empty: Bool {
        !ambiguous && inactive && endpoints.allSatisfy { ($0.host ?? "").isEmpty && ($0.port ?? 0) == 0 }
    }
}

struct ProxyChange: Equatable, Sendable {
    let stored: ProxySnapshot
    let applied: ProxySnapshot

    var reason: ProxyInterruption {
        if stored.automatic || applied.automatic { return .automaticProxy }
        if stored.cleared && applied.empty { return .cleared }
        if stored.inactive && applied.inactive { return .disabled }
        return .otherProxy
    }
}

/// Polls normally arrive every two seconds. A single stale reading must never
/// trigger networksetup. Only changes on the original service count.
struct ProxyMonitor {
    private var pending: ProxyChange?
    private var count = 0
    private(set) var attemptedRecovery = false
    private var uninterrupted = true

    mutating func reset(connected: Bool) {
        pending = nil
        count = 0
        uninterrupted = connected
    }

    mutating func confirm(_ change: ProxyChange) -> Bool {
        // A brief switch to another server or a manual switch-off followed by
        // clearing its fields is not an uninterrupted, all-at-once reset.
        if change.reason != .cleared { uninterrupted = false }
        count = pending == change ? min(count + 1, 3) : 1
        pending = change
        return count == 3
    }

    mutating func beginRecovery(_ change: ProxyChange, lease: ProxyLease) -> Bool {
        guard uninterrupted, !attemptedRecovery, change == pending, count == 3,
              change.reason == .cleared, lease.previous.count == ProxyLease.protocols.count,
              lease.previous.values.allSatisfy({ ($0.enabled ?? 0) == 0 }) else { return false }
        attemptedRecovery = true
        return true
    }
}
