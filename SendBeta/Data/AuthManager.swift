import Foundation
import CryptoKit
import SwiftData

enum AccountRole: String, CaseIterable, Codable, Identifiable, Sendable {
    case admin = "Gym Admin / Coach"
    case climber = "Climber / Athlete"
    case parent = "Parent / Guardian"

    var id: String { rawValue }

    var shortBadge: String {
        switch self {
        case .admin: "ADMIN"
        case .climber: "CLIMBER"
        case .parent: "PARENT"
        }
    }

    var isAdmin: Bool { self == .admin }

    var defaultTeamPerspective: TeamRolePerspective {
        switch self {
        case .admin: .coach
        case .climber: .athlete
        case .parent: .parent
        }
    }
}

struct UserAccount: Identifiable, Codable, Hashable, Sendable {
    var id: String = UUID().uuidString
    var displayName: String
    var handle: String
    var email: String
    var passwordHash: String
    var role: AccountRole
    var homeCity: String
    var homeGymName: String
    var bio: String = ""
    var avatarHex: UInt32 = 0xD9FF52
    var favoriteStyle: String = "Overhang"
    var isBuiltInDemo: Bool = false
    var createdAt: Date = .now

    var initials: String {
        let parts = displayName.split(separator: " ")
        if parts.count >= 2 { return "\(parts[0].prefix(1))\(parts[1].prefix(1))".uppercased() }
        return String(displayName.prefix(2)).uppercased()
    }
}

enum AuthError: LocalizedError, Equatable {
    case invalidEmail
    case weakPassword
    case emptyName
    case emailAlreadyExists
    case invalidCredentials
    case invalidAdminCode

    var errorDescription: String? {
        switch self {
        case .invalidEmail: "Please enter a valid email address."
        case .weakPassword: "Password must be at least 6 characters."
        case .emptyName: "Please enter your name."
        case .emailAlreadyExists: "An account with that email already exists. Try signing in instead."
        case .invalidCredentials: "Incorrect email or password."
        case .invalidAdminCode: "Invalid admin code. Use SENDBETA-ADMIN to create an admin account."
        }
    }
}

/// Manages local user accounts, salted SHA-256 password hashing, active session persistence,
/// pre-seeded Admin & Test accounts, and syncing the signed-in user to SwiftData's ClimberProfile.
@MainActor
@Observable
final class AuthManager {
    static let adminInviteCode = "SENDBETA-ADMIN"

    private(set) var accounts: [UserAccount] = []
    private(set) var currentUser: UserAccount?

    private let storeURL: URL?
    private let defaults: UserDefaults
    private let sessionKey: String

    var isSignedIn: Bool { currentUser != nil }
    var isAdmin: Bool { currentUser?.role.isAdmin == true }

    init(
        storageURL: URL? = AuthManager.defaultStorageURL(),
        defaults: UserDefaults = .standard,
        sessionKey: String = "sendbeta.activeAccountId"
    ) {
        self.storeURL = storageURL
        self.defaults = defaults
        self.sessionKey = sessionKey
        loadAccounts()
        ensureBuiltInAccounts()
        restoreSession()
    }

    nonisolated static func defaultStorageURL() -> URL? {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("sendbeta_accounts.json")
    }

