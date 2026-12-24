import SwiftUI
import UIKit

/// Semantic visual tokens & iOS 26 Liquid Glass helpers for the Camera Duo native iOS app.
/// Conforms to Apple iOS 26 Liquid Glass HIG & Impeccable iOS standards:
/// - Genuine `.glassEffect(_:in:)`, `GlassEffectContainer`, and `.buttonStyle(.glass / .glassProminent)` on iOS 26+.
/// - Graceful translucent `.regularMaterial` fallback on iOS 17.4–25.
/// - Adaptive Light & Dark semantic colors for library and settings surfaces.
/// - Optical dark canvas reserved strictly for the camera viewfinder.
/// - Concentric continuous squircle corner geometry & guaranteed >= 44×44 pt touch targets.
public enum CameraDuoTokens {
    /// Primary brand accent: deep optical teal in Light Mode (high contrast >= 4.5:1 on light canvas),
    /// luminous cyan-teal in Dark Mode & over viewfinder Liquid Glass chrome.
    public static let accent = Color(
        UIColor { traits in
            if traits.userInterfaceStyle == .dark {
                return UIColor(red: 0.22, green: 0.80, blue: 0.86, alpha: 1.0) // #38CCDB
            } else {
                return UIColor(red: 0.03, green: 0.45, blue: 0.54, alpha: 1.0) // #08738A
            }
        }
    )

    /// Recording tally crimson (standardized tally indicator).
    public static let tallyRed = Color(
        UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 1.0, green: 0.27, blue: 0.23, alpha: 1.0) // #FF453A
                : UIColor(red: 0.84, green: 0.16, blue: 0.16, alpha: 1.0) // #D62929
        }
    )

    /// Optical viewfinder canvas (always dark so ambient chrome never skews exposure/HDR judgment).
    public static let viewfinderCanvas = Color.black

    /// Semantic surface colors for standard iOS screens (Library, AI Copilot, Optics & Calibration).
    public static let surfacePrimary = Color(UIColor.systemBackground)
    public static let surfaceGrouped = Color(UIColor.systemGroupedBackground)
    public static let surfaceSecondary = Color(UIColor.secondarySystemGroupedBackground)
    public static let labelPrimary = Color(UIColor.label)
    public static let labelSecondary = Color(UIColor.secondaryLabel)

    /// Spacing rhythm (4pt base grid).
    public enum Spacing {
        public static let xxs: CGFloat = 4
        public static let xs: CGFloat = 8
        public static let sm: CGFloat = 12
        public static let md: CGFloat = 16
        public static let lg: CGFloat = 24
    }

    /// Concentric continuous squircle radii aligned with iOS 26 Liquid Glass geometry.
    public enum Radius {
        public static let control: CGFloat = 14
        public static let panel: CGFloat = 24
        public static let pill: CGFloat = 999
    }

    /// Minimum HIG interactive touch target dimension.
    public static let minTouchTarget: CGFloat = 44
}

/// Groups sibling Liquid Glass controls in an iOS 26 `GlassEffectContainer` so adjacent
/// floating capsules and decks blend and morph smoothly. Falls back cleanly on iOS 17–25.
struct LiquidGlassCluster<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    init(spacing: CGFloat = CameraDuoTokens.Spacing.xs, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
        #else
        content()
        #endif
    }
}

extension View {
    /// Ensures every interactive control honors Apple HIG's 44×44 pt minimum touch target.
    func minimumTouchTarget() -> some View {
        frame(minWidth: CameraDuoTokens.minTouchTarget, minHeight: CameraDuoTokens.minTouchTarget)
            .contentShape(Rectangle())
    }

