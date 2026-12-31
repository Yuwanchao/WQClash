import CoreGraphics
import Foundation
import Testing
@testable import MeridianCore

struct GeometryTests {
    private func measured(_ node: FlightNode, city: String) -> FlightNode {
        var value = node
        value.quality = Quality(ip:"192.0.2.33",checkedAt:.now)
        value.quality.exitPlace = NodeGeography.exit(city:city,code:nil,latitude:nil,longitude:nil)
        return value
    }

    @Test func coLocatedRoutesKeepOrderAndSelectedIdentity() throws {
        var privateLine = FlightNode.live("🇺🇸 美国 CN2 GIA · NTT家宽 · 192.0",type:"Vless",latency:155)
        privateLine.quality.exitPlace = NodePlace(point:GeoCoord(37.345,-121.90),label:"圣何塞",source:.exit)
        let sharedLine = measured(FlightNode.live("⚡ 🇺🇸 美国圣何塞 (直连) [公益]",type:"Vmess",latency:nil),city:"San Jose")
        let lines = [privateLine,sharedLine]
        for index in lines.indices {
            let data = try #require(RouteSelection(members:lines,selectedID:lines[index].id))
            #expect(data.title == "圣何塞")
            #expect(data.rows.map(\.id) == lines.map(\.id))
            #expect(data.rows.map(\.label) == ["美国 CN2 GIA · NTT家宽","美国圣何塞 (直连) [公益]"])
            #expect(data.rows.map(\.node.protocolLabel) == ["VLESS","VMess"])
            #expect(data.rows.filter(\.isCurrent).map(\.id) == [lines[index].id])
            #expect(RouteSelection.currentLabel(for:lines[index], in:lines) == data.rows[index].label)
        }
        #expect(RouteSelection(members:lines,selectedID:"圣何塞") == nil)
        let single = try #require(RouteSelection(members:[privateLine],selectedID:privateLine.id))
        #expect(single.rows.first?.label == "美国 CN2 GIA · NTT家宽")
        #expect(RouteSelection.currentLabel(for:privateLine,in:[privateLine]) == privateLine.displayTitle)
        let other = measured(FlightNode.live("新加坡 · 普通(直连) [公益]",type:"SS",latency:nil),city:"Singapore")
        let row = try #require(RouteSelection(members:[other],selectedID:other.id)?.rows.first)
        #expect(row.label == "新加坡 · 普通(直连) [公益]")
    }

    @Test func failedSelectionDoesNotClaimAnotherRoutesPin() throws {
        let cn2 = measured(FlightNode.live("美国 CN2 GIA · NTT家宽 · 192.0",type:"Vless",latency:168),city:"San Jose")
        var other = FlightNode.live("美国圣何塞 (直连) [新源]",type:"Vmess",latency:nil)
        other.exitLookupFailed = true
        other.latencyFailed = true
        #expect(RouteSelection.pinLabel(for:cn2) == "圣何塞")
        #expect(RouteSelection.pinLabel(for:other) == nil)
        #expect(other.location == nil)
        #expect(RouteSelection(members:[cn2],selectedID:other.id) == nil)
        other = measured(other,city:"San Jose")
        other.exitLookupFailed = false
        let combined = try #require(RouteSelection(members:[cn2,other],selectedID:other.id))
        #expect(combined.title == "圣何塞")
        #expect(combined.rows.map(\.label) == [cn2.displayTitle,other.displayTitle])
        #expect(combined.rows.filter(\.isCurrent).map(\.id) == [other.id])
    }

    @Test func samePrefixUsesThePopoverNumberInBothWindowSizes() throws {
        let a = measured(.live("美国圣何塞 · 专线 · 192.1",type:"Vless",latency:nil),city:"San Jose")
        let b = measured(.live("美国圣何塞 · 专线 · 192.2",type:"VMess",latency:nil),city:"San Jose")
        let c = measured(.live("美国圣何塞 · 专线 · B",type:"Vless",latency:nil),city:"San Jose")
        let pool = [a,a,b,c]
        for (index,node) in [a,b].enumerated() {
            let current = RouteSelection.choices(members:pool,selectedID:node.id).first(where:\.isCurrent)
            let selected = try #require(current)
            #expect(selected.label == node.displayTitle + " #\(index + 1)")
            #expect(RouteSelection.currentLabel(for:node,in:pool) == node.displayTitle)
            for compact in [true,false] {
                #expect(RouteSelection.stripLabel(for:node,in:pool,compact:compact) == "🇺🇸 " + selected.label)
            }
        }
        #expect(RouteSelection.stripLabel(for:c,in:pool,compact:true) == c.stripLabel)
        #expect(RouteSelection.stripLabel(for:b,in:[b],compact:true) == b.compactStripLabel)
    }

