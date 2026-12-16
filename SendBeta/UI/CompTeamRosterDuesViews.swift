import SwiftUI
import SwiftData

// MARK: - Roster & Single-Page Athlete Profile

struct CompTeamRosterSection: View {
    let gym: Gym
    let role: TeamRolePerspective
    let roster: [TeamAthlete]
    let coachName: String
    let assignments: [TrainingAssignment]
    let mockComps: [MockCompEvent]
    let events: [TeamCalendarEvent]

    @State private var groupFilter: String? = nil
    @State private var selectedAthlete: TeamAthlete?
    @State private var teamEmergencyPDFURL: URL?
    @State private var showAddCompKid = false

    private var groups: [String] { Array(Set(roster.map(\.ageGroup))).sorted() }

    private var filtered: [TeamAthlete] {
        guard let groupFilter else { return roster }
        return roster.filter { $0.ageGroup == groupFilter }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Eyebrow("Team roster")
                    Text("Every athlete on one page").font(.headline).foregroundStyle(Color.ink)
                }
                Spacer()
                if role == .coach {
                    HStack(spacing: 6) {
                        Button { showAddCompKid = true } label: {
                            Label("Add Kid", systemImage: "person.badge.plus")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(Color.ink)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(Color.lime, in: Capsule())
                        }
                        .buttonStyle(.plain)

                        if !roster.isEmpty {
                            if let url = teamEmergencyPDFURL {
                                ShareLink(item: url) {
                                    Image(systemName: "printer.fill")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(Color.ink)
                                        .frame(width: 30, height: 30)
                                        .background(Color.lime, in: Circle())
                                }
                                .accessibilityLabel("Print Emergency Sheet PDF")
                            } else {
                                Button {
                                    teamEmergencyPDFURL = EmergencyTripSheetExporter.generatePDF(gymName: gym.name, athletes: roster)
                                    if teamEmergencyPDFURL != nil {
                                        Toast.show("Team Emergency Trip Sheet PDF ready")
                                    }
                                } label: {
                                    Image(systemName: "cross.case.fill")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(.white)
                                        .frame(width: 30, height: 30)
                                        .background(Color.danger, in: Circle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Generate Emergency Sheet PDF")
                            }
                        }
                    }
                }
            }

            if groups.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Button { groupFilter = nil } label: { ChipLabel(text: "All (\(roster.count))", selected: groupFilter == nil) }
                        ForEach(groups, id: \.self) { g in
                            Button { groupFilter = (groupFilter == g ? nil : g) } label: {
                                ChipLabel(text: g, selected: groupFilter == g)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }

            ForEach(filtered) { athlete in
                let att = TeamAttendanceStats.rate(for: athlete.handle, events: events)
                Button { selectedAthlete = athlete } label: {
                    HStack(spacing: 12) {
                        Text(athlete.initials)
                            .font(.subheadline.weight(.heavy))
                            .foregroundStyle(Color.ink)
                            .frame(width: 44, height: 44)
                            .background(Color.lime, in: Circle())

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(athlete.fullName)
                                    .font(.headline)
                                    .foregroundStyle(Color.ink)
                                Text(athlete.ageGroup)
                                    .font(.caption2.weight(.heavy))
                                    .foregroundStyle(Color.ink)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.paper, in: Capsule())
                            }
                            Text("Parent: \(athlete.parentName) · Att \(att.percent)%")
                                .font(.caption)
                                .foregroundStyle(Color.muted)
                                .lineLimit(1)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 4) {
                            duesPill(athlete.duesStatus)
                            if role == .coach && !athlete.medicalNotes.lowercased().hasPrefix("none") {
                                Label("Medical", systemImage: "cross.case.fill")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(Color.danger)
                            }
                        }
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(Color.muted)
                    }
                    .card(padding: 13)
                }
                .buttonStyle(.plain)
            }
        }
        .sheet(item: $selectedAthlete) { athlete in
            TeamAthleteOnePageSheet(
                gym: gym,
                athlete: athlete,
                role: role,
                coachName: coachName,
                assignments: assignments,
                mockComps: mockComps,
                events: events
            )
            .presentationDetents([.large])
        }
        .sheet(isPresented: $showAddCompKid) {
            AddCompKidSheet(gymName: gym.name, coachName: coachName)
                .presentationDetents([.large])
        }
    }

    private func duesPill(_ status: String) -> some View {
        let color: Color = switch status {
        case "Paid": .sbGreen
        case "Overdue": .danger
        case "Plan": .sbBlue
        default: .gold
        }
        return Text(status)
            .font(.caption2.weight(.heavy))
            .foregroundStyle(status == "Paid" || status == "Overdue" ? .white : Color.ink)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color, in: Capsule())
    }
}

