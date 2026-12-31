import SwiftUI

enum SlidingPillStyle {
    case navigation, lens, quiet
}

struct SlidingPill<Item: Hashable>: View {
    let items: [Item]
    var selected: Item
    var label: (Item) -> String
    var height: CGFloat = 34
    var itemWidth: CGFloat = 47
    var lens = false
    var style: SlidingPillStyle? = nil
    var onSelect: (Item) -> Void
    @FocusState private var focus: Item?
    @State private var hovered: Item?
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.colorScheme) private var scheme

    private var resolvedStyle: SlidingPillStyle {
        if let style { return style }
        return lens ? .lens : .navigation
    }

    var body: some View {
        let mode = resolvedStyle
        let gutter: CGFloat = height <= 30 ? 2 : 3
        let thumbHeight = height - gutter * 2
        let dark = scheme == .dark
        let selectedIndex = items.firstIndex(of: selected)

        ZStack(alignment: .leading) {
            if let idx = selectedIndex {
                Group {
                    if mode == .quiet {
                        Capsule()
                            .fill(MeridianSurfaceFill.activePill(dark: dark))
                            .overlay(Capsule().strokeBorder(P.hairline, lineWidth: 0.6))
                            .shadow(color: .black.opacity(dark ? 0.22 : 0.06), radius: 2.5, y: 1)
                    } else {
                        Color.clear
                            .meridianGlass(.pillThumb, cornerRadius: thumbHeight / 2)
                    }
                }
                .frame(width: itemWidth, height: thumbHeight)
                .offset(x: CGFloat(idx) * itemWidth)
                .animation(reduce ? nil : .spring(response: 0.24, dampingFraction: 0.86), value: idx)
                .allowsHitTesting(false)
            }

            HStack(spacing: 0) {
                ForEach(items, id: \.self) { item in
                    let isSelected = selected == item
                    let isHovered = hovered == item && !isSelected
                    Button {
                        onSelect(item)
                    } label: {
                        Text(label(item))
                            .font(.ui(mode == .lens || height <= 30 ? 11.8 : 12.5, isSelected ? .semibold : .medium))
                            .lineLimit(1)
                            .foregroundStyle(isSelected ? P.inkPrimary : (isHovered ? P.inkPrimary : P.inkSecondary))
                            .frame(width: itemWidth, height: thumbHeight)
                            .background {
                                if isHovered {
                                    Capsule().fill(P.recessed.opacity(0.65))
                                }
                            }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(SoftPress())
                    .focused($focus, equals: item)
                    .focusEffectDisabled()
                    .onHover { enter in
                        if enter { hovered = item }
                        else if hovered == item { hovered = nil }
                    }
                    .meridianFocusRing(Capsule(), active: focus == item)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
        .padding(gutter)
        .frame(height: height)
        .background {
            switch mode {
            case .lens, .navigation:
                Color.clear.meridianGlass(.floatingPanel, cornerRadius: height / 2)
            case .quiet:
                Capsule()
                    .fill(P.recessed.opacity(dark ? 0.78 : 0.72))
                    .overlay(Capsule().strokeBorder(P.hairline.opacity(0.8), lineWidth: 0.6))
            }
        }
    }
}

struct SoftPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.68 : 1)
    }
}

struct ToggleCapsule: View {
    let enabled: Bool
    var title: String = "代理"
    var action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if !title.isEmpty {
                    Text(title)
                        .foregroundStyle(enabled ? P.inkPrimary : P.inkSecondary)
                        .font(.ui(12, enabled ? .semibold : .medium))
                }
                Capsule().fill(enabled ? P.jade : P.controlBorder)
                    .frame(width: 32, height: 18)
                    .overlay(alignment: enabled ? .trailing : .leading) {
                        Circle().fill(.white).frame(width: 14, height: 14)
                            .shadow(color: .black.opacity(0.20), radius: 1.5, y: 1).padding(2)
                    }
                    .animation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.82), value: enabled)
            }
            .padding(.leading, title.isEmpty ? 0 : 11).padding(.trailing, title.isEmpty ? 0 : 6)
            .frame(height: title.isEmpty ? 20 : 30)
            .background {
                if !title.isEmpty {
                    Color.clear.meridianGlass(.floatingPanel, cornerRadius: 15)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(SoftPress())
        .focusEffectDisabled()
        .accessibilityLabel(title.isEmpty ? "代理" : title)
        .accessibilityValue(enabled ? "已开启" : "已关闭")
        .accessibilityAddTraits(.isToggle)
    }
}

