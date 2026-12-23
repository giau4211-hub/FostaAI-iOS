import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Distinctive Fosta AI visual design system supporting adaptive Dark & Light Mode.
public enum FostaTheme {
    public static let brandPrimary = Color(red: 0.055, green: 0.647, blue: 0.914)   // Electric Sky Cyan
    public static let brandSecondary = Color(red: 0.388, green: 0.400, blue: 0.945) // Deep Indigo
    public static let brandGradient = LinearGradient(
        colors: [brandPrimary, brandSecondary],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    public static let success = Color(red: 0.063, green: 0.725, blue: 0.506)
    public static let warning = Color(red: 0.961, green: 0.620, blue: 0.043)
    public static let danger = Color(red: 0.937, green: 0.267, blue: 0.267)

    public static func surfaceBackground(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.06, green: 0.07, blue: 0.09) : Color(red: 0.97, green: 0.98, blue: 0.99)
    }

    public static func cardBackground(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.11, green: 0.125, blue: 0.16) : Color.white
    }

    public static func elevatedBackground(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.15, green: 0.17, blue: 0.21) : Color(red: 0.94, green: 0.95, blue: 0.97)
    }

    public static func subtleBorder(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.08)
    }
}

public enum FostaHaptics {
    public static func impact(_ style: ImpactStyle = .light) {
        #if canImport(UIKit)
        let uiStyle: UIImpactFeedbackGenerator.FeedbackStyle
        switch style {
        case .light: uiStyle = .light
        case .medium: uiStyle = .medium
        case .soft: uiStyle = .soft
        }
        let generator = UIImpactFeedbackGenerator(style: uiStyle)
        generator.impactOccurred()
        #endif
    }

    public static func notification(_ type: NotificationType) {
        #if canImport(UIKit)
        let generator = UINotificationFeedbackGenerator()
        switch type {
        case .success: generator.notificationOccurred(.success)
        case .warning: generator.notificationOccurred(.warning)
        case .error: generator.notificationOccurred(.error)
        }
        #endif
    }

    public enum ImpactStyle {
        case light, medium, soft
    }

    public enum NotificationType {
        case success, warning, error
    }
}