    /// Applies an iOS 26 Liquid Glass circular surface (ideal for 1:1 rotating camera HUD controls
    /// so ±90° rotation never clips or shifts layout bounds) with `.regularMaterial` fallback.
    @ViewBuilder
    func liquidGlassCircle(
        tint: Color? = nil,
        interactive: Bool = true,
        fallbackFill: Color? = nil
    ) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            let base: Glass = tint.map { Glass.regular.tint($0) } ?? .regular
            let styled: Glass = interactive ? base.interactive() : base
            self.glassEffect(styled, in: Circle())
        } else if let fallbackFill {
            self.background(fallbackFill, in: Circle())
        } else {
            self.background(.regularMaterial, in: Circle())
        }
        #else
        if let fallbackFill {
            self.background(fallbackFill, in: Circle())
        } else {
            self.background(.regularMaterial, in: Circle())
        }
        #endif
    }

    /// Applies an iOS 26 Liquid Glass capsule surface with automatic `.regularMaterial` fallback.
    @ViewBuilder
    func liquidGlassCapsule(
        tint: Color? = nil,
        interactive: Bool = true,
        fallbackFill: Color? = nil
    ) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            let base: Glass = tint.map { Glass.regular.tint($0) } ?? .regular
            let styled: Glass = interactive ? base.interactive() : base
            self.glassEffect(styled, in: Capsule())
        } else if let fallbackFill {
            self.background(fallbackFill, in: Capsule())
        } else {
            self.background(.regularMaterial, in: Capsule())
        }
        #else
        if let fallbackFill {
            self.background(fallbackFill, in: Capsule())
        } else {
            self.background(.regularMaterial, in: Capsule())
        }
        #endif
    }

    /// Applies an iOS 26 Liquid Glass floating panel with concentric continuous corners.
    @ViewBuilder
    func liquidGlassPanel(
        cornerRadius: CGFloat = CameraDuoTokens.Radius.panel,
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            let base: Glass = tint.map { Glass.regular.tint($0) } ?? .regular
            let styled: Glass = interactive ? base.interactive() : base
            self.glassEffect(styled, in: shape)
        } else {
            self.background(.regularMaterial, in: shape)
        }
        #else
        self.background(.regularMaterial, in: shape)
        #endif
    }

    /// Applies an iOS 26 Liquid Glass interactive control tile (pro tool pills, preset chips, menus).
    @ViewBuilder
    func liquidGlassControl(
        cornerRadius: CGFloat = CameraDuoTokens.Radius.control,
        tint: Color? = nil,
        active: Bool = false
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            let glass: Glass = active
                ? Glass.regular.tint((tint ?? CameraDuoTokens.accent).opacity(0.65)).interactive()
                : Glass.regular.interactive()
            self.glassEffect(glass, in: shape)
        } else {
            self.background(
                active ? (tint ?? CameraDuoTokens.accent) : Color.white.opacity(0.12),
                in: shape
            )
        }
        #else
        self.background(
            active ? (tint ?? CameraDuoTokens.accent) : Color.white.opacity(0.12),
            in: shape
        )
        #endif
    }

    /// Applies Apple iOS 26 native `.glass` / `.glassProminent` button styling with `.bordered` fallback.
    @ViewBuilder
    func liquidGlassButtonStyle(prominent: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            if prominent {
                self.buttonStyle(.glassProminent)
            } else {
                self.buttonStyle(.glass)
            }
        } else {
            if prominent {
                self.buttonStyle(.borderedProminent)
            } else {
                self.buttonStyle(.bordered)
            }
        }
        #else
        if prominent {
            self.buttonStyle(.borderedProminent)
        } else {
            self.buttonStyle(.bordered)
        }
        #endif
    }

    /// Lets iOS 26 render the native floating Liquid Glass tab bar above the dark optical viewfinder,
    /// while preserving a high-contrast dark translucent tab bar on iOS 17–25.
    @ViewBuilder
    func liquidGlassViewfinderTabBar() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.toolbarColorScheme(.dark, for: .tabBar)
        } else {
            self
                .toolbarBackground(.black.opacity(0.85), for: .tabBar)
                .toolbarColorScheme(.dark, for: .tabBar)
        }
        #else
        self
            .toolbarBackground(.black.opacity(0.85), for: .tabBar)
            .toolbarColorScheme(.dark, for: .tabBar)
        #endif
    }
}
