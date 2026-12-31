import SwiftUI
import AppKit

enum MeridianPalette {
    static func adaptive(
        light: NSColor,
        dark: NSColor,
        lightHighContrast: NSColor? = nil,
        darkHighContrast: NSColor? = nil
    ) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            switch appearance.bestMatch(from: [
                .accessibilityHighContrastDarkAqua,
                .accessibilityHighContrastAqua,
                .darkAqua,
                .aqua
            ]) {
            case .accessibilityHighContrastDarkAqua:
                darkHighContrast ?? dark
            case .accessibilityHighContrastAqua:
                lightHighContrast ?? light
            case .darkAqua:
                dark
            default:
                light
            }
        })
    }

    static func hex(_ value: UInt32, alpha: CGFloat = 1.0) -> NSColor {
        NSColor(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255.0,
            green: CGFloat((value >> 8) & 0xFF) / 255.0,
            blue: CGFloat(value & 0xFF) / 255.0,
            alpha: alpha
        )
    }

    // Ink & Structural Hairlines
    static let inkPrimary = adaptive(
        light: hex(0x11151C),
        dark: hex(0xF4F6FA),
        lightHighContrast: hex(0x000000),
        darkHighContrast: hex(0xFFFFFF)
    )
    static let inkSecondary = adaptive(
        light: hex(0x141A24, alpha: 0.76),
        dark: hex(0xEEF2F7, alpha: 0.78),
        lightHighContrast: hex(0x11151C, alpha: 0.90),
        darkHighContrast: hex(0xF4F6FA, alpha: 0.92)
    )
    static let inkTertiary = adaptive(
        light: hex(0x141A24, alpha: 0.64),
        dark: hex(0xEEF2F7, alpha: 0.62),
        lightHighContrast: hex(0x11151C, alpha: 0.80),
        darkHighContrast: hex(0xF4F6FA, alpha: 0.82)
    )
    static let hairline = adaptive(
        light: hex(0x0F172A, alpha: 0.088),
        dark: hex(0xFFFFFF, alpha: 0.095),
        lightHighContrast: hex(0x0F172A, alpha: 0.28),
        darkHighContrast: hex(0xFFFFFF, alpha: 0.28)
    )
    static let borderStrong = adaptive(
        light: hex(0x0F172A, alpha: 0.15),
        dark: hex(0xFFFFFF, alpha: 0.16),
        lightHighContrast: hex(0x0F172A, alpha: 0.48),
        darkHighContrast: hex(0xFFFFFF, alpha: 0.46)
    )
    static let controlBorder = adaptive(
        light: hex(0x0F172A, alpha: 0.50),
        dark: hex(0xFFFFFF, alpha: 0.42),
        lightHighContrast: hex(0x0F172A, alpha: 0.72),
        darkHighContrast: hex(0xFFFFFF, alpha: 0.66)
    )
    static let focusRing = adaptive(
        light: hex(0x245F94),
        dark: hex(0x74B2EB),
        lightHighContrast: hex(0x163F66),
        darkHighContrast: hex(0x9CC7F0)
    )
    static let recessed = adaptive(
        light: hex(0x0F172A, alpha: 0.044),
        dark: hex(0xFFFFFF, alpha: 0.062),
        lightHighContrast: hex(0x0F172A, alpha: 0.08),
        darkHighContrast: hex(0xFFFFFF, alpha: 0.10)
    )

    // Architectural Marine & Signal Pigments
    static let sky      = adaptive(light: hex(0x2E6A9E), dark: hex(0x6AA3D8))
    static let skyInk   = adaptive(light: hex(0x1D4B75), dark: hex(0x9CC7F0))
    static let skyWash  = adaptive(light: hex(0x2E6A9E, alpha: 0.095), dark: hex(0x6AA3D8, alpha: 0.15))
    static let skySoft  = adaptive(light: hex(0x2E6A9E, alpha: 0.145), dark: hex(0x6AA3D8, alpha: 0.21))

    static let jade     = adaptive(light: hex(0x2B8464), dark: hex(0x58B690))
    static let jadeInk  = adaptive(light: hex(0x1D6349), dark: hex(0x8CD6B7))
    static let jadeWash = adaptive(light: hex(0x2B8464, alpha: 0.095), dark: hex(0x58B690, alpha: 0.15))
    static let jadeSoft = adaptive(light: hex(0x2B8464, alpha: 0.145), dark: hex(0x58B690, alpha: 0.21))

    static let coral     = adaptive(light: hex(0xC26B4A), dark: hex(0xDE8B6B))
    static let coralInk  = adaptive(light: hex(0x944B30), dark: hex(0xF0B39A))
    static let coralWash = adaptive(light: hex(0xC26B4A, alpha: 0.105), dark: hex(0xDE8B6B, alpha: 0.15))
    static let coralSoft = adaptive(light: hex(0xC26B4A, alpha: 0.155), dark: hex(0xDE8B6B, alpha: 0.21))

    static let wisteria     = adaptive(light: hex(0x58628A), dark: hex(0x8E98C4))
    static let wisteriaInk  = adaptive(light: hex(0x3D4669), dark: hex(0xBAC2E8))
    static let wisteriaWash = adaptive(light: hex(0x58628A, alpha: 0.095), dark: hex(0x8E98C4, alpha: 0.15))
    static let wisteriaSoft = adaptive(light: hex(0x58628A, alpha: 0.145), dark: hex(0x8E98C4, alpha: 0.21))

    static let rose     = adaptive(light: hex(0xB65A6A), dark: hex(0xD07D8B))
    static let roseInk  = adaptive(light: hex(0x8B3C4A), dark: hex(0xE8A8B3))
    static let roseSoft = adaptive(light: hex(0xB65A6A, alpha: 0.15), dark: hex(0xD07D8B, alpha: 0.21))

    static let teal     = adaptive(light: hex(0x3A7A8C), dark: hex(0x66A4B5))
    static let tealInk  = adaptive(light: hex(0x265A69), dark: hex(0x95CAD9))
    static let tealSoft = adaptive(light: hex(0x3A7A8C, alpha: 0.145), dark: hex(0x66A4B5, alpha: 0.21))

    // Primary Action Fill (Obsidian Slate in Daylight, Luminous Sapphire in Midnight)
    static let primaryFillTop    = adaptive(light: hex(0x25364D), dark: hex(0x3672AC))
    static let primaryFillBottom = adaptive(light: hex(0x162131), dark: hex(0x24507D))
    static let smartPickGradient = LinearGradient(
        colors: [primaryFillTop, primaryFillBottom],
        startPoint: .top,
        endPoint: .bottom
    )
    static let dockActiveGradient = LinearGradient(
        colors: [
            adaptive(light: hex(0x2C5584), dark: hex(0x346FA8)),
            adaptive(light: hex(0x1B3658), dark: hex(0x214872))
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}


typealias P = MeridianPalette

extension Color {
    init(rgb: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255,
                  blue: Double(rgb & 255) / 255, opacity: opacity)
    }
}

