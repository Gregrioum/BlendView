import SwiftUI

/// Monotoned Glassmorphism Design System with Blender Logo Orange (#EA7600) Accent.
enum BlendTheme {
    // MARK: - Brand Accent (Blender Logo Orange)
    static let accent = Color(red: 234.0 / 255.0, green: 118.0 / 255.0, blue: 0.0 / 255.0) // #EA7600
    static let accentSoft = Color(red: 234.0 / 255.0, green: 118.0 / 255.0, blue: 0.0 / 255.0).opacity(0.20)
    static let accentGlow = Color(red: 255.0 / 255.0, green: 146.0 / 255.0, blue: 43.0 / 255.0)

    // MARK: - Monotoned Neutral Studio Backdrop
    static let backdropCenter = Color(red: 0.17, green: 0.17, blue: 0.18) // #2B2B2E
    static let backdropMid    = Color(red: 0.10, green: 0.10, blue: 0.11) // #19191C
    static let backdropEdge   = Color(red: 0.055, green: 0.055, blue: 0.06) // #0E0E0F

    // MARK: - Glassmorphism Surfaces
    static let glassTint        = Color(white: 0.14).opacity(0.56)
    static let glassTintElevated = Color(white: 0.12).opacity(0.68)
    static let glassRim         = Color.white.opacity(0.16)
    static let glassRimStrong   = Color.white.opacity(0.28)
    static let groupFill        = Color.white.opacity(0.055)
    static let groupBorder      = Color.white.opacity(0.10)

    // MARK: - Neutral Monochrome Text
    static let textPrimary   = Color.white
    static let textSecondary = Color(white: 0.78)
    static let textMuted     = Color(white: 0.58)
}

struct GlassSurfaceModifier: ViewModifier {
    var cornerRadius: CGFloat = 22
    var elevated: Bool = false

    func body(content: Content) -> some View {
        content
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(elevated ? .thinMaterial : .ultraThinMaterial)
                        .environment(\.colorScheme, .dark)
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(elevated ? BlendTheme.glassTintElevated : BlendTheme.glassTint)
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.24),
                                Color.white.opacity(0.08),
                                Color.white.opacity(0.14)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
            )
            .shadow(color: Color.black.opacity(0.45), radius: 22, x: 0, y: 12)
    }
}

extension View {
    func glassSurface(cornerRadius: CGFloat = 22, elevated: Bool = false) -> some View {
        modifier(GlassSurfaceModifier(cornerRadius: cornerRadius, elevated: elevated))
    }
}