    @Test func retryOnlyRechecksUnresolvedAttempts() {
        let untouched = FlightNode.live("未检测",type:"VLESS",latency:nil)
        let local = FlightNode.live("直连",type:"Direct",latency:nil)
        let ok = measured(.live("已检测",type:"VMess",latency:nil),city:"San Jose")
        var failed = FlightNode.live("失败",type:"VLESS",latency:nil)
        failed.exitLookupFailed = true
        failed.lastExit = ok.place?.previous
        var countryOnly = FlightNode.live("只有国家",type:"VLESS",latency:nil)
        countryOnly.quality = Quality(ip:"192.0.2.42",checkedAt:.now)
        countryOnly.quality.exitCountryCode = "US"
        let retry = [untouched,local,ok,failed,countryOnly].filter(\.needsExitRetry)
        #expect(retry.map(\.id) == [failed.id,countryOnly.id])
    }

    @Test func hefeiUsesMeasuredCoordinatesOrTheSameCityReferenceAsTheOrigin() throws {
        let listed = FlightNode.live("合肥 01",type:"VLESS",latency:nil)
        #expect(listed.verifiedPlace == nil && listed.region == .cn)
        #expect(listed.place?.source == .estimated && listed.location == OriginCity.hefei.coord)
        #expect(FlightNode.live("CN2 GIA",type:"VLESS",latency:nil).region != .cn)
        let exact = try #require(NodeGeography.exit(city:"Hefei",code:"CN",latitude:31.81,longitude:117.33))
        #expect(exact.label == "合肥" && exact.point == GeoCoord(31.81,117.33))
        let fallback = try #require(NodeGeography.exit(city:"合肥市",code:"CN",latitude:nil,longitude:nil))
        #expect(fallback.point == OriginCity.hefei.coord)
        #expect(NodeGeography.exit(city:"Hefei",code:"US",latitude:nil,longitude:nil) == nil)
        #expect(measured(listed,city:"San Jose").region == .us)
    }

    @Test func markersDistinguishDuplicateLabelsAndShowOverflowSelection() throws {
        let names = (1...7).map { "新加坡 · 专线 · 192.\($0)" }
        let nodes = names.map { measured(FlightNode.live($0,type:"Vless",latency:nil),city:"Singapore") }
        #expect(Set(nodes.map(\.displayTitle)).count == 1)
        #expect(Set(nodes.map { RouteSelection.stripLabel(for:$0,in:nodes,compact:false) }).count == nodes.count)
        let duplicate = try #require(RouteSelection(members:[nodes[0]] + nodes,selectedID:nodes[2].id))
        #expect(duplicate.count == nodes.count)
        #expect(duplicate.rows.map(\.id) == Array(nodes.prefix(3)).map(\.id))
        for current in nodes {
            let data = try #require(RouteSelection(members:nodes,selectedID:current.id))
            #expect(data.count == 7 && data.rows.count == 3)
            #expect(data.rows.filter(\.isCurrent).map(\.id) == [current.id])
            #expect(Set(data.rows.map(\.label)).count == 3)
            #expect(data.rows.allSatisfy { !$0.label.contains("192.") })
        }
    }

    @Test func selectedRoutesFitInMap() throws {
        for city in ["圣何塞","新加坡","纽约","东京","香港","台湾台北"] {
            let nodes = (1...3).map { measured(FlightNode.live(city+" 0\($0)",type:"Vless",latency:nil),city:city) }
            let destination = try #require(nodes.first?.location)
            let circle = GreatCircle(from:.shanghai,to:destination,steps:72)
            let extent = MercatorViewport.Extent(destinations:[destination], flyingTo:[destination])
            for width in [860.0,1080,1300,1600] {
                for height in [354.0,478,635] {
                    let viewport = MercatorViewport(size:.init(width:width,height:height),extent:extent)
                    let origin = viewport.project(.shanghai)
                    let pin = viewport.project(destination)
                    let text = CGRect(x:origin.x-39,y:origin.y-9,width:47,height:18)
                    for count in [2,3] {
                        let data = try #require(RouteSelection(members:Array(nodes.prefix(count)),selectedID:nodes[1].id))
                        let frame = data.frame(near:pin,in:viewport,avoiding:[text],route:circle.points.map(viewport.project))
                        #expect(frame.minX >= 8 && frame.maxX <= viewport.availableWidth-8)
                        #expect(frame.minY >= 55 && frame.maxY <= height-60)
                        #expect(!frame.insetBy(dx:-10,dy:-10).contains(pin))
                        #expect(!frame.intersects(text))
                    }
                }
            }
        }
    }