struct TinyBadge: View {
    let tone: Tone
    var symbol: String? = nil
    var text: String? = nil
    var size: CGFloat = 22
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
        ZStack {
            shape.fill(P.recessed)
                .overlay(shape.strokeBorder(P.hairline, lineWidth: 0.7))
            if let symbol { Image(systemName: symbol).font(.system(size: size * 0.46, weight: .semibold)) }
            if let text { Text(text).font(.ui(size * 0.46, .semibold)) }
        }.foregroundStyle(tone.ink).frame(width: size, height: size).accessibilityHidden(true)
    }
}

struct GhostRow: View {
    let title: String
    var icon: String? = nil
    var trailing: String? = nil
    var selected: Bool = false
    var destructive: Bool = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon { Image(systemName: icon).frame(width: 15) }
                Text(title).font(.ui(12.5, .medium)).lineLimit(1)
                Spacer(minLength: 6)
                if let trailing {
                    Text(trailing)
                        .font(.telemetry(11.5))
                        .foregroundStyle(destructive ? P.roseInk : selected ? P.skyInk : P.inkSecondary)
                }
                else if selected { Image(systemName: "checkmark").font(.ui(11, .semibold)) }
            }
            .padding(.horizontal, 10).frame(height: 31)
            .foregroundStyle(destructive ? P.roseInk : selected ? P.skyInk : P.inkPrimary)
            .background(selected ? P.skyWash : (hovered ? P.recessed : .clear),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .focusable(false)
        .focusEffectDisabled()
        .onHover { hovered = $0 }
        .accessibilityLabel(trailing.map { title + "，" + $0 } ?? title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct OutlineAction: ButtonStyle {
    var tone: Tone = .sky
    var filled = false
    var height: CGFloat = 30
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    func makeBody(configuration: Configuration) -> some View {
        let dark = scheme == .dark
        let alertTone = (tone == .coral || tone == .rose)
        return configuration.label
            .font(.ui(12, filled ? .semibold : .medium)).lineLimit(1)
            .foregroundStyle(filled ? .white : (alertTone ? tone.ink : P.inkPrimary))
            .padding(.horizontal, 12.5).frame(height: height)
            .background {
                if filled {
                    Capsule().fill(P.smartPickGradient)
                        .overlay(
                            Capsule().strokeBorder(.white.opacity(dark ? 0.18 : 0.14), lineWidth: 0.65)
                        )
                        .shadow(color: .black.opacity(dark ? 0.28 : 0.13), radius: 3.5, y: 1.5)
                } else if alertTone {
                    Capsule().fill(tone.wash.opacity(0.65))
                        .overlay(Capsule().strokeBorder(tone.base, lineWidth: 1))
                } else {
                    Capsule()
                        .fill(dark ? Color.white.opacity(0.065) : Color.white.opacity(0.86))
                        .overlay(Capsule().strokeBorder(P.controlBorder, lineWidth: 1))
                }
            }
            .contentShape(Capsule())
            .opacity(enabled ? (configuration.isPressed ? 0.72 : 1) : 0.48)
    }
}

struct Hairline: View {
    var body: some View { Rectangle().fill(P.hairline).frame(height: 0.7) }
}

struct FixedMetricSlot: ViewModifier {
    let width: CGFloat
    var alignment: Alignment = .trailing

    func body(content: Content) -> some View {
        content
            .lineLimit(1)
            .frame(width: width, alignment: alignment)
            .transaction { $0.animation = nil }
    }
}

extension View {
    func fixedMetricSlot(width: CGFloat, alignment: Alignment = .trailing) -> some View {
        modifier(FixedMetricSlot(width: width, alignment: alignment))
    }

    func meridianFocusRing<S: InsettableShape>(_ shape: S, active: Bool, lineWidth: CGFloat = 1.75) -> some View {
        overlay {
            if active {
                shape
                    .strokeBorder(P.focusRing, lineWidth: lineWidth)
                    .allowsHitTesting(false)
            }
        }
    }
}

struct Tag: View {
    let title: String
    let tone: Tone
    var body: some View {
        Text(title).font(.ui(11.5, .medium)).foregroundStyle(tone.ink).lineLimit(1)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(tone.soft, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

struct EmptyState: View {
    let icon: String
    let title: String
    var detail: String = ""
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 23, weight: .light)).foregroundStyle(P.sky)
            Text(title).font(.ui(13, .medium))
            if !detail.isEmpty {
                Text(detail).font(.ui()).foregroundStyle(P.inkSecondary).multilineTextAlignment(.center)
            }
        }.padding(12).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
