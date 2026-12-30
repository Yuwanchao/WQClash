import Foundation
import Testing
@testable import MeridianCore

struct SystemProxyTests {
    private var baseline: [String: Any] {
        [
            "HTTPEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPPort": 7897,
            "HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": 7897,
            "SOCKSEnable": 1, "SOCKSProxy": "127.0.0.1", "SOCKSPort": 7897,
            "ExceptionsList": ["*.local", "127.0.0.1", "10.0.0.0/8"],
            "ExcludeSimpleHostnames": 1, "ProxyAutoConfigEnable": 0,
            "ProxyAutoConfigURLString": "https://example.invalid/private.pac",
            "FTPEnable": 1, "FTPPort": 8021
        ]
    }

    @Test func switchAndRestoreOnlyOwnedKeys() throws {
        let saved = try ProxyLease(id: UUID(), service: "wifi", values: baseline)
        let data = try JSONEncoder().encode(saved)
        #expect(!String(decoding: data, as: UTF8.self).contains("private.pac"))
        let recovered = try JSONDecoder().decode(ProxyLease.self, from: data)
        #expect(recovered == saved)
        let target = saved.installing(in: baseline)
        #expect(ProxyLease.routed(target))
        for key in ["HTTP", "HTTPS", "SOCKS"] {
            #expect(target[key + "Port"] as? Int == 7907)
            #expect(target[key + "Proxy"] as? String == "127.0.0.1")
            #expect(target[key + "Enable"] as? Int == 1)
        }
        #expect(target["ExceptionsList"] as? [String] == baseline["ExceptionsList"] as? [String])
        #expect(target["FTPPort"] as? Int == 8021)
        let restored = recovered.restoring(in: target)
        #expect((restored as NSDictionary).isEqual(to: baseline))
        #expect((recovered.restoring(in: restored) as NSDictionary).isEqual(to: restored))
    }

    @Test func noPriorProxyAndDisabledValuesArePreserved() throws {
        let states: [[String: Any]] = [[:], ["HTTPEnable": 0, "HTTPPort": 8118, "HTTPProxy": "proxy.invalid",
                                             "SOCKSEnable": 0, "ExcludeSimpleHostnames": 0]]
        for state in states {
            let saved = try ProxyLease(id: UUID(), service: "wired", values: state)
            let restored = saved.restoring(in: saved.installing(in: state))
            #expect((restored as NSDictionary).isEqual(to: state))
        }
    }

    @Test func otherClientsEditsWinEvenDuringRecovery() throws {
        let saved = try ProxyLease(id: UUID(), service: "wifi", values: baseline)
        var current = saved.installing(in: baseline)
        current["HTTPSPort"] = 8123
        current["HTTPSProxy"] = "proxy.example"
        current["SOCKSEnable"] = 0
        current["ExceptionsList"] = ["new.local"]
        #expect(!ProxyLease.routed(current))
        let restored = saved.restoring(in: current)
        #expect(restored["HTTPPort"] as? Int == 7897)
        #expect(restored["HTTPSPort"] as? Int == 8123)
        #expect(restored["HTTPSProxy"] as? String == "proxy.example")
        #expect(restored["SOCKSEnable"] as? Int == 0)
        #expect(restored["ExceptionsList"] as? [String] == ["new.local"])
        #expect((saved.restoring(in: baseline) as NSDictionary).isEqual(to: baseline))
    }

