import SwiftUI
import UIKit

/// Reusable squircle preview of a KyoSign app icon with a hairline border so dark/OLED tiles stay crisp.
struct KyoSignIconThumbnail: View {
    let icon: KyoSignIcon
    let image: UIImage?
    let size: CGFloat

    private var cornerRadius: CGFloat { size * 0.225 }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Color(red: 0.067, green: 0.075, blue: 0.098)
                    Image(systemName: "bolt.fill")
                        .font(.system(size: size * 0.44, weight: .semibold))
                        .foregroundStyle(icon.accentColor)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(.primary.opacity(0.14), lineWidth: 0.75)
        }
        .accessibilityHidden(true)
    }
}

/// Feather-style grouped list picker for switching KyoSign's Home Screen icon.
struct AppIconPickerView: View {
    let manager: AppIconManager

    @Environment(\.scenePhase) private var scenePhase

    private struct IconSection: Identifiable {
        let title: String
        let icons: [KyoSignIcon]
        var id: String { title }
    }

    private let sections: [IconSection] = [
        .init(title: "Main", icons: [.classic, .oled]),
        .init(title: "Seasons", icons: [.sunset, .spring, .summer, .autumn, .frost]),
        .init(title: "Holidays", icons: [.halloween, .christmas]),
    ]

    var body: some View {
        Form {
            ForEach(sections) { section in
                Section(section.title) {
                    ForEach(section.icons) { icon in
                        iconRow(icon)
                    }
                }
            }

            if let error = manager.error {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            } else if !manager.supportsAlternateIcons {
                Section {
                    Text("Alternate app icons aren't supported on this device.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("App Icon")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if manager.selected != .classic {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Reset") {
                        choose(.classic)
                    }
                    .disabled(manager.applying != nil)
                }
            }
        }
        .onAppear { manager.sync() }
        .onChange(of: scenePhase) {
            if scenePhase == .active { manager.sync() }
        }
        .sensoryFeedback(.success, trigger: manager.selected)
    }

    private func iconRow(_ icon: KyoSignIcon) -> some View {
        let isSelected = manager.selected == icon
        let isApplying = manager.applying == icon

        return Button {
            choose(icon)
        } label: {
            HStack(spacing: 16) {
                KyoSignIconThumbnail(icon: icon, image: manager.image(for: icon), size: 54)

                VStack(alignment: .leading, spacing: 2) {
                    Text(icon.title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                    Text(icon.subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Spacer(minLength: 8)

                if isApplying {
                    ProgressView()
                } else if isSelected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.tint)
                }
            }
            .padding(.vertical, 2)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(manager.applying != nil)
        .accessibilityLabel("\(icon.title), \(icon.subtitle)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
    }

    private func choose(_ icon: KyoSignIcon) {
        Task { await manager.select(icon) }
    }
}
