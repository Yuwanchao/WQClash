import CoreGraphics
import Foundation

public enum TrafficCurve {
    public static func ceiling(_ peak: Double, demo: Bool) -> Double {
        let floorValue = demo ? 30.0 * 1048576 : 64.0 * 1024
        guard peak.isFinite, peak > floorValue else { return floorValue }
        let unit: Double = peak >= 1073741824 ? 1073741824 : (peak >= 1048576 ? 1048576 : 1024)
        let scaled = peak / unit
        let decade = pow(10.0, floor(log10(max(scaled, 1))))
        let step = max(0.5, decade / 2)
        return max(floorValue, ceil(scaled / step) * step * unit)
    }

    public struct Segment: Sendable {
        public let start, control1, control2, end: CGPoint
    }

    /// Fritsch–Carlson monotone cubic Hermite interpolation. The horizontal
    /// distances are actual sample intervals, including missing samples.
    public static func segments(_ points: [CGPoint]) -> [Segment] {
        var samples = [CGPoint]()
        for p in points where p.x.isFinite && p.y.isFinite {
            if let last = samples.last, p.x <= last.x {
                if p.x == last.x { samples[samples.count - 1] = p }
                continue
            }
            samples.append(p)
        }
        guard samples.count > 1 else { return [] }
        let slopes = zip(samples, samples.dropFirst()).map { a,b in (b.y-a.y)/(b.x-a.x) }
        var tangent = [slopes[0]]
        for i in 1..<slopes.count {
            let a = slopes[i-1], b = slopes[i]
            tangent.append(a*b > 0 ? (a+b)/2 : 0)
        }
        tangent.append(slopes[slopes.count-1])
        for i in slopes.indices {
            let slope = slopes[i]
            if slope == 0 {
                tangent[i] = 0
                tangent[i+1] = 0
                continue
            }
            let norm = hypot(tangent[i]/slope, tangent[i+1]/slope)
            if norm > 3 {
                tangent[i] *= 3 / norm
                tangent[i+1] *= 3 / norm
            }
        }
        return slopes.indices.map { i in
            let a = samples[i], b = samples[i+1], dx = (b.x-a.x)/3
            return Segment(start:a,control1:.init(x:a.x+dx,y:a.y+dx*tangent[i]),
                           control2:.init(x:b.x-dx,y:b.y-dx*tangent[i+1]),end:b)
        }
    }
}
