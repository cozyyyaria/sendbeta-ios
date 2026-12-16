import Foundation
import UIKit
import SwiftData

// MARK: - 1. Automatic Wall Assignment Sync Engine

enum AssignmentSyncEngine {

    /// Automatically syncs logged sends/flashes from the user's `Route` attempts directly into matching
    /// `TrainingAssignment` items for this gym (no check-ins or manual spreadsheets needed).
    @MainActor
    static func syncFromRoutes(
        assignments: [TrainingAssignment],
        routes: [Route],
        athleteHandle: String,
        in ctx: ModelContext
    ) {
        let key = athleteHandle.lowercased()
        guard !key.isEmpty, !assignments.isEmpty else { return }

        // Map route name (lowercased) -> best outcome ("flashed" > "sent")
        var routeOutcomes: [String: AssignmentOutcome] = [:]
        for route in routes {
            let stats = route.sendStats
            guard stats.isSent else { continue }
            let outcome: AssignmentOutcome = (stats.isFlash || route.attempts.contains(where: { $0.sent && $0.isFlash })) ? .flashed : .sent
            let nameKey = route.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if routeOutcomes[nameKey] != .flashed {
                routeOutcomes[nameKey] = outcome
            }
        }

        var didChange = false
        for assignment in assignments {
            var items = assignment.items
            var updated = false
            for idx in items.indices {
                let nameKey = items[idx].routeName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard let logged = routeOutcomes[nameKey] else { continue }
                let existing = items[idx].outcome(for: key)
                if existing == .pending || (existing == .sent && logged == .flashed) {
                    items[idx].progressByAthlete[key] = logged
                    updated = true
                }
            }
            if updated {
                assignment.items = items
                didChange = true
            }
        }
        if didChange { try? ctx.save() }
    }

    /// Returns athletes targeted by `assignment` who have not yet completed every climb goal.
    static func unfinishedAthletes(for assignment: TrainingAssignment, roster: [TeamAthlete]) -> [TeamAthlete] {
        let targets = roster.filter { assignment.applies(to: $0) }
        let items = assignment.items
        guard !items.isEmpty else { return [] }
        return targets.filter { athlete in
            !items.allSatisfy { $0.isComplete(for: athlete.handle) }
        }
    }

    /// Completion fraction (0...1) across all targeted athletes × climbs.
    static func completionRatio(for assignment: TrainingAssignment, roster: [TeamAthlete]) -> Double {
        let targets = roster.filter { assignment.applies(to: $0) }
        let items = assignment.items
        let totalCells = targets.count * items.count
        guard totalCells > 0 else { return 0 }
        var done = 0
        for athlete in targets {
            for item in items where item.isComplete(for: athlete.handle) {
                done += 1
            }
        }
        return Double(done) / Double(totalCells)
    }
}

// MARK: - 2. Mock Comp Scoring, Season Standings & CSV Spreadsheet Exporter

struct RankedMockCompRow: Identifiable, Hashable, Sendable {
    let rank: Int
    let score: MockCompAthleteScore
    let points: Int
    let tops: Int
    let zones: Int
    let flashes: Int
    let seasonPointsAwarded: Int

    var id: String { "\(score.ageGroup)-\(score.athleteHandle)" }
}

struct SeasonStandingRow: Identifiable, Hashable, Sendable {
    let rank: Int
    let athleteName: String
    let athleteHandle: String
    let ageGroup: String
    let compsCount: Int
    let totalSeasonPoints: Int
    let perCompPoints: [String: Int] // comp title -> points

    var id: String { "\(ageGroup)-\(athleteHandle)" }
}

enum SeasonStandingsCalculator {
    /// Standard IFSC-inspired season points awarded by placement within an age group.
    static let placementPoints: [Int] = [100, 80, 65, 55, 50, 45, 40, 35, 30, 25, 20, 15, 10, 5]

    static func pointsForPlace(_ rank: Int) -> Int {
        guard rank >= 1 else { return 0 }
        let idx = rank - 1
        return idx < placementPoints.count ? placementPoints[idx] : 5
    }

    /// Ranks athletes in one age group for a single mock comp.
    static func rankGroup(
        ageGroup: String,
        boulders: [MockCompBoulder],
        scores: [MockCompAthleteScore]
    ) -> [RankedMockCompRow] {
        let filtered = scores.filter { $0.ageGroup.caseInsensitiveCompare(ageGroup) == .orderedSame }
        let sorted = filtered.sorted { a, b in
            let pa = a.totalPoints(boulders: boulders)
            let pb = b.totalPoints(boulders: boulders)
            if pa != pb { return pa > pb }
            let ta = a.topsCount(boulders: boulders)
            let tb = b.topsCount(boulders: boulders)
            if ta != tb { return ta > tb }
            let fa = a.flashesCount(boulders: boulders)
            let fb = b.flashesCount(boulders: boulders)
            if fa != fb { return fa > fb }
            return a.zonesCount(boulders: boulders) > b.zonesCount(boulders: boulders)
        }
        return sorted.enumerated().map { idx, s in
            let place = idx + 1
            return RankedMockCompRow(
                rank: place,
                score: s,
                points: s.totalPoints(boulders: boulders),
                tops: s.topsCount(boulders: boulders),
                zones: s.zonesCount(boulders: boulders),
                flashes: s.flashesCount(boulders: boulders),
                seasonPointsAwarded: pointsForPlace(place)
            )
        }
    }

