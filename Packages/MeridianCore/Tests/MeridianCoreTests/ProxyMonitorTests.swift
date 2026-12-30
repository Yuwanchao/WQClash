import Foundation
import Testing
@testable import MeridianCore

struct ProxyMonitorTests {
    /// Every test owns a fresh instance. Mutations are sequenced between awaited
    /// polls or inside the supplied synchronous callbacks. No system calls to
    /// networksetup, proxy services, or the live app's support directory.
    private final class Network: @unchecked Sendable {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var journal: URL { root.appendingPathComponent("SystemProxy/previous.json") }
        var service: String? = "wifi"
        var applied: [String: Any]? = [:]
        var stored: [String: Any] = [:]
        var readable = true
        var running = false
        var cannotStart = false
        var watcherCount = 0
        var writes = 0
        var releaseAttempts = 0
        var probes = 0
        var failRelease = false
        var failAfterHTTP = false

        static func settings(port: Int = 0) -> [String: Any] {
            var values: [String: Any] = ["ExceptionsList": ["*.local"], "ProxyAutoConfigEnable": 0]
            for name in ProxyLease.protocols {
                values[name + "Enable"] = port == 0 ? 0 : 1
                values[name + "Proxy"] = port == 0 ? "" : "127.0.0.1"
                values[name + "Port"] = port
            }
            return values
        }

        func set(_ settings: [String: Any]) {
            stored = settings
            applied = settings
        }

        func start(previous: [String: Any] = Network.settings()) async throws -> SystemProxy {
            set(previous)
            let io = ProxyEnvironment(
                primary: { self.service }, applied: { self.applied },
                configured: { id in self.readable && id == self.service ? self.stored : nil },
                edit: { id, restoring, change in
                    guard id == "wifi" else { throw MeridianError.proxyWrite }
                    if restoring {
                        self.releaseAttempts += 1
                        if self.failRelease { throw MeridianError.proxyWrite }
                    }
                    let next = try change(self.stored)
                    guard !(next as NSDictionary).isEqual(to: self.stored) else { return }
                    self.writes += 1
                    if self.failAfterHTTP && !restoring {
                        for suffix in ["Enable", "Proxy", "Port"] {
                            self.stored["HTTP" + suffix] = next["HTTP" + suffix]
                        }
                        self.applied = self.stored
                        throw MeridianError.proxyWrite
                    }
                    self.set(next)
                },
                watch: { _ in
                    self.watcherCount += 1
                    if self.cannotStart { throw MeridianError.missingHelper }
                    self.running = true
                    return ProxyWatch(running: { self.running }, close: { self.running = false })
                })
            let proxy = SystemProxy(root: root, environment: io)
            let active = try await proxy.enable(port: 7897) {}
            #expect(active.managed && active.connected && !active.autoRecovered)
            #expect(writes == 1 && running)
            return proxy
        }

        func confirm(_ proxy: SystemProxy) async {
            for _ in 0..<2 {
                let status = await proxy.observe { self.probes += 1 }
                #expect(status.managed && !status.connected && status.interruption == .verifying)
            }
        }

        deinit { try? FileManager.default.removeItem(at: root) }
    }

