import SwiftUI
import SwiftData

// MARK: - Calendar & Wallside Attendance

struct CompTeamCalendarSection: View {
    let gym: Gym
    let role: TeamRolePerspective
    let roster: [TeamAthlete]
    let currentAthlete: TeamAthlete?
    let events: [TeamCalendarEvent]

    @Environment(\.modelContext) private var ctx
    @State private var showNewEvent = false
    @State private var rsvpEvent: TeamCalendarEvent?
    @State private var expandedAttendanceId: PersistentIdentifier?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Eyebrow("Season calendar")
                    Text("Practices, Comps & Attendance").font(.headline).foregroundStyle(Color.ink)
                }
                Spacer()
                if role == .coach {
                    Button { showNewEvent = true } label: {
                        Label("Add Event", systemImage: "plus")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Color.ink)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.lime, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

            if events.isEmpty {
                Text("No team practices or events scheduled yet.")
                    .font(.subheadline)
                    .foregroundStyle(Color.muted)
                    .card()
            } else {
                ForEach(events) { event in
                    eventCard(event)
                }
            }
        }
        .sheet(isPresented: $showNewEvent) {
            NewTeamEventSheet(gymName: gym.name)
                .presentationDetents([.medium])
        }
        .sheet(item: $rsvpEvent) { ev in
            if let athlete = currentAthlete {
                EventRSVPSheet(event: ev, athlete: athlete)
                    .presentationDetents([.medium])
            }
        }
    }

    private func eventCard(_ event: TeamCalendarEvent) -> some View {
        let rsvps = event.rsvps
        let attendance = event.attendance
        let goingCount = rsvps.filter { $0.response == .going }.count
        let presentCount = attendance.values.filter { $0 == .present || $0 == .late }.count
        let myRSVP = currentAthlete.flatMap { a in rsvps.first { $0.athleteHandle.caseInsensitiveCompare(a.handle) == .orderedSame } }
        let isTakingAttendance = expandedAttendanceId == event.persistentModelID

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(event.kind.uppercased())
                            .font(.system(size: 9, weight: .heavy))
                            .foregroundStyle(Color.ink)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(kindColor(event.kind), in: Capsule())
                        Text("\(Fmt.shortDate(event.startDate)) · \(Fmt.timeOfDay(event.startDate)) – \(Fmt.timeOfDay(event.endDate))")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.muted)
                    }
                    Text(event.title).font(.headline).foregroundStyle(Color.ink)
                    Label(event.location, systemImage: "mappin.and.ellipse")
                        .font(.caption)
                        .foregroundStyle(Color.muted)
                }
                Spacer()
            }

            if !event.notes.isEmpty {
                Text(event.notes).font(.caption).foregroundStyle(Color.ink.opacity(0.85))
            }

            HStack(spacing: 12) {
                Label("\(goingCount) Going", systemImage: "hand.thumbsup.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.sbGreen)
                if presentCount > 0 {
                    Label("\(presentCount)/\(roster.count) Present", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.ink)
                }
                Spacer()
            }

            // RSVP reasons from athletes who can't make it / late
            let withReasons = rsvps.filter { !$0.reason.trimmingCharacters(in: .whitespaces).isEmpty }
            if !withReasons.isEmpty && role == .coach {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(withReasons) { r in
                        Text("\(r.athleteName) (\(r.response.rawValue)): \"\(r.reason)\"")
                            .font(.caption2)
                            .foregroundStyle(Color.muted)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.paper, in: RoundedRectangle(cornerRadius: 10))
            }

            if role == .coach {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        expandedAttendanceId = isTakingAttendance ? nil : event.persistentModelID
                    }
                } label: {
                    Label(isTakingAttendance ? "Hide Wallside Attendance" : "Take Attendance at the Wall",
                          systemImage: "person.badge.clock.fill")
                }
                .buttonStyle(PrimaryButtonStyle(compact: true))

                if isTakingAttendance {
                    VStack(spacing: 6) {
                        ForEach(roster) { athlete in
                            let key = athlete.handle.lowercased()
                            let status = attendance[key] ?? .unmarked
                            let rsvp = rsvps.first { $0.athleteHandle.caseInsensitiveCompare(athlete.handle) == .orderedSame }
                            Button {
                                var next = event.attendance
                                next[key] = status.next
                                event.attendance = next
                                try? ctx.save()
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(athlete.fullName).font(.subheadline.weight(.bold)).foregroundStyle(Color.ink)
                                        Text("\(athlete.ageGroup) · RSVP: \(rsvp?.response.rawValue ?? "No reply")")
                                            .font(.caption2)
                                            .foregroundStyle(Color.muted)
                                    }
                                    Spacer()
                                    Text(status.rawValue)
                                        .font(.caption.weight(.heavy))
                                        .foregroundStyle(status == .present || status == .absent ? .white : Color.ink)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(attendanceColor(status), in: Capsule())
                                }
                                .padding(9)
                                .background(Color.paper, in: RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            } else if currentAthlete != nil {
                Button { rsvpEvent = event } label: {
                    Label(myRSVP.map { "RSVP: \($0.response.rawValue) (Tap to update)" } ?? "RSVP with a Reason",
                          systemImage: "calendar.badge.checkmark")
                }
                .buttonStyle(PrimaryButtonStyle(compact: true))
            }
        }
        .card()
    }

    private func kindColor(_ kind: String) -> Color {
        switch kind {
        case "Practice": .lime
        case "Mock Comp": .gold
        case "Team Night": .violet
        default: .sbBlue
        }
    }

    private func attendanceColor(_ status: AttendanceStatus) -> Color {
        switch status {
        case .unmarked: .white
        case .present: .sbGreen
        case .late: .gold
        case .absent: .danger
        }
    }
}