    /// Aggregates finished mock comps into per-age-group season standings.
    static func seasonStandings(
        ageGroup: String,
        comps: [MockCompEvent]
    ) -> [SeasonStandingRow] {
        let finished = comps.filter { $0.status == "Finished" }.sorted { $0.date < $1.date }
        var totals: [String: (name: String, comps: Int, pts: Int, breakdown: [String: Int])] = [:]

        for comp in finished {
            let ranked = rankGroup(ageGroup: ageGroup, boulders: comp.boulders, scores: comp.scores)
            for row in ranked {
                let key = row.score.athleteHandle.lowercased()
                var cur = totals[key] ?? (row.score.athleteName, 0, 0, [:])
                cur.comps += 1
                cur.pts += row.seasonPointsAwarded
                cur.breakdown[comp.title] = row.seasonPointsAwarded
                totals[key] = cur
            }
        }

        let sorted = totals.sorted { lhs, rhs in
            if lhs.value.pts != rhs.value.pts { return lhs.value.pts > rhs.value.pts }
            return lhs.value.name < rhs.value.name
        }

        return sorted.enumerated().map { idx, pair in
            SeasonStandingRow(
                rank: idx + 1,
                athleteName: pair.value.name,
                athleteHandle: pair.key,
                ageGroup: ageGroup,
                compsCount: pair.value.comps,
                totalSeasonPoints: pair.value.pts,
                perCompPoints: pair.value.breakdown
            )
        }
    }

    /// Builds a CSV spreadsheet string of season standings across all age groups.
    static func formatStandingsCSV(gymName: String, comps: [MockCompEvent], ageGroups: [String]) -> String {
        let finished = comps.filter { $0.status == "Finished" }.sorted { $0.date < $1.date }
        let compHeaders = finished.map { "\"\($0.title.replacingOccurrences(of: "\"", with: "'"))\"" }
        var lines = [
            (["Group", "Rank", "Athlete", "Handle", "Comps", "Season Points"] + compHeaders).joined(separator: ",")
        ]
        for group in ageGroups {
            let rows = seasonStandings(ageGroup: group, comps: finished)
            for row in rows {
                let compCols = finished.map { "\(row.perCompPoints[$0.title] ?? 0)" }
                let safeName = "\"\(row.athleteName.replacingOccurrences(of: "\"", with: "'"))\""
                let fields = [group, "\(row.rank)", safeName, "@\(row.athleteHandle)", "\(row.compsCount)", "\(row.totalSeasonPoints)"] + compCols
                lines.append(fields.joined(separator: ","))
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Exports season standings CSV to a temporary file URL ready for `ShareLink`.
    static func exportStandingsCSVFile(gymName: String, comps: [MockCompEvent], ageGroups: [String]) -> URL? {
        let csv = formatStandingsCSV(gymName: gymName, comps: comps, ageGroups: ageGroups)
        let slug = gymName.lowercased().replacingOccurrences(of: " ", with: "-").filter { $0.isLetter || $0.isNumber || $0 == "-" }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(slug)-season-standings.csv")
        do {
            try csv.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }
}

// MARK: - 3. Dues, Sibling Discounts, Payment Plans & Receipts

enum DuesCalculator {
    static func netAmountCents(baseCents: Int, siblingDiscountPercent: Int) -> Int {
        let clampedDiscount = min(max(siblingDiscountPercent, 0), 90)
        let factor = Double(100 - clampedDiscount) / 100.0
        return Int((Double(max(baseCents, 0)) * factor).rounded())
    }

    static func installmentCents(netCents: Int, installmentsTotal: Int) -> Int {
        let count = max(installmentsTotal, 1)
        return Int((Double(netCents) / Double(count)).rounded())
    }

    static func formatMoney(_ cents: Int) -> String {
        let dollars = Double(cents) / 100.0
        return String(format: "$%.2f", dollars)
    }

    static func makeReceiptText(gymName: String, athleteName: String, receipt: DuesReceipt) -> String {
        """
        SendBeta Payment Receipt
        Gym: \(gymName)
        Receipt #: \(receipt.receiptNumber)
        Athlete: \(athleteName)
        Paid By: \(receipt.paidBy)
        Method: \(receipt.method.rawValue)
        Amount Paid: \(formatMoney(receipt.amountCents))
        Date: \(Fmt.longDate(receipt.paidAt)) · \(Fmt.timeOfDay(receipt.paidAt))
        Note: \(receipt.note)
        """
    }
}

// MARK: - 4. Printable Coach-Only Emergency Trip Sheet PDF

