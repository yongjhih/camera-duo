import SwiftUI
import UIKit

/// Semantic visual tokens for the Spatially native iOS app.
/// Conforms to Apple HIG & Impeccable iOS standards:
/// - Adaptive Light & Dark semantic colors for library and settings surfaces.
/// - Optical dark canvas reserved strictly for the camera viewfinder.
/// - Single brand accent hue (`opticalTeal`) driving interactive controls.
/// - Guaranteed >= 44×44 pt minimum hit targets.
public enum SpatiallyTokens {
    /// Primary brand accent: deep optical teal in Light Mode (high contrast >= 4.5:1 on light canvas),
    /// luminous cyan-teal in Dark Mode & over viewfinder materials.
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

    /// Semantic surface colors for standard iOS screens (Library, Optics & Calibration).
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

    /// Corner radii aligned with iOS continuous squircle geometry.
    public enum Radius {
        public static let control: CGFloat = 10
        public static let panel: CGFloat = 16
        public static let pill: CGFloat = 999
    }

    /// Minimum HIG interactive touch target dimension.
    public static let minTouchTarget: CGFloat = 44
}

extension View {
    /// Ensures every interactive control honors Apple HIG's 44×44 pt minimum touch target.
    func minimumTouchTarget() -> some View {
        frame(minWidth: SpatiallyTokens.minTouchTarget, minHeight: SpatiallyTokens.minTouchTarget)
            .contentShape(Rectangle())
    }
}
