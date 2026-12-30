import Foundation
import Testing
@testable import MeridianCore

struct ProxyLocationTests {
    /// Both profiles expose the display name "Wi-Fi". The test has distinct
    /// IDs and one current set, just like two macOS network locations.
    private final class WiFi: @unchecked Sendable {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var folder: URL { root.appendingPathComponent("SystemProxy") }
        var journal: URL { folder.appendingPathComponent("previous.json") }
        var current = "A"
        var values = ["A": config(), "B": config()]
        var writes: [String] = []
        var failInstall = false
        var failRestore = false
        var inconsistent = false
        var attempts = 0
        var available = true

        static func config(_ active: Set<String> = []) -> [String: Any] {
            var result: [String: Any] = ["ExceptionsList": ["*.local"], "ProxyAutoConfigEnable": 0]
            for key in ProxyLease.protocols {
                result[key + "Enable"] = active.contains(key) ? 1 : 0
                result[key + "Proxy"] = "127.0.0.1"
                result[key + "Port"] = 7897
            }
            return result
        }

        func client() -> SystemProxy {
            let io = ProxyEnvironment(
                primary: { self.current },
                applied: { self.inconsistent ? Self.config(["SOCKS"]) : self.values[self.current] },
                configured: { id in self.values[id] },
                edit: { id, restoring, change in
                    let present = try NetworkPreferences.isCurrent(id, current:[self.current], restoring:restoring) {
                        self.available ? Set(self.values.keys) : nil
                    }
                    guard present, let old = self.values[id] else { return }
                    if restoring {
                        self.attempts += 1
                        if self.failRestore { throw MeridianError.proxyWrite }
                    }
                    let target = try change(old)
                    for key in ProxyLease.protocols where ProxyLease.endpoint(key, in: old) != ProxyLease.endpoint(key, in: target) {
                        self.writes.append(id + "." + key)
                        for suffix in ["Enable","Proxy","Port"] { self.values[id]?[key + suffix] = target[key + suffix] }
                        if !restoring && self.failInstall { throw MeridianError.proxyWrite }
                    }
                },
                watch: { _ in ProxyWatch(running: { true }, close: {}) })
            return SystemProxy(root:root, environment:io)
        }

        @discardableResult func legacyJournal() throws -> ProxyLease {
            let saved = try ProxyLease(id: UUID(), service:"A", values:Self.config(), port:7897)
            values["A"] = saved.installing(in:Self.config())
            values["B"] = Self.config(["HTTPS","SOCKS"])
            current = "B"
            try PrivateFiles.directory(folder)
            try PrivateFiles.write(JSONEncoder().encode(saved), to:journal)
            return saved
        }

        deinit { try? FileManager.default.removeItem(at:root) }
    }

    @Test func inactiveJournalCannotChangeCurrentWiFiOrBlockTakeover() async throws {
        let network = WiFi()
        let old = try network.legacyJournal()
        let parked = ProxyRecovery.parked(old.id, in:network.folder)
        let original = try Data(contentsOf:network.journal)
        let proxy = network.client()
        try await proxy.recover()
        #expect(network.writes.isEmpty)
        #expect(!FileManager.default.fileExists(atPath:network.journal.path))
        #expect(try Data(contentsOf:parked) == original)
        let partial = await proxy.status()
        #expect(partial.hasDeferredRestore && !partial.connected && !partial.managed)
        #expect(partial.adoptablePort == 7897 && partial.activeLocalProtocols == ["HTTPS","SOCKS"])
        let active = try await proxy.enable(port:7897, adoptingLocal:true) {}
        #expect(active.connected && active.managed && active.hasDeferredRestore)
        #expect(network.writes == ["B.HTTP"])
        let new = try ProxyRecovery.read(network.journal)
        #expect(new.service == "B" && new.id != old.id)
        #expect(new.previous.values.allSatisfy { $0.enabled == 0 })
        try await proxy.disable()
        #expect(ProxySnapshot(network.values["B"]!).inactive)
        #expect(ProxyLease.routed(network.values["A"]!,port:7897))
        #expect(try Data(contentsOf:parked) == original)
        network.current = "A"
        let restored = await proxy.observe()
        #expect(!restored.hasDeferredRestore)
        #expect(ProxySnapshot(network.values["A"]!).inactive)
        #expect(!FileManager.default.fileExists(atPath:parked.path))
    }

