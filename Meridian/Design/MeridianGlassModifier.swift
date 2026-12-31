import AppKit
import SwiftUI

enum GlassTier {
    case spatialSheet, workspaceSheet, floatingPanel, deckCard, popover, pillThumb
}

enum MeridianSurfaceFill {
    static func selectedCard(dark: Bool) -> LinearGradient {
        LinearGradient(
            colors: dark
                ? [Color.white.opacity(0.10), P.sky.opacity(0.12)]
                : [Color.white.opacity(0.86), Color(rgb: 0xECF5FD, opacity: 0.82)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    static func activePill(dark: Bool) -> Color {
        dark ? Color.white.opacity(0.15) : Color.white.opacity(0.88)
    }

    static func iconBadge(dark: Bool) -> Color {
        dark ? Color.white.opacity(0.065) : Color.white.opacity(0.84)
    }
}

private struct MeridianThemeSchemeKey: EnvironmentKey {
    static let defaultValue: ColorScheme? = nil
}

extension EnvironmentValues {
    var meridianThemeScheme: ColorScheme? {
        get { self[MeridianThemeSchemeKey.self] }
        set { self[MeridianThemeSchemeKey.self] = newValue }
    }
}

private struct MeridianPopoverModifier<PopoverContent: View>: ViewModifier {
    @Environment(\.meridianThemeScheme) private var themeScheme
    @Binding var isPresented: Bool
    let attachmentAnchor: PopoverAttachmentAnchor
    let arrowEdge: Edge?
    let preferredScheme: ColorScheme?
    let popoverContent: @MainActor () -> PopoverContent

    func body(content: Content) -> some View {
        let resolvedScheme = preferredScheme ?? themeScheme
        if let arrowEdge {
            content.popover(
                isPresented: $isPresented,
                attachmentAnchor: attachmentAnchor,
                arrowEdge: arrowEdge
            ) {
                popoverContent()
                    .preferredColorScheme(resolvedScheme)
                    .environment(\.meridianThemeScheme, resolvedScheme)
            }
        } else {
            content.popover(
                isPresented: $isPresented,
                attachmentAnchor: attachmentAnchor
            ) {
                popoverContent()
                    .preferredColorScheme(resolvedScheme)
                    .environment(\.meridianThemeScheme, resolvedScheme)
            }
        }
    }
}

struct MeridianGlassModifier: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduce
    let tier: GlassTier
    let cornerRadius: CGFloat

    private var dark: Bool { scheme == .dark }
    private var increasedContrast: Bool { contrast == .increased }
    private var material: Material {
        switch tier {
        case .spatialSheet, .workspaceSheet: .ultraThinMaterial
        case .floatingPanel: .thinMaterial
        case .deckCard: .thinMaterial
        case .popover: .regularMaterial
        case .pillThumb: .thickMaterial
        }
    }
    private var tint: Color {
        switch tier {
        case .spatialSheet:
            dark ? Color(rgb: 0x101622, opacity: 0.78) : Color.white.opacity(0.75)
        case .workspaceSheet:
            dark ? Color(rgb: 0x0F1521, opacity: 0.74) : Color.white.opacity(0.67)
        case .floatingPanel:
            dark ? Color(rgb: 0x121926, opacity: 0.80) : Color.white.opacity(0.80)
        case .deckCard:
            dark ? Color(rgb: 0x151D2B, opacity: 0.72) : Color.white.opacity(0.78)
        case .popover:
            dark ? Color(rgb: 0x111826, opacity: 0.90) : Color.white.opacity(0.90)
        case .pillThumb:
            dark ? Color(rgb: 0x263042, opacity: 0.92) : Color.white.opacity(0.98)
        }
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let rim = LinearGradient(
            colors: [
                .white.opacity(dark ? 0.17 : 0.96),
                .white.opacity(dark ? 0.05 : 0.42),
                .white.opacity(dark ? 0.015 : 0.10)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        let shadowRadius: CGFloat = switch tier {
        case .popover: 26
        case .spatialSheet, .workspaceSheet: 22
        case .pillThumb: 2.5
        case .floatingPanel, .deckCard: 12
        }
        let shadowY: CGFloat = switch tier {
        case .popover: 12
        case .spatialSheet, .workspaceSheet: 9
        case .pillThumb: 1
        case .floatingPanel, .deckCard: 4
        }
        let shadowOpacity: Double = switch tier {
        case .popover: dark ? 0.56 : 0.18
        case .spatialSheet, .workspaceSheet: dark ? 0.46 : 0.13
        case .pillThumb: dark ? 0.24 : 0.06
        case .floatingPanel, .deckCard: dark ? 0.28 : 0.075
        }
        content
            .background {
                Group {
                    if reduce {
                        shape.fill(Color(rgb: dark ? 0x161B24 : 0xFFFFFF))
                    } else {
                        glassSurface(in: shape)
                    }
                }
                .overlay(
                    shape.strokeBorder(
                        increasedContrast ? P.controlBorder : P.hairline,
                        lineWidth: increasedContrast ? 1.1 : (dark ? 0.75 : 0.85)
                    )
                )
                .overlay(shape.strokeBorder(rim, lineWidth: dark ? 0.65 : 0.95))
                .shadow(
                    color: (dark ? Color.black : Color(rgb: 0x122038)).opacity(shadowOpacity),
                    radius: shadowRadius,
                    y: shadowY
                )
                .allowsHitTesting(false)
            }
    }

    @ViewBuilder
    private func glassSurface(in shape: RoundedRectangle) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            if tier == .popover || tier == .spatialSheet || tier == .workspaceSheet || tier == .floatingPanel {
                ZStack {
                    Color.clear.glassEffect(.regular, in: shape)
                    shape.fill(tint)
                }
            } else {
                Color.clear.glassEffect(.regular.tint(tint), in: shape)
                    .opacity(tier == .deckCard ? 0.86 : 0.96)
            }
        } else {
            legacyMaterialSurface(in: shape)
        }
        #else
        legacyMaterialSurface(in: shape)
        #endif
    }

    @ViewBuilder
    private func legacyMaterialSurface(in shape: RoundedRectangle) -> some View {
        ZStack {
            if tier == .popover {
                Vibrancy(material: .popover, blending: .withinWindow).clipShape(shape)
            } else {
                shape.fill(material)
            }
            shape.fill(tint)
        }
    }
}

extension View {
    func meridianGlass(_ tier: GlassTier, cornerRadius: CGFloat = 15) -> some View {
        modifier(MeridianGlassModifier(tier: tier, cornerRadius: cornerRadius))
    }

    func meridianPopover<Content: View>(
        isPresented: Binding<Bool>,
        attachmentAnchor: PopoverAttachmentAnchor = .rect(.bounds),
        arrowEdge: Edge? = nil,
        scheme: ColorScheme? = nil,
        @ViewBuilder content: @escaping @MainActor () -> Content
    ) -> some View {
        modifier(
            MeridianPopoverModifier(
                isPresented: isPresented,
                attachmentAnchor: attachmentAnchor,
                arrowEdge: arrowEdge,
                preferredScheme: scheme,
                popoverContent: content
            )
        )
    }

    func washed(_ tone: Tone, radius: CGFloat = 8) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return self.background(tone.wash, in: shape)
            .overlay(shape.strokeBorder(tone.base.opacity(0.24), lineWidth: 0.7).allowsHitTesting(false))
    }

    func visualBase() -> some View {
        font(.ui()).foregroundStyle(P.inkPrimary).tint(P.sky).buttonStyle(.plain).textFieldStyle(.plain)
    }
}

struct Vibrancy: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blending: NSVisualEffectView.BlendingMode

    func makeNSView(context: Context) -> NSVisualEffectView { NSVisualEffectView() }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
        view.blendingMode = blending
        view.state = .active
    }
}

struct Atmosphere: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduce
    var body: some View {
        let dark = scheme == .dark
        Group {
            if reduce {
                Color(rgb: dark ? 0x0C1018 : 0xE6ECF2)
            } else {
                GeometryReader { bounds in
                    ZStack {
                        Vibrancy(material: .underWindowBackground, blending: .behindWindow)
                        LinearGradient(
                            colors: dark
                                ? [Color(rgb: 0x0A0E15, opacity: 0.97), Color(rgb: 0x0E131D, opacity: 0.98)]
                                : [Color(rgb: 0xEAEEF4, opacity: 0.96), Color(rgb: 0xE2E8F0, opacity: 0.97)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        RadialGradient(
                            colors: [
                                Color(rgb: dark ? 0x2A5885 : 0x7E9FC0, opacity: dark ? 0.09 : 0.08),
                                .clear
                            ],
                            center: .top,
                            startRadius: 0,
                            endRadius: max(bounds.size.width * 0.58, 400)
                        )
                    }
                }
            }
        }.allowsHitTesting(false)
    }
}
