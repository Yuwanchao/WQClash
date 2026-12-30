import SwiftUI
import AppKit
import QuartzCore
import MeridianCore

/// Render each incoming Canvas sample once, then let the compositor fade
/// between frames. Pointer inspection uses the original Canvas directly.
struct ChartBacking<Graph: View>: NSViewRepresentable {
    let graph: Graph
    let size: CGSize
    let sample: RatePoint?
    let window: Int
    let ceiling: Double
    let idle: Bool
    let animated: Bool

    struct Key: Equatable {
        let size: CGSize
        let scale: CGFloat
        let scheme: ColorScheme
        let last: RatePoint?
        let window: Int
        let ceiling: Double
        let idle: Bool
    }
    final class Host: NSView {
        var key: Key?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Host {
        let view = Host()
        view.wantsLayer = true
        view.layerContentsRedrawPolicy = .never
        return view
    }

    func updateNSView(_ view: Host, context: Context) {
        let key = Key(size:size,scale:context.environment.displayScale,scheme:context.environment.colorScheme,
                      last:sample,window:window,ceiling:ceiling,idle:idle)
        guard view.key != key, size.width > 1, size.height > 1, let layer = view.layer else { return }
        if view.window != nil, view.window?.occlusionState.contains(.visible) == false, view.key != nil {
            return
        }
        if let old = view.key, old.idle && key.idle,
           old.size == key.size, old.scale == key.scale,
           old.scheme == key.scheme, old.window == key.window, old.ceiling == key.ceiling {
            view.key = key
            return
        }
        let appearance = NSAppearance(named: key.scheme == .dark ? .darkAqua : .aqua)
        var rendered: CGImage?
        let renderBlock = {
            let renderer = ImageRenderer(content:graph.frame(width:size.width,height:size.height)
                .environment(\.colorScheme,key.scheme)
                .environment(\.displayScale,key.scale))
            renderer.scale = key.scale
            rendered = renderer.cgImage
        }
        if let appearance {
            appearance.performAsCurrentDrawingAppearance(renderBlock)
        } else {
            renderBlock()
        }
        guard let image = rendered else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if animated, let old = view.key, old.size == key.size, old.window == window,
           old.scheme == key.scheme, old.last != nil, sample != nil, !(old.idle && key.idle) {
            let transition = CATransition()
            transition.type = .fade
            transition.timingFunction = CAMediaTimingFunction(name:.easeOut)
            transition.duration = 0.24
            transition.preferredFrameRateRange = .init(minimum:30,maximum:60,preferred:60)
            layer.add(transition,forKey:"rate")
        }
        layer.contentsScale = key.scale
        layer.contents = image
        view.key = key
    }
}