    @Test func temporaryLossAndServiceChangesNeverReleaseOrWrite() async throws {
        let net = Network()
        let proxy = try await net.start()
        let original = try Data(contentsOf: net.journal)
        net.service = nil
        net.applied = nil
        for _ in 0..<5 { #expect(await proxy.observe().interruption == .noNetwork) }
        net.service = "ethernet"
        net.applied = Network.settings(port: 8888)
        for _ in 0..<4 { #expect(await proxy.observe().interruption == .differentNetwork) }
        net.service = "wifi"
        net.applied = nil
        #expect(await proxy.observe().interruption == .unavailable)
        net.applied = Network.settings()
        for _ in 0..<6 { #expect(await proxy.observe().interruption == .unavailable) }
        net.readable = false
        #expect(await proxy.observe().interruption == .unavailable)
        net.readable = true
        net.applied = net.stored
        let resumed = await proxy.observe()
        #expect(resumed.managed && resumed.connected && resumed.interruption == nil)
        #expect(try Data(contentsOf: net.journal) == original)
        #expect(net.writes == 1 && net.running)
        try await proxy.disable()
    }

    @Test func transientClearAndChangingPortsRestartConfirmation() async throws {
        let net = Network()
        let proxy = try await net.start()
        net.set(Network.settings())
        await net.confirm(proxy)
        net.set(Network.settings(port: 8111))
        await net.confirm(proxy)
        net.set(Network.settings(port: 8222))
        await net.confirm(proxy)
        net.set(Network.settings(port: 7897))
        #expect(await proxy.observe().connected)
        #expect(net.writes == 1 && net.probes == 0 && net.running)
        try await proxy.disable()
    }

    @Test func clearedWithoutPermissionRetainsWarningAndDoesNotWrite() async throws {
        let net = Network()
        let proxy = try await net.start()
        net.set(Network.settings())
        await net.confirm(proxy)
        let status = await proxy.refresh()
        #expect(!status.managed && !status.connected && status.interruption == .cleared)
        #expect(net.writes == 1 && net.probes == 0 && !net.running)
        #expect(!FileManager.default.fileExists(atPath: net.journal.path))
        #expect(await proxy.observe().interruption == .cleared)
        try await proxy.disable()
        #expect(await proxy.status().interruption == nil)
    }

    @Test func clearAfterNetworkSwitchOrOtherProxyDoesNotTriggerRepair() async throws {
        for switchNetwork in [false, true] {
            let net = Network()
            let proxy = try await net.start()
            if switchNetwork {
                net.service = "ethernet"
                #expect(await proxy.observe().interruption == .differentNetwork)
                net.service = "wifi"
            } else {
                net.set(Network.settings(port: 8123))
                #expect(await proxy.observe().interruption == .verifying)
            }
            net.set(Network.settings())
            await net.confirm(proxy)
            let result = await proxy.observe { net.probes += 1 }
            #expect(!result.managed && result.interruption == .cleared)
            #expect(net.probes == 0 && net.writes == 1)
        }
    }

    @Test func stoppingDuringProbeCannotReinstallOrResurrectAWarning() async throws {
        let net = Network()
        let proxy = try await net.start()
        net.set(Network.settings())
        await net.confirm(proxy)
        let stopped = await proxy.observe { try await proxy.disable() }
        #expect(!stopped.managed && !stopped.connected && !net.running)
        #expect(stopped.interruption == nil && net.writes == 1)
        #expect(!FileManager.default.fileExists(atPath: net.journal.path))
    }

    @Test func explicitNewActivationGetsItsOwnRecoveryBudget() async throws {
        let net = Network()
        let proxy = try await net.start()
        for round in 1...2 {
            if round == 2 { _ = try await proxy.enable(port: 7897) {} }
            net.set(Network.settings())
            await net.confirm(proxy)
            let repaired = await proxy.observe { net.probes += 1 }
            #expect(repaired.autoRecovered && repaired.connected && net.probes == round)
            try await proxy.disable()
            #expect(!net.running && ProxySnapshot(net.stored).cleared)
        }
    }

    @Test func exactlyOneRepairKeepsJournalAndBypassList() async throws {
        let net = Network()
        let proxy = try await net.start()
        let original = try Data(contentsOf: net.journal)
        var wiped = Network.settings()
        wiped["ExceptionsList"] = ["new.local"]
        net.set(wiped)
        net.applied = ["HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0]
        await net.confirm(proxy)
        let repaired = await proxy.observe { net.probes += 1 }
        #expect(repaired.connected && repaired.managed && repaired.autoRecovered)
        #expect(repaired.localPort == 7897 && repaired.interruption == nil)
        #expect(try Data(contentsOf: net.journal) == original)
        #expect(net.stored["ExceptionsList"] as? [String] == ["new.local"])
        #expect(net.writes == 2 && net.probes == 1 && net.watcherCount == 1)
        net.set(wiped)
        await net.confirm(proxy)
        let lost = await proxy.observe { net.probes += 1 }
        #expect(!lost.managed && lost.interruption == .cleared)
        #expect(net.writes == 2 && net.probes == 1 && !net.running)
    }

    @Test func manualOffOtherClientsPACAndPriorProxyAreNotReclaimed() async throws {
        var manual = Network.settings(port: 7897)
        for name in ProxyLease.protocols { manual[name + "Enable"] = 0 }
        var pac = Network.settings()
        pac["ProxyAutoConfigEnable"] = 1
        var discovery = Network.settings()
        discovery["ProxyAutoDiscoveryEnable"] = 1
        let cases: [([String: Any], ProxyInterruption, Int)] = [
            (manual, .disabled, 0), (Network.settings(port: 8123), .otherProxy, 0),
            (pac, .automaticProxy, 0), (discovery, .automaticProxy, 0),
            (Network.settings(), .cleared, 8888)
        ]
        for (next, reason, prior) in cases {
            let net = Network()
            let proxy = try await net.start(previous: Network.settings(port: prior))
            net.set(next)
            await net.confirm(proxy)
            let current = await proxy.observe { net.probes += 1 }
            #expect(!current.managed && !current.connected && current.interruption == reason)
            #expect(net.probes == 0 && net.writes == 1)
            #expect((net.stored as NSDictionary).isEqual(to: next))
        }
    }

    @Test func incompleteOrAuthenticatedReadIsNotAnExplicitReset() async throws {
        let net = Network()
        let proxy = try await net.start()
        var ambiguous = Network.settings()
        ambiguous["HTTPPort"] = "0"
        var auth = Network.settings()
        auth["SOCKSUser"] = "other"
        for values in [[:], ["HTTPEnable": 0], ambiguous, auth] {
            net.set(values)
            for _ in 0..<5 {
                let current = await proxy.observe { net.probes += 1 }
                #expect(current.managed && current.interruption == .unavailable)
            }
        }
        #expect(net.writes == 1 && net.probes == 0)
        try await proxy.disable()
    }

    @Test func userStopDuringPreflightWinsEvenIfNewSessionStarts() async throws {
        let net = Network()
        let proxy = try await net.start()
        net.set(Network.settings())
        await net.confirm(proxy)
        let current = await proxy.observe {
            try await proxy.disable()
            _ = try await proxy.enable(port: 8899) {}
        }
        #expect(current.connected && current.localPort == 8899 && !current.autoRecovered)
        #expect(net.writes == 2 && net.watcherCount == 2)
        try await proxy.disable()
    }

    @Test func clientTakesOverOrNetworkChangesDuringPreflight() async throws {
        for switchNetwork in [false, true] {
            let net = Network()
            let proxy = try await net.start()
            net.set(Network.settings())
            await net.confirm(proxy)
            let current = await proxy.observe {
                if switchNetwork { net.service = "ethernet" }
                net.set(Network.settings(port: 8999))
            }
            #expect(!current.connected && !current.autoRecovered)
            #expect(net.writes == 1 && current.localPort == 8999)
            try await proxy.disable()
            #expect(net.writes == 1)
        }
    }

    @Test func unsuccessfulProbeOrPartialWriteLeavesNoBrokenProxy() async throws {
        for partial in [false, true] {
            let net = Network()
            let proxy = try await net.start()
            net.set(Network.settings())
            await net.confirm(proxy)
            net.failAfterHTTP = partial
            let current = await proxy.observe {
                if !partial { throw MeridianError.proxyPreflight }
            }
            #expect(!current.managed && !current.connected && current.interruption == .recoveryFailed)
            #expect(net.writes == (partial ? 3 : 1))
            #expect(ProxySnapshot(net.stored).cleared && !net.running)
        }
    }

    @Test func watchdogIsRearmedWithoutTouchingTheProxy() async throws {
        let net = Network()
        let proxy = try await net.start()
        net.running = false
        #expect(await proxy.observe().connected)
        #expect(net.watcherCount == 2 && net.running && net.writes == 1)
        net.running = false
        net.cannotStart = true
        let lost = await proxy.observe()
        #expect(!lost.managed && lost.interruption == .watchdogFailed)
        #expect(net.writes == 2 && !net.running)
    }

    @Test func failedRestoreRetainsLeaseAndJournalForRetry() async throws {
        let net = Network()
        let proxy = try await net.start()
        var partial = net.stored
        partial["HTTPSPort"] = 8123
        net.set(partial)
        await net.confirm(proxy)
        net.failRelease = true
        let current = await proxy.observe()
        #expect(current.managed && current.interruption == .releaseFailed && net.running)
        #expect(FileManager.default.fileExists(atPath: net.journal.path))
        for _ in 0..<4 { #expect(await proxy.observe().interruption == .releaseFailed) }
        #expect(net.releaseAttempts == 1)
        net.failRelease = false
        try await proxy.disable()
        #expect(net.stored["HTTPSPort"] as? Int == 8123)
        #expect(net.stored["HTTPEnable"] as? Int == 0 && net.stored["SOCKSEnable"] as? Int == 0)
    }
}
