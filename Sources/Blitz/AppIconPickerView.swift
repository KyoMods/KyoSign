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

/// Visual 3x3 picker for switching KyoSign's Home Screen icon.
struct AppIconPickerView: View {
    let manager: AppIconManager

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: 3)

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                heroPreview
                iconGrid
                footerSection
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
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

    private var heroPreview: some View {
        let active = manager.selected
        let isBusy = manager.applying != nil
        return HStack(spacing: 16) {
            KyoSignIconThumbnail(icon: active, image: manager.image(for: active), size: 74)
                .shadow(color: active.accentColor.opacity(0.32), radius: 14, y: 6)
                .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: active)

            VStack(alignment: .leading, spacing: 4) {
                Text(active.title)
                    .font(.title3.bold())
                Text(active.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)

                HStack(spacing: 6) {
                    if isBusy {
                        ProgressView()
                            .controlSize(.mini)
                        Text("Applying \(manager.applying?.title ?? "")…")
                    } else {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(active == .classic ? "Default Icon" : "Active Icon")
                    }
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .background {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
                .overlay {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(
                            RadialGradient(
                                colors: [active.accentColor.opacity(0.16), .clear],
                                center: .leading,
                                startRadius: 8,
                                endRadius: 190
                            )
                        )
                }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(.separator.opacity(0.45), lineWidth: 0.75)
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: active)
    }

    private var iconGrid: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Collection")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
                .padding(.horizontal, 6)

            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(KyoSignIcon.allCases) { icon in
                    IconTileButton(
                        icon: icon,
                        image: manager.image(for: icon),
                        isSelected: manager.selected == icon,
                        isApplying: manager.applying == icon,
                        isDisabled: manager.applying != nil,
                        reduceMotion: reduceMotion
                    ) {
                        choose(icon)
                    }
                }
            }
            .padding(16)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 20, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(.separator.opacity(0.45), lineWidth: 0.75)
            }
        }
    }

    @ViewBuilder private var footerSection: some View {
        if let error = manager.error {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(.red.opacity(0.1), in: .rect(cornerRadius: 14, style: .continuous))
        } else if !manager.supportsAlternateIcons {
            Label("Alternate app icons aren't supported on this device.", systemImage: "info.circle")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6)
        } else {
            Text("Tap any icon to update KyoSign on your Home Screen. iOS shows a confirmation alert after each change.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6)
        }
    }

    private func choose(_ icon: KyoSignIcon) {
        Task { await manager.select(icon) }
    }
}

private struct IconTileButton: View {
    let icon: KyoSignIcon
    let image: UIImage?
    let isSelected: Bool
    let isApplying: Bool
    let isDisabled: Bool
    let reduceMotion: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                GeometryReader { proxy in
                    let side = max(0, min(proxy.size.width - 10, 78))
                    let outerRadius = side * 0.225 + 4
                    ZStack {
                        RoundedRectangle(cornerRadius: outerRadius, style: .continuous)
                            .strokeBorder(isSelected ? icon.accentColor : .clear, lineWidth: 2.5)
                            .frame(width: side + 8, height: side + 8)

                        KyoSignIconThumbnail(icon: icon, image: image, size: side)
                            .shadow(
                                color: isSelected ? icon.accentColor.opacity(0.35) : .black.opacity(0.16),
                                radius: isSelected ? 8 : 4,
                                y: isSelected ? 4 : 2
                            )

                        if isApplying {
                            RoundedRectangle(cornerRadius: side * 0.225, style: .continuous)
                                .fill(.black.opacity(0.42))
                                .frame(width: side, height: side)
                            ProgressView()
                                .tint(.white)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if isSelected && !isApplying {
                            ZStack {
                                Circle()
                                    .fill(icon.accentColor)
                                    .frame(width: 22, height: 22)
                                Circle()
                                    .strokeBorder(Color(.secondarySystemGroupedBackground), lineWidth: 2)
                                    .frame(width: 22, height: 22)
                                Image(systemName: "checkmark")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(icon.badgeForeground)
                            }
                            .offset(x: 4, y: -4)
                            .transition(reduceMotion ? .opacity : .scale.combined(with: .opacity))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: 90)

                Text(icon.title)
                    .font(.footnote.weight(isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(TilePressStyle(reduceMotion: reduceMotion))
        .disabled(isDisabled)
        .accessibilityLabel("\(icon.title), \(icon.subtitle)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: isSelected)
    }
}

private struct TilePressStyle: ButtonStyle {
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.93 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(reduceMotion ? nil : .snappy(duration: 0.16), value: configuration.isPressed)
    }
}
