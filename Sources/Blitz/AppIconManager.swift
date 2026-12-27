import SwiftUI
import UIKit

/// Alternate Home Screen icons bundled with KyoSign.
enum KyoSignIcon: String, CaseIterable, Identifiable, Sendable {
    case classic
    case oled
    case sunset
    case spring
    case summer
    case autumn
    case frost
    case halloween
    case christmas

    var id: String { rawValue }

    /// Value passed to `UIApplication.shared.setAlternateIconName(_:)`.
    /// `nil` selects the primary `AppIcon` (Classic).
    var alternateIconName: String? {
        switch self {
        case .classic: nil
        case .oled: "KyoSignOLED"
        case .sunset: "KyoSignSunset"
        case .spring: "KyoSignSpring"
        case .summer: "KyoSignSummer"
        case .autumn: "KyoSignAutumn"
        case .frost: "KyoSignFrost"
        case .halloween: "KyoSignHalloween"
        case .christmas: "KyoSignChristmas"
        }
    }

    /// Root bundle PNG filename (without extension) used for crisp in-app previews.
    var resourceName: String {
        switch self {
        case .classic: "AppIcon60x60@3x"
        case .oled: "KyoSignOLED60x60@3x"
        case .sunset: "KyoSignSunset60x60@3x"
        case .spring: "KyoSignSpring60x60@3x"
        case .summer: "KyoSignSummer60x60@3x"
        case .autumn: "KyoSignAutumn60x60@3x"
        case .frost: "KyoSignFrost60x60@3x"
        case .halloween: "KyoSignHalloween60x60@3x"
        case .christmas: "KyoSignChristmas60x60@3x"
        }
    }

    var title: String {
        switch self {
        case .classic: "Classic"
        case .oled: "OLED"
        case .sunset: "Sunset"
        case .spring: "Spring"
        case .summer: "Summer"
        case .autumn: "Autumn"
        case .frost: "Frost"
        case .halloween: "Halloween"
        case .christmas: "Christmas"
        }
    }

    var subtitle: String {
        switch self {
        case .classic: "Signature blue on slate"
        case .oled: "Ice silver on pure black"
        case .sunset: "Peach twilight gradient"
        case .spring: "Sakura blossoms at dusk"
        case .summer: "Teal waves and sunlight"
        case .autumn: "Amber glow and falling leaves"
        case .frost: "Snowflakes over icy blue"
        case .halloween: "Moonlight, hat and pumpkin"
        case .christmas: "Holiday snow and Santa hat"
        }
    }

    /// Accent matched to each icon's gradient palette for selection rings and ambient glow.
    var accentColor: Color {
        switch self {
        case .classic: Color(red: 0.34, green: 0.69, blue: 0.94)
        case .oled: Color(red: 0.72, green: 0.80, blue: 0.88)
        case .sunset: Color(red: 0.91, green: 0.56, blue: 0.66)
        case .spring: Color(red: 0.93, green: 0.58, blue: 0.75)
        case .summer: Color(red: 0.28, green: 0.80, blue: 0.76)
        case .autumn: Color(red: 0.92, green: 0.57, blue: 0.32)
        case .frost: Color(red: 0.52, green: 0.79, blue: 0.95)
        case .halloween: Color(red: 0.97, green: 0.54, blue: 0.28)
        case .christmas: Color(red: 0.91, green: 0.34, blue: 0.39)
        }
    }

    /// Foreground color used for the checkmark glyph inside the selected badge.
    var badgeForeground: Color {
        switch self {
        case .oled, .frost, .summer, .sunset, .spring: Color(red: 0.08, green: 0.09, blue: 0.13)
        case .classic, .autumn, .halloween, .christmas: .white
        }
    }

    static func from(alternateIconName name: String?) -> KyoSignIcon {
        guard let name else { return .classic }
        return allCases.first { $0.alternateIconName == name } ?? .classic
    }
}

/// Manages active Home Screen icon selection and caches decoded preview images.
@MainActor @Observable
final class AppIconManager {
    private(set) var selected: KyoSignIcon
    private(set) var applying: KyoSignIcon?
    var error: String?

    @ObservationIgnored private var imageCache: [KyoSignIcon: UIImage] = [:]

    var supportsAlternateIcons: Bool {
        UIApplication.shared.supportsAlternateIcons
    }

    init() {
        selected = KyoSignIcon.from(alternateIconName: UIApplication.shared.alternateIconName)
    }

    /// Keeps UI aligned if iOS changes or restores the icon outside this screen.
    func sync() {
        guard applying == nil else { return }
        selected = KyoSignIcon.from(alternateIconName: UIApplication.shared.alternateIconName)
    }

    func image(for icon: KyoSignIcon) -> UIImage? {
        if let cached = imageCache[icon] {
            return cached
        }
        let loaded = Bundle.main.url(forResource: icon.resourceName, withExtension: "png")
            .flatMap { UIImage(contentsOfFile: $0.path) }
            ?? UIImage(named: icon.resourceName)
            ?? (icon == .classic ? UIImage(named: "kyosign-icon") : nil)
        if let loaded {
            imageCache[icon] = loaded
        }
        return loaded
    }

    func select(_ icon: KyoSignIcon) async {
        error = nil
        guard applying == nil, icon != selected else { return }
        guard supportsAlternateIcons else {
            error = "Alternate app icons aren't supported on this device."
            return
        }

        applying = icon
        defer { applying = nil }

        do {
            try await UIApplication.shared.setAlternateIconName(icon.alternateIconName)
            selected = icon
        } catch {
            // Re-sync with SpringBoard so the selected badge always matches reality.
            selected = KyoSignIcon.from(alternateIconName: UIApplication.shared.alternateIconName)
            self.error = error.localizedDescription
        }
    }
}
