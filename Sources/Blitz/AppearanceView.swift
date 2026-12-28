import SwiftUI
import UIKit

/// Shared keys and helpers for app-wide appearance (style, tint color, Discover row style).
enum Appearance {
    static let styleKey = "kyosign.userInterfaceStyle"
    static let tintKey = "kyosign.tintColor"
    static let storeCellKey = "kyosign.storeCellAppearance"
    static let defaultTintHex = "#5E5CE6"

    struct TintPreset: Identifiable, Hashable {
        let name: String
        let hex: String
        var id: String { hex }
    }

    static let presets: [TintPreset] = [
        .init(name: "Default", hex: "#5E5CE6"),
        .init(name: "Periwinkle", hex: "#848EF9"),
        .init(name: "V2", hex: "#B496DC"),
        .init(name: "Berry", hex: "#FF7A83"),
        .init(name: "Cool Blue", hex: "#4161F1"),
        .init(name: "Fuchsia", hex: "#FF00FF"),
        .init(name: "Protokolle", hex: "#4CD964"),
        .init(name: "Aidoku", hex: "#FF2D55"),
        .init(name: "Clock", hex: "#FF9500"),
        .init(name: "Peculiar", hex: "#4860E8"),
        .init(name: "Very Peculiar", hex: "#5394F7"),
        .init(name: "Emily", hex: "#E18AAB"),
    ]

    static func colorScheme(for styleRaw: Int) -> ColorScheme? {
        switch UIUserInterfaceStyle(rawValue: styleRaw) {
        case .light: .light
        case .dark: .dark
        default: nil
        }
    }

    static func color(hex: String) -> Color {
        Color(uiColor: uiColor(hex: hex))
    }

    static func uiColor(hex: String) -> UIColor {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else {
            return .systemIndigo
        }
        let r = CGFloat((value >> 16) & 0xFF) / 255.0
        let g = CGFloat((value >> 8) & 0xFF) / 255.0
        let b = CGFloat(value & 0xFF) / 255.0
        return UIColor(red: r, green: g, blue: b, alpha: 1.0)
    }

    static func hexString(from color: Color) -> String {
        let ui = UIColor(color)
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        guard ui.getRed(&r, green: &g, blue: &b, alpha: &a) else {
            return defaultTintHex
        }
        return String(
            format: "#%02X%02X%02X",
            Int(round(min(max(r, 0), 1) * 255)),
            Int(round(min(max(g, 0), 1) * 255)),
            Int(round(min(max(b, 0), 1) * 255))
        )
    }

    @MainActor
    static func applyToWindows(styleRaw: Int, tintHex: String) {
        let style = UIUserInterfaceStyle(rawValue: styleRaw) ?? .unspecified
        let tint = uiColor(hex: tintHex)
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.overrideUserInterfaceStyle = style
                window.tintColor = tint
            }
        }
    }
}

/// Feather-style Appearance settings: interface style, theme color cards, custom picker, and Discover row density.
struct AppearanceView: View {
    @AppStorage(Appearance.styleKey) private var styleRaw = UIUserInterfaceStyle.unspecified.rawValue
    @AppStorage(Appearance.tintKey) private var selectedColorHex = Appearance.defaultTintHex
    @AppStorage(Appearance.storeCellKey) private var storeCellAppearance = 0

    private let cellStyles: [(title: String, subtitle: String)] = [
        ("Standard", "Default style for the app, only includes subtitle."),
        ("Big Description", "Adds the localized description of the app."),
    ]

    private var tintColorBinding: Binding<Color> {
        Binding(
            get: { Appearance.color(hex: selectedColorHex) },
            set: { selectedColorHex = Appearance.hexString(from: $0) }
        )
    }

    var body: some View {
        Form {
            Section {
                Picker("Appearance", selection: $styleRaw) {
                    Text("System").tag(UIUserInterfaceStyle.unspecified.rawValue)
                    Text("Light").tag(UIUserInterfaceStyle.light.rawValue)
                    Text("Dark").tag(UIUserInterfaceStyle.dark.rawValue)
                }
                .pickerStyle(.segmented)
            }

            Section("Theme") {
                AppearanceTintColorStrip(selectedColorHex: $selectedColorHex)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }

            Section {
                ColorPicker("Custom Theme Color", selection: tintColorBinding, supportsOpacity: false)
                if selectedColorHex.caseInsensitiveCompare(Appearance.defaultTintHex) != .orderedSame {
                    Button("Reset Theme") {
                        selectedColorHex = Appearance.defaultTintHex
                    }
                }
            }

            Section("Sources") {
                Picker("Store Cell Appearance", selection: $storeCellAppearance) {
                    ForEach(cellStyles.indices, id: \.self) { index in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(cellStyles[index].title)
                                .font(.body)
                            Text(cellStyles[index].subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .tag(index)
                    }
                }
                .labelsHidden()
                .pickerStyle(.inline)
            }
        }
        .navigationTitle("Appearance")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: styleRaw) { _, newValue in
            Appearance.applyToWindows(styleRaw: newValue, tintHex: selectedColorHex)
        }
        .onChange(of: selectedColorHex) { _, newHex in
            Appearance.applyToWindows(styleRaw: styleRaw, tintHex: newHex)
        }
    }
}

private struct AppearanceTintColorStrip: View {
    @Binding var selectedColorHex: String

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHGrid(rows: [GridItem(.fixed(100))], spacing: 12) {
                ForEach(Appearance.presets) { preset in
                    let color = Appearance.color(hex: preset.hex)
                    let isSelected = selectedColorHex.caseInsensitiveCompare(preset.hex) == .orderedSame
                    VStack(spacing: 8) {
                        Circle()
                            .fill(color)
                            .frame(width: 30, height: 30)
                            .overlay {
                                Circle()
                                    .strokeBorder(.black.opacity(0.28), lineWidth: 2)
                            }
                        Text(preset.name)
                            .font(.subheadline)
                            .foregroundStyle(isSelected ? .primary : .secondary)
                            .lineLimit(1)
                    }
                    .frame(width: 120, height: 100)
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 28, style: .continuous)
                            .strokeBorder(isSelected ? color : .clear, lineWidth: 2)
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                    .onTapGesture {
                        selectedColorHex = preset.hex
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
                }
            }
            .padding(.horizontal, 4)
        }
    }
}
