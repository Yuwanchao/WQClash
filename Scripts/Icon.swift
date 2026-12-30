import AppKit

// Draw the same meridian, route and pair of beacons used in the window mark.
let target = URL(fileURLWithPath: CommandLine.arguments[1])
func color(_ hex: Int, _ alpha: Double = 1) -> NSColor {
    NSColor(srgbRed: Double((hex>>16)&255)/255, green: Double((hex>>8)&255)/255, blue: Double(hex&255)/255, alpha: alpha)
}

for side in [16, 32, 128, 256, 512] {
    for multiplier in [1, 2] {
        let pixels = side * multiplier
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let ctx = NSGraphicsContext(bitmapImageRep: rep)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        let cg = ctx.cgContext
        let scale = Double(pixels)/1024
        cg.scaleBy(x: scale, y: scale)
        let bounds = NSRect(x: 100, y: 100, width: 824, height: 824)
        let plate = NSBezierPath(roundedRect: bounds, xRadius: 194, yRadius: 194)
        cg.saveGState()
        cg.setShadow(offset: .init(width: 0, height: -15), blur: 32, color: color(0x152539,0.28).cgColor)
        color(0xD6E2E8).setFill()
        plate.fill()
        cg.restoreGState()
        NSGradient(colors: [color(0xE8F4FA),color(0xC2D9E9),color(0xDFDCEC),color(0xF9DFD3)])!.draw(in: plate,angle:-28)
        color(0xFFFFFF,0.72).setStroke()
        plate.lineWidth = 6
        plate.stroke()
        let disc = NSBezierPath(ovalIn: .init(x: 215, y: 215, width: 594, height: 594))
        cg.saveGState()
        cg.setShadow(offset: .init(width: 0,height: -10), blur: 25, color: color(0x243D5A,0.28).cgColor)
        color(0xFAFAFA).setFill()
        disc.fill()
        cg.restoreGState()
        NSGradient(colors: [color(0xFFFFFF),color(0xD5E8F2)])!.draw(in: disc,angle:-90)
        color(0x537DA5).setStroke()
        disc.lineWidth = side <= 32 ? 48 : 34
        disc.stroke()
        if side > 32 {
            for i in 0..<36 {
                let angle = Double(i) * Double.pi / 18.0
                let len = i % 3 == 0 ? 26.0 : 12.0
                let tick = NSBezierPath()
                tick.move(to: .init(x: 512 + 260*cos(angle),y: 512 + 260*sin(angle)))
                tick.line(to: .init(x: 512+(260-len)*cos(angle),y: 512+(260-len)*sin(angle)))
                tick.lineWidth = i % 3 == 0 ? 5 : 3
                color(0x6689A6,0.58).setStroke()
                tick.stroke()
            }
        }
        let arc = NSBezierPath()
        arc.move(to: .init(x: 284, y: 414))
        arc.curve(to: .init(x: 740, y: 601),controlPoint1: .init(x: 380, y: 603), controlPoint2: .init(x: 578,y: 657))
        arc.lineCapStyle = .round
        arc.lineWidth = side <= 32 ? 66 : 43
        color(0xD88260).setStroke()
        arc.stroke()
        for (x,y,tint) in [(284.0,414.0,0x4D977B),(740.0,601.0,0xD87952)] {
            let r = side <= 32 ? 80.0 : 58.0
            let dot = NSBezierPath(ovalIn: .init(x:x-r,y:y-r,width:r*2,height:r*2))
            color(0xFFFFFF).setStroke()
            dot.lineWidth = 22
            dot.stroke()
            color(tint).setFill()
            dot.fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        let suffix = multiplier == 2 ? "@2x" : ""
        let name = "icon_\(side)x\(side)\(suffix).png"
        try rep.representation(using: .png, properties: [:])!.write(to: target.appendingPathComponent(name))
    }
}