enum EmergencyTripSheetExporter {
    /// Generates a formatted multi-athlete (or single-athlete) Emergency & Medical Trip Sheet PDF.
    /// Intended strictly for coach/admin eyes only.
    static func generatePDF(gymName: String, athletes: [TeamAthlete]) -> URL? {
        let pageRect = CGRect(x: 0, y: 0, width: 612, height: 792) // US Letter
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect)

        let data = renderer.pdfData { ctx in
            let margin: CGFloat = 36
            var y: CGFloat = margin

            func startNewPage() {
                ctx.beginPage()
                y = margin
                let headerAttrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 18, weight: .bold),
                    .foregroundColor: UIColor(red: 0.09, green: 0.13, blue: 0.11, alpha: 1),
                ]
                let subAttrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 10, weight: .semibold),
                    .foregroundColor: UIColor.darkGray,
                ]
                ("CONFIDENTIAL — COACH EMERGENCY TRIP SHEET").draw(at: CGPoint(x: margin, y: y), withAttributes: subAttrs)
                y += 16
                ("\(gymName) Comp Team").draw(at: CGPoint(x: margin, y: y), withAttributes: headerAttrs)
                y += 24
                ("Generated \(Fmt.longDate(.now)) · \(athletes.count) \(athletes.count == 1 ? "athlete" : "athletes") · Coaches Only").draw(at: CGPoint(x: margin, y: y), withAttributes: subAttrs)
                y += 20

                ctx.cgContext.setStrokeColor(UIColor.lightGray.cgColor)
                ctx.cgContext.setLineWidth(1)
                ctx.cgContext.move(to: CGPoint(x: margin, y: y))
                ctx.cgContext.addLine(to: CGPoint(x: pageRect.width - margin, y: y))
                ctx.cgContext.strokePath()
                y += 14
            }

            startNewPage()

            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 13, weight: .bold),
                .foregroundColor: UIColor.black,
            ]
            let bodyAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 10.5, weight: .regular),
                .foregroundColor: UIColor.darkGray,
            ]
            let alertAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 10.5, weight: .bold),
                .foregroundColor: UIColor(red: 0.78, green: 0.18, blue: 0.16, alpha: 1),
            ]

            for athlete in athletes.sorted(by: { $0.ageGroup == $1.ageGroup ? $0.fullName < $1.fullName : $0.ageGroup < $1.ageGroup }) {
                if y > pageRect.height - 135 { startNewPage() }

                let cardRect = CGRect(x: margin, y: y, width: pageRect.width - margin * 2, height: 96)
                let path = UIBezierPath(roundedRect: cardRect, cornerRadius: 8)
                UIColor(white: 0.97, alpha: 1).setFill()
                path.fill()
                UIColor(white: 0.84, alpha: 1).setStroke()
                path.lineWidth = 0.8
                path.stroke()

                var ty = y + 10
                let waiverTag = athlete.waiverSigned ? "Waiver Signed ✓" : "Waiver Missing!"
                ("\(athlete.fullName)  [\(athlete.ageGroup)]  ·  \(waiverTag)")
                    .draw(at: CGPoint(x: margin + 12, y: ty), withAttributes: titleAttrs)
                ty += 18

                ("Parent / Guardian: \(athlete.parentName)  ·  \(athlete.parentPhone)  ·  \(athlete.parentEmail)")
                    .draw(at: CGPoint(x: margin + 12, y: ty), withAttributes: bodyAttrs)
                ty += 15

                ("Emergency Contact: \(athlete.emergencyContactName)  ·  \(athlete.emergencyContactPhone)")
                    .draw(at: CGPoint(x: margin + 12, y: ty), withAttributes: bodyAttrs)
                ty += 16

                let hasMedical = !athlete.medicalNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && !athlete.medicalNotes.lowercased().hasPrefix("none")
                ("Medical / Allergies: \(athlete.medicalNotes)")
                    .draw(
                        in: CGRect(x: margin + 12, y: ty, width: cardRect.width - 24, height: 32),
                        withAttributes: hasMedical ? alertAttrs : bodyAttrs
                    )

                y += 108
            }
        }

        let slug = gymName.lowercased().replacingOccurrences(of: " ", with: "-").filter { $0.isLetter || $0.isNumber || $0 == "-" }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(slug)-emergency-trip-sheet.pdf")
        do {
            try data.write(to: url)
            return url
        } catch {
            return nil
        }
    }
}

// MARK: - 5. Attendance Rate Helper

enum TeamAttendanceStats {
    static func rate(for handle: String, events: [TeamCalendarEvent]) -> (attended: Int, total: Int, percent: Int) {
        let key = handle.lowercased()
        var attended = 0, total = 0
        for ev in events {
            let map = ev.attendance
            if let status = map[key] ?? map.first(where: { $0.key.lowercased() == key })?.value, status != .unmarked {
                total += 1
                if status == .present || status == .late { attended += 1 }
            }
        }
        let pct = total > 0 ? Int((Double(attended) / Double(total) * 100.0).rounded()) : 100
        return (attended, total, pct)
    }
}
