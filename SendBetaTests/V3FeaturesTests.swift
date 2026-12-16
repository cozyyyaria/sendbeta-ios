import XCTest
import UIKit
import SwiftData
@testable import SendBeta

final class V3FeaturesTests: XCTestCase {

    // MARK: - Route Annotation Fixes: Magic Wand, Moore Contour + Douglas-Peucker, Hit-Testing, Contour Translation

    func testMooreContourAndDouglasPeuckerSimplifiesIrregularHoldMask() {
        // L-shaped concave climbing hold mask
        var pixels: [(x: Int, y: Int)] = []
        for y in 40...80 {
            for x in 40...55 { pixels.append((x, y)) }
        }
        for y in 65...80 {
            for x in 56...85 { pixels.append((x, y)) }
        }
        let traced = AutoWallDetector.traceMaskContour(pixels: pixels)
        XCTAssertGreaterThan(traced.count, 30)

        let simplified = AutoWallDetector.douglasPeuckerClosed(traced, epsilon: 2.0)
        // Simplification dramatically reduces raw boundary pixels to clean lightweight polygon vertices
        XCTAssertLessThan(simplified.count, traced.count / 2)
        XCTAssertGreaterThanOrEqual(simplified.count, 6)

        let contour = AutoWallDetector.extractHoldContour(
            pixels: pixels, cxPx: 55, cyPx: 65, width: 200, height: 200
        )
        XCTAssertGreaterThanOrEqual(contour.count, 6)
        XCTAssertLessThanOrEqual(contour.count, 26)
    }