/// Form allowing any verified coach to add a comp kid directly onto the gym's team roster.
struct AddCompKidSheet: View {
    let gymName: String
    let coachName: String

    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss

    @State private var fullName = ""
    @State private var handle = ""
    @State private var ageGroup = "U15"
    @State private var parentName = ""
    @State private var parentPhone = ""
    @State private var parentEmail = ""
    @State private var emergencyContact = ""
    @State private var medicalNotes = ""
    @State private var duesDollars = 240
    @State private var siblingDiscount = false
    @State private var paymentPlan = false
    @State private var waiverOnFile = true
    @State private var initialNote = ""

    private let ageGroups = ["U11", "U13", "U15", "U17", "U19"]

    var body: some View {
        NavigationStack {
            Form {
                Section("Comp Athlete") {
                    TextField("Athlete Full Name", text: $fullName)
                    HStack {
                        Text("@").foregroundStyle(Color.muted)
                        TextField("handle (optional)", text: $handle)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    Picker("Age Group", selection: $ageGroup) {
                        ForEach(ageGroups, id: \.self) { Text($0).tag($0) }
                    }
                }

                Section("Parent / Guardian & Emergency (Coaches Only)") {
                    TextField("Parent / Guardian Name", text: $parentName)
                    TextField("Parent Phone", text: $parentPhone).keyboardType(.phonePad)
                    TextField("Parent Email", text: $parentEmail)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Emergency Contact (if different)", text: $emergencyContact)
                    TextField("Medical Notes / Allergies", text: $medicalNotes)
                    Toggle("Liability waiver signed on file", isOn: $waiverOnFile)
                }

                Section("Team Dues & Discounts") {
                    Stepper("Season Fee: $\(duesDollars)", value: $duesDollars, in: 0...1000, step: 20)
                    Toggle("Apply 15% Sibling Discount", isOn: $siblingDiscount)
                    Toggle("3-Month Payment Plan", isOn: $paymentPlan)
                }

                Section("Initial Private Coach Note (Optional)") {
                    TextField("e.g. Evaluated at tryout — great slab balance", text: $initialNote, axis: .vertical)
                        .lineLimit(2...4)
                }
            }
            .navigationTitle("Add Comp Kid")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add Athlete") { saveAthlete() }
                        .fontWeight(.bold)
                        .disabled(fullName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private func saveAthlete() {
        let cleanName = fullName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanHandle: String = {
            let raw = handle.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "@", with: "").lowercased().filter { $0.isLetter || $0.isNumber || $0 == "_" }
            if !raw.isEmpty { return raw }
            let auto = cleanName.lowercased().replacingOccurrences(of: " ", with: "_").filter { $0.isLetter || $0.isNumber || $0 == "_" }
            return auto.isEmpty ? "athlete_\(Int.random(in: 100...999))" : auto
        }()
        let cleanParent = parentName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanEmergency = emergencyContact.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanMedical = medicalNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanNote = initialNote.trimmingCharacters(in: .whitespacesAndNewlines)
        let notes: [CoachNote] = cleanNote.isEmpty ? [] : [CoachNote(authorCoach: coachName, text: cleanNote)]

        ctx.insert(TeamAthlete(
            gymName: gymName,
            fullName: cleanName,
            handle: cleanHandle,
            ageGroup: ageGroup,
            parentName: cleanParent.isEmpty ? "Parent on file" : cleanParent,
            parentEmail: parentEmail.trimmingCharacters(in: .whitespacesAndNewlines),
            parentPhone: parentPhone.trimmingCharacters(in: .whitespacesAndNewlines),
            emergencyContactName: cleanEmergency.isEmpty ? (cleanParent.isEmpty ? "Parent on file" : cleanParent) : cleanEmergency,
            emergencyContactPhone: parentPhone.trimmingCharacters(in: .whitespacesAndNewlines),
            medicalNotes: cleanMedical.isEmpty ? "None reported" : cleanMedical,
            waiverSigned: waiverOnFile,
            waiverSignedBy: waiverOnFile ? (cleanParent.isEmpty ? "Parent on file" : cleanParent) : "",
            waiverSignedAt: waiverOnFile ? .now : nil,
            coachNotes: notes,
            duesAmountCents: duesDollars * 100,
            siblingDiscountPercent: siblingDiscount ? 15 : 0,
            paymentPlanEnabled: paymentPlan,
            installmentsPaid: 0,
            installmentsTotal: paymentPlan ? 3 : 1,
            duesStatus: duesDollars == 0 ? "Paid" : (paymentPlan ? "Plan" : "Pending")
        ))
        try? ctx.save()
        Toast.show("Added \(cleanName) (\(ageGroup)) to \(gymName) Comp Team ✓")
        dismiss()
    }
}

/// Every athlete on one page, ready for comp day:
/// groups, parents, climbing progress, comp results, attendance, dues, coach-only private notes,
/// coach-only emergency/medical info with printable PDF, and direct parent messaging.
struct TeamAthleteOnePageSheet: View {
    let gym: Gym
    let athlete: TeamAthlete
    let role: TeamRolePerspective
    let coachName: String
    let assignments: [TrainingAssignment]
    let mockComps: [MockCompEvent]
    let events: [TeamCalendarEvent]

    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss

    @State private var newNoteText = ""
    @State private var showMessageParent = false
    @State private var parentMessageDraft = ""
    @State private var emergencyPDFURL: URL?

    private var attendance: (attended: Int, total: Int, percent: Int) {
        TeamAttendanceStats.rate(for: athlete.handle, events: events)
    }

    private var assignmentCounts: (done: Int, total: Int) {
        var done = 0, total = 0
        for a in assignments where a.applies(to: athlete) {
            for item in a.items {
                total += 1
                if item.isComplete(for: athlete.handle) { done += 1 }
            }
        }
        return (done, total)
    }

    private var compResults: [(compTitle: String, rank: Int, points: Int, tops: Int, zones: Int)] {
        var rows: [(String, Int, Int, Int, Int)] = []
        for comp in mockComps {
            let ranked = SeasonStandingsCalculator.rankGroup(
                ageGroup: athlete.ageGroup,
                boulders: comp.boulders,
                scores: comp.scores
            )
            if let hit = ranked.first(where: { $0.score.athleteHandle.caseInsensitiveCompare(athlete.handle) == .orderedSame }) {
                rows.append((comp.title, hit.rank, hit.points, hit.tops, hit.zones))
            }
        }
        return rows
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // Header
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 12) {
                            Text(athlete.initials)
                                .font(.title2.weight(.heavy))
                                .foregroundStyle(Color.ink)
                                .frame(width: 56, height: 56)
                                .background(Color.lime, in: Circle())
                            VStack(alignment: .leading, spacing: 3) {
                                Text(athlete.fullName).font(.title3.weight(.heavy)).foregroundStyle(.white)
                                Text("@\(athlete.handle) · Group \(athlete.ageGroup)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.lime)
                                Text(athlete.waiverSigned
                                     ? "Waiver signed by \(athlete.waiverSignedBy)"
                                     : "Waiver not on file")
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.75))
                            }
                            Spacer()
                        }
                        HStack(spacing: 10) {
                            miniStat("\(assignmentCounts.done)/\(assignmentCounts.total)", "Climbs")
                            miniStat("\(attendance.percent)%", "Attendance")
                            miniStat(athlete.duesStatus, "Dues")
                            miniStat("\(compResults.count)", "Comps")
                        }
                    }
                    .padding(16)
                    .background(Color.ink, in: RoundedRectangle(cornerRadius: 22, style: .continuous))

                    // Parent / Guardian + Direct Message
                    VStack(alignment: .leading, spacing: 10) {
                        Eyebrow("Parent / Guardian")
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(athlete.parentName).font(.headline).foregroundStyle(Color.ink)
                                Text("\(athlete.parentPhone) · \(athlete.parentEmail)")
                                    .font(.caption)
                                    .foregroundStyle(Color.muted)
                            }
                            Spacer()
                        }
                        HStack(spacing: 8) {
                            Button { showMessageParent = true } label: {
                                Label("Message Parent", systemImage: "message.fill")
                            }
                            .buttonStyle(PrimaryButtonStyle(compact: true))

                            if let tel = URL(string: "tel:\(athlete.parentPhone.filter { "+0123456789".contains($0) })") {
                                Link(destination: tel) {
                                    Label("Call", systemImage: "phone.fill")
                                        .font(.subheadline.weight(.bold))
                                        .foregroundStyle(Color.ink)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 10)
                                        .background(Color.paper, in: Capsule())
                                }
                            }
                        }
                    }
                    .card()

                    // Comp Results
                    VStack(alignment: .leading, spacing: 10) {
                        Eyebrow("Mock Comp Results")
                        if compResults.isEmpty {
                            Text("No mock comp scores yet.").font(.subheadline).foregroundStyle(Color.muted)
                        } else {
                            ForEach(Array(compResults.enumerated()), id: \.offset) { idx, r in
                                HStack {
                                    Text("#\(r.rank)")
                                        .font(.caption.weight(.heavy))
                                        .frame(width: 28, height: 28)
                                        .background(r.rank == 1 ? Color.gold : Color.paper, in: Circle())
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(r.compTitle).font(.subheadline.weight(.bold)).foregroundStyle(Color.ink)
                                        Text("\(r.tops) Tops · \(r.zones) Zones").font(.caption).foregroundStyle(Color.muted)
                                    }
                                    Spacer()
                                    Text("\(r.points) pts").font(.subheadline.weight(.heavy)).foregroundStyle(Color.sbGreen)
                                }
                                if idx < compResults.count - 1 { Divider() }
                            }
                        }
                    }
                    .card()

                    // COACH-ONLY: Emergency Contacts, Medical Notes & Printable Emergency Sheet
                    if role == .coach {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Label("COACHES ONLY · EMERGENCY & MEDICAL", systemImage: "lock.shield.fill")
                                    .font(.caption2.weight(.heavy))
                                    .foregroundStyle(Color.danger)
                                Spacer()
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Emergency Contact: \(athlete.emergencyContactName)")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(Color.ink)
                                Text(athlete.emergencyContactPhone)
                                    .font(.caption)
                                    .foregroundStyle(Color.muted)
                            }
                            Divider()
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Medical Notes & Allergies")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(Color.muted)
                                Text(athlete.medicalNotes)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(athlete.medicalNotes.lowercased().hasPrefix("none") ? Color.ink : Color.danger)
                            }
                            if let url = emergencyPDFURL {
                                ShareLink(item: url) {
                                    Label("Print / Share Emergency Sheet PDF", systemImage: "printer.fill")
                                }
                                .buttonStyle(DarkButtonStyle(compact: true))
                            } else {
                                Button {
                                    emergencyPDFURL = EmergencyTripSheetExporter.generatePDF(gymName: gym.name, athletes: [athlete])
                                    if emergencyPDFURL != nil { Toast.show("Emergency Sheet PDF ready") }
                                } label: {
                                    Label("Generate Printable Emergency Sheet", systemImage: "doc.text.fill")
                                }
                                .buttonStyle(DarkButtonStyle(compact: true))
                            }
                        }
                        .padding(16)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Color.danger.opacity(0.45), lineWidth: 1.5))

                        // COACH-ONLY: Private Dated & Signed Coach Notes
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Label("PRIVATE COACH NOTES", systemImage: "lock.fill")
                                    .font(.caption2.weight(.heavy))
                                    .foregroundStyle(Color.muted)
                                Spacer()
                                Text("Hidden from families")
                                    .font(.caption2)
                                    .foregroundStyle(Color.muted)
                            }
                            ForEach(athlete.coachNotes.sorted { $0.createdAt > $1.createdAt }) { note in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(note.text).font(.subheadline).foregroundStyle(Color.ink)
                                    Text("— \(note.authorCoach) · \(Fmt.shortDate(note.createdAt))")
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(Color.muted)
                                }
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.paper, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            HStack(spacing: 8) {
                                TextField("Add dated note (signed as \(coachName))…", text: $newNoteText)
                                    .padding(10)
                                    .background(Color.paper, in: RoundedRectangle(cornerRadius: 12))
                                Button("Add") {
                                    let clean = newNoteText.trimmingCharacters(in: .whitespacesAndNewlines)
                                    guard !clean.isEmpty else { return }
                                    var notes = athlete.coachNotes
                                    notes.insert(CoachNote(authorCoach: coachName, text: clean), at: 0)
                                    athlete.coachNotes = notes
                                    try? ctx.save()
                                    newNoteText = ""
                                    Toast.show("Signed coach note saved")
                                }
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(Color.ink)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .background(Color.lime, in: Capsule())
                                .buttonStyle(.plain)
                            }
                        }
                        .card()
                    }
                }
                .padding(16)
            }
            .background(Color.paper)
            .navigationTitle("Athlete Profile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .alert("Message \(athlete.parentName)", isPresented: $showMessageParent) {
                TextField("e.g. Great session today — see you Saturday!", text: $parentMessageDraft)
                Button("Send") {
                    guard !parentMessageDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                    parentMessageDraft = ""
                    Toast.show("Message sent to \(athlete.parentName)")
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Direct message regarding \(athlete.fullName) (\(athlete.parentEmail))")
            }
        }
    }

    private func miniStat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.subheadline.weight(.heavy)).foregroundStyle(.white)
            Text(label).font(.caption2).foregroundStyle(.white.opacity(0.65))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - Collect Dues Without the Chasing

