import Foundation
import SwiftUI

/// Multi-account signing store (inspired by MultiStore).
/// Keeps multiple .p12 + Profile, App Store Connect API, or Apple ID accounts in Keychain
/// and mirrors the active account into `SigningKeys.stored` for backwards compatibility.
@MainActor @Observable
final class AccountStore {
    enum Kind: String, Codable, CaseIterable {
        case importedP12 = "Imported .p12"
        case appStoreConnectAPI = "App Store Connect API"
        case appleID = "Apple ID"
    }

    struct Account: Codable, Identifiable, Equatable {
        let id: UUID
        var label: String
        var kind: Kind
        var keys: SigningKeys
        var createdAt: Date

        static func == (lhs: Account, rhs: Account) -> Bool {
            lhs.id == rhs.id && lhs.label == rhs.label && lhs.kind == rhs.kind && lhs.keys.team == rhs.keys.team && lhs.keys.p12 == rhs.keys.p12
        }
    }

    private static let stored = KeychainItem<[Account]>(account: "signing-accounts")
    private static let activeKey = "accounts.activeID"

    private(set) var accounts: [Account] = []
    private(set) var activeID: UUID?

    var active: Account? {
        if let activeID, let match = accounts.first(where: { $0.id == activeID }) { return match }
        return accounts.first
    }

    init() {
        reload()
    }

    func reload() {
        var list = Self.stored.load() ?? []
        if list.isEmpty, let legacy = SigningKeys.stored.load() {
            let migrated = Account(
                id: UUID(),
                label: legacy.displayName,
                kind: legacy.isAppleID ? .appleID : (legacy.isImported ? .importedP12 : .appStoreConnectAPI),
                keys: legacy,
                createdAt: .now
            )
            list = [migrated]
            try? Self.stored.save(list)
            UserDefaults.standard.set(migrated.id.uuidString, forKey: Self.activeKey)
        }
        accounts = list
        if let raw = UserDefaults.standard.string(forKey: Self.activeKey),
           let id = UUID(uuidString: raw),
           list.contains(where: { $0.id == id }) {
            activeID = id
        } else {
            activeID = list.first?.id
        }
    }

    @discardableResult
    func add(keys: SigningKeys, label: String? = nil) -> Account {
        let trimmed = label?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (trimmed?.isEmpty == false ? trimmed! : keys.displayName)
        let kind: Kind = keys.isAppleID ? .appleID : (keys.isImported ? .importedP12 : .appStoreConnectAPI)
        let account = Account(id: UUID(), label: name, kind: kind, keys: keys, createdAt: .now)
        accounts.append(account)
        try? Self.stored.save(accounts)
        setActive(account)
        return account
    }

    func setActive(_ account: Account) {
        activeID = account.id
        UserDefaults.standard.set(account.id.uuidString, forKey: Self.activeKey)
        try? SigningKeys.stored.save(account.keys)
        ProfileCache.clear()
    }

    /// Switches away from an Apple ID account when LocalDevVPN is unavailable and another
    /// signing certificate exists.
    @discardableResult
    func fallbackIfAppleIDUnavailable(localDevOnline: Bool) -> Account? {
        guard !localDevOnline,
              active?.kind == .appleID,
              let fallback = accounts.first(where: { $0.kind != .appleID }) else {
            return nil
        }
        setActive(fallback)
        return fallback
    }

    func remove(_ account: Account) {
        if let stateID = account.keys.apple_state_id, !stateID.isEmpty {
            AppleAuth.deleteState(for: stateID)
        }
        accounts.removeAll { $0.id == account.id }
        try? Self.stored.save(accounts)
        if activeID == account.id {
            if let next = accounts.first {
                setActive(next)
            } else {
                activeID = nil
                UserDefaults.standard.removeObject(forKey: Self.activeKey)
                SigningKeys.stored.delete()
                ProfileCache.clear()
            }
        }
    }

    func rename(_ account: Account, to newLabel: String) {
        let trimmed = newLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = accounts.firstIndex(where: { $0.id == account.id }) else { return }
        accounts[index].label = trimmed
        try? Self.stored.save(accounts)
    }
}