    static func hashPassword(_ password: String, email: String) -> String {
        let salted = "\(email.lowercased().trimmingCharacters(in: .whitespacesAndNewlines))::sendbeta::\(password)"
        let digest = SHA256.hash(data: Data(salted.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Sign In / Sign Up / Switch / Sign Out

    @discardableResult
    func signIn(email: String, password: String, ctx: ModelContext? = nil) throws -> UserAccount {
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let account = accounts.first(where: { $0.email.lowercased() == cleanEmail }) else {
            throw AuthError.invalidCredentials
        }
        let expectedHash = Self.hashPassword(password, email: cleanEmail)
        guard account.passwordHash == expectedHash else {
            throw AuthError.invalidCredentials
        }
        activate(account, ctx: ctx)
        return account
    }

    /// 1-tap sign-in for built-in Admin or Test accounts (for fast QA & role switching).
    @discardableResult
    func quickSignIn(email: String, ctx: ModelContext? = nil) -> UserAccount? {
        let clean = email.lowercased()
        guard let account = accounts.first(where: { $0.email.lowercased() == clean }) else { return nil }
        activate(account, ctx: ctx)
        return account
    }

    @discardableResult
    func createAccount(
        displayName: String,
        handle: String,
        email: String,
        password: String,
        role: AccountRole,
        adminCode: String = "",
        homeCity: String = "Toronto, ON",
        homeGymName: String = "The Rock Oasis",
        ctx: ModelContext? = nil
    ) throws -> UserAccount {
        let cleanName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { throw AuthError.emptyName }

        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard cleanEmail.contains("@"), cleanEmail.contains(".") else { throw AuthError.invalidEmail }
        guard password.count >= 6 else { throw AuthError.weakPassword }

        if accounts.contains(where: { $0.email.lowercased() == cleanEmail }) {
            throw AuthError.emailAlreadyExists
        }

        if role == .admin {
            let cleanCode = adminCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard cleanCode == Self.adminInviteCode else {
                throw AuthError.invalidAdminCode
            }
        }

        let cleanHandle: String = {
            let raw = handle.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "@", with: "")
                .lowercased()
                .filter { $0.isLetter || $0.isNumber || $0 == "_" }
            if !raw.isEmpty { return raw }
            let fallback = cleanName.lowercased().replacingOccurrences(of: " ", with: "_").filter { $0.isLetter || $0.isNumber || $0 == "_" }
            return fallback.isEmpty ? "climber" : fallback
        }()

        let newAccount = UserAccount(
            displayName: cleanName,
            handle: cleanHandle,
            email: cleanEmail,
            passwordHash: Self.hashPassword(password, email: cleanEmail),
            role: role,
            homeCity: homeCity.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Toronto, ON" : homeCity,
            homeGymName: homeGymName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "The Rock Oasis" : homeGymName,
            isBuiltInDemo: false
        )
        accounts.append(newAccount)
        saveAccounts()
        activate(newAccount, ctx: ctx)
        return newAccount
    }

    func updateCurrentAccount(
        displayName: String,
        handle: String,
        homeCity: String,
        homeGymName: String,
        bio: String? = nil,
        avatarHex: UInt32? = nil,
        favoriteStyle: String? = nil,
        ctx: ModelContext? = nil
    ) {
        guard var active = currentUser else { return }
        active.displayName = displayName
        active.handle = handle
        active.homeCity = homeCity
        active.homeGymName = homeGymName
        if let bio { active.bio = bio }
        if let avatarHex { active.avatarHex = avatarHex }
        if let favoriteStyle { active.favoriteStyle = favoriteStyle }
        if let idx = accounts.firstIndex(where: { $0.id == active.id }) {
            accounts[idx] = active
        }
        currentUser = active
        saveAccounts()
        if let ctx { syncToSwiftData(active, in: ctx) }
    }

    func signOut() {
        currentUser = nil
        defaults.removeObject(forKey: sessionKey)
    }

    /// Ensures the active account's display name, handle, home gym, and gym membership are reflected in SwiftData.
    func syncToSwiftData(_ account: UserAccount, in ctx: ModelContext) {
        let profiles = (try? ctx.fetch(FetchDescriptor<ClimberProfile>())) ?? []
        if let p = profiles.first {
            p.displayName = account.displayName
            p.handle = account.handle
            p.homeCity = account.homeCity
            p.homeGymName = account.homeGymName
            p.updatedAt = .now
        } else {
            ctx.insert(ClimberProfile(
                displayName: account.displayName,
                handle: account.handle,
                homeCity: account.homeCity,
                homeGymName: account.homeGymName
            ))
        }

        let memberships = (try? ctx.fetch(FetchDescriptor<GymMembership>())) ?? []
        if !account.homeGymName.isEmpty {
            let exists = memberships.contains { $0.gymName.caseInsensitiveCompare(account.homeGymName) == .orderedSame }
            if !exists {
                ctx.insert(GymMembership(
                    gymName: account.homeGymName,
                    memberHandle: account.handle,
                    memberDisplayName: account.displayName,
                    isHomeGym: true,
                    role: account.role.isAdmin ? "Admin" : "Member"
                ))
            }
        }
        try? ctx.save()
    }

    // MARK: - Persistence & Built-In Admin / Test Accounts

    private func activate(_ account: UserAccount, ctx: ModelContext?) {
        currentUser = account
        defaults.set(account.id, forKey: sessionKey)
        if let ctx { syncToSwiftData(account, in: ctx) }
    }

    private func ensureBuiltInAccounts() {
        let presets: [(id: String, name: String, handle: String, email: String, password: String, role: AccountRole, gym: String)] = [
            (
                id: "builtin-admin",
                name: "Ariana Cruz",
                handle: "cozyyyaria",
                email: "admin@sendbeta.app",
                password: "admin123",
                role: .admin,
                gym: "The Rock Oasis"
            ),
            (
                id: "builtin-test-climber",
                name: "Test Climber",
                handle: "testclimber",
                email: "test@sendbeta.app",
                password: "test123",
                role: .climber,
                gym: "The Rock Oasis"
            ),
            (
                id: "builtin-test-parent",
                name: "Elena Cruz",
                handle: "elenacruz",
                email: "parent@sendbeta.app",
                password: "parent123",
                role: .parent,
                gym: "The Rock Oasis"
            ),
        ]

        var changed = false
        for p in presets {
            if !accounts.contains(where: { $0.email.lowercased() == p.email }) {
                accounts.append(UserAccount(
                    id: p.id,
                    displayName: p.name,
                    handle: p.handle,
                    email: p.email,
                    passwordHash: Self.hashPassword(p.password, email: p.email),
                    role: p.role,
                    homeCity: "Toronto, ON",
                    homeGymName: p.gym,
                    bio: p.role.isAdmin ? "Gym Admin & Head Coach · Building better beta on SendBeta." : "Climbing smarter beta and logging sends on SendBeta.",
                    avatarHex: p.role == .admin ? 0xD9FF52 : (p.role == .climber ? 0x79B9FF : 0xB69AFF),
                    isBuiltInDemo: true
                ))
                changed = true
            }
        }
        if changed { saveAccounts() }
    }

    private func restoreSession() {
        guard let savedId = defaults.string(forKey: sessionKey),
              let found = accounts.first(where: { $0.id == savedId }) else {
            return
        }
        currentUser = found
    }

    private func loadAccounts() {
        guard let storeURL, let data = try? Data(contentsOf: storeURL),
              let decoded = try? JSONDecoder().decode([UserAccount].self, from: data) else {
            return
        }
        accounts = decoded
    }

    private func saveAccounts() {
        guard let storeURL, let data = try? JSONEncoder().encode(accounts) else { return }
        try? data.write(to: storeURL, options: [.atomic])
    }
}