struct CompTeamDuesSection: View {
    let gym: Gym
    let role: TeamRolePerspective
    let roster: [TeamAthlete]

    @Environment(\.modelContext) private var ctx
    @State private var autoReminders = true
    @State private var payingAthlete: TeamAthlete?
    @State private var viewingReceiptsFor: TeamAthlete?

    private var collectedCents: Int {
        roster.reduce(0) { sum, a in sum + a.receipts.reduce(0) { $0 + $1.amountCents } }
    }

    private var outstandingCents: Int {
        roster.reduce(0) { $0 + $1.remainingDuesCents }
    }

    private var overdueAthletes: [TeamAthlete] {
        roster.filter { $0.duesStatus == "Overdue" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Eyebrow("Team fees & billing")
                    Text("Dues & Payments").font(.headline).foregroundStyle(Color.ink)
                }
                Spacer()
                if role == .coach && !overdueAthletes.isEmpty {
                    Button {
                        for a in overdueAthletes { a.lastDuesReminderAt = .now }
                        try? ctx.save()
                        Toast.show("Sent payment reminder to \(overdueAthletes.count) overdue \(overdueAthletes.count == 1 ? "family" : "families")")
                    } label: {
                        Label("Remind Overdue", systemImage: "bell.badge.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(Color.danger, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

            if role == .coach {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        summaryBox(DuesCalculator.formatMoney(collectedCents), "Collected", .sbGreen)
                        summaryBox(DuesCalculator.formatMoney(outstandingCents), "Outstanding", outstandingCents > 0 ? .coral : .sbGreen)
                        summaryBox("\(overdueAthletes.count)", "Overdue", overdueAthletes.isEmpty ? .sbGreen : .danger)
                    }
                    Toggle("Auto-remind families before & after due dates", isOn: $autoReminders)
                        .font(.caption.weight(.semibold))
                        .tint(.ink)
                }
                .card()
            }

            ForEach(roster) { athlete in
                duesCard(for: athlete)
            }
        }
        .sheet(item: $payingAthlete) { athlete in
            PayTeamDuesSheet(gym: gym, athlete: athlete)
                .presentationDetents([.medium, .large])
        }
        .sheet(item: $viewingReceiptsFor) { athlete in
            DuesReceiptsSheet(gym: gym, athlete: athlete)
                .presentationDetents([.medium])
        }
    }