private struct EventRSVPSheet: View {
    let event: TeamCalendarEvent
    let athlete: TeamAthlete
    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss

    @State private var response: RSVPResponse = .going
    @State private var reason = ""

    var body: some View {
        NavigationStack {
            Form {
                Section(event.title) {
                    Picker("Response", selection: $response) {
                        ForEach(RSVPResponse.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    TextField("Reason or note (e.g. 10 min late from school)", text: $reason)
                }
            }
            .navigationTitle("RSVP")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save RSVP") {
                        var list = event.rsvps
                        list.removeAll { $0.athleteHandle.caseInsensitiveCompare(athlete.handle) == .orderedSame }
                        list.append(EventRSVP(
                            athleteName: athlete.fullName,
                            athleteHandle: athlete.handle,
                            response: response,
                            reason: reason.trimmingCharacters(in: .whitespacesAndNewlines)
                        ))
                        event.rsvps = list
                        try? ctx.save()
                        Toast.show("RSVP saved: \(response.rawValue)")
                        dismiss()
                    }
                    .fontWeight(.bold)
                }
            }
            .onAppear {
                if let existing = event.rsvps.first(where: { $0.athleteHandle.caseInsensitiveCompare(athlete.handle) == .orderedSame }) {
                    response = existing.response
                    reason = existing.reason
                }
            }
        }
    }
}

private struct NewTeamEventSheet: View {
    let gymName: String
    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss

    @State private var title = ""
    @State private var kind = "Practice"
    @State private var location = "Main Comp Wall"
    @State private var startDate = Date().addingTimeInterval(86_400)
    @State private var durationHours = 2
    @State private var notes = ""

    private let kinds = ["Practice", "Mock Comp", "Team Night", "Away Comp"]

    var body: some View {
        NavigationStack {
            Form {
                Section("Event") {
                    TextField("Title (e.g. Friday Comp Simulation)", text: $title)
                    Picker("Type", selection: $kind) {
                        ForEach(kinds, id: \.self) { Text($0).tag($0) }
                    }
                    TextField("Location / Wall", text: $location)
                    DatePicker("Starts", selection: $startDate)
                    Stepper("Duration: \(durationHours) hr", value: $durationHours, in: 1...8)
                    TextField("Notes for athletes & parents", text: $notes)
                }
            }
            .navigationTitle("New Team Event")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !clean.isEmpty else { return }
                        ctx.insert(TeamCalendarEvent(
                            gymName: gymName,
                            title: clean,
                            kind: kind,
                            startDate: startDate,
                            endDate: startDate.addingTimeInterval(Double(durationHours) * 3600),
                            location: location,
                            notes: notes
                        ))
                        try? ctx.save()
                        Toast.show("Added \(clean) to calendar")
                        dismiss()
                    }
                    .fontWeight(.bold)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

// MARK: - Registration Requests, Waivers, Team News, Files & Read Receipts

struct CompTeamAdminSection: View {
    let gym: Gym
    let role: TeamRolePerspective
    let roster: [TeamAthlete]
    let currentAthlete: TeamAthlete?
    let coachName: String
    let requests: [TeamRegistrationRequest]
    let news: [TeamNewsItem]

    @Environment(\.modelContext) private var ctx
    @State private var showRegisterSheet = false
    @State private var showNewNewsSheet = false
    @State private var expandedReceiptsId: PersistentIdentifier?

    private var pendingRequests: [TeamRegistrationRequest] {
        requests.filter { $0.status == "Pending" }
    }

    private var registrationShareLink: String {
        let slug = gym.name.lowercased().replacingOccurrences(of: " ", with: "-").filter { $0.isLetter || $0.isNumber || $0 == "-" }
        return "https://sendbeta.app/team/register/\(slug)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            // 1. News, Files & Read Receipts
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Eyebrow("News & files")
                        Text("Announcements & Read Receipts").font(.headline).foregroundStyle(Color.ink)
                    }
                    Spacer()
                    if role == .coach {
                        Button { showNewNewsSheet = true } label: {
                            Label("Post", systemImage: "square.and.pencil")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(Color.ink)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Color.lime, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }

                if news.isEmpty {
                    Text("Post team news, comp rules, trip forms, and beta videos with live read receipts.")
                        .font(.subheadline)
                        .foregroundStyle(Color.muted)
                        .card()
                } else {
                    ForEach(news) { item in
                        newsCard(item)
                    }
                }
            }

            // 2. Online Registration & Waivers
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Eyebrow("Registration & waivers")
                        Text(role == .coach ? "Family Registration Requests" : "Register & Sign Waiver")
                            .font(.headline)
                            .foregroundStyle(Color.ink)
                    }
                    Spacer()
                }

