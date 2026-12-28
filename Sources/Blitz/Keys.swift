/// Everything needed to sign.
struct SigningKeys: Codable, Equatable {
    let key_id: String
    let issuer_id: String
    let p8: String
    let p12: String
    let p12_password: String
    let cert: String
    let team: String
    let udid: String
    /// Optional custom label shown in Settings when imported from .p12 + .mobileprovision.
    var name: String? = nil
    /// Base64-encoded .mobileprovision for imported certificate mode (nil = API / Apple ID mode).
    var profile: String? = nil
    /// Apple ID signing fields (nil for .p12 and App Store Connect API accounts).
    var apple_email: String? = nil
    var apple_adsid: String? = nil
    var apple_token: String? = nil
    var anisette_url: String? = nil
    /// Local `apple-auth` state directory identifier under Application Support/apple-auth/.
    var apple_state_id: String? = nil

    var isImported: Bool {
        guard let profile else { return false }
        return !profile.isEmpty
    }

    var isAppleID: Bool {
        if let apple_state_id, !apple_state_id.isEmpty { return true }
        guard let apple_adsid, !apple_adsid.isEmpty,
              let apple_token, !apple_token.isEmpty else { return false }
        return true
    }

    var displayName: String {
        if let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        if let apple_email = apple_email?.trimmingCharacters(in: .whitespacesAndNewlines), !apple_email.isEmpty {
            return apple_email
        }
        return team.isEmpty ? "Imported" : team
    }

    static let stored = KeychainItem<SigningKeys>(account: "signing-keys")
}

/// The signing certificate and its private key. Kept when the other keys are removed: Apple
/// won't issue another certificate to an API key while one is current, so losing the private
/// key would block setting up again until the certificate is revoked.
struct SigningIdentity: Codable {
    let p12: String
    let p12_password: String
    let cert: String
    let team: String

    static let stored = KeychainItem<SigningIdentity>(account: "signing-identity")
}
