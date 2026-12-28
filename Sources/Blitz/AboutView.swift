import SwiftUI

/// Feather-inspired About screen with active app icon hero, credits, and project links.
struct AboutView: View {
    let iconManager: AppIconManager

    @Environment(\.openURL) private var openURL

    private struct Credit: Identifiable {
        let name: String
        let role: String
        let githubUser: String
        let url: URL
        var id: String { "\(githubUser)-\(name)" }
        var avatarURL: URL { URL(string: "https://github.com/\(githubUser).png")! }
    }

    static let githubURL = URL(string: "https://github.com/KyoMods/KyoSign")!
    static let issuesURL = URL(string: "https://github.com/KyoMods/KyoSign/issues/new/choose")!

    private let credits: [Credit] = [
        .init(name: "nurssssky", role: "Developer", githubUser: "nurssssky", url: URL(string: "https://github.com/nurssssky")!),
        .init(name: "KyoMods", role: "KyoSign", githubUser: "KyoMods", url: URL(string: "https://github.com/KyoMods/KyoSign")!),
        .init(name: "Blitz", role: "Original App Foundation", githubUser: "DjangoCustard225", url: URL(string: "https://github.com/DjangoCustard225/Blitz")!),
        .init(name: "zsign", role: "On-Device Signing", githubUser: "zhlynn", url: URL(string: "https://github.com/zhlynn/zsign")!),
        .init(name: "idevice", role: "LocalDevVPN Transport", githubUser: "jkcoxson", url: URL(string: "https://github.com/jkcoxson/idevice")!),
        .init(name: "Feather", role: "Design Inspiration", githubUser: "khcrysalis", url: URL(string: "https://github.com/khcrysalis/Feather")!),
    ]

    private var versionText: String {
        "Version \(Updater.currentVersion)"
    }

    var body: some View {
        Form {
            Section {
                VStack(spacing: 8) {
                    KyoSignIconThumbnail(
                        icon: iconManager.selected,
                        image: iconManager.image(for: iconManager.selected),
                        size: 72
                    )
                    .padding(.bottom, 2)

                    Text("KyoSign")
                        .font(.largeTitle.bold())
                        .foregroundStyle(.tint)

                    Text(versionText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            .listRowBackground(Color.clear)

            Section("Credits") {
                ForEach(credits) { credit in
                    Button {
                        openURL(credit.url)
                    } label: {
                        HStack(spacing: 12) {
                            AsyncImage(url: credit.avatarURL) { phase in
                                switch phase {
                                case .success(let image):
                                    image.resizable().scaledToFill()
                                default:
                                    Circle()
                                        .fill(Color(.tertiarySystemFill))
                                        .overlay {
                                            Image(systemName: "person.fill")
                                                .font(.callout)
                                                .foregroundStyle(.secondary)
                                        }
                                }
                            }
                            .frame(width: 42, height: 42)
                            .clipShape(Circle())
                            .overlay {
                                Circle().strokeBorder(.separator.opacity(0.4), lineWidth: 0.5)
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                Text(credit.name)
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(.primary)
                                Text(credit.role)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer(minLength: 8)

                            Image(systemName: "arrow.up.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.secondary.opacity(0.65))
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }

            Section("Links") {
                Button {
                    openURL(Self.githubURL)
                } label: {
                    Label("GitHub Repository", systemImage: "safari")
                }
                Button {
                    openURL(Self.issuesURL)
                } label: {
                    Label("Report an Issue", systemImage: "exclamationmark.bubble")
                }
                NavigationLink {
                    Acknowledgements()
                } label: {
                    Label("Acknowledgements", systemImage: "doc.text")
                }
            }
        }
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
    }
}
