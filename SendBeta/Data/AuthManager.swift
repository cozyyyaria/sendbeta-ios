import Foundation
import CryptoKit
import SwiftData

enum AccountRole: String, CaseIterable, Codable, Identifiable, Sendable {
    case admin = "Gym Admin / Head Coach"
    case coach = "Team Coach"
    case climber = "Climber / Athlete"
    case parent = "Parent / Guardian"

    var id: String { rawValue }

    var shortBadge: String {
        switch self {
        case .admin: "ADMIN"
        case .coach: "COACH"
        case .climber: "CLIMBER"
        case .parent: "PARENT"
        }
    }

    var isAdmin: Bool { self == .admin }
    var isCoachRole: Bool { self == .admin || self == .coach }

    var defaultTeamPerspective: TeamRolePerspective {
        switch self {
        case .admin, .coach: .coach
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
    var isCoachVerified: Bool = false
    var coachCredentials: String = ""
    var coachAvailability: String = ""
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
    static let coachVerifyCode = "COACH-2026"

    private(set) var accounts: [UserAccount] = []
    private(set) var currentUser: UserAccount?

    private let storeURL: URL?
    private let defaults: UserDefaults
    private let sessionKey: String

    var isSignedIn: Bool { currentUser != nil }
    var isAdmin: Bool { currentUser?.role.isAdmin == true }
    /// True for Gym Admins/Head Coaches AND verified Team Coaches.
    var hasCoachAccess: Bool {
        guard let u = currentUser else { return false }
        return u.role == .admin || (u.role == .coach && u.isCoachVerified)
    }
    /// True when a coach signed up without a gym verification code and is awaiting Head Coach approval.
    var isPendingCoachVerification: Bool {
        guard let u = currentUser else { return false }
        return u.role == .coach && !u.isCoachVerified
    }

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
        coachCredentials: String = "",
        coachAvailability: String = "",
        coachSpecialty: String = "Bouldering & Technique",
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

        let cleanCode = adminCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if role == .admin {
            guard cleanCode == Self.adminInviteCode else {
                throw AuthError.invalidAdminCode
            }
        }

        // Coaches verify immediately if they enter COACH-2026 or SENDBETA-ADMIN; otherwise enter Pending verification
        let verifiedImmediately: Bool = {
            if role == .admin { return true }
            if role == .coach {
                return cleanCode == Self.coachVerifyCode || cleanCode == Self.adminInviteCode
            }
            return false
        }()

        let cleanHandle: String = {
            let raw = handle.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "@", with: "")
                .lowercased()
                .filter { $0.isLetter || $0.isNumber || $0 == "_" }
            if !raw.isEmpty { return raw }
            let fallback = cleanName.lowercased().replacingOccurrences(of: " ", with: "_").filter { $0.isLetter || $0.isNumber || $0 == "_" }
            return fallback.isEmpty ? "climber" : fallback
        }()

        let finalGym = homeGymName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "The Rock Oasis" : homeGymName
        let cleanCreds = coachCredentials.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAvail = coachAvailability.trimmingCharacters(in: .whitespacesAndNewlines)

        let newAccount = UserAccount(
            displayName: cleanName,
            handle: cleanHandle,
            email: cleanEmail,
            passwordHash: Self.hashPassword(password, email: cleanEmail),
            role: role,
            homeCity: homeCity.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Toronto, ON" : homeCity,
            homeGymName: finalGym,
            avatarHex: role == .admin ? 0xD9FF52 : (role == .coach ? 0x4ECDC4 : (role == .parent ? 0xB69AFF : 0x79B9FF)),
            isCoachVerified: verifiedImmediately,
            coachCredentials: cleanCreds,
            coachAvailability: cleanAvail,
            isBuiltInDemo: false
        )
        accounts.append(newAccount)
        saveAccounts()
        activate(newAccount, ctx: ctx)

        // Register coach in the gym's multi-coach staff roster (Verified or Pending admin review)
        if let ctx, role == .coach || role == .admin {
            let existingCoaches = (try? ctx.fetch(FetchDescriptor<TeamCoachMember>())) ?? []
            if !existingCoaches.contains(where: { $0.email.caseInsensitiveCompare(cleanEmail) == .orderedSame && $0.gymName.caseInsensitiveCompare(finalGym) == .orderedSame }) {
                ctx.insert(TeamCoachMember(
                    gymName: finalGym,
                    fullName: cleanName,
                    handle: cleanHandle,
                    email: cleanEmail,
                    coachRole: role == .admin ? "Head Coach" : "Part-Time Coach",
                    specialty: coachSpecialty.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Bouldering & Technique" : coachSpecialty,
                    availability: cleanAvail.isEmpty ? "Part-Time · Flexible" : cleanAvail,
                    credentials: cleanCreds.isEmpty ? "Submitted at sign-up" : cleanCreds,
                    assignedGroups: ["U15", "U17"],
                    verificationStatus: verifiedImmediately ? "Verified" : "Pending",
                    verifiedBy: verifiedImmediately ? "Gym Coach Code" : "",
                    verifiedAt: verifiedImmediately ? .now : nil
                ))
                try? ctx.save()
            }
        }
        return newAccount
    }

