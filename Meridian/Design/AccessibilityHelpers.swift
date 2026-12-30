import SwiftUI

extension View {
    /// Semantic accessibility metadata for icon-only buttons so VoiceOver speaks
    /// localized copy instead of raw SF Symbol names while keeping hover tooltips aligned.
    func meridianIconButtonAccessibility(
        label: String,
        help: String? = nil,
        value: String? = nil,
        hint: String? = nil
    ) -> some View {
        self
            .accessibilityLabel(label)
            .optionalAccessibilityValue(value)
            .optionalAccessibilityHint(hint)
            .optionalHelp(help)
    }

    /// Semantic selection state for filter pills and segmented filter controls.
    func meridianSelectableFilter(
        selected: Bool,
        label: String? = nil,
        hint: String? = nil
    ) -> some View {
        self
            .optionalAccessibilityLabel(label)
            .optionalAccessibilityHint(hint)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// Semantic composite trigger for interactive cards, badges, and capsules that combine
    /// multiple child views into a single VoiceOver summary, optional value, and action hint.
    func meridianCompositeTrigger(
        label: String,
        value: String? = nil,
        hint: String,
        help: String? = nil
    ) -> some View {
        self
            .accessibilityElement(children: .combine)
            .accessibilityLabel(label)
            .optionalAccessibilityValue(value)
            .accessibilityHint(hint)
            .optionalHelp(help)
    }
}

private extension View {
    @ViewBuilder
    func optionalAccessibilityLabel(_ label: String?) -> some View {
        if let label, !label.isEmpty {
            self.accessibilityLabel(label)
        } else {
            self
        }
    }

    @ViewBuilder
    func optionalAccessibilityValue(_ value: String?) -> some View {
        if let value, !value.isEmpty {
            self.accessibilityValue(value)
        } else {
            self
        }
    }

    @ViewBuilder
    func optionalAccessibilityHint(_ hint: String?) -> some View {
        if let hint, !hint.isEmpty {
            self.accessibilityHint(hint)
        } else {
            self
        }
    }

    @ViewBuilder
    func optionalHelp(_ help: String?) -> some View {
        if let help, !help.isEmpty {
            self.help(help)
        } else {
            self
        }
    }
}
