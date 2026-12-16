import XCTest
import SwiftData
@testable import SendBeta

final class V4CompTeamTests: XCTestCase {

    @MainActor
    func testV4ContainerSeedsCompTeamAndAutoSyncsLoggedSendToAssignment() throws {
        let container = try SendBetaStore.makeContainer(inMemory: true)
        let ctx = container.mainContext

        SeedData.seedIfNeeded(ctx)

        let athletes = try ctx.fetch(FetchDescriptor<TeamAthlete>())
        let assignments = try ctx.fetch(FetchDescriptor<TrainingAssignment>())
        let mockComps = try ctx.fetch(FetchDescriptor<MockCompEvent>())
        let events = try ctx.fetch(FetchDescriptor<TeamCalendarEvent>())
        let requests = try ctx.fetch(FetchDescriptor<TeamRegistrationRequest>())
        let news = try ctx.fetch(FetchDescriptor<TeamNewsItem>())
        let gyms = try ctx.fetch(FetchDescriptor<Gym>())

        XCTAssertEqual(athletes.count, 5)
        XCTAssertEqual(assignments.count, 1)
        XCTAssertEqual(mockComps.count, 2)
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(news.count, 2)

        // Create a route matching the 3rd assignment item ("Cave Tension Pinch") which Ariana hasn't sent yet
        let rockOasis = try XCTUnwrap(gyms.first { $0.name == "The Rock Oasis" })
        let route = Route(name: "Cave Tension Pinch", gym: rockOasis, grade: "V4", tags: "Overhang", rating: 4, notes: "")
        ctx.insert(route)
        try ctx.save()

        let assignment = try XCTUnwrap(assignments.first)
        XCTAssertFalse(assignment.items[2].isComplete(for: "cozyyyaria"))

        // Logging a send on the route automatically counts toward the training assignment!
        DataStore.logQuickTick(on: route, outcome: .send, in: ctx)
        XCTAssertTrue(assignment.items[2].isComplete(for: "cozyyyaria"))

        let unfinished = AssignmentSyncEngine.unfinishedAthletes(for: assignment, roster: athletes)
        XCTAssertFalse(unfinished.contains(where: { $0.handle == "cozyyyaria" }))
        XCTAssertTrue(unfinished.contains(where: { $0.handle == "mila_c" }))
    }

    @MainActor
    func testMockCompSeasonStandingsAndCSVExport() throws {
        let container = try SendBetaStore.makeContainer(inMemory: true)
        let ctx = container.mainContext
        SeedData.seedIfNeeded(ctx)

        let comps = try ctx.fetch(FetchDescriptor<MockCompEvent>())
        // Initially only Mock Comp #1 is Finished -> U17 leader should have 100 season pts
        let u17Before = SeasonStandingsCalculator.seasonStandings(ageGroup: "U17", comps: comps)
        XCTAssertEqual(u17Before.first?.totalSeasonPoints, 100)
        XCTAssertEqual(u17Before.count, 3)

        // Mark Mock Comp #2 Finished -> season standings immediately accumulate 2nd comp points!
        let liveComp = try XCTUnwrap(comps.first { $0.status == "Live" })
        liveComp.status = "Finished"
        try ctx.save()

        let u17After = SeasonStandingsCalculator.seasonStandings(ageGroup: "U17", comps: comps)
        XCTAssertEqual(u17After.first?.compsCount, 2)
        XCTAssertEqual(u17After.first?.totalSeasonPoints, 180)

        let csv = SeasonStandingsCalculator.formatStandingsCSV(gymName: "The Rock Oasis", comps: comps, ageGroups: ["U15", "U17"])
        XCTAssertTrue(csv.contains("Group,Rank,Athlete,Handle,Comps,Season Points"))
        XCTAssertTrue(csv.contains("U15"))
        XCTAssertTrue(csv.contains("U17"))

        let fileURL = SeasonStandingsCalculator.exportStandingsCSVFile(gymName: "The Rock Oasis", comps: comps, ageGroups: ["U15", "U17"])
        XCTAssertNotNil(fileURL)
    }

    func testDuesCalculatorSiblingDiscountInstallmentsAndEmergencyPDF() throws {
        // $240 base with 15% sibling discount = $204.00
        let net = DuesCalculator.netAmountCents(baseCents: 24000, siblingDiscountPercent: 15)
        XCTAssertEqual(net, 20400)
        XCTAssertEqual(DuesCalculator.formatMoney(net), "$204.00")

        let inst = DuesCalculator.installmentCents(netCents: net, installmentsTotal: 3)
        XCTAssertEqual(inst, 6800)

        let receipt = DuesReceipt(receiptNumber: "SB-2026-9999", amountCents: 6800, method: .applePay, paidBy: "David Chen", note: "Installment 1 of 3")
        let receiptText = DuesCalculator.makeReceiptText(gymName: "The Rock Oasis", athleteName: "Noah Chen", receipt: receipt)
        XCTAssertTrue(receiptText.contains("SB-2026-9999"))
        XCTAssertTrue(receiptText.contains("Apple Pay"))
        XCTAssertTrue(receiptText.contains("$68.00"))

        // Generate printable Emergency Trip Sheet PDF and verify valid PDF header
        let athlete = TeamAthlete(
            gymName: "The Rock Oasis",
            fullName: "Lucas Tremblay",
            handle: "lucas_t",
            ageGroup: "U15",
            parentName: "Sophie Tremblay",
            parentEmail: "sophie@example.com",
            parentPhone: "(416) 555-0194",
            emergencyContactName: "Sophie Tremblay",
            emergencyContactPhone: "(416) 555-0194",
            medicalNotes: "Peanut allergy — EpiPen in front pocket"
        )
        let pdfURL = try XCTUnwrap(EmergencyTripSheetExporter.generatePDF(gymName: "The Rock Oasis", athletes: [athlete]))
        let pdfData = try Data(contentsOf: pdfURL)
        XCTAssertGreaterThan(pdfData.count, 500)
        XCTAssertEqual(String(data: pdfData.prefix(4), encoding: .ascii), "%PDF")
    }

    func testAttendanceRateComputesPresentLateAndAbsent() {
        let now = Date()
        let e1 = TeamCalendarEvent(
            gymName: "The Rock Oasis", title: "P1", startDate: now, endDate: now.addingTimeInterval(3600),
            location: "Main Wall", attendance: ["cozyyyaria": .present]
        )
        let e2 = TeamCalendarEvent(
            gymName: "The Rock Oasis", title: "P2", startDate: now, endDate: now.addingTimeInterval(3600),
            location: "Main Wall", attendance: ["cozyyyaria": .late]
        )
        let e3 = TeamCalendarEvent(
            gymName: "The Rock Oasis", title: "P3", startDate: now, endDate: now.addingTimeInterval(3600),
            location: "Main Wall", attendance: ["cozyyyaria": .absent]
        )
        let stats = TeamAttendanceStats.rate(for: "cozyyyaria", events: [e1, e2, e3])
        XCTAssertEqual(stats.attended, 2)
        XCTAssertEqual(stats.total, 3)
        XCTAssertEqual(stats.percent, 67)
    }
}
