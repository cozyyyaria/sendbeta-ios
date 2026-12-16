import XCTest
import SwiftData
@testable import SendBeta

final class V6AuthTests: XCTestCase {

    @MainActor
    private func makeIsolatedAuth() -> (AuthManager, URL, UserDefaults, String) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("accounts.json")
        let suiteName = "sendbeta.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let key = "activeAccount"
        return (AuthManager(storageURL: url, defaults: defaults, sessionKey: key), url, defaults, key)
    }

    @MainActor
    func testBuiltInAdminAndTestAccountsSignInAndRejectBadPassword() throws {
        let (auth, _, _, _) = makeIsolatedAuth()
        XCTAssertFalse(auth.isSignedIn)

        // Built-in Admin account
        let admin = try auth.signIn(email: "admin@sendbeta.app", password: "admin123")
        XCTAssertEqual(admin.role, .admin)
        XCTAssertTrue(auth.isAdmin)
        XCTAssertEqual(admin.role.defaultTeamPerspective, .coach)

        // Wrong password throws invalidCredentials
        XCTAssertThrowsError(try auth.signIn(email: "admin@sendbeta.app", password: "wrong")) { err in
            XCTAssertEqual(err as? AuthError, .invalidCredentials)
        }

        // Built-in Test Climber account
        let testClimber = try auth.signIn(email: "test@sendbeta.app", password: "test123")
        XCTAssertEqual(testClimber.role, .climber)
        XCTAssertFalse(auth.isAdmin)
        XCTAssertEqual(testClimber.role.defaultTeamPerspective, .athlete)

        // Built-in Test Parent account
        let testParent = try auth.signIn(email: "parent@sendbeta.app", password: "parent123")
        XCTAssertEqual(testParent.role, .parent)
        XCTAssertFalse(auth.isAdmin)
        XCTAssertEqual(testParent.role.defaultTeamPerspective, .parent)

        // Sign out clears session
        auth.signOut()
        XCTAssertFalse(auth.isSignedIn)
        XCTAssertNil(auth.currentUser)
    }

    @MainActor
    func testCreateAccountHashesPasswordEnforcesAdminCodeAndSyncsSwiftData() throws {
        let (auth, url, defaults, key) = makeIsolatedAuth()
        let container = try SendBetaStore.makeContainer(inMemory: true)
        let ctx = container.mainContext

        // Admin creation without valid invite code is rejected
        XCTAssertThrowsError(
            try auth.createAccount(
                displayName: "Rogue Admin",
                handle: "rogue",
                email: "rogue@example.com",
                password: "password123",
                role: .admin,
                adminCode: "BAD-CODE",
                ctx: ctx
            )
        ) { err in
            XCTAssertEqual(err as? AuthError, .invalidAdminCode)
        }

        // Create standard climber account -> hashes password & syncs SwiftData profile + gym membership
        let created = try auth.createAccount(
            displayName: "Jordan Lee",
            handle: "jordan_climbs",
            email: "jordan@example.com",
            password: "secretpassword",
            role: .climber,
            homeCity: "Toronto, ON",
            homeGymName: "Basecamp Queen West",
            ctx: ctx
        )
        XCTAssertNotEqual(created.passwordHash, "secretpassword")
        XCTAssertEqual(created.passwordHash.count, 64) // SHA-256 hex digest

        let profiles = try ctx.fetch(FetchDescriptor<ClimberProfile>())
        let memberships = try ctx.fetch(FetchDescriptor<GymMembership>())
        XCTAssertEqual(profiles.first?.displayName, "Jordan Lee")
        XCTAssertEqual(profiles.first?.homeGymName, "Basecamp Queen West")
        XCTAssertTrue(memberships.contains(where: { $0.gymName == "Basecamp Queen West" }))

        // Reloading AuthManager from disk restores the signed-in session
        let reloaded = AuthManager(storageURL: url, defaults: defaults, sessionKey: key)
        XCTAssertTrue(reloaded.isSignedIn)
        XCTAssertEqual(reloaded.currentUser?.email, "jordan@example.com")
    }
}