    @Test func importedNamesKeepExactControllerKeys() throws {
        let original = "🇺🇸 🖥️ 美国 CN2 GIA · 家宽 · 192.0"
        let n = FlightNode.live(original, type:"Vless", latency:155)
        #expect(n.name == original && n.id == original)
        #expect(n.title == "美国 CN2 GIA · 家宽 · 192.0")
        #expect(n.displayTitle == "美国 CN2 GIA · 家宽")
        #expect(n.region == .us && n.verifiedPlace == nil && n.place?.source == .estimated)
        #expect(n.displayMeta == "VLESS · 预估 洛杉矶")
        #expect(n.protocolLabel == "VLESS" && n.transport == "Vless")
        let point = try #require(measured(n,city:"San Jose").location)
        #expect(point.lon < -60 && point.lon > -130)
        #expect(GreatCircle(from:.shanghai,to:point).km == 9946)
        for alias in ["US01", "US-West", "🇺🇸", "美国 1", "美國 家寬", "United States"] {
            let us = FlightNode.live(alias,type:"Vless",latency:nil)
            #expect(us.verifiedPlace == nil && us.region == .us && us.mapLabel == "洛杉矶")
        }
        for alias in ["PLUS 1", "本地节点 01", "未命名节点", "DEFAULT"] {
            #expect(FlightNode.live(alias,type:"Http",latency:nil).location == nil)
        }
        #expect(FlightNode.live("美国",type:"Direct",latency:nil).location == nil)
    }

    @Test func cityLabelsAreEstimatesUntilTheExitIsKnown() {
        for (name, city) in [
            ("🇺🇸 🗽 纽约 HY2","纽约"),("US NYC-01","纽约"),("New York 02","纽约"),
            ("⚡ 🇺🇸 美国圣何塞 (直连)","圣何塞"),("🇺🇸 美国旧金山","旧金山"),
            ("⚡ 🏝️ 台湾溪湖 · 01","溪湖"), ("TW 彰化","彰化"), ("台湾台北 03","台北"),
            ("New Taipei","新北"),("🏠 🇯🇵 日本东京","东京"),("⚡ 🇸🇬 新加坡","新加坡"),
            ("HK03","香港"),("SG-02","新加坡"),("Tokyo NRT","东京")
        ] {
            let node = FlightNode.live(name,type:"AnyTLS",latency:nil)
            #expect(node.verifiedPlace == nil && !node.hasVerifiedLocation)
            #expect(node.place?.source == .estimated && node.place?.label == city)
            #expect(node.location != nil && !node.needsExitRetry)
            #expect(node.place?.explanation.contains("按名称预估") == true)
            #expect(measured(node,city:city).mapLabel == city)
            #expect(!node.title.contains(node.flag), "Redundant region mark in \(name)")
        }
        for (name,city) in [
            ("JP01","东京"),("台湾","台北"),("KR-02","首尔"),("美国","洛杉矶"),("英国 01","伦敦"),
            ("德国 02","法兰克福"),("荷兰","阿姆斯特丹"),("法国 03","巴黎"),("Australia","悉尼"),
            ("加拿大","温哥华"),("巴西","圣保罗"),("香港 01","香港"),("新加坡 03","新加坡")
        ] {
            let node = FlightNode.live(name,type:"Vless",latency:nil)
            #expect(node.place?.source == .estimated && node.mapLabel == city)
            #expect(node.verifiedPlace == nil && node.location != nil)
        }
    }

    @Test func theSubscriptionTitleIsIndependentOfObservedCity() throws {
        let first = measured(FlightNode.live("🇺🇸 美国 CN2 GIA · NTT家宽 · 192.0",type:"Vless",latency:nil),city:"San Jose")
        let second = measured(FlightNode.live("美国圣何塞 (直连) [公益]",type:"Vmess",latency:nil),city:"San Jose")
        #expect(first.compactStripLabel == "🇺🇸 美国 CN2 GIA · NTT家宽")
        #expect(second.compactStripLabel == "🇺🇸 美国圣何塞 (直连) [公益]")
        #expect(first.displayMeta == "VLESS · 圣何塞")
        var node = FlightNode.live("🇺🇸 纽约 HY2",type:"Hysteria2",latency:nil)
        let place = try #require(NodeGeography.exit(city:"Buffalo", code:"US",latitude:42.89,longitude:-78.87))
        node.quality.exitPlace = place
        #expect(node.name.contains("纽约"))
        #expect(node.stripLabel == "🇺🇸 纽约 HY2")
        #expect(RouteSelection.pinLabel(for:node) == "布法罗")
        #expect(node.displayMeta == "HY2 · 布法罗")
        #expect(node.location == place.point)
        #expect(FlightNode.live("🇨🇦 CA 01 · 100GB",type:"Vless",latency:nil).region == .ca)
        #expect(FlightNode.live("100GB",type:"Vless",latency:nil).region == .other)
    }