    private func summaryBox(_ value: String, _ label: String, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.headline.weight(.heavy).monospacedDigit()).foregroundStyle(tint)
            Text(label).font(.caption2.weight(.semibold)).foregroundStyle(Color.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.paper, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func duesCard(for athlete: TeamAthlete) -> some View {
        let remaining = athlete.remainingDuesCents
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(athlete.fullName).font(.headline).foregroundStyle(Color.ink)
                        if athlete.siblingDiscountPercent > 0 {
                            Text("-\(athlete.siblingDiscountPercent)% SIBLING")
                                .font(.system(size: 9, weight: .heavy))
                                .foregroundStyle(Color.ink)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.violet.opacity(0.45), in: Capsule())
                        }
                    }
                    Text("\(athlete.parentName) · Due \(Fmt.shortDate(athlete.duesDueDate))")
                        .font(.caption)
                        .foregroundStyle(Color.muted)
                    if athlete.paymentPlanEnabled {
                        Text("Payment Plan: \(athlete.installmentsPaid) of \(athlete.installmentsTotal) installments paid")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Color.sbBlue)
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 3) {
                    Text(remaining == 0 ? "Paid ✓" : DuesCalculator.formatMoney(remaining))
                        .font(.headline.weight(.heavy).monospacedDigit())
                        .foregroundStyle(remaining == 0 ? Color.sbGreen : (athlete.duesStatus == "Overdue" ? Color.danger : Color.ink))
                    Text(athlete.duesStatus)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Color.muted)
                }
            }

            HStack(spacing: 8) {
                if remaining > 0 {
                    Button { payingAthlete = athlete } label: {
                        Label("Pay Online (Apple Pay / Card / Bank)", systemImage: "creditcard.fill")
                    }
                    .buttonStyle(PrimaryButtonStyle(compact: true))
                }
                if !athlete.receipts.isEmpty {
                    Button { viewingReceiptsFor = athlete } label: {
                        Label("Receipts (\(athlete.receipts.count))", systemImage: "doc.plaintext")
                    }
                    .buttonStyle(OutlineButtonStyle(compact: true))
                }
            }
        }
        .card()
    }
}