                // One-link share & in-app registration form
                VStack(alignment: .leading, spacing: 10) {
                    Text("Share one link so families register their athletes and sign liability waivers online. Every signature is kept on record.")
                        .font(.caption)
                        .foregroundStyle(Color.muted)
                    HStack(spacing: 8) {
                        ShareLink(item: "Register for \(gym.name) Comp Team & sign waiver online: \(registrationShareLink)") {
                            Label("Share Link", systemImage: "link")
                        }
                        .buttonStyle(OutlineButtonStyle(compact: true))

                        Button { showRegisterSheet = true } label: {
                            Label("Open Waiver Form", systemImage: "signature")
                        }
                        .buttonStyle(PrimaryButtonStyle(compact: true))
                    }
                }
                .card()

                if role == .coach {
                    if pendingRequests.isEmpty {
                        Label("All registration requests reviewed ✓", systemImage: "checkmark.seal.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.sbGreen)
                            .card()
                    } else {
                        ForEach(pendingRequests) { req in
                            registrationRequestCard(req)
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showRegisterSheet) {
            OnlineRegistrationWaiverSheet(gymName: gym.name)
                .presentationDetents([.large])
        }
        .sheet(isPresented: $showNewNewsSheet) {
            NewTeamNewsSheet(gymName: gym.name, coachName: coachName)
                .presentationDetents([.medium])
        }
    }

    private func newsCard(_ item: TeamNewsItem) -> some View {
        let readers = item.readByHandles
        let total = max(roster.count, 1)
        let readAthletes = roster.filter { readers.contains($0.handle.lowercased()) }
        let unreadAthletes = roster.filter { !readers.contains($0.handle.lowercased()) }
        let myHandle = currentAthlete?.handle.lowercased() ?? "cozyyyaria"
        let iRead = readers.contains(myHandle)
        let showWho = expandedReceiptsId == item.persistentModelID

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(item.authorName).font(.caption.weight(.bold)).foregroundStyle(Color.sbGreen)
                Spacer()
                Text(Fmt.shortDate(item.createdAt)).font(.caption2).foregroundStyle(Color.muted)
            }
            Text(item.title).font(.headline).foregroundStyle(Color.ink)
            Text(item.body).font(.subheadline).foregroundStyle(Color.ink.opacity(0.85))

            if !item.attachmentTitle.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: item.attachmentKind.contains("Video") ? "play.rectangle.fill" : "doc.text.fill")
                        .foregroundStyle(Color.ink)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.attachmentTitle).font(.caption.weight(.bold)).foregroundStyle(Color.ink)
                        Text(item.attachmentKind.isEmpty ? "Team File" : item.attachmentKind)
                            .font(.caption2)
                            .foregroundStyle(Color.muted)
                    }
                    Spacer()
                    Button("Open") {
                        var set = item.readByHandles
                        set.insert(myHandle)
                        item.readByHandles = set
                        try? ctx.save()
                        Toast.show("Opened \(item.attachmentTitle) — marked as read")
                    }
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.ink)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.lime, in: Capsule())
                    .buttonStyle(.plain)
                }
                .padding(10)
                .background(Color.paper, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            Divider()

            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        expandedReceiptsId = showWho ? nil : item.persistentModelID
                    }
                } label: {
                    Label("\(readAthletes.count) of \(total) said Got it", systemImage: "checkmark.bubble.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(unreadAthletes.isEmpty ? Color.sbGreen : Color.ink)
                }
                .buttonStyle(.plain)

                Spacer()

                if role == .coach {
                    if !unreadAthletes.isEmpty {
                        Button {
                            item.lastRemindedAt = .now
                            try? ctx.save()
                            Toast.show("Reminded \(unreadAthletes.count) who \(unreadAthletes.count == 1 ? "hasn't" : "haven't") read this")
                        } label: {
                            Text("Remind \(unreadAthletes.count)")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(Color.ink)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 5)
                                .background(Color.lime, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                } else {
                    Button {
                        var set = item.readByHandles
                        if iRead { set.remove(myHandle) } else { set.insert(myHandle) }
                        item.readByHandles = set
                        try? ctx.save()
                        Toast.show(iRead ? "Unmarked" : "Marked Got it ✓")
                    } label: {
                        Label(iRead ? "Got it ✓" : "Tap Got it", systemImage: iRead ? "checkmark.circle.fill" : "hand.thumbsup")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(iRead ? .white : Color.ink)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(iRead ? Color.sbGreen : Color.lime, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

            if showWho {
                VStack(alignment: .leading, spacing: 4) {
                    if !unreadAthletes.isEmpty {
                        Text("Haven't confirmed: \(unreadAthletes.map(\.fullName).joined(separator: ", "))")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Color.coral)
                    }
                    if !readAthletes.isEmpty {
                        Text("Confirmed: \(readAthletes.map(\.fullName).joined(separator: ", "))")
                            .font(.caption2)
                            .foregroundStyle(Color.muted)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.paper, in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .card()
    }

    private func registrationRequestCard(_ req: TeamRegistrationRequest) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(req.athleteName).font(.headline).foregroundStyle(Color.ink)
                        Text(req.ageGroup)
                            .font(.caption2.weight(.heavy))
                            .foregroundStyle(Color.ink)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.paper, in: Capsule())
                    }
                    Text("Parent: \(req.parentName) · \(req.parentPhone)")
                        .font(.caption)
                        .foregroundStyle(Color.muted)
                    Text(req.parentEmail).font(.caption2).foregroundStyle(Color.muted)
                }
                Spacer()
                if req.waiverSigned {
                    Label("Waiver Signed", systemImage: "checkmark.seal.fill")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Color.sbGreen)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.sbGreen.opacity(0.14), in: Capsule())
                }
            }

            Text("Signed by \(req.waiverSignerName) on \(Fmt.shortDate(req.waiverSignedAt)) · Medical: \(req.medicalNotes)")
                .font(.caption2)
                .foregroundStyle(Color.muted)

            HStack(spacing: 8) {
                Button { approve(req) } label: {
                    Label("Approve & Add to Team", systemImage: "checkmark")
                }
                .buttonStyle(PrimaryButtonStyle(compact: true))

                Button(role: .destructive) {
                    req.status = "Declined"
                    try? ctx.save()
                    Toast.show("Declined \(req.athleteName)'s request")
                } label: {
                    Text("Decline")
                }
                .buttonStyle(OutlineButtonStyle(compact: true))
            }
        }
        .card()
    }

    private func approve(_ req: TeamRegistrationRequest) {
        req.status = "Approved"
        let handle = req.athleteName.lowercased().replacingOccurrences(of: " ", with: "_").filter { $0.isLetter || $0.isNumber || $0 == "_" }
        let newAthlete = TeamAthlete(
            gymName: req.gymName,
            fullName: req.athleteName,
            handle: handle.isEmpty ? "athlete_\(Int.random(in: 10...99))" : handle,
            ageGroup: req.ageGroup,
            parentName: req.parentName,
            parentEmail: req.parentEmail,
            parentPhone: req.parentPhone,
            emergencyContactName: req.emergencyContact,
            emergencyContactPhone: req.parentPhone,
            medicalNotes: req.medicalNotes,
            waiverSigned: req.waiverSigned,
            waiverSignedBy: req.waiverSignerName,
            waiverSignedAt: req.waiverSignedAt,
            duesStatus: "Pending"
        )
        ctx.insert(newAthlete)
        try? ctx.save()
        Toast.show("Approved \(req.athleteName) — added to \(req.ageGroup) roster!")
    }
}