    @Test func activeArcAvoidsToolbarAndConsole() throws {
        let nodes = ["洛杉矶","纽约","圣何塞","台湾彰化","新加坡","日本东京","西雅图",
                     "法兰克福","阿姆斯特丹","悉尼","温哥华","墨尔本","多伦多","伦敦","巴黎","圣保罗"]
        let destinations = nodes.compactMap { NodeGeography.exit(city:$0,code:nil,latitude:nil,longitude:nil)?.point }
        #expect(destinations.count == nodes.count)
        for target in destinations + [GeoCoord(51.5,-0.12),GeoCoord(-33.87,151.2)] {
            let extent = MercatorViewport.Extent(destinations:destinations, flyingTo:[target])
            let flight = GreatCircle(from:.shanghai,to:target,steps:72)
            for width in [860.0,1080,1400,1900] {
                for height in [354.0,490,670] {
                    let view = MercatorViewport(size:CGSize(width:width,height:height),extent:extent)
                    let line = flight.points.map(view.project)
                    #expect(line.allSatisfy { $0.x > 5 && $0.x < view.availableWidth-6 })
                    #expect(line.allSatisfy { $0.y > 50 && $0.y < height-54 })
                    #expect(zip(line,line.dropFirst()).allSatisfy { abs($0.x-$1.x) < width/5 })
                }
            }
        }
    }

    @Test func mileageAvoidsMeridionalAndEastWestRoutes() throws {
        let origin = try #require(OriginCity.presets.first { $0.id == "beijing" })
        for target in [GeoCoord(-33.87,151.21), GeoCoord(-37.81,144.96), GeoCoord(51.51,-0.13),
                       GeoCoord(37.34,-121.89), GeoCoord(-35,origin.coord.lon)] {
            let extent = MercatorViewport.Extent(flyingTo:[target], origin:origin)
            for width in [860.0, 1080, 1560] {
                let view = MercatorViewport(size:.init(width:width,height:354),extent:extent)
                let arc = GreatCircle(from:origin.coord,to:target,steps:72).points.map(view.project)
                let mid = arc[arc.count/2]
                let rect = try #require(view.distanceBadge(near:mid,arc:arc,width:154,avoiding:[]))
                #expect(arc.allSatisfy { !rect.contains($0) })
                #expect(rect.minY > 50 && rect.maxY < view.size.height - 54)
                #expect(rect.minX >= 8 && rect.maxX <= view.availableWidth - 8)
                if let alternative = view.distanceBadge(near:mid,arc:arc,width:154,avoiding:[rect]) {
                    #expect(!rect.intersects(alternative))
                }
            }
        }
    }

    @Test func polarLimitsAndDateLine() {
        #expect(MercatorViewport.mercY(90).isFinite)
        #expect(MercatorViewport.mercY(-90).isFinite)
        let flight = GreatCircle(from: .shanghai, to: GeoCoord(34.05, -118.24))
        #expect((10420...10450).contains(flight.km))
        #expect(flight.points.contains { $0.lat > 51 })
        let map = MercatorViewport(size: .init(width: 1080, height: 354))
        let line = flight.points.map(map.project)
        #expect(zip(line, line.dropFirst()).allSatisfy { a,b in a.x <= b.x && b.x-a.x < 20 })
        #expect(map.project(GeoCoord(25,-157)) == map.project(GeoCoord(25,203)))
    }