private struct PayTeamDuesSheet: View {
    let gym: Gym
    let athlete: TeamAthlete

    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss

    @State private var method: DuesPaymentMethod = .applePay
    @State private var usePaymentPlan = false
    @State private var applySiblingDiscount = false

    private var effectiveDiscount: Int {
        applySiblingDiscount ? max(athlete.siblingDiscountPercent, 15) : athlete.siblingDiscountPercent
    }

    private var netTotalCents: Int {
        DuesCalculator.netAmountCents(baseCents: athlete.duesAmountCents, siblingDiscountPercent: effectiveDiscount)
    }

    private var alreadyPaidCents: Int {
        athlete.receipts.reduce(0) { $0 + $1.amountCents }
    }

    private var remainingCents: Int {
        max(0, netTotalCents - alreadyPaidCents)
    }

    private var amountDueNowCents: Int {
        if usePaymentPlan {
            let remainingInstallments = max(1, 3 - athlete.installmentsPaid)
            return min(remainingCents, DuesCalculator.installmentCents(netCents: remainingCents, installmentsTotal: remainingInstallments))
        }
        return remainingCents
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Family & Plan") {
                    LabeledContent("Athlete", value: athlete.fullName)
                    LabeledContent("Season Fee", value: DuesCalculator.formatMoney(athlete.duesAmountCents))
                    Toggle("Apply 15% Sibling Discount", isOn: $applySiblingDiscount)
                    Toggle("Split into 3-Month Payment Plan", isOn: $usePaymentPlan)
                    LabeledContent("Due Today", value: DuesCalculator.formatMoney(amountDueNowCents))
                        .fontWeight(.bold)
                }

