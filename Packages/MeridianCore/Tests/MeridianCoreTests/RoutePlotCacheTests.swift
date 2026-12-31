import CoreGraphics
import Foundation
import Testing
@testable import MeridianCore

struct RoutePlotCacheTests {
    private func makeNode(
        id: String,
        city: String,
        coord: GeoCoord,
        region: Region = .us,
        latency: Int? = 82,
        score: Int? = 90
    ) -> FlightNode {
        var quality = Quality(ip: "192.0.2.10", score: score, checkedAt: .now)
        quality.exitPlace = NodePlace(point: coord, label: city, source: .exit, region: region)
        return FlightNode(
            id: id,
            name: id,
            short: city,
            region: region,
            location: nil,
            transport: "VLESS",
            latency: latency,
            quality: quality
        )
    }

    @Test func routePlotKeyIgnoresNonActiveVolatileFieldsAndInvalidatesOnGeometryChanges() {
        let size = CGSize(width: 1280, height: 820)
        let active = makeNode(id: "us-1", city: "圣何塞", coord: GeoCoord(37.34, -121.89), region: .us, latency: 85, score: 92)
        var standby = makeNode(id: "jp-1", city: "东京", coord: GeoCoord(35.68, 139.69), region: .jp, latency: 48, score: 88)
        let media = makeNode(id: "sg-1", city: "新加坡", coord: GeoCoord(1.35, 103.82), region: .sg, latency: 72, score: 95)

        let baseline = RoutePlotKey(
            size: size,
            nodes: [active, standby, media],
            selected: active,
            mode: .rule,
            enabled: true,
            mediaID: media.id,
            origin: .shanghai
        )

        // Mutating non-active latency, latencyFailed, and quality.score must not invalidate RoutePlotKey.
        standby.latency = 210
        standby.latencyFailed = true
        standby.quality.score = 40
        let afterNonActivePing = RoutePlotKey(
            size: size,
            nodes: [active, standby, media],
            selected: active,
            mode: .rule,
            enabled: true,
            mediaID: media.id,
            origin: .shanghai
        )
        #expect(baseline == afterNonActivePing)

        // Mutating active latency within the same digit count keeps the distance-badge width budget stable.
        var activeSameDigits = active
        activeSameDigits.latency = 64
        let afterSameDigitActivePing = RoutePlotKey(
            size: size,
            nodes: [activeSameDigits, standby, media],
            selected: activeSameDigits,
            mode: .rule,
            enabled: true,
            mediaID: media.id,
            origin: .shanghai
        )
        #expect(baseline == afterSameDigitActivePing)

        // Changing active latency digit count invalidates the key so badge width recalculates.
        var activeThreeDigits = active
        activeThreeDigits.latency = 142
        let afterThreeDigitActivePing = RoutePlotKey(
            size: size,
            nodes: [activeThreeDigits, standby, media],
            selected: activeThreeDigits,
            mode: .rule,
            enabled: true,
            mediaID: media.id,
            origin: .shanghai
        )
        #expect(baseline != afterThreeDigitActivePing)

        // Viewport size change invalidates.
        #expect(baseline != RoutePlotKey(
            size: CGSize(width: 1440, height: 900),
            nodes: [active, standby, media],
            selected: active,
            mode: .rule,
            enabled: true,
            mediaID: media.id,
            origin: .shanghai
        ))

        // Origin change invalidates.
        #expect(baseline != RoutePlotKey(
            size: size,
            nodes: [active, standby, media],
            selected: active,
            mode: .rule,
            enabled: true,
            mediaID: media.id,
            origin: .hefei
        ))

        // Mode change invalidates.
        #expect(baseline != RoutePlotKey(
            size: size,
            nodes: [active, standby, media],
            selected: active,
            mode: .global,
            enabled: true,
            mediaID: media.id,
            origin: .shanghai
        ))

        // Enabled toggle invalidates.
        #expect(baseline != RoutePlotKey(
            size: size,
            nodes: [active, standby, media],
            selected: active,
            mode: .rule,
            enabled: false,
            mediaID: media.id,
            origin: .shanghai
        ))

        // Selected node change invalidates.
        #expect(baseline != RoutePlotKey(
            size: size,
            nodes: [active, standby, media],
            selected: standby,
            mode: .rule,
            enabled: true,
            mediaID: media.id,
            origin: .shanghai
        ))

        // Media route change invalidates.
        #expect(baseline != RoutePlotKey(
            size: size,
            nodes: [active, standby, media],
            selected: active,
            mode: .rule,
            enabled: true,
            mediaID: standby.id,
            origin: .shanghai
        ))

        // Node location change invalidates.
        let relocatedStandby = makeNode(id: "jp-1", city: "东京", coord: GeoCoord(34.69, 135.50), region: .jp, latency: 48, score: 88)
        #expect(baseline != RoutePlotKey(
            size: size,
            nodes: [active, relocatedStandby, media],
            selected: active,
            mode: .rule,
            enabled: true,
            mediaID: media.id,
            origin: .shanghai
        ))

        // Node mapLabel change invalidates.
        let relabeledStandby = makeNode(id: "jp-1", city: "大阪", coord: GeoCoord(35.68, 139.69), region: .jp, latency: 48, score: 88)
        #expect(baseline != RoutePlotKey(
            size: size,
            nodes: [active, relabeledStandby, media],
            selected: active,
            mode: .rule,
            enabled: true,
            mediaID: media.id,
            origin: .shanghai
        ))
    }

    @Test @MainActor func routePlotCacheReusesPlotAcrossLatencyFlushesAndHoverChanges() {
        let cache = RoutePlotCache<Int>()
        let size = CGSize(width: 1280, height: 820)
        var nodes = (0..<100).map { index in
            makeNode(
                id: "node-\(index)",
                city: "东京",
                coord: GeoCoord(35.68 + Double(index % 5) * 0.1, 139.69 + Double(index / 5) * 0.1),
                region: .jp,
                latency: 50 + index
            )
        }

        var buildInvocations = 0
        func lookup(hoveredID _: String?) -> RoutePlotCache<Int>.Entry {
            let key = RoutePlotKey(
                size: size,
                nodes: nodes,
                selected: nodes[0],
                mode: .rule,
                enabled: true,
                mediaID: nil,
                origin: .shanghai
            )
            return cache.resolve(for: key) {
                buildInvocations += 1
                return buildInvocations
            }
        }

        let initial = lookup(hoveredID: nil)
        #expect(initial.revision == 1)
        #expect(buildInvocations == 1)
        #expect(cache.buildCount == 1)

        // Simulate 20 sidebar hover changes and repeated non-active batch latency flushes.
        for batch in 1...20 {
            for i in 1..<nodes.count {
                nodes[i].latency = (batch * 7 + i) % 300
                nodes[i].latencyFailed = (i % 13 == 0)
                nodes[i].quality.score = (batch + i) % 100
            }
            let entry = lookup(hoveredID: nodes[batch].id)
            #expect(entry.revision == initial.revision)
            #expect(entry.plot == initial.plot)
        }
        #expect(buildInvocations == 1)
        #expect(cache.buildCount == 1)

        // Geometry change (origin city) must invalidate and increment revision.
        let movedKey = RoutePlotKey(
            size: size,
            nodes: nodes,
            selected: nodes[0],
            mode: .rule,
            enabled: true,
            mediaID: nil,
            origin: .hefei
        )
        let rebuilt = cache.resolve(for: movedKey) {
            buildInvocations += 1
            return buildInvocations
        }
        #expect(rebuilt.revision == 2)
        #expect(buildInvocations == 2)
        #expect(cache.buildCount == 2)
    }

    @Test func tooltipPointerMotionWithinSamePinPreservesFlightStrokesEquality() {
        var hover = MapHoverState()
        hover.update(pinID: "jp-1", point: CGPoint(x: 420, y: 260))
        let first = hover.strokesKey(plotRevision: 1, previewID: nil, dark: false)

        // Moving pointer across pixels inside the same pin must preserve FlightStrokes equality.
        hover.update(pinID: "jp-1", point: CGPoint(x: 426, y: 264))
        let movedWithinSamePin = hover.strokesKey(plotRevision: 1, previewID: nil, dark: false)
        #expect(first == movedWithinSamePin)

        // Moving to a different pin invalidates FlightStrokes equality.
        hover.update(pinID: "us-1", point: CGPoint(x: 710, y: 240))
        let differentPin = hover.strokesKey(plotRevision: 1, previewID: nil, dark: false)
        #expect(first != differentPin)

        // Clearing hover invalidates FlightStrokes equality.
        hover.clear()
        let cleared = hover.strokesKey(plotRevision: 1, previewID: nil, dark: false)
        #expect(differentPin != cleared)
    }

    @Test func mapRippleIsEquatable() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let a = MapRipple(coord: GeoCoord(35.68, 139.69), startedAt: now)
        let b = MapRipple(coord: GeoCoord(35.68, 139.69), startedAt: now)
        let c = MapRipple(coord: GeoCoord(37.34, -121.89), startedAt: now)
        #expect(a == b)
        #expect(a != c)
    }
}