    @Test func originControlsSeamAndSouthernFraming() throws {
        let beijing = try #require(OriginCity.presets.first { $0.id == "beijing" })
        let shenzhen = try #require(OriginCity.presets.first { $0.id == "shenzhen" })
        let western = OriginCity(id:"west",name:"温哥华",coord:.init(49.28,-123.12))
        #expect(OriginCity.presets.count >= 14)
        #expect(OriginCity.restored(from:try JSONEncoder().encode(shenzhen)) == shenzhen)
        #expect(OriginCity.restored(from:Data()) == .shanghai)
        let europe = GeoCoord(51.51,-0.13), america = GeoCoord(42.36,-71.06)
        let sydney = GeoCoord(-33.87,151.21)
        for origin in [beijing,shenzhen,western] {
            for target in [europe,america,sydney,GeoCoord(35.68,139.69),GeoCoord(50.11,8.68)] {
                let fit = MercatorViewport.Extent(flyingTo:[target],origin:origin)
                let view = MercatorViewport(size:.init(width:860,height:354),extent:fit)
                let samples = GreatCircle(from:origin.coord,to:target,steps:72).points.map(view.project)
                #expect(samples.allSatisfy { view.edge(for:$0) == nil })
                #expect(zip(samples,samples.dropFirst()).allSatisfy { abs($0.x-$1.x) < 140 })
                #expect(view.origin == origin)
            }
        }
        let frame = MercatorViewport.Extent(origin:beijing)
        let normal = MercatorViewport(size:.init(width:860,height:354),extent:frame)
        #expect(normal.edge(for:normal.project(europe)) == .left)
        #expect(normal.edge(for:normal.project(sydney)) == .bottom)
        let south = MercatorViewport(size:.init(width:860,height:354),extent:.init(destinations:[sydney],origin:beijing))
        #expect(south.edge(for:south.project(sydney)) == nil)
        #expect(normal.scale > south.scale)
        let other = MercatorViewport.Extent(origin:shenzhen)
        #expect(frame.rasterExtent(rings:false) == other.rasterExtent(rings:false))
        #expect(frame.rasterExtent(rings:true) != other.rasterExtent(rings:true))
    }

    @Test func sixNewRegionsAndBrazilFollowMeasuredCity() throws {
        let cities: [(String,String,Region)] = [
            ("LHR","伦敦",.gb), ("LON","伦敦",.gb), ("FRA","法兰克福",.de),
            ("AMS","阿姆斯特丹",.nl),("CDG","巴黎",.fr), ("PAR","巴黎",.fr),
            ("SYD","悉尼",.au),("MEL","墨尔本",.au),("YVR","温哥华",.ca),
            ("YYZ","多伦多",.ca),("GRU","圣保罗",.br)
        ]
        for (iata, city, region) in cities {
            let listed = FlightNode.live(iata + "02",type:"Vless",latency:nil)
            #expect(listed.region == region && listed.verifiedPlace == nil)
            #expect(listed.place?.source == .estimated && listed.mapLabel == city)
            #expect(FlightNode.live(region.flag,type:"SS",latency:nil).region == region)
            let node = measured(FlightNode.live("US 1",type:"SS",latency:nil),city:iata)
            #expect(node.mapLabel == city && node.region == region)
            #expect(node.displayMeta.contains(city) && node.displayTitle == "US 1")
            let local = measured(FlightNode.live(city + " 02",type:"SS",latency:nil),city:city)
            #expect(local.stripLabel.components(separatedBy:city).count == 2)
        }
        #expect(NodeGeography.countryCode("uk") == "GB")
        #expect(FlightNode.live("DEFAULT",type:"SS",latency:nil).region == .other)
    }

    @Test func entirePopoverKeepsStableDistinctChoices() {
        let nodes = (0..<8).map { measured(.live("美国 · 圣何塞 · 专线 · 192.\($0)",type:"SS",latency:nil),city:"圣何塞") }
        let choices = RouteSelection.choices(members:nodes+[nodes[5]],selectedID:nodes[6].id)
        #expect(choices.map(\.id) == nodes.map(\.id))
        #expect(choices.filter(\.isCurrent).map(\.id) == [nodes[6].id])
        #expect(Set(choices.map(\.label)).count == nodes.count)
    }

    @Test func conformalAndUnobstructed() {
        for width in stride(from: 900, through: 1800, by: 10) {
            for height in [354.0, 410.0, 550.0] {
                let map = MercatorViewport(size: CGSize(width: Double(width)-40, height: height))
                let unitX = map.project(.init(0,151)).x - map.project(.init(0,150)).x
                let unitY = map.project(.init(0,150)).y - map.project(.init(1,150)).y
                #expect(abs(unitX/unitY-1) < 0.0001)
                for city in [GeoCoord(34.05,-118.24), GeoCoord(37.55,-122.25)] {
                    let point = map.project(city)
                    #expect(point.x + 35 < map.availableWidth)
                    #expect(point.y > 50 && point.y < height - 53)
                }
            }
        }
    }