                Section("Payment Method") {
                    Picker("Pay with", selection: $method) {
                        ForEach(DuesPaymentMethod.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.inline)
                }

                Section {
                    Button {
                        completePayment()
                    } label: {
                        Label("Pay \(DuesCalculator.formatMoney(amountDueNowCents)) via \(method.rawValue)", systemImage: "lock.fill")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .listRowBackground(Color.clear)
                }
            }
            .navigationTitle("Pay Team Dues")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .onAppear {
                usePaymentPlan = athlete.paymentPlanEnabled
                applySiblingDiscount = athlete.siblingDiscountPercent > 0
            }
        }
    }

    private func completePayment() {
        athlete.siblingDiscountPercent = effectiveDiscount
        athlete.paymentPlanEnabled = usePaymentPlan
        let payCents = amountDueNowCents
        let receiptNum = "SB-2026-\(Int.random(in: 2000...9999))"
        let note = usePaymentPlan
            ? "Installment \(athlete.installmentsPaid + 1) of 3"
            : (effectiveDiscount > 0 ? "Season Dues (\(effectiveDiscount)% sibling discount)" : "Season Dues Paid in Full")

        var receipts = athlete.receipts
        receipts.insert(DuesReceipt(
            receiptNumber: receiptNum,
            amountCents: payCents,
            method: method,
            paidBy: athlete.parentName,
            note: note
        ), at: 0)
        athlete.receipts = receipts

        if usePaymentPlan && (alreadyPaidCents + payCents) < netTotalCents {
            athlete.installmentsTotal = 3
            athlete.installmentsPaid = min(3, athlete.installmentsPaid + 1)
            athlete.duesStatus = "Plan"
        } else {
            athlete.installmentsPaid = athlete.installmentsTotal
            athlete.duesStatus = "Paid"
        }
        try? ctx.save()
        Toast.show("Paid \(DuesCalculator.formatMoney(payCents)) · Receipt \(receiptNum) saved")
        dismiss()
    }
}

private struct DuesReceiptsSheet: View {
    let gym: Gym
    let athlete: TeamAthlete
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(athlete.receipts) { r in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(r.receiptNumber).font(.headline).foregroundStyle(Color.ink)
                            Spacer()
                            Text(DuesCalculator.formatMoney(r.amountCents))
                                .font(.headline.weight(.heavy))
                                .foregroundStyle(Color.sbGreen)
                        }
                        Text("\(r.method.rawValue) · Paid by \(r.paidBy)")
                            .font(.caption)
                            .foregroundStyle(Color.muted)
                        Text("\(Fmt.longDate(r.paidAt)) · \(r.note)")
                            .font(.caption2)
                            .foregroundStyle(Color.muted)
                        ShareLink(item: DuesCalculator.makeReceiptText(gymName: gym.name, athleteName: athlete.fullName, receipt: r)) {
                            Label("Share Receipt", systemImage: "square.and.arrow.up")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(Color.sbGreen)
                        }
                        .padding(.top, 2)
                    }
                    .padding(.vertical, 4)
                }
            }
            .navigationTitle("Payment Receipts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}
