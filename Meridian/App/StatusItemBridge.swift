import AppKit
import Observation
import SwiftUI

/// Keep SwiftUI's MenuBarExtra and its presentation wherever the system
/// supplies a click action. An unbound status button uses the same content
/// in a floating AppKit panel anchored to the actual status item.
@MainActor final class StatusItemBridge: NSObject, NSWindowDelegate {
    private final class QuickPanel: NSPanel {
        var onCancel: (() -> Void)?
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }
        override func cancelOperation(_ sender: Any?) { onCancel?() }
        override func keyDown(with event: NSEvent) {
            if event.keyCode == 53 { cancelOperation(nil) }
            else { super.keyDown(with:event) }
        }
    }
    private weak var store: AppStore?
    private weak var indicator: NSStatusBarButton?
    private var panel: QuickPanel?
    private var anchorTopY: CGFloat = 0
    private var observationTicket = 0

    func connect(_ store: AppStore) {
        self.store = store
        for window in NSApp.windows {
            guard let content = window.contentView, let button = statusButton(in:content) else { continue }
            if indicator !== button {
                indicator = button
                observationTicket &+= 1
                updateIndicator(ticket: observationTicket)
            }
            guard button.action == nil, button.menu == nil else { continue }
            button.target = self
            button.action = #selector(show(_:))
        }
    }

    // MenuBarExtra can discard SwiftUI's help text when it extracts an image.
    private func updateIndicator(ticket: Int) {
        guard observationTicket == ticket, let store, let indicator else { return }
        let label = withObservationTracking {
            if let reason = store.proxyWarning { return "WQClash · " + reason.title }
            return "WQClash · " + store.accessLabel
        } onChange: { [weak self] in
            Task { @MainActor in self?.updateIndicator(ticket: ticket) }
        }
        indicator.toolTip = label
        indicator.setAccessibilityLabel(label)
    }

    private func statusButton(in view: NSView) -> NSStatusBarButton? {
        if let button = view as? NSStatusBarButton { return button }
        for child in view.subviews {
            if let button = statusButton(in:child) { return button }
        }
        return nil
    }

    @objc private func show(_ button: NSStatusBarButton) {
        if panel != nil { dismiss(); return }
        guard let store, let anchor = button.window,
              let screen = anchor.screen ?? NSScreen.main else { return }
        let host = NSHostingView(rootView: MenuExtra(
            store: store,
            onClose: { [weak self] in self?.dismiss() },
            onHeightChange: { [weak self] newHeight in self?.resizePanel(to: newHeight) }
        )
        .fixedSize(horizontal:false,vertical:true)
        .clipShape(RoundedRectangle(cornerRadius:17,style:.continuous))
        .preferredColorScheme(store.theme.scheme))
        host.sizingOptions = []
        let height = max(100,host.fittingSize.height)
        let status = anchor.convertToScreen(button.convert(button.bounds,to:nil))
        let frame = screen.visibleFrame
        let x = max(frame.minX+6,min(status.midX-156,frame.maxX-318))
        let topY = min(status.minY-6,frame.maxY-4)
        anchorTopY = topY
        let y = max(frame.minY+6, topY - height)
        let floating = QuickPanel(contentRect:.init(x:x,y:y,width:312,height:height),
                                  styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        floating.onCancel = { [weak self] in self?.dismiss() }
        floating.identifier = .init("meridian-menu")
        floating.isOpaque = false
        floating.backgroundColor = .clear
        floating.hasShadow = true
        floating.level = .popUpMenu
        floating.hidesOnDeactivate = false
        floating.collectionBehavior = [.moveToActiveSpace,.fullScreenAuxiliary]
        floating.isReleasedWhenClosed = false
        floating.contentView = host
        floating.delegate = self
        panel = floating
        floating.makeKeyAndOrderFront(nil)
    }

    private func resizePanel(to rawHeight: CGFloat) {
        guard let panel, rawHeight >= 100 else { return }
        let height = ceil(rawHeight)
        guard abs(panel.frame.height - height) > 1 else { return }
        let minY = (panel.screen ?? NSScreen.main)?.visibleFrame.minY ?? 0
        let nextY = max(minY + 6, anchorTopY - height)
        panel.setFrame(NSRect(x: panel.frame.origin.x, y: nextY, width: 312, height: height), display: true)
    }

    func windowDidResignKey(_ notification: Notification) {
        if let sender = notification.object as? NSPanel, sender === panel { dismiss() }
    }

    private func dismiss() {
        panel?.onCancel = nil
        panel?.delegate = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }
}