    /// Marks a coach account verified (called when Head Coach / Gym Admin approves a pending coach).
    func markCoachAccountVerified(email: String) {
        let clean = email.lowercased()
        if let idx = accounts.firstIndex(where: { $0.email.lowercased() == clean }) {
            accounts[idx].isCoachVerified = true
            if currentUser?.id == accounts[idx].id {
                currentUser = accounts[idx]
            }
            saveAccounts()
        }
    }

    /// Lets a pending coach verify immediately with their gym's coach verification code (`COACH-2026`).
    func verifyCurrentCoach(withCode code: String, in ctx: ModelContext) -> Bool {
        let clean = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard clean == Self.coachVerifyCode || clean == Self.adminInviteCode,
              let active = currentUser else { return false }
        markCoachAccountVerified(email: active.email)
        let coaches = (try? ctx.fetch(FetchDescriptor<TeamCoachMember>())) ?? []
        for c in coaches where c.email.caseInsensitiveCompare(active.email) == .orderedSame {
            c.verificationStatus = "Verified"
            c.verifiedBy = "Gym Coach Code"
            c.verifiedAt = .now
        }
        try? ctx.save()
        return true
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
                    role: account.role.isAdmin ? "Admin" : (account.role == .coach ? "Coach" : "Member")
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
        let presets: [(id: String, name: String, handle: String, email: String, password: String, role: AccountRole, gym: String, verified: Bool, creds: String, avail: String)] = [
            (
                id: "builtin-admin",
                name: "Ariana Cruz",
                handle: "cozyyyaria",
                email: "admin@sendbeta.app",
                password: "admin123",
                role: .admin,
                gym: "The Rock Oasis",
                verified: true,
                creds: "CEC Comp Coach · First Aid & CPR",
                avail: "Tue/Thu 5–8 PM · Sat Comps"
            ),
            (
                id: "builtin-coach-devon",
                name: "Devon Brooks",
                handle: "coachdevon",
                email: "coach@sendbeta.app",
                password: "coach123",
                role: .coach,
                gym: "The Rock Oasis",
                verified: true,
                creds: "CEC Level 1 · SafeSport Certified",
                avail: "Mon/Wed 5:30–8 PM · Sub Thu"
            ),
            (
                id: "builtin-test-climber",
                name: "Test Climber",
                handle: "testclimber",
                email: "test@sendbeta.app",
                password: "test123",
                role: .climber,
                gym: "The Rock Oasis",
                verified: false,
                creds: "",
                avail: ""
            ),
            (
                id: "builtin-test-parent",
                name: "Elena Cruz",
                handle: "elenacruz",
                email: "parent@sendbeta.app",
                password: "parent123",
                role: .parent,
                gym: "The Rock Oasis",
                verified: false,
                creds: "",
                avail: ""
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
                    bio: p.role.isCoachRole ? "Comp Team Coach · Helping athletes climb smarter beta." : "Climbing smarter beta and logging sends on SendBeta.",
                    avatarHex: p.role == .admin ? 0xD9FF52 : (p.role == .coach ? 0x4ECDC4 : (p.role == .climber ? 0x79B9FF : 0xB69AFF)),
                    isCoachVerified: p.verified,
                    coachCredentials: p.creds,
                    coachAvailability: p.avail,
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