    @Test func changingLocationDuringActivationNeverUsesTheNewService() async throws {
        let network = WiFi()
        let proxy = network.client()
        await #expect(throws:MeridianError.proxyConflict) {
            _ = try await proxy.enable(port:7897) { network.current = "B" }
        }
        #expect(network.writes.isEmpty)
        #expect(!FileManager.default.fileExists(atPath:network.journal.path))
    }

    @Test func activeLeaseCanBeReleasedInAnotherLocationAndRecoveredAcrossLaunches() async throws {
        let network = WiFi()
        let proxy = network.client()
        _ = try await proxy.enable(port:7897) {}
        network.current = "B"
        #expect(await proxy.observe().interruption == .differentNetwork)
        try await proxy.disable()
        #expect(await proxy.status().hasDeferredRestore)
        #expect(network.writes == ["A.HTTP","A.HTTPS","A.SOCKS"])
        let second = network.client()
        try await second.recover()
        let active = try await second.enable(port:7897) {}
        #expect(active.connected && active.hasDeferredRestore)
        network.current = "A"
        network.values["A"]?["HTTPSPort"] = 9010
        let changed = await second.observe()
        #expect(changed.managed && !changed.hasDeferredRestore && changed.interruption == .differentNetwork)
        #expect(network.values["A"]?["HTTPSPort"] as? Int == 9010)
        #expect(network.values["A"]?["HTTPEnable"] as? Int == 0)
        #expect(network.values["A"]?["SOCKSEnable"] as? Int == 0)
        #expect(ProxyLease.routed(network.values["B"]!,port:7897))
        network.current = "B"
        #expect(await second.observe().connected)
        try await second.disable()
    }

    @Test func missingEnumerationDoesNotDiscardAnOldJournal() async throws {
        let net = WiFi()
        try net.legacyJournal()
        net.available = false
        let proxy = net.client()
        await #expect(throws:MeridianError.proxyRestore) { try await proxy.recover() }
        #expect(FileManager.default.fileExists(atPath:net.journal.path))
        #expect(net.writes.isEmpty)
        net.available = true
        net.values["A"] = nil
        try await proxy.recover()
        #expect(!FileManager.default.fileExists(atPath:net.journal.path))
        #expect(try ProxyRecovery.parkedFiles(in:net.folder).isEmpty)
        #expect(net.writes.isEmpty)
    }

    @Test func errorAfterCompletingOneFieldRollsBackOnlyThatField() async throws {
        let net = WiFi()
        try net.legacyJournal()
        let proxy = net.client()
        try await proxy.recover()
        let original = net.values["B"]!
        net.failInstall = true
        await #expect(throws:MeridianError.proxyWrite) {
            _ = try await proxy.enable(port:7897,adoptingLocal:true) {}
        }
        #expect(net.writes == ["B.HTTP","B.HTTP"])
        #expect((net.values["B"]! as NSDictionary).isEqual(to:original))
        #expect(!FileManager.default.fileExists(atPath:net.journal.path))
        #expect(await proxy.status().hasDeferredRestore)
    }

    @Test func takeoverRequiresExplicitIntentAndAnUnambiguousLiveListener() async throws {
        let net = WiFi()
        net.values["A"] = WiFi.config(["HTTPS","SOCKS"])
        let proxy = net.client()
        await #expect(throws:MeridianError.proxyConflict) { _ = try await proxy.enable(port:7897) {} }
        net.inconsistent = true
        await #expect(throws:MeridianError.proxyConflict) {
            _ = try await proxy.enable(port:7897,adoptingLocal:true) {}
        }
        net.inconsistent = false
        await #expect(throws:MeridianError.unavailable) {
            _ = try await proxy.enable(port:7897,adoptingLocal:true) { throw MeridianError.unavailable }
        }
        #expect(net.writes.isEmpty)
        #expect(!FileManager.default.fileExists(atPath:net.journal.path))
        for key in ["HTTPPort","SOCKSProxy","ProxyAutoConfigEnable","ProxyAutoDiscoveryEnable","HTTPSUser"] {
            var settings = WiFi.config(["HTTP","HTTPS","SOCKS"])
            if key == "HTTPPort" { settings[key] = 8123 }
            else if key == "SOCKSProxy" || key == "HTTPSUser" { settings[key] = "example.invalid" }
            else { settings[key] = 1 }
            #expect(!ProxyLease.canAdopt(settings,port:7897))
            #expect(throws:MeridianError.proxyConflict) {
                _ = try ProxyLease(id: UUID(),service:"A",values:settings,port:7897,adoptingLocal:true)
            }
        }
    }

    @Test func threeMatchingLocalProxiesStillRequireExplicitOwnership() async throws {
        let net = WiFi()
        net.values["A"] = WiFi.config(["HTTP","HTTPS","SOCKS"])
        let proxy = net.client()
        let before = await proxy.status()
        #expect(!before.managed && !before.connected && before.activeLocalProtocols.count == 3)
        let connected = try await proxy.enable(port:7897,adoptingLocal:true) {}
        #expect(connected.connected && connected.adoptablePort == nil && net.writes.isEmpty)
        try await proxy.disable()
        #expect(net.writes == ["A.HTTP","A.HTTPS","A.SOCKS"])
        #expect(ProxySnapshot(net.values["A"]!).inactive)
    }

    @Test func pendingPermissionFailureDoesNotPromptOnEveryTick() async throws {
        let net = WiFi()
        try net.legacyJournal()
        let proxy = net.client()
        try await proxy.recover()
        net.current = "A"
        net.failRestore = true
        for _ in 0..<6 { #expect(await proxy.observe().interruption == .releaseFailed) }
        #expect(net.attempts == 1 && net.writes.isEmpty)
        net.failRestore = false
        try await proxy.recover()
        #expect(await proxy.status().interruption == nil)
        #expect(!ProxySnapshot(net.values["A"]!).automatic)
        #expect(ProxySnapshot(net.values["A"]!).inactive)
        #expect(try ProxyRecovery.parkedFiles(in:net.folder).isEmpty)
    }

    @Test func seamlessCrossNetworkHandoverParksOldServiceAndRestoresOnReturn() async throws {
        let net = WiFi()
        net.values["C"] = ["ProxyAutoConfigEnable": 1, "ExceptionsList": ["*.local"]]
        let proxy = net.client()

        // 1. Enable on Network A
        let onA = try await proxy.enable(port: 7897) {}
        #expect(onA.connected && onA.primaryService == "A")

        // 2. Switch to Network B (e.g. waking MacBook on office Wi-Fi) -> seamless handover
        net.current = "B"
        #expect(await proxy.observe().interruption == .differentNetwork)
        let onB = try await proxy.handover(port: 7897) {}
        #expect(onB.connected && onB.managed && onB.primaryService == "B" && onB.hasDeferredRestore)
        #expect(ProxyLease.routed(net.values["B"]!, port: 7897))

        // 3. Switch to Network C which has a corporate PAC -> handover refuses without overwriting C
        net.current = "C"
        await #expect(throws: MeridianError.proxyConflict) {
            _ = try await proxy.handover(port: 7897) {}
        }
        #expect(net.values["C"]?["ProxyAutoConfigEnable"] as? Int == 1)

        // 4. Disable while on C -> parks B as well, and returning to A & B restores both cleanly
        try await proxy.disable()
        #expect(await proxy.status().hasDeferredRestore)

        net.current = "A"
        _ = await proxy.observe()
        #expect(ProxySnapshot(net.values["A"]!).inactive)

        net.current = "B"
        let finalStatus = await proxy.observe()
        #expect(ProxySnapshot(net.values["B"]!).inactive)
        #expect(!finalStatus.hasDeferredRestore)
        #expect(try ProxyRecovery.parkedFiles(in: net.folder).isEmpty)
    }
}
