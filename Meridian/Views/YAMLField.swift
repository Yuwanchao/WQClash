import SwiftUI

/// Plain text in both themes. Typographic quotes, autocorrect and substitutions
/// would silently change valid YAML, especially inline proxy definitions.
struct YAMLField: NSViewRepresentable {
    @Binding var text: String

    final class Delegate: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }
        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            text.wrappedValue = editor.string
        }
    }

    func makeCoordinator() -> Delegate { Delegate(text:$text) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.usesPredominantAxisScrolling = true
        guard let editor = scroll.documentView as? NSTextView else { return scroll }
        editor.delegate = context.coordinator
        editor.isRichText = false
        editor.importsGraphics = false
        editor.usesFindBar = true
        editor.allowsUndo = true
        editor.drawsBackground = false
        editor.font = NSFont.monospacedSystemFont(ofSize:12.5,weight:.regular)
        editor.textColor = .labelColor
        editor.textContainerInset = CGSize(width:9,height:11)
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticLinkDetectionEnabled = false
        editor.isAutomaticDataDetectionEnabled = false
        editor.isAutomaticTextCompletionEnabled = false
        editor.setAccessibilityLabel("YAML 配置")
        editor.string = text
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView,context: Context) {
        context.coordinator.text = $text
        if let editor = scroll.documentView as? NSTextView, editor.string != text { editor.string = text }
    }
}