    @Test func spatialLeftInspectorStageKeepsRoutesInOpenOcean() throws {
        let hefei = OriginCity.hefei
        for city in ["圣何塞", "东京", "新加坡", "香港", "伦敦"] {
            let dest = try #require(NodeGeography.exit(city: city, code: nil, latitude: nil, longitude: nil)?.point)
            let extent = MercatorViewport.Extent(destinations: [dest], flyingTo: [dest], origin: hefei)
            let arc = GreatCircle(from: hefei.coord, to: dest, steps: 72)
            for size in [CGSize(width: 960, height: 680), CGSize(width: 1280, height: 820), CGSize(width: 1440, height: 900)] {
                let stage = MercatorViewport.Stage.spatial(for: size)
                let view = MercatorViewport(size: size, extent: extent, stage: stage)
                let projected = arc.points.map(view.project)
                #expect(projected.allSatisfy { $0.x > view.leftInset + 4 && $0.x < view.availableWidth - 4 })
                #expect(projected.allSatisfy { $0.y > view.topInset + 2 && $0.y < view.bottomLimit - 2 })
                #expect(projected.allSatisfy { view.edge(for: $0) == nil })
            }
        }
    }

    @Test func coincidentAndAntipodal() {
        let zero = GreatCircle(from: .shanghai, to: .shanghai, steps: 0)
        #expect(zero.km == 0)
        let across = GreatCircle(from: .init(0,0), to: .init(0,180))
        #expect(across.points.allSatisfy { $0.lat.isFinite && $0.lon.isFinite })
        #expect(abs(across.points[32].lon - 90) < 1e-6)
    }

    @Test func localDomainMatching() {
        let policies = [Policy(0,"DOMAIN-SUFFIX","openai.com / claude.ai","AI"),
                        Policy(1,"GEOIP","cn","DIRECT"), Policy(2,"MATCH","","default")]
        #expect(RuleEngine.match("HTTPS://API.OpenAI.COM:443/v1", policies: policies)?.policy.target == "AI")
        #expect(RuleEngine.match("notopenai.com", policies: policies)?.policy.target == "default")
        #expect(RuleEngine.match("notopenai.com", policies: policies)?.approximate == true)
        #expect(RuleEngine.match(" ", policies: policies) == nil)
    }

    @Test func realTimeWindowAndMasking() {
        var history = RateHistory()
        let first = Date(timeIntervalSince1970: 10000)
        for i in 0...3605 {
            history.append(RatePoint(at: first.addingTimeInterval(Double(i)), down: i == 3100 ? 130.5 : 1, up: 2))
        }
        #expect(history.points.count == 3601)
        #expect(history.window(minutes: 10).map(\.down).max() == 130.5)
        #expect(history.window(minutes: 10, limit: 5000).count == 601)
        #expect(Quality(ip: "198.51.100.24").address(masked: true) == "198.51.•••.•••")
        #expect(!Quality(ip: "2001:db8::1").address(masked: true).contains("db8"))
    }

    private enum PathOp: Equatable {
        case move(CGPoint)
        case line(CGPoint)
        case quad(CGPoint, CGPoint)
        case curve(CGPoint, CGPoint, CGPoint)
        case close
    }

    private func pathOperations(_ path: CGPath) -> [PathOp] {
        var ops: [PathOp] = []
        path.applyWithBlock { elementPointer in
            let element = elementPointer.pointee
            switch element.type {
            case .moveToPoint:
                ops.append(.move(element.points[0]))
            case .addLineToPoint:
                ops.append(.line(element.points[0]))
            case .addQuadCurveToPoint:
                ops.append(.quad(element.points[0], element.points[1]))
            case .addCurveToPoint:
                ops.append(.curve(element.points[0], element.points[1], element.points[2]))
            case .closeSubpath:
                ops.append(.close)
            @unknown default:
                break
            }
        }
        return ops
    }

    private func referenceIsMapSeam(_ a: GeoCoord, _ b: GeoCoord) -> Bool {
        (abs(a.lon) > 179.96 && abs(b.lon) > 179.96 && a.lon * b.lon > 0) ||
        (abs(a.lat) > 89.8 && abs(b.lat) > 89.8)
    }

