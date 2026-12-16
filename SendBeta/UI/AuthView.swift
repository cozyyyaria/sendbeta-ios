import SwiftUI
import SwiftData

/// Sign In & Create Account flow with built-in Admin and Test accounts for instant role testing.
struct AuthView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case signIn = "Sign In"
        case signUp = "Create Account"
        var id: String { rawValue }
    }

    @Environment(AuthManager.self) private var auth
    @Environment(\.modelContext) private var ctx
    @Query(sort: \Gym.sortOrder) private var gyms: [Gym]

    @State private var mode: Mode = .signIn
    @State private var displayName = ""
    @State private var handle = ""
    @State private var email = ""
    @State private var password = ""
    @State private var selectedRole: AccountRole = .climber
    @State private var adminCode = ""
    @State private var coachCredentials = ""
    @State private var coachAvailability = ""
    @State private var coachSpecialty = ""
    @State private var homeCity = "Toronto, ON"
    @State private var homeGymName = "The Rock Oasis"
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                brandHeader

                Picker("Mode", selection: $mode) {
                    ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .onChange(of: mode) { _, _ in errorMessage = nil }

                if mode == .signIn {
                    signInCard
                } else {
                    signUpCard
                }

                quickAccessCard
            }
            .padding(20)
        }
        .background(Color.paper.ignoresSafeArea())
        .onAppear {
            if let first = gyms.first, homeGymName.isEmpty {
                homeGymName = first.name
            }
        }
    }

    // MARK: - Header

    private var brandHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "triangle.fill")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(Color.ink)
                    .frame(width: 48, height: 48)
                    .background(Color.lime, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Eyebrow("Welcome to SendBeta", color: .lime)
                    Text("Climb smarter beta.")
                        .font(.title2.weight(.heavy))
                        .foregroundStyle(.white)
                }
                Spacer()
            }
            Text("Sign in to join your climbing gym, log sends, annotate wall photos, or manage your comp team.")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.78))
        }
        .padding(18)
        .background(Color.ink, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    // MARK: - Sign In Card

    private var signInCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Eyebrow("Account Sign In")

            inputField("Email", text: $email, icon: "envelope.fill", keyboard: .emailAddress)
            secureField("Password", text: $password)

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.danger)
            }

            Button {
                submitSignIn()
            } label: {
                Label("Sign In", systemImage: "arrow.right.circle.fill")
            }
            .buttonStyle(PrimaryButtonStyle())
            .padding(.top, 4)
        }
        .card()
    }

    // MARK: - Create Account Card

    private var signUpCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Eyebrow("Create Your Account")

            inputField("Full Name (e.g. Alex Rivera)", text: $displayName, icon: "person.fill", capitalize: true)
            inputField("Handle (e.g. alex_climbs)", text: $handle, icon: "at")
            inputField("Email", text: $email, icon: "envelope.fill", keyboard: .emailAddress)
            secureField("Password (min 6 chars)", text: $password)

            VStack(alignment: .leading, spacing: 6) {
                Text("Account Type")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.muted)
                Picker("Role", selection: $selectedRole) {
                    ForEach(AccountRole.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.paper, in: RoundedRectangle(cornerRadius: 12))
            }

            if selectedRole == .admin {
                VStack(alignment: .leading, spacing: 4) {
                    inputField("Admin Invite Code", text: $adminCode, icon: "lock.shield.fill")
                    Text("Head Coach / Gym Admin code: \(AuthManager.adminInviteCode)")
                        .font(.caption2)
                        .foregroundStyle(Color.muted)
                }
            } else if selectedRole == .coach {
                VStack(alignment: .leading, spacing: 8) {
                    inputField("Certifications (e.g. CEC L1, First Aid)", text: $coachCredentials, icon: "checkmark.seal.fill", capitalize: true)
                    inputField("Availability (e.g. Part-Time Tue/Thu)", text: $coachAvailability, icon: "clock.fill", capitalize: true)
                    inputField("Specialty (e.g. Footwork & Slab)", text: $coachSpecialty, icon: "figure.climbing", capitalize: true)
                    inputField("Gym Coach Code (optional for instant verify)", text: $adminCode, icon: "key.fill")
                    Text("Have code \(AuthManager.coachVerifyCode)? Enter it for instant verification — or leave blank to send a verification request to your gym's Head Coach.")
                        .font(.caption2)
                        .foregroundStyle(Color.muted)
                }
            }

            inputField("Home City", text: $homeCity, icon: "mappin.and.ellipse", capitalize: true)

            if !gyms.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Home Climbing Gym")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.muted)
                    Picker("Home Gym", selection: $homeGymName) {
                        ForEach(gyms) { g in
                            Text(g.name).tag(g.name)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.paper, in: RoundedRectangle(cornerRadius: 12))
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.danger)
            }

            Button {
                submitSignUp()
            } label: {
                Label("Create Account & Join Gym", systemImage: "person.badge.plus")
            }
            .buttonStyle(PrimaryButtonStyle())
            .padding(.top, 4)
        }
        .card()
    }

    // MARK: - Quick Access: Admin & Test Accounts

    private var quickAccessCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Eyebrow("Quick Sign In · Admin & Test Accounts")
            Text("Tap any account below to sign in instantly, or use its email & password above.")
                .font(.caption)
                .foregroundStyle(Color.muted)

            quickAccountRow(
                title: "Head Coach / Admin (Ariana)",
                credentials: "admin@sendbeta.app · admin123",
                badge: "ADMIN",
                badgeColor: .lime,
                email: "admin@sendbeta.app"
            )
            Divider()
            quickAccountRow(
                title: "Part-Time Coach (Devon)",
                credentials: "coach@sendbeta.app · coach123",
                badge: "COACH",
                badgeColor: Color(hex: 0x4ECDC4),
                email: "coach@sendbeta.app"
            )
            Divider()
            quickAccountRow(
                title: "Test Climber Account",
                credentials: "test@sendbeta.app · test123",
                badge: "TEST",
                badgeColor: .sbBlue,
                email: "test@sendbeta.app"
            )
            Divider()
            quickAccountRow(
                title: "Test Parent Account",
                credentials: "parent@sendbeta.app · parent123",
                badge: "PARENT",
                badgeColor: .violet,
                email: "parent@sendbeta.app"
            )
        }
        .card()
    }

    private func quickAccountRow(title: String, credentials: String, badge: String, badgeColor: Color, email: String) -> some View {
        Button {
            if let acc = auth.quickSignIn(email: email, ctx: ctx) {
                Toast.show("Signed in as \(acc.displayName) (\(acc.role.shortBadge))")
            }
        } label: {
            HStack(spacing: 12) {
                Text(badge)
                    .font(.system(size: 10, weight: .heavy))
                    .foregroundStyle(Color.ink)
                    .frame(width: 56, height: 30)
                    .background(badgeColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.bold)).foregroundStyle(Color.ink)
                    Text(credentials).font(.caption2.monospaced()).foregroundStyle(Color.muted)
                }
                Spacer()
                Image(systemName: "arrow.right.circle.fill")
                    .font(.title3)
                    .foregroundStyle(Color.ink)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Helpers

    private func inputField(_ placeholder: String, text: Binding<String>, icon: String, keyboard: UIKeyboardType = .default, capitalize: Bool = false) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(Color.muted)
                .frame(width: 20)
            TextField(placeholder, text: text)
                .keyboardType(keyboard)
                .textInputAutocapitalization(capitalize ? .words : .never)
                .autocorrectionDisabled()
        }
        .padding(12)
        .background(Color.paper, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func secureField(_ placeholder: String, text: Binding<String>) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.fill")
                .foregroundStyle(Color.muted)
                .frame(width: 20)
            SecureField(placeholder, text: text)
        }
        .padding(12)
        .background(Color.paper, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func submitSignIn() {
        errorMessage = nil
        do {
            let acc = try auth.signIn(email: email, password: password, ctx: ctx)
            Toast.show("Welcome back, \(acc.displayName)!")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func submitSignUp() {
        errorMessage = nil
        do {
            let acc = try auth.createAccount(
                displayName: displayName,
                handle: handle,
                email: email,
                password: password,
                role: selectedRole,
                adminCode: adminCode,
                coachCredentials: coachCredentials,
                coachAvailability: coachAvailability,
                coachSpecialty: coachSpecialty,
                homeCity: homeCity,
                homeGymName: homeGymName,
                ctx: ctx
            )
            if acc.role == .coach && !acc.isCoachVerified {
                Toast.show("Coach account created — awaiting Head Coach verification")
            } else {
                Toast.show("Account created! Welcome, \(acc.displayName)")
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