private struct OnlineRegistrationWaiverSheet: View {
    let gymName: String
    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss

    @State private var athleteName = ""
    @State private var ageGroup = "U15"
    @State private var parentName = ""
    @State private var parentEmail = ""
    @State private var parentPhone = ""
    @State private var emergencyContact = ""
    @State private var medicalNotes = ""
    @State private var agreedWaiver = false
    @State private var signatureName = ""

    private let groups = ["U13", "U15", "U17", "U19"]

    var body: some View {
        NavigationStack {
            Form {
                Section("Athlete Information") {
                    TextField("Athlete Full Name", text: $athleteName)
                    Picker("Age Group", selection: $ageGroup) {
                        ForEach(groups, id: \.self) { Text($0).tag($0) }
                    }
                }
                Section("Parent / Guardian & Emergency") {
                    TextField("Parent Full Name", text: $parentName)
                    TextField("Parent Email", text: $parentEmail).keyboardType(.emailAddress).textInputAutocapitalization(.never)
                    TextField("Parent Phone", text: $parentPhone).keyboardType(.phonePad)
                    TextField("Emergency Contact (Name & Phone)", text: $emergencyContact)
                    TextField("Medical Notes / Allergies (Coaches Only)", text: $medicalNotes)
                }
                Section("Digital Liability Waiver") {
                    Text("I acknowledge the inherent risks of indoor & competitive climbing at \(gymName) and authorize emergency medical care if needed during team travel or competitions.")
                        .font(.caption)
                        .foregroundStyle(Color.muted)
                    Toggle("I accept the liability waiver", isOn: $agreedWaiver)
                    TextField("Type Full Legal Name to Sign", text: $signatureName)
                }
            }
            .navigationTitle("Team Registration")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Submit") {
                        ctx.insert(TeamRegistrationRequest(
                            gymName: gymName,
                            athleteName: athleteName.trimmingCharacters(in: .whitespacesAndNewlines),
                            ageGroup: ageGroup,
                            parentName: parentName.trimmingCharacters(in: .whitespacesAndNewlines),
                            parentEmail: parentEmail.trimmingCharacters(in: .whitespacesAndNewlines),
                            parentPhone: parentPhone.trimmingCharacters(in: .whitespacesAndNewlines),
                            emergencyContact: emergencyContact.isEmpty ? parentName : emergencyContact,
                            medicalNotes: medicalNotes.isEmpty ? "None reported" : medicalNotes,
                            waiverSigned: true,
                            waiverSignerName: signatureName.trimmingCharacters(in: .whitespacesAndNewlines)
                        ))
                        try? ctx.save()
                        Toast.show("Registration & signed waiver submitted for coach approval")
                        dismiss()
                    }
                    .fontWeight(.bold)
                    .disabled(athleteName.trimmingCharacters(in: .whitespaces).isEmpty || !agreedWaiver || signatureName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

private struct NewTeamNewsSheet: View {
    let gymName: String
    let coachName: String
    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss

    @State private var title = ""
    @State private var messageBody = ""
    @State private var attachmentTitle = ""
    @State private var attachmentKind = "Comp Rules PDF"

    private let attachmentKinds = ["Comp Rules PDF", "Trip Form", "Beta Video"]

    var body: some View {
        NavigationStack {
            Form {
                Section("Team Announcement") {
                    TextField("Headline", text: $title)
                    TextField("Message for athletes & parents…", text: $messageBody, axis: .vertical)
                        .lineLimit(3...6)
                }
                Section("Optional Attachment") {
                    TextField("File name (e.g. Finals_Schedule.pdf)", text: $attachmentTitle)
                    Picker("File Type", selection: $attachmentKind) {
                        ForEach(attachmentKinds, id: \.self) { Text($0).tag($0) }
                    }
                }
            }
            .navigationTitle("Post Team News")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Post") {
                        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !clean.isEmpty else { return }
                        ctx.insert(TeamNewsItem(
                            gymName: gymName,
                            title: clean,
                            body: messageBody.trimmingCharacters(in: .whitespacesAndNewlines),
                            authorName: coachName,
                            attachmentTitle: attachmentTitle.trimmingCharacters(in: .whitespacesAndNewlines),
                            attachmentKind: attachmentTitle.isEmpty ? "" : attachmentKind
                        ))
                        try? ctx.save()
                        Toast.show("Posted announcement with read receipts")
                        dismiss()
                    }
                    .fontWeight(.bold)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