    private func referenceGeometry(
        _ lines: [[GeoCoord]],
        viewport: MercatorViewport,
        size: CGSize,
        closed: Bool,
        shelf: Bool = false,
        seamFree: Bool = false
    ) -> CGPath {
        let result = CGMutablePath()
        let bounds = CGRect(origin: .zero, size: size).insetBy(dx: -9, dy: -9)
        let circumference = .pi * 2 * viewport.scale
        for line in lines where line.count > 1 {
            let points = line.map { viewport.project(latitude: $0.lat, unwrappedLongitude: $0.lon) }
            var rect = CGRect.null
            for p in points { rect = rect.union(CGRect(x: p.x, y: p.y, width: 0.001, height: 0.001)) }
            guard rect.minY < bounds.maxY && rect.maxY > bounds.minY else { continue }
            if (closed || seamFree), max(rect.width, rect.height) < (shelf ? 2.7 : 0.48) { continue }
            let start = Int(ceil((bounds.minX - rect.maxX) / circumference))
            let end = Int(floor((bounds.maxX - rect.minX) / circumference))
            if end < start { continue }
            for copy in start...end {
                let dx = Double(copy) * circumference
                let path = CGMutablePath()
                var previous = points[0]
                var prevVertex = line[0]
                path.move(to: previous)
                for index in 1..<points.count {
                    let p = points[index]
                    let v = line[index]
                    if seamFree && referenceIsMapSeam(prevVertex, v) {
                        path.move(to: p)
                        previous = p
                        prevVertex = v
                        continue
                    }
                    if index + 1 < points.count && abs(p.x - previous.x) + abs(p.y - previous.y) < (shelf ? 1.7 : 0.55) { continue }
                    path.addLine(to: p)
                    previous = p
                    prevVertex = v
                }
                if closed {
                    path.closeSubpath()
                } else if seamFree, let firstV = line.first, let firstP = points.first, !referenceIsMapSeam(prevVertex, firstV) {
                    path.addLine(to: firstP)
                }
                result.addPath(path, transform: CGAffineTransform(translationX: dx, y: 0))
            }
        }
        return result
    }

