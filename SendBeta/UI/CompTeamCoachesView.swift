import SwiftUI
import SwiftData

/// Multi-Coach Staff & Verification Hub inside a gym's Comp Team:
/// - Lists all verified coaches (Head, Part-Time, Assistant, Sub) with their schedules & groups covered.
/// - Displays Pending Coach Verification requests so the Gym Admin / Head Coach can verify or decline.
/// - Lets verified coaches share the Gym Coach Verification Code (`COACH-2026`) or directly invite/add co-coaches.
struct CompTeamCoachesSection: View {
    let gym: Gym
    let coaches: [TeamCoachMember]
    let isAdmin: Bool
    let hasCoachAccess: Bool
    let currentCoachName: String

    @Environment(\.modelContext) private var ctx
    @Environment(AuthManager.self) private var auth
    @State private var showAddCoach = false

    private var verifiedCoaches: [TeamCoachMember] {
        coaches.filter { $0.verificationStatus == "Verified" }
    }

    private var pendingCoaches: [TeamCoachMember] {
        coaches.filter { $0.verificationStatus == "Pending" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Eyebrow("Multi-coach team")
                    Text("Coaching Staff (\(verifiedCoaches.count))").font(.headline).foregroundStyle(Color.ink)
                }
                Spacer()
                if hasCoachAccess {
                    Button { showAddCoach = true } label: {
                        Label("Add Coach", systemImage: "person.badge.plus")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Color.ink)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.lime, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

            // Shareable Coach Invite & Verification Code card (for part-time / assistant coaches)
            if hasCoachAccess {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Eyebrow("Co-coach onboarding")
                            Text("Gym Coach Verification Code").font(.subheadline.weight(.bold)).foregroundStyle(Color.ink)
                        }
                        Spacer()
                        Text(AuthManager.coachVerifyCode)
                            .font(.subheadline.weight(.heavy).monospaced())
                            .foregroundStyle(Color.ink)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.lime, in: Capsule())
                    }
                    Text("Not coaching full-time? Share this code with assistant or part-time coaches when they sign up as Team Coach so they verify instantly and can cover practices, add comp kids, and sign notes.")
                        .font(.caption)
                        .foregroundStyle(Color.muted)
                    ShareLink(
                        item: "Join the \(gym.name) coaching staff on SendBeta! Create a Team Coach account and enter verification code \(AuthManager.coachVerifyCode)."
                    ) {
                        Label("Share Coach Invite & Code", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(OutlineButtonStyle(compact: true))
                }
                .card()
            }

            // Pending Coach Verification Queue (Head Coach / Gym Admin)
            if isAdmin && !pendingCoaches.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("PENDING COACH VERIFICATION (\(pendingCoaches.count))", systemImage: "person.badge.clock.fill")
                            .font(.caption2.weight(.heavy))
                            .foregroundStyle(Color.coral)
                        Spacer()
                    }
                    ForEach(pendingCoaches) { coach in
                        pendingCoachCard(coach)
                    }
                }
            }

            // Verified Coaching Staff List
            VStack(alignment: .leading, spacing: 10) {
                Eyebrow("Verified coaches · shared team access")
                if verifiedCoaches.isEmpty {
                    Text("No verified coaches yet. Tap Add Coach to add your head coach and part-time assistants.")
                        .font(.subheadline)
                        .foregroundStyle(Color.muted)
                        .card()
                } else {
                    ForEach(verifiedCoaches) { coach in
                        verifiedCoachCard(coach)
                    }
                }
            }
        }
        .sheet(isPresented: $showAddCoach) {
            AddCoCoachSheet(gymName: gym.name, verifiedBy: currentCoachName, canAutoVerify: isAdmin || hasCoachAccess)
                .presentationDetents([.large])
        }
    }

    private func pendingCoachCard(_ coach: TeamCoachMember) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                Text(coach.initials)
                    .font(.subheadline.weight(.heavy))
                    .foregroundStyle(Color.ink)
                    .frame(width: 42, height: 42)
                    .background(Color.coral.opacity(0.45), in: Circle())

                VStack(alignment: .leading, spacing: 2) {
                    Text(coach.fullName).font(.headline).foregroundStyle(Color.ink)
                    Text("\(coach.coachRole) · @\(coach.handle) · \(coach.email)")
                        .font(.caption)
                        .foregroundStyle(Color.muted)
                    Text("Credentials: \(coach.credentials)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.ink)
                    Text("Availability: \(coach.availability)")
                        .font(.caption2)
                        .foregroundStyle(Color.muted)
                }
                Spacer()
            }

            HStack(spacing: 8) {
                Button {
                    coach.verificationStatus = "Verified"
                    coach.verifiedBy = currentCoachName
                    coach.verifiedAt = .now
                    try? ctx.save()
                    auth.markCoachAccountVerified(email: coach.email)
                    Toast.show("Verified \(coach.fullName) as a coach ✓")
                } label: {
                    Label("Verify Coach ✓", systemImage: "checkmark.seal.fill")
                }
                .buttonStyle(PrimaryButtonStyle(compact: true))

                Button(role: .destructive) {
                    coach.verificationStatus = "Declined"
                    try? ctx.save()
                    Toast.show("Declined \(coach.fullName)'s request")
                } label: {
                    Text("Decline")
                }
                .buttonStyle(OutlineButtonStyle(compact: true))
            }
        }
        .padding(14)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Color.coral.opacity(0.55), lineWidth: 1.5))
    }

    private func verifiedCoachCard(_ coach: TeamCoachMember) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text(coach.initials)
                    .font(.subheadline.weight(.heavy))
                    .foregroundStyle(Color.ink)
                    .frame(width: 44, height: 44)
                    .background(coach.coachRole == "Head Coach" ? Color.lime : Color(hex: 0x4ECDC4), in: Circle())

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(coach.fullName).font(.headline).foregroundStyle(Color.ink)
                        Label("Verified", systemImage: "checkmark.seal.fill")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Color.sbGreen)
                    }
                    Text("\(coach.coachRole) · @\(coach.handle)")
                        .font(.caption)
                        .foregroundStyle(Color.muted)
                }
                Spacer()
            }

            HStack(spacing: 6) {
                Image(systemName: "clock.fill").foregroundStyle(Color.sbGreen)
                Text(coach.availability).font(.caption.weight(.semibold)).foregroundStyle(Color.ink)
            }

            Text("\(coach.specialty) · \(coach.credentials)")
                .font(.caption)
                .foregroundStyle(Color.muted)

            if !coach.assignedGroups.isEmpty {
                HStack(spacing: 6) {
                    Text("Covers:")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Color.muted)
                    ForEach(coach.assignedGroups, id: \.self) { g in
                        Text(g)
                            .font(.caption2.weight(.heavy))
                            .foregroundStyle(Color.ink)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.paper, in: Capsule())
                    }
                }
            }
        }
        .card(padding: 14)
    }
}