    @Test func refusesAutomaticAuthenticatedAndAmbiguousConfigurations() throws {
        let unsafe: [[String: Any]] = [
            ["ProxyAutoConfigEnable": 1], ["ProxyAutoDiscoveryEnable": 1],
            ["HTTPUser": "example"], ["SOCKSPassword": "example"],
            ["HTTPSProxy": "example@host"], ["HTTPPort": "1234"],
            ["HTTPEnable": 1, "HTTPPort": 7907, "HTTPProxy": "127.0.0.1"]
        ]
        for values in unsafe {
            #expect(throws: MeridianError.proxyConflict) {
                _ = try ProxyLease(id: UUID(), service: "wifi", values: values)
            }
        }
    }

    @Test func runningLocalCoreAloneDoesNotClaimSystemTraffic() throws {
        let saved = try ProxyLease(id: UUID(), service: "wifi", values: baseline)
        let target = saved.installing(in: baseline)
        let before = SystemProxyStatus(lease: nil, service: "wifi", settings: baseline)
        #expect(!before.connected && !before.managed)
        #expect(before.localPort == 7897)
        #expect(!SystemProxyStatus(lease: nil, service: "wifi", settings: target).connected)
        #expect(!SystemProxyStatus(lease: saved, service: "ethernet", settings: target).connected)
        #expect(!SystemProxyStatus(lease: saved, service: "wifi", settings: baseline).connected)
        let connected = SystemProxyStatus(lease: saved, service: "wifi", settings: target)
        #expect(connected.managed && connected.connected && connected.localPort == 7907)
        var pac = target
        pac["ProxyAutoConfigEnable"] = 1
        #expect(!SystemProxyStatus(lease: saved, service: "wifi", settings: pac).connected)
    }

    @Test func proxyCommandsPreserveThePreviousEnabledState() throws {
        let name = "Office Wi-Fi"
        #expect(try NetworkPreferences.arguments(command: "securewebproxy", name: name, target: .init(
            enabled: 1, host: "127.0.0.1", port: 7897)) ==
            [["-setsecurewebproxy", name, "127.0.0.1", "7897", "off"]])
        #expect(try NetworkPreferences.arguments(command: "webproxy", name: name, target: .init(
            enabled: 0, host: "proxy.example", port: 8888)) ==
            [["-setwebproxy", name, "proxy.example", "8888", "off"],
             ["-setwebproxystate", name, "off"]])
        #expect(try NetworkPreferences.arguments(command: "socksfirewallproxy", name: name, target: .init(
            enabled: nil, host: nil, port: nil)) == [["-setsocksfirewallproxystate", name, "off"]])
        for host in ["-help", "user@host", "https://host", "has spaces", ""] {
            #expect(throws: MeridianError.proxyConflict) {
                _ = try NetworkPreferences.arguments(command: "webproxy", name: name,
                    target: .init(enabled: 1, host: host, port: 8080))
            }
        }
    }

    @Test func interruptedUpdateRestoresOnlyCompletedSteps() throws {
        let saved = try ProxyLease(id: UUID(), service: "wifi", values: baseline)
        var partial = baseline
        partial["HTTPPort"] = 7907
        #expect(!ProxyLease.routed(partial))
        #expect((saved.restoring(in: partial) as NSDictionary).isEqual(to: baseline))
        partial["HTTPSPort"] = 7907
        #expect(!ProxyLease.routed(partial))
        #expect((saved.restoring(in: partial) as NSDictionary).isEqual(to: baseline))
    }

    @Test func systemProxyUsesTheChosenPortWithoutAReservedRange() throws {
        let prior: [String:Any] = ["HTTPEnable":0,"HTTPProxy":"127.0.0.1","HTTPPort":7897]
        for port: UInt16 in [1,1023,7895,7896,7897,7898,7899,9097,65535] {
            let lease = try ProxyLease(id:UUID(),service:"wifi",values:prior,port:port)
            let installed = lease.installing(in:prior)
            #expect(ProxyLease.routed(installed,port:port))
            #expect((lease.restoring(in:installed) as NSDictionary).isEqual(to:prior))
        }
    }

    @Test func customPortSurvivesRecoveryAndLegacyJournalUses7907() throws {
        let saved = try ProxyLease(id: UUID(), service: "wifi", values: baseline, port: 8812)
        let installed = saved.installing(in: baseline)
        let data = try JSONEncoder().encode(saved)
        let decoded = try JSONDecoder().decode(ProxyLease.self, from: data)
        #expect(SystemProxyStatus(lease: decoded, service: "wifi", settings: installed).connected)
        #expect(!ProxyLease.routed(installed))
        #expect(ProxyLease.routed(installed, port: 8812))
        #expect((decoded.restoring(in: installed) as NSDictionary).isEqual(to: baseline))
        var legacy = try #require(JSONSerialization.jsonObject(with: data) as? [String:Any])
        legacy["managedPort"] = nil
        let old = try JSONDecoder().decode(ProxyLease.self, from: JSONSerialization.data(withJSONObject: legacy))
        #expect(old.port == 7907)
        #expect((old.restoring(in: installed) as NSDictionary).isEqual(to: installed))
    }
}