    @Test func singlePassLandPathsMatchMultiPassReferenceAcrossLenses() throws {
        let size = CGSize(width: 1280, height: 820)
        let stage = MercatorViewport.Stage.spatial(for: size)
        let viewports = [
            MercatorViewport(size: size, extent: MercatorViewport.Extent(), stage: stage),
            MercatorViewport(
                size: CGSize(width: 960, height: 540),
                extent: MercatorViewport.Extent(destinations: [GeoCoord(-33.87, 151.21), GeoCoord(51.51, -0.13)]),
                stage: nil
            )
        ]

        // Synthetic rings covering continents, antimeridian/polar seams, decimation,
        // reefs below 0.48 pt and between 0.48 and 2.7 pt, wrapped copies, and degenerate rings.
        let continent: [GeoCoord] = [
            GeoCoord(20, 110), GeoCoord(20.05, 110.05), GeoCoord(20.2, 110.2),
            GeoCoord(35, 110), GeoCoord(35, 130), GeoCoord(20, 130)
        ]
        let antimeridianEast: [GeoCoord] = [
            GeoCoord(10, 179.98), GeoCoord(25, 179.99), GeoCoord(25, 175), GeoCoord(10, 175)
        ]
        let antimeridianWest: [GeoCoord] = [
            GeoCoord(10, -179.99), GeoCoord(25, -179.98), GeoCoord(25, -174), GeoCoord(10, -174)
        ]
        let polarSeam: [GeoCoord] = [
            GeoCoord(89.9, 120), GeoCoord(89.95, 145), GeoCoord(72, 145), GeoCoord(72, 120)
        ]
        let tinyReef: [GeoCoord] = [
            GeoCoord(25.0, 150.0), GeoCoord(25.01, 150.0), GeoCoord(25.01, 150.01), GeoCoord(25.0, 150.01)
        ]
        let mediumReef: [GeoCoord] = [
            GeoCoord(25.0, 155.0), GeoCoord(25.25, 155.0), GeoCoord(25.25, 155.25), GeoCoord(25.0, 155.25)
        ]
        let offscreenRing: [GeoCoord] = [
            GeoCoord(-78, 120), GeoCoord(-75, 120), GeoCoord(-75, 130), GeoCoord(-78, 130)
        ]
        let rings: [[GeoCoord]] = [
            [],
            [GeoCoord(30, 120)],
            continent,
            antimeridianEast,
            antimeridianWest,
            polarSeam,
            tinyReef,
            mediumReef,
            offscreenRing
        ]
        let boundaries: [[GeoCoord]] = [
            [],
            [GeoCoord(20, 120)],
            [GeoCoord(22, 115), GeoCoord(22.02, 115.02), GeoCoord(28, 122), GeoCoord(31, 125)],
            tinyReef,
            [GeoCoord(15, 179.98), GeoCoord(20, 179.99)]
        ]

        for viewport in viewports {
            for includeShelf in [true, false] {
                let actual = try viewport.landPaths(for: rings, size: viewport.size, includeShelf: includeShelf)
                let expectedFill = referenceGeometry(rings, viewport: viewport, size: viewport.size, closed: true)
                let expectedCoastline = referenceGeometry(rings, viewport: viewport, size: viewport.size, closed: false, seamFree: true)

                #expect(pathOperations(actual.fill) == pathOperations(expectedFill))
                #expect(pathOperations(actual.coastline) == pathOperations(expectedCoastline))
                if includeShelf {
                    let shelf = try #require(actual.shelf)
                    let expectedShelf = referenceGeometry(rings, viewport: viewport, size: viewport.size, closed: false, shelf: true, seamFree: true)
                    #expect(pathOperations(shelf) == pathOperations(expectedShelf))
                } else {
                    #expect(actual.shelf == nil)
                }
            }

            let actualBoundaries = try viewport.polylinePath(for: boundaries, size: viewport.size)
            let expectedBoundaries = referenceGeometry(boundaries, viewport: viewport, size: viewport.size, closed: false)
            #expect(pathOperations(actualBoundaries) == pathOperations(expectedBoundaries))
        }

        // Verify reef culling and seam-split behavior directly on the standard viewport.
        let standard = viewports[0]
        let tinyPaths = try standard.landPaths(for: [tinyReef], size: standard.size, includeShelf: true)
        #expect(pathOperations(tinyPaths.fill).isEmpty)
        #expect(pathOperations(try #require(tinyPaths.shelf)).isEmpty)
        #expect(pathOperations(tinyPaths.coastline).isEmpty)

        let mediumPaths = try standard.landPaths(for: [mediumReef], size: standard.size, includeShelf: true)
        #expect(!pathOperations(mediumPaths.fill).isEmpty)
        #expect(pathOperations(try #require(mediumPaths.shelf)).isEmpty)
        #expect(!pathOperations(mediumPaths.coastline).isEmpty)

        let seamPaths = try standard.landPaths(for: [antimeridianEast], size: standard.size, includeShelf: true)
        #expect(pathOperations(seamPaths.fill).contains(.close))
        #expect(!pathOperations(seamPaths.coastline).contains(.close))
        #expect(pathOperations(seamPaths.coastline).filter {
            if case .move = $0 { return true }
            return false
        }.count >= 2)
    }

    @Test func landPathsProjectEachVertexOnce() throws {
        let size = CGSize(width: 1280, height: 820)
        let viewport = MercatorViewport(size: size, extent: MercatorViewport.Extent(), stage: .spatial(for: size))
        let rings: [[GeoCoord]] = [
            [GeoCoord(20, 110), GeoCoord(35, 110), GeoCoord(35, 130), GeoCoord(20, 130)],
            [GeoCoord(10, 179.98), GeoCoord(25, 179.99), GeoCoord(25, 175), GeoCoord(10, 175)],
            [GeoCoord(25.0, 155.0), GeoCoord(25.25, 155.0), GeoCoord(25.25, 155.25), GeoCoord(25.0, 155.25)],
            [GeoCoord(30, 120)] // Single-vertex ring is skipped without projecting.
        ]
        let expectedProjections = rings.filter { $0.count > 1 }.reduce(0) { $0 + $1.count }

        for includeShelf in [true, false] {
            var projectionCount = 0
            let paths = try viewport.landPaths(for: rings, size: size, includeShelf: includeShelf) { coord in
                projectionCount += 1
                return viewport.project(latitude: coord.lat, unwrappedLongitude: coord.lon)
            }
            #expect(projectionCount == expectedProjections)
            #expect(!pathOperations(paths.fill).isEmpty)
            #expect(!pathOperations(paths.coastline).isEmpty)
            #expect((paths.shelf != nil) == includeShelf)
        }

        var boundaryProjections = 0
        let boundaryLines: [[GeoCoord]] = [
            [GeoCoord(22, 115), GeoCoord(28, 122), GeoCoord(31, 125)],
            [GeoCoord(10, 100)]
        ]
        let boundaryPath = try viewport.polylinePath(for: boundaryLines, size: size) { coord in
            boundaryProjections += 1
            return viewport.project(latitude: coord.lat, unwrappedLongitude: coord.lon)
        }
        #expect(boundaryProjections == 3)
        #expect(!pathOperations(boundaryPath).isEmpty)
    }
}