    func testMagicWandSegmentsSingleHoldAtTapPoint() {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300))
        let wall = renderer.image { ctx in
            UIColor(red: 0.68, green: 0.68, blue: 0.66, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 300))

            // Bright coral hold at (180..225, 110..150)
            UIColor(red: 0.95, green: 0.30, blue: 0.25, alpha: 1).setFill()
            ctx.fill(CGRect(x: 180, y: 110, width: 45, height: 40))
        }

        let tap = NormPoint(x: 202.0 / 400.0, y: 130.0 / 300.0)
        let hold = AutoWallDetector.segmentSingleHold(in: wall, at: tap, role: .start)

        XCTAssertEqual(hold.role, .start)
        XCTAssertTrue(hold.isStartCandidate)
        XCTAssertNotNil(hold.contour)
        XCTAssertGreaterThanOrEqual(hold.contour?.count ?? 0, 4)
        XCTAssertEqual(hold.x, tap.x, accuracy: 0.04)
        XCTAssertEqual(hold.y, tap.y, accuracy: 0.04)
    }

    func testHoldPolygonHitTestAndContourTranslation() {
        let rect = CGRect(x: 0, y: 0, width: 400, height: 400)
        var hold = ScannedHold(
            id: "poly-1", x: 0.30, y: 0.30, w: 0.20, h: 0.10,
            colorName: "Lime", colorHex: 0xD9FF52, holdType: "Volume", confidence: 0.99,
            contour: [
                NormPoint(x: 0.20, y: 0.25),
                NormPoint(x: 0.40, y: 0.25),
                NormPoint(x: 0.40, y: 0.35),
                NormPoint(x: 0.20, y: 0.35),
            ],
            role: .finish
        )

        // Point near the right edge of the wide volume (x = 152, y = 120 -> 32pt from center!)
        XCTAssertTrue(hold.contains(screenPoint: CGPoint(x: 152, y: 120), in: rect, fallbackRadius: 10))
        // Point far outside the polygon
        XCTAssertFalse(hold.contains(screenPoint: CGPoint(x: 300, y: 300), in: rect, fallbackRadius: 10))

        // Translate hold by (+0.20, +0.20) -> contour must move with the center!
        hold.translate(to: NormPoint(x: 0.50, y: 0.50))
        XCTAssertEqual(hold.x, 0.50, accuracy: 1e-6)
        XCTAssertEqual(hold.contour?.first?.x ?? 0, 0.40, accuracy: 1e-6)
        XCTAssertEqual(hold.contour?.first?.y ?? 0, 0.45, accuracy: 1e-6)
        XCTAssertTrue(hold.contains(screenPoint: CGPoint(x: 200, y: 200), in: rect, fallbackRadius: 10))
    }

    // MARK: - Climber Stats Engine (Streaks, Heatmap, Monthly Comparison, Progression, Styles)

    func testClimberStatsEngineComputesAllProfileMetrics() {
        let cal = Calendar(identifier: .gregorian)
        let now = Date()
        let day: TimeInterval = 86_400

        let entries: [ClimbLogEntry] = [
            // Route 1: Flashed V4 today (Overhang, Dynamic)
            ClimbLogEntry(routeId: "r1", routeName: "Cave Dyno", gymName: "The Rock Oasis", grade: "V4", tags: ["Overhang", "Dynamic"], date: now, sent: true, isFlash: true),
            // Route 2: Sent V6 in 2 tries 7 days ago (Overhang, Crimps)
            ClimbLogEntry(routeId: "r2", routeName: "Roof Crimp", gymName: "The Rock Oasis", grade: "V6", tags: ["Overhang", "Crimps"], date: now - 8 * day, sent: false, isFlash: false),
            ClimbLogEntry(routeId: "r2", routeName: "Roof Crimp", gymName: "The Rock Oasis", grade: "V6", tags: ["Overhang", "Crimps"], date: now - 7 * day, sent: true, isFlash: false),
            // Route 3: Flashed V2 last month (Slab)
            ClimbLogEntry(routeId: "r3", routeName: "Quiet Slab", gymName: "Basecamp Queen West", grade: "V2", tags: ["Slab"], date: now - 35 * day, sent: true, isFlash: true),
        ]

        let report = ClimberStatsEngine.compute(entries: entries, joinedGyms: ["The Rock Oasis"], now: now, calendar: cal)

        XCTAssertEqual(report.climbsSent, 3)
        XCTAssertEqual(report.flashesCount, 2)
        XCTAssertEqual(report.flashRate, (2.0 / 3.0) * 100.0, accuracy: 0.5)
        XCTAssertEqual(report.hardestSent, "V6")
        XCTAssertEqual(report.hardestFlash, "V4")
        XCTAssertGreaterThanOrEqual(report.currentWeekStreak, 2)
        XCTAssertEqual(report.heatmapWeeks.count, 16)
        XCTAssertEqual(report.heatmapWeeks.first?.count, 7)
        XCTAssertEqual(report.monthlyComparison.count, 6)
        XCTAssertGreaterThanOrEqual(report.gradeProgression.count, 2)
        XCTAssertEqual(report.hardestWonSends.first?.routeName, "Roof Crimp")
        XCTAssertEqual(report.styleBreakdown.first?.name, "Overhang")
        XCTAssertFalse(report.recentMilestones.isEmpty)
        XCTAssertGreaterThan(report.leaderboardPoints, 0)
    }

    // MARK: - SwiftData V3 Container, Gym Memberships, Blackboard, Comps & Leaderboard

    @MainActor
    func testV3ContainerSupportsGymCommunityAndCompetitions() throws {
        let container = try SendBetaStore.makeContainer(inMemory: true)
        let ctx = container.mainContext

        SeedData.seedIfNeeded(ctx)

        let gyms = try ctx.fetch(FetchDescriptor<Gym>())
        let memberships = try ctx.fetch(FetchDescriptor<GymMembership>())
        let posts = try ctx.fetch(FetchDescriptor<GymBlackboardPost>())
        let comps = try ctx.fetch(FetchDescriptor<GymCompetition>())
        let routes = try ctx.fetch(FetchDescriptor<Route>())
        let profiles = try ctx.fetch(FetchDescriptor<ClimberProfile>())

        XCTAssertEqual(gyms.count, 12)
        XCTAssertFalse(memberships.isEmpty)
        XCTAssertFalse(posts.isEmpty)
        XCTAssertFalse(comps.isEmpty)

        // Verify comp scorecard scoring
        let comp = try XCTUnwrap(comps.first { $0.title == "Winter Send Fest" })
        XCTAssertGreaterThan(comp.userScore, 0)
        var probs = comp.problems
        probs[0].outcome = .flash
        comp.problems = probs
        XCTAssertEqual(comp.problems[0].earnedPoints, probs[0].topPoints + probs[0].flashBonus)

        // Verify per-gym leaderboard includes current user and sorts descending by points
        let rockOasis = try XCTUnwrap(gyms.first { $0.name == "The Rock Oasis" })
        let board = GymCommunityRoster.leaderboard(
            for: rockOasis,
            userProfile: profiles.first,
            userRoutes: routes,
            userMemberships: memberships,
            sort: .points
        )
        XCTAssertTrue(board.contains(where: { $0.profile.isCurrentUser }))
        for i in 1..<board.count {
            XCTAssertGreaterThanOrEqual(board[i - 1].profile.stats.leaderboardPoints, board[i].profile.stats.leaderboardPoints)
        }
    }
}
