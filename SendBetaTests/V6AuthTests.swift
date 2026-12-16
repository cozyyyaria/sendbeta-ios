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

        // Built-in Part-Time Coach account
        let coach = try auth.signIn(email: "coach@sendbeta.app", password: "coach123")
        XCTAssertEqual(coach.role, .coach)
        XCTAssertTrue(coach.isCoachVerified)
        XCTAssertTrue(auth.hasCoachAccess)
        XCTAssertFalse(auth.isAdmin)
        XCTAssertFalse(auth.isPendingCoachVerification)
        XCTAssertEqual(coach.role.defaultTeamPerspective, .coach)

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

    @MainActor
    func testCoachSignUpPendingAndCodeVerificationFlow() throws {
        let (auth, _, _, _) = makeIsolatedAuth()
        let container = try SendBetaStore.makeContainer(inMemory: true)
        let ctx = container.mainContext

        // 1. Coach signs up WITHOUT a gym verification code -> enters Pending status
        let pendingCoach = try auth.createAccount(
            displayName: "Taylor Chen",
            handle: "coachtaylor",
            email: "taylor@coach.ca",
            password: "password123",
            role: .coach,
            adminCode: "",
            coachCredentials: "CEC Level 1 · First Aid",
            coachAvailability: "Wed/Fri 5-8 PM",
            coachSpecialty: "Slab & Footwork",
            homeGymName: "The Rock Oasis",
            ctx: ctx
        )
        XCTAssertEqual(pendingCoach.role, .coach)
        XCTAssertFalse(pendingCoach.isCoachVerified)
        XCTAssertFalse(auth.hasCoachAccess)
        XCTAssertTrue(auth.isPendingCoachVerification)

        // SwiftData TeamCoachMember record is created as Pending
        var staff = try ctx.fetch(FetchDescriptor<TeamCoachMember>())
        let taylorRecord = try XCTUnwrap(staff.first(where: { $0.email == "taylor@coach.ca" }))
        XCTAssertEqual(taylorRecord.verificationStatus, "Pending")
        XCTAssertFalse(taylorRecord.isVerified)
        XCTAssertEqual(taylorRecord.availability, "Wed/Fri 5-8 PM")

        // 2. Wrong verification code fails
        XCTAssertFalse(auth.verifyCurrentCoach(withCode: "WRONG-CODE", in: ctx))
        XCTAssertFalse(auth.hasCoachAccess)

        // 3. Valid coach code COACH-2026 verifies both AuthManager account & SwiftData TeamCoachMember
        XCTAssertTrue(auth.verifyCurrentCoach(withCode: AuthManager.coachVerifyCode, in: ctx))
        XCTAssertTrue(auth.hasCoachAccess)
        XCTAssertFalse(auth.isPendingCoachVerification)
        XCTAssertEqual(auth.currentUser?.isCoachVerified, true)

        staff = try ctx.fetch(FetchDescriptor<TeamCoachMember>())
        let verifiedTaylor = try XCTUnwrap(staff.first(where: { $0.email == "taylor@coach.ca" }))
        XCTAssertEqual(verifiedTaylor.verificationStatus, "Verified")
        XCTAssertTrue(verifiedTaylor.isVerified)
        XCTAssertNotNil(verifiedTaylor.verifiedAt)
    }

    @MainActor
    func testCoachInstantCodeSignUpAdminApprovalAndMultiCoachAddingCompKids() throws {
        let (auth, _, _, _) = makeIsolatedAuth()
        let container = try SendBetaStore.makeContainer(inMemory: true)
        let ctx = container.mainContext

        // 1. Seed default multi-coach staff (Head, Part-Time, Assistant + Pending coach)
        SeedData.seedCoachesIfNeeded(gymName: "The Rock Oasis", in: ctx)
        let seeded = try ctx.fetch(FetchDescriptor<TeamCoachMember>())
        XCTAssertGreaterThanOrEqual(seeded.count, 4)
        XCTAssertTrue(seeded.contains(where: { $0.isVerified && $0.coachRole == "Part-Time Coach" }))
        XCTAssertTrue(seeded.contains(where: { $0.isPending }))

        // 2. New coach signs up WITH COACH-2026 -> verified immediately
        let instantCoach = try auth.createAccount(
            displayName: "Morgan Patel",
            handle: "coachmorgan",
            email: "morgan@coach.ca",
            password: "password123",
            role: .coach,
            adminCode: "coach-2026", // case-insensitive
            coachCredentials: "SafeSport + CPR",
            coachAvailability: "Sat/Sun Comps",
            homeGymName: "The Rock Oasis",
            ctx: ctx
        )
        XCTAssertTrue(instantCoach.isCoachVerified)
        XCTAssertTrue(auth.hasCoachAccess)

        // 3. Another coach signs up pending, then Head Coach / Admin approves via markCoachAccountVerified
        _ = try auth.createAccount(
            displayName: "Riley Nguyen",
            handle: "coachriley",
            email: "riley@coach.ca",
            password: "password123",
            role: .coach,
            adminCode: "",
            homeGymName: "The Rock Oasis",
            ctx: ctx
        )
        XCTAssertTrue(auth.isPendingCoachVerification)
        auth.markCoachAccountVerified(email: "riley@coach.ca")
        XCTAssertTrue(auth.hasCoachAccess)
        XCTAssertFalse(auth.isPendingCoachVerification)

        // 4. Verified coach adds a comp kid directly onto the gym's comp roster
        let kid = TeamAthlete(
            gymName: "The Rock Oasis",
            fullName: "Nora Al-Mansoor",
            handle: "nora_sends",
            ageGroup: "U15",
            parentName: "Tariq Al-Mansoor",
            parentEmail: "tariq@example.com",
            parentPhone: "416-555-0199",
            emergencyContactName: "Tariq Al-Mansoor",
            emergencyContactPhone: "416-555-0199",
            medicalNotes: "No allergies",
            waiverSigned: true,
            waiverSignedBy: "Tariq Al-Mansoor",
            duesAmountCents: 24500,
            duesStatus: "Due"
        )
        ctx.insert(kid)
        try ctx.save()

        let roster = try ctx.fetch(FetchDescriptor<TeamAthlete>())
        let savedKid = try XCTUnwrap(roster.first(where: { $0.handle == "nora_sends" }))
        XCTAssertEqual(savedKid.fullName, "Nora Al-Mansoor")
        XCTAssertEqual(savedKid.ageGroup, "U15")
        XCTAssertTrue(savedKid.waiverSigned)
    }
}
