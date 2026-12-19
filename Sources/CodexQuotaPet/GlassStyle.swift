import AppKit
import SwiftUI

enum AuroraStyle {
    private static func adaptive(_ light: Int, _ dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(rgb >> 16) / 255,
                           green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }

    // Original v0.2.9 accentBlue, kept at its source precision.
    private static func classicBlue(dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(srgbRed: CGFloat(dark >> 16) / 255,
                               green: CGFloat((dark >> 8) & 255) / 255,
                               blue: CGFloat(dark & 255) / 255, alpha: 1)
            }
            return NSColor(srgbRed: 0.28, green: 0.65, blue: 0.96, alpha: 1)
        })
    }

    static let accent = adaptive(0x175D99, 0xB2F9C5)
    static let ocean = adaptive(0x308ADA, 0x71D794)
    static let lagoon = classicBlue(dark: 0xADF5BF)
    static let week = classicBlue(dark: 0xFFE199)
    static let tide = LinearGradient(colors: [lagoon, ocean], startPoint: .topLeading, endPoint: .bottomTrailing)
    static let badge = LinearGradient(colors: [week, classicBlue(dark: 0xEDC878)],
                                      startPoint: .leading, endPoint: .trailing)
    static let badgeInk = adaptive(0x082640, 0x202D27)
    static let highlight = adaptive(0xB1E2FF, 0x9BFFBB)
    static let depth = classicBlue(dark: 0x31B77B)
    static let foam = adaptive(0xD4EEFF, 0xCDFFDB)

    static func surface(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color(red: 0.085, green: 0.115, blue: 0.102)
            : Color(red: 0.965, green: 0.973, blue: 1)
    }
}

struct MacGlassBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
    }
}

struct AuroraBackdrop: View {
    @Environment(\.colorScheme) private var colorScheme

    var material: NSVisualEffectView.Material

    var body: some View {
        ZStack {
            MacGlassBackground(material: material)
            LinearGradient(
                colors: [AuroraStyle.surface(for: colorScheme).opacity(0.82),
                         AuroraStyle.surface(for: colorScheme).opacity(0.64)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [AuroraStyle.ocean.opacity(colorScheme == .dark ? 0.11 : 0.16), .clear],
                center: .topLeading,
                startRadius: 0,
                endRadius: 340
            )
            RadialGradient(
                colors: [AuroraStyle.lagoon.opacity(colorScheme == .dark ? 0.10 : 0.14), .clear],
                center: .bottomTrailing,
                startRadius: 0,
                endRadius: 320
            )
        }
        .allowsHitTesting(false)
    }
}

struct GlassCardBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var cornerRadius: CGFloat = 14
    var shadowOpacity: Double = 0.08

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(.ultraThinMaterial)
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                AuroraStyle.surface(for: colorScheme).opacity(0.72),
                                AuroraStyle.ocean.opacity(colorScheme == .dark ? 0.13 : 0.16),
                                AuroraStyle.lagoon.opacity(0.12)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        colorScheme == .dark
                            ? AuroraStyle.lagoon.opacity(0.18)
                            : Color.white.opacity(0.78),
                        lineWidth: 0.8
                    )
            }
            .shadow(
                color: AuroraStyle.accent.opacity(shadowOpacity * (colorScheme == .dark ? 1.15 : 0.72)),
                radius: 14,
                y: 6
            )
    }
}

extension View {
    func glassCard(cornerRadius: CGFloat = 14, shadowOpacity: Double = 0.08) -> some View {
        background(
            GlassCardBackground(
                cornerRadius: cornerRadius,
                shadowOpacity: shadowOpacity
            )
        )
    }
}