enum Tone: String, CaseIterable, Sendable {
    case sky, jade, coral, wisteria, rose, teal

    var base: Color {
        switch self {
        case .sky: P.sky
        case .jade: P.jade
        case .coral: P.coral
        case .wisteria: P.wisteria
        case .rose: P.rose
        case .teal: P.teal
        }
    }
    var ink: Color {
        switch self {
        case .sky: P.skyInk
        case .jade: P.jadeInk
        case .coral: P.coralInk
        case .wisteria: P.wisteriaInk
        case .rose: P.roseInk
        case .teal: P.tealInk
        }
    }
    var soft: Color {
        switch self {
        case .sky: P.skySoft
        case .jade: P.jadeSoft
        case .coral: P.coralSoft
        case .wisteria: P.wisteriaSoft
        case .rose: P.roseSoft
        case .teal: P.tealSoft
        }
    }
    var wash: Color {
        switch self {
        case .sky: P.skyWash
        case .jade: P.jadeWash
        case .coral: P.coralWash
        case .wisteria: P.wisteriaWash
        case .rose, .teal: soft.opacity(0.78)
        }
    }
}

extension Font {
    static func ui(_ size: CGFloat = 12, _ weight: Weight = .regular) -> Font {
        .system(size: size, weight: weight).monospacedDigit()
    }
    static func telemetry(_ size: CGFloat = 12, _ weight: Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .default).monospacedDigit()
    }
}

enum TelemetryLayout {
    static let chartAxisGutter: CGFloat = 50
    static let slotHysteresisInterval: TimeInterval = 4.5
    static let latencyPillWidth: CGFloat = 78
    static let compactLatencyPillWidth: CGFloat = 70
    static let boardingPassLatencyWidth: CGFloat = 70
    static let flowSpeedColumnWidth: CGFloat = 80
    static let connectionCounterWidth: CGFloat = 158
    static let connectionActionWidth: CGFloat = 136
}

enum Theme: String, CaseIterable, Identifiable {
    case daylight, midnight, system
    var id: Self { self }
    var title: String {
        switch self {
        case .daylight: "晴日海雾"
        case .midnight: "午夜航图"
        case .system: "跟随系统"
        }
    }
    var symbol: String {
        switch self {
        case .daylight: "sun.max"
        case .midnight: "moon.stars"
        case .system: "circle.lefthalf.filled"
        }
    }
    var scheme: ColorScheme? {
        switch self {
        case .daylight: .light
        case .midnight: .dark
        case .system: nil
        }
    }
}

struct MeridianMark: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6.5, style: .continuous)
        ZStack {
            shape.fill(
                LinearGradient(
                    colors: [Color(rgb: 0x1E2B3E), Color(rgb: 0x111824)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            shape.strokeBorder(
                LinearGradient(
                    colors: [.white.opacity(0.28), .white.opacity(0.06)],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 0.65
            )
            Canvas { ctx, size in
                ctx.scaleBy(x: size.width / 24, y: size.height / 24)
                var arc = Path()
                arc.move(to: CGPoint(x: 5.2, y: 15.2))
                arc.addCurve(
                    to: CGPoint(x: 18.8, y: 8.6),
                    control1: CGPoint(x: 8.6, y: 8.8),
                    control2: CGPoint(x: 13.8, y: 7.4)
                )
                ctx.stroke(
                    arc,
                    with: .linearGradient(
                        Gradient(colors: [Color(rgb: 0x56C298), Color(rgb: 0x76B4EA)]),
                        startPoint: CGPoint(x: 5, y: 15),
                        endPoint: CGPoint(x: 19, y: 8.5)
                    ),
                    style: .init(lineWidth: 2.1, lineCap: .round)
                )
                ctx.fill(Path(ellipseIn: CGRect(x: 3.7, y: 13.7, width: 3.2, height: 3.2)),
                         with: .color(Color(rgb: 0x56C298)))
                ctx.fill(Path(ellipseIn: CGRect(x: 16.9, y: 6.8, width: 3.6, height: 3.6)),
                         with: .color(.white))
            }
        }
        .shadow(color: .black.opacity(0.16), radius: 2.5, y: 1)
        .accessibilityHidden(true)
    }
}
