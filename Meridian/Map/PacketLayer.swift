import AppKit
import SwiftUI
import MeridianCore
import QuartzCore

/// The Canvas draws the transition, click ripple and first frames. Once the
/// path settles, the compositor replays the same projected polyline by arc
/// length. Both renderers share the phase so a handoff never resets the route.
struct PacketLayer: NSViewRepresentable {
    let plot: RoutePlot
    let lens: MapLens
    @Environment(\.colorScheme) private var scheme

    struct Key: Equatable {
        let main: GeoCoord?
        let media: GeoCoord?
        let size: CGSize
        let extent: MercatorViewport.Extent
        let lens: MapLens
        let scheme: ColorScheme
    }

    final class Host: NSView {
        var key: Key?
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Host {
        let host = Host()
        host.wantsLayer = true
        return host
    }

    func updateNSView(_ host: Host,context: Context) {
        let key = Key(main:plot.flying ? plot.active?.node.location : nil, media:plot.secondary?.node.location,
                      size:plot.viewport.size,extent:plot.extent,lens:lens,scheme:scheme)
        guard let parent = host.layer, host.key != key else { return }
        host.key = key
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        parent.sublayers?.forEach { $0.removeFromSuperlayer() }
        let now = Date.timeIntervalSinceReferenceDate
        let epoch = parent.convertTime(CACurrentMediaTime(),from:nil)
        func color(_ value: Color) -> CGColor {
            let rgb = value.resolve(in:context.environment)
            return NSColor(srgbRed:CGFloat(rgb.red),green:CGFloat(rgb.green),blue:CGFloat(rgb.blue),alpha:1).cgColor
        }
        func draw(_ flight: FlightPath, count: Int, period: Double, radius: CGFloat) {
            let shades = (count == 2 ? [P.wisteria] : [P.jade, P.sky, P.coral]).map(color)
            for i in 0..<count {
                let dot = CALayer()
                let side = (radius+0.68)*2
                dot.bounds = CGRect(x:0,y:0,width:side,height:side)
                dot.cornerRadius = side/2
                dot.backgroundColor = NSColor.white.cgColor
                dot.borderColor = shades.first
                dot.borderWidth = 1.35
                dot.shadowRadius = 1.65
                dot.shadowOpacity = 0.55
                dot.shadowOffset = .zero
                dot.shadowColor = shades.first
                dot.shadowPath = CGPath(ellipseIn:dot.bounds.insetBy(dx:-1,dy:-1),transform:nil)
                dot.contentsScale = max(2,context.environment.displayScale)
                parent.addSublayer(dot)
                let motion = CAKeyframeAnimation(keyPath:"position")
                motion.path = flight.path.cgPath
                motion.calculationMode = .paced
                motion.duration = period
                var components: [CAAnimation] = [motion]
                if shades.count > 1 {
                    for property in ["borderColor","shadowColor"] {
                        let colors = CAKeyframeAnimation(keyPath:property)
                        colors.calculationMode = .discrete
                        colors.values = shades + shades.suffix(1)
                        colors.keyTimes = [0,0.35,0.65,1]
                        colors.duration = period
                        components.append(colors)
                    }
                }
                let group = CAAnimationGroup()
                group.animations = components
                group.duration = period
                group.repeatCount = .infinity
                group.preferredFrameRateRange = CAFrameRateRange(minimum:30,maximum:60,preferred:60)
                group.beginTime = epoch
                group.timeOffset = (now + Double(i)*period/Double(count)).truncatingRemainder(dividingBy:period)
                dot.add(group,forKey:"flight")
            }
        }
        if let primary = plot.active, plot.flying { draw(primary,count:3,period:5.1,radius:3.2) }
        if let media = plot.secondary { draw(media,count:2,period:3.6,radius:2.1) }
        if lens == .rtt {
            let ring = CAShapeLayer()
            ring.fillColor = nil
            ring.lineWidth = 1.2
            ring.strokeColor = color(P.sky)
            func circle(_ radius: CGFloat) -> CGPath {
                CGPath(ellipseIn:.init(x:plot.origin.x-radius,y:plot.origin.y-radius,width:2*radius,height:2*radius),transform:nil)
            }
            let size = CABasicAnimation(keyPath:"path")
            size.fromValue = circle(12)
            size.toValue = circle(12+plot.viewport.scale*1.8)
            size.duration = 4
            let fade = CABasicAnimation(keyPath:"opacity")
            fade.fromValue = 0.65
            fade.toValue = 0
            fade.duration = 4
            let sweep = CAAnimationGroup()
            sweep.animations = [size,fade]
            sweep.duration = 4
            sweep.repeatCount = .infinity
            sweep.beginTime = epoch
            sweep.timeOffset = now.truncatingRemainder(dividingBy:4)
            sweep.preferredFrameRateRange = CAFrameRateRange(minimum:30,maximum:60,preferred:60)
            parent.addSublayer(ring)
            ring.add(sweep,forKey:"latency")
        }
    }
}
