import Foundation
import Testing
import Carbon.HIToolbox
@testable import MeridianCore

struct ClientPreferencesTests {
    @Test func shortcutMigrationNeverRegistersBareCommandK() throws {
        let name = "MeridianTests." + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName:name))
        defer { prefs.removePersistentDomain(forName:name) }
        #expect(!SpotlightPreset.restore(prefs).enabled)
        prefs.set(true,forKey:"globalCommandK")
        let old = SpotlightPreset.restore(prefs)
        #expect(old.enabled && old.preset == .commandShiftK)
        #expect(prefs.object(forKey:"globalCommandK") == nil)
        #expect(old.preset.modifiers == UInt32(cmdKey | shiftKey))
        #expect(SpotlightPreset.optionSpace.keyCode == UInt32(kVK_Space))
        #expect(SpotlightPreset.controlOptionK.modifiers == UInt32(controlKey | optionKey))
        for key in SpotlightPreset.allCases {
            #expect(key.keyCode != UInt32(kVK_ANSI_K) || key.modifiers != UInt32(cmdKey))
            key.save(enabled:true,in:prefs)
            #expect(SpotlightPreset.restore(prefs).preset == key)
        }
    }

    @Test func shellCommandUsesTheCurrentPortForAllProtocols() {
        #expect(LocalEndpoint.shellCommand(port:8812) ==
            "export https_proxy=http://127.0.0.1:8812 http_proxy=http://127.0.0.1:8812 all_proxy=socks5://127.0.0.1:8812")
    }

    @Test func directOriginIsExplicitAndKeepsNoIP() throws {
        let config = OriginLookup.directConfiguration()
        #expect(config.connectionProxyDictionary?.isEmpty == true)
        #expect(config.httpCookieStorage == nil && config.urlCredentialStorage == nil)
        let known = try OriginLookup.city(from:Data(#"{"city":"Shenzhen","countryCode":"CN"}"#.utf8))
        #expect(known.name == "深圳")
        let hefei = try #require(OriginCity.presets.first { $0.id == "hefei" })
        #expect(hefei.name == "合肥" && hefei.coord == .init(31.87,117.28))
        for name in ["合肥","合肥市","Hefei","HEFEI","Hefei Shi","Héféi"] {
            let payload = try JSONSerialization.data(withJSONObject:["city":name,"countryCode":"CN"])
            #expect(try OriginLookup.city(from:payload) == hefei)
        }
        #expect(try OriginCity.restored(from:JSONEncoder().encode(hefei)) == hefei)
        let located = try OriginLookup.city(from:Data(#"{"city":"厦门","ip":"192.0.2.88","latitude":"24.48","longitude":118.08}"#.utf8))
        #expect(located.name == "厦门" && located.coord == .init(24.48,118.08))
        #expect(try !String(decoding:JSONEncoder().encode(located),as:UTF8.self).contains("192.0.2.88"))
        for source in [#"{"countryCode":"US"}"#,#"{"city":"","latitude":1,"longitude":2}"#,
                       #"{"city":"未知","latitude":99,"longitude":2}"#] {
            #expect(throws:MeridianError.originUnavailable) { _ = try OriginLookup.city(from:Data(source.utf8)) }
        }
    }

    @Test func idleGraphAndMonotoneHermiteNeverOvershoot() {
        #expect(TrafficCurve.ceiling(10240,demo:false) == 65536)
        #expect(TrafficCurve.ceiling(0,demo:true) == 30*1048576)
        #expect(TrafficCurve.ceiling(920000,demo:false) >= 920000)
        #expect(TrafficCurve.segments([]).isEmpty)
        let values: [CGFloat] = [0,0,5,900,0,0,7,8,120,100,30,1,0]
        let points = values.enumerated().map { CGPoint(x:Double($0.offset*$0.offset),y:$0.element) }
        let pieces = TrafficCurve.segments([.zero]+points)
        #expect(pieces.count == values.count - 1)
        for s in pieces {
            var previous = s.start.y
            for i in 1...50 {
                let t = CGFloat(i)/50, u = 1-t
                let y = u*u*u*s.start.y + 3*u*u*t*s.control1.y + 3*u*t*t*s.control2.y + t*t*t*s.end.y
                #expect(y >= min(s.start.y,s.end.y)-0.00001 && y <= max(s.start.y,s.end.y)+0.00001)
                #expect((y-previous)*(s.end.y-s.start.y) >= -0.00001)
                previous = y
            }
        }
    }
}