private struct AddCoCoachSheet: View {
    let gymName: String
    let verifiedBy: String
    let canAutoVerify: Bool

    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss

    @State private var fullName = ""
    @State private var email = ""
    @State private var coachRole = "Part-Time Coach"
    @State private var availability = "Mon/Wed 5:30–8 PM"
    @State private var specialty = "Bouldering & Technique"
    @State private var credentials = "CEC Level 1 · First Aid"
    @State private var selectedGroups: Set<String> = ["U15", "U17"]
    @State private var verifyNow = true

    private let roles = ["Head Coach", "Part-Time Coach", "Assistant Coach", "Guest / Sub Coach"]
    private let allGroups = ["U11", "U13", "U15", "U17", "U19"]

    var body: some View {
        NavigationStack {
            Form {
                Section("Coach Details") {
                    TextField("Full Name (e.g. Jordan Kim)", text: $fullName)
                    TextField("Email", text: $email)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Picker("Role", selection: $coachRole) {
                        ForEach(roles, id: \.self) { Text($0).tag($0) }
                    }
                    TextField("Schedule / Availability", text: $availability)
                    TextField("Specialty", text: $specialty)
                    TextField("Credentials / Certs", text: $credentials)
                }

                Section("Groups Covered") {
                    FlowLayout(spacing: 8) {
                        ForEach(allGroups, id: \.self) { g in
                            Button {
                                if selectedGroups.contains(g) { selectedGroups.remove(g) } else { selectedGroups.insert(g) }
                            } label: {
                                ChipLabel(text: g, selected: selectedGroups.contains(g))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }

                if canAutoVerify {
                    Section("Verification") {
                        Toggle("Mark Verified immediately", isOn: $verifyNow)
                    }
                }
            }
            .navigationTitle("Add Co-Coach")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { saveCoach() }
                        .fontWeight(.bold)
                        .disabled(fullName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private func saveCoach() {
        let cleanName = fullName.trimmingCharacters(in: .whitespacesAndNewlines)
        let handle = cleanName.lowercased().replacingOccurrences(of: " ", with: "_").filter { $0.isLetter || $0.isNumber || $0 == "_" }
        let verified = canAutoVerify && verifyNow
        ctx.insert(TeamCoachMember(
            gymName: gymName,
            fullName: cleanName,
            handle: handle.isEmpty ? "coach_\(Int.random(in: 10...99))" : handle,
            email: email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            coachRole: coachRole,
            specialty: specialty,
            availability: availability,
            credentials: credentials,
            assignedGroups: selectedGroups.isEmpty ? ["U15", "U17"] : selectedGroups.sorted(),
            verificationStatus: verified ? "Verified" : "Pending",
            verifiedBy: verified ? verifiedBy : "",
            verifiedAt: verified ? .now : nil
        ))
        try? ctx.save()
        Toast.show(verified ? "Added & verified \(cleanName) ✓" : "Added \(cleanName) as pending verification")
        dismiss()
    }
}
