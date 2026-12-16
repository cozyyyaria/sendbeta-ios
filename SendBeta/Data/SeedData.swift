import Foundation
import SwiftData

/// Starter data inserted the first time the app runs (same as the Android SeedData):
///  - all 12 open climbing gyms in the City of Toronto (source: torontoclimbs.ca)
///  - 4 sample routes and a few attempts so the app isn't empty on first launch
enum SeedData {

    @MainActor
    static func seedIfNeeded(_ ctx: ModelContext) {
        let count = (try? ctx.fetchCount(FetchDescriptor<Gym>())) ?? 0
        if count == 0 {
            let gyms = makeGyms()
            for gym in gyms { ctx.insert(gym) }
            func gym(_ name: String) -> Gym? { gyms.first { $0.name == name } }

            let day: TimeInterval = 24 * 60 * 60
            let now = Date()

            let pink = route(ctx, "The Pink Arête", gym("The Rock Oasis"), "V5", "Arête,Balance", 4,
                             "Keep the left hip glued in through the arête. Trust the right toe, then drive through the heel before reaching.",
                             now - 20 * day)
            let dyno = route(ctx, "The Dyno Problem", gym("Basecamp Queen West"), "V4", "Dynamic,Overhang", 4,
                             "Load the legs, look at the target hold, commit fully.", now - 15 * day)
            let sloper = route(ctx, "Sloper Traverse", gym("Joe Rockhead's"), "V6", "Slopers,Overhang", 3,
                               "Hips close to the wall, keep tension through the toes.", now - 10 * day)
            let quiet = route(ctx, "Quiet Feet", gym("Boulderz Etobicoke"), "V3", "Slab,Crimps", 5,
                              "Silent feet drill: place each foot once.", now - 6 * day)

            attempt(ctx, pink, false, "Fell at the crux", 18_000, now - 12 * day)
            attempt(ctx, pink, true, "Sent it!", 22_000, now - 2 * day)
            attempt(ctx, dyno, false, "Short on the dyno", 9_000, now - 4 * day)
            attempt(ctx, sloper, false, "Slipped off the second sloper", 25_000, now - 3 * day)
            attempt(ctx, quiet, true, "Clean send", 31_000, now - 1 * day, isFlash: true)
        }

        seedCommunityIfNeeded(ctx)
        seedCompTeamIfNeeded(gymName: "The Rock Oasis", in: ctx)
        seedCoachesIfNeeded(gymName: "The Rock Oasis", in: ctx)
        try? ctx.save()
    }

    /// Seeds a realistic multi-coach staff (Head Coach + Part-Time Assistant Coaches + 1 Pending verification request)
    /// so gyms immediately see multi-coach shift coverage & verification in action.
    @MainActor
    static func seedCoachesIfNeeded(gymName: String, in ctx: ModelContext) {
        let existing = (try? ctx.fetch(FetchDescriptor<TeamCoachMember>())) ?? []
        guard !existing.contains(where: { $0.gymName.caseInsensitiveCompare(gymName) == .orderedSame }) else { return }

        let now = Date()
        let day: TimeInterval = 86_400

        let headCoach = TeamCoachMember(
            gymName: gymName,
            fullName: "Ariana Cruz",
            handle: "cozyyyaria",
            email: "admin@sendbeta.app",
            coachRole: "Head Coach",
            specialty: "Comp Strategy, Movement & Program Lead",
            availability: "Tue/Thu 5–8 PM · Sat Comps",
            credentials: "CEC Comp Coach · First Aid & CPR",
            assignedGroups: ["U15", "U17"],
            verificationStatus: "Verified",
            verifiedBy: "Gym Admin",
            verifiedAt: now - 90 * day,
            joinedAt: now - 90 * day
        )
        let partTimeCoach1 = TeamCoachMember(
            gymName: gymName,
            fullName: "Devon Brooks",
            handle: "coachdevon",
            email: "coach@sendbeta.app",
            coachRole: "Part-Time Coach",
            specialty: "Overhang Power & Coordination",
            availability: "Mon/Wed 5:30–8 PM · Sub Thu",
            credentials: "CEC Level 1 · SafeSport Certified",
            assignedGroups: ["U17"],
            verificationStatus: "Verified",
            verifiedBy: "Ariana Cruz",
            verifiedAt: now - 45 * day,
            joinedAt: now - 45 * day
        )
        let partTimeCoach2 = TeamCoachMember(
            gymName: gymName,
            fullName: "Maya Lin",
            handle: "mayasets",
            email: "maya@sendbeta.app",
            coachRole: "Assistant Coach",
            specialty: "Slab Footwork, Arêtes & Mock Setting",
            availability: "Thu 6–8 PM · Sun Practice",
            credentials: "Routesetter L2 · First Aid",
            assignedGroups: ["U15"],
            verificationStatus: "Verified",
            verifiedBy: "Ariana Cruz",
            verifiedAt: now - 30 * day,
            joinedAt: now - 30 * day
        )
        let pendingCoach = TeamCoachMember(
            gymName: gymName,
            fullName: "Samira Haddad",
            handle: "samira_climbs",
            email: "samira.coach@example.com",
            coachRole: "Part-Time Coach",
            specialty: "Youth Conditioning & Mobility",
            availability: "Wed 5–7:30 PM · Weekend Sub",
            credentials: "Kinesiology BSc · First Aid · Background Check ✓",
            assignedGroups: ["U13", "U15"],
            verificationStatus: "Pending",
            verifiedBy: "",
            verifiedAt: nil,
            joinedAt: now - 1 * day
        )

        for c in [headCoach, partTimeCoach1, partTimeCoach2, pendingCoach] {
            ctx.insert(c)
        }
    }

    /// Seeds realistic comp team data (roster across U15/U17, wall assignments, live & finished mock comps,
    /// dues with payment plans & sibling discounts, team practices, pending waiver registrations, and news with read receipts).
    @MainActor
    static func seedCompTeamIfNeeded(gymName: String, in ctx: ModelContext) {
        let existing = (try? ctx.fetch(FetchDescriptor<TeamAthlete>())) ?? []
        guard !existing.contains(where: { $0.gymName.caseInsensitiveCompare(gymName) == .orderedSame }) else { return }

        let now = Date()
        let day: TimeInterval = 86_400

        let a1 = TeamAthlete(
            gymName: gymName,
            fullName: "Ariana Cruz",
            handle: "cozyyyaria",
            ageGroup: "U17",
            parentName: "Elena Cruz",
            parentEmail: "elena.cruz@example.com",
            parentPhone: "(416) 555-0142",
            isLinkedChild: true,
            emergencyContactName: "Elena Cruz (Mother)",
            emergencyContactPhone: "(416) 555-0142",
            medicalNotes: "No known allergies. Tape left ring finger A2 on heavy crimp sessions.",
            waiverSigned: true,
            waiverSignedBy: "Elena Cruz",
            waiverSignedAt: now - 40 * day,
            coachNotes: [
                CoachNote(authorCoach: "Coach Maya", text: "Strong footwork on arêtes; push commitment on dynamic coordination moves.", createdAt: now - 6 * day),
                CoachNote(authorCoach: "Coach Devon", text: "Great pacing in Mock Comp #1 — kept rest intervals steady.", createdAt: now - 2 * day),
            ],
            duesAmountCents: 24000,
            siblingDiscountPercent: 0,
            paymentPlanEnabled: false,
            installmentsPaid: 1,
            installmentsTotal: 1,
            duesStatus: "Paid",
            duesDueDate: now - 10 * day,
            receipts: [
                DuesReceipt(receiptNumber: "SB-2026-1041", amountCents: 24000, method: .applePay, paidBy: "Elena Cruz", paidAt: now - 12 * day, note: "Winter Season Team Dues")
            ],
            joinedAt: now - 40 * day
        )

        let a2 = TeamAthlete(
            gymName: gymName,
            fullName: "Noah Chen",
            handle: "noah_c",
            ageGroup: "U17",
            parentName: "David Chen",
            parentEmail: "david.chen@example.com",
            parentPhone: "(416) 555-0188",
            emergencyContactName: "David Chen (Father)",
            emergencyContactPhone: "(416) 555-0188",
            medicalNotes: "Mild seasonal asthma — carries Ventolin inhaler in chalk bag.",
            waiverSigned: true,
            waiverSignedBy: "David Chen",
            waiverSignedAt: now - 38 * day,
            coachNotes: [
                CoachNote(authorCoach: "Coach Maya", text: "Explosive upper body; drill silent feet on slab warmups.", createdAt: now - 5 * day)
            ],
            duesAmountCents: 24000,
            siblingDiscountPercent: 15,
            paymentPlanEnabled: true,
            installmentsPaid: 1,
            installmentsTotal: 3,
            duesStatus: "Plan",
            duesDueDate: now + 5 * day,
            receipts: [
                DuesReceipt(receiptNumber: "SB-2026-1052", amountCents: 6800, method: .card, paidBy: "David Chen", paidAt: now - 20 * day, note: "Installment 1 of 3 (15% sibling discount)")
            ],
            joinedAt: now - 38 * day
        )

        let a3 = TeamAthlete(
            gymName: gymName,
            fullName: "Mila Chen",
            handle: "mila_c",
            ageGroup: "U15",
            parentName: "David Chen",
            parentEmail: "david.chen@example.com",
            parentPhone: "(416) 555-0188",
            emergencyContactName: "David Chen (Father)",
            emergencyContactPhone: "(416) 555-0188",
            medicalNotes: "None reported.",
            waiverSigned: true,
            waiverSignedBy: "David Chen",
            waiverSignedAt: now - 38 * day,
            coachNotes: [
                CoachNote(authorCoach: "Coach Maya", text: "Consistently flashes V3–V4 slabs. Ready to try U15 finals boulders.", createdAt: now - 3 * day)
            ],
            duesAmountCents: 24000,
            siblingDiscountPercent: 15,
            paymentPlanEnabled: false,
            installmentsPaid: 0,
            installmentsTotal: 1,
            duesStatus: "Overdue",
            duesDueDate: now - 4 * day,
            joinedAt: now - 38 * day
        )

        let a4 = TeamAthlete(
            gymName: gymName,
            fullName: "Lucas Tremblay",
            handle: "lucas_t",
            ageGroup: "U15",
            parentName: "Sophie Tremblay",
            parentEmail: "sophie.tremblay@example.com",
            parentPhone: "(416) 555-0194",
            emergencyContactName: "Sophie Tremblay (Mother)",
            emergencyContactPhone: "(416) 555-0194",
            medicalNotes: "Peanut allergy — carries EpiPen in front pocket of red pack.",
            waiverSigned: true,
            waiverSignedBy: "Sophie Tremblay",
            waiverSignedAt: now - 35 * day,
            coachNotes: [
                CoachNote(authorCoach: "Coach Devon", text: "Awesome reading on comp boulders; keep hips closer on steep roofs.", createdAt: now - 4 * day)
            ],
            duesAmountCents: 24000,
            siblingDiscountPercent: 0,
            paymentPlanEnabled: false,
            installmentsPaid: 1,
            installmentsTotal: 1,
            duesStatus: "Paid",
            duesDueDate: now - 10 * day,
            receipts: [
                DuesReceipt(receiptNumber: "SB-2026-1039", amountCents: 24000, method: .bankEFT, paidBy: "Sophie Tremblay", paidAt: now - 14 * day, note: "Winter Season Team Dues")
            ],
            joinedAt: now - 35 * day
        )

        let a5 = TeamAthlete(
            gymName: gymName,
            fullName: "Zara Okafor",
            handle: "zara_o",
            ageGroup: "U17",
            parentName: "Amara Okafor",
            parentEmail: "amara.okafor@example.com",
            parentPhone: "(647) 555-0129",
            emergencyContactName: "Amara Okafor (Mother)",
            emergencyContactPhone: "(647) 555-0129",
            medicalNotes: "None reported.",
            waiverSigned: true,
            waiverSignedBy: "Amara Okafor",
            waiverSignedAt: now - 30 * day,
            coachNotes: [
                CoachNote(authorCoach: "Coach Maya", text: "Leading the U17 group on overhang endurance.", createdAt: now - 1 * day)
            ],
            duesAmountCents: 24000,
            siblingDiscountPercent: 0,
            paymentPlanEnabled: false,
            installmentsPaid: 0,
            installmentsTotal: 1,
            duesStatus: "Pending",
            duesDueDate: now + 6 * day,
            joinedAt: now - 30 * day
        )

        for a in [a1, a2, a3, a4, a5] { ctx.insert(a) }

        // Training Assignment on the gym's own walls
        let assignment = TrainingAssignment(
            gymName: gymName,
            title: "Week 4 Comp Wall Circuit",
            targetScope: "Whole Team",
            targetValue: "All",
            dueDate: now + 4 * day,
            items: [
                AssignmentClimbItem(
                    routeName: "The Pink Arête",
                    grade: "V5",
                    goal: .send,
                    progressByAthlete: [
                        "cozyyyaria": .sent,
                        "noah_c": .sent,
                        "zara_o": .flashed,
                        "lucas_t": .pending,
                        "mila_c": .pending,
                    ]
                ),
                AssignmentClimbItem(
                    routeName: "Warmup Slab",
                    grade: "V3",
                    goal: .flash,
                    progressByAthlete: [
                        "cozyyyaria": .flashed,
                        "noah_c": .sent,
                        "zara_o": .flashed,
                        "lucas_t": .flashed,
                        "mila_c": .flashed,
                    ]
                ),
                AssignmentClimbItem(
                    routeName: "Cave Tension Pinch",
                    grade: "V4",
                    goal: .send,
                    progressByAthlete: [
                        "cozyyyaria": .pending,
                        "noah_c": .sent,
                        "zara_o": .sent,
                        "lucas_t": .sent,
                        "mila_c": .pending,
                    ]
                ),
            ],
            createdBy: "Coach Maya"
        )
        ctx.insert(assignment)

        // Finished Mock Comp #1 (feeds Season Standings)
        let b1 = MockCompBoulder(id: "mc1-b1", code: "M1", routeName: "Slab Balance #1", grade: "V3")
        let b2 = MockCompBoulder(id: "mc1-b2", code: "M2", routeName: "Volume Coordination", grade: "V4")
        let b3 = MockCompBoulder(id: "mc1-b3", code: "M3", routeName: "The Pink Arête", grade: "V5")
        let b4 = MockCompBoulder(id: "mc1-b4", code: "M4", routeName: "Cave Roof Finisher", grade: "V6")
        let comp1 = MockCompEvent(
            gymName: gymName,
            title: "Mock Comp #1 — Season Opener",
            seasonName: "Winter 2026 Season",
            date: now - 14 * day,
            status: "Finished",
            visibleToFamilies: true,
            ageGroups: ["U15", "U17"],
            boulders: [b1, b2, b3, b4],
            scores: [
                MockCompAthleteScore(athleteName: "Zara Okafor", athleteHandle: "zara_o", ageGroup: "U17", boulderScores: [
                    b1.id: .init(zone: true, top: true, attempts: 1),
                    b2.id: .init(zone: true, top: true, attempts: 1),
                    b3.id: .init(zone: true, top: true, attempts: 2),
                    b4.id: .init(zone: true, top: false, attempts: 3),
                ]),
                MockCompAthleteScore(athleteName: "Ariana Cruz", athleteHandle: "cozyyyaria", ageGroup: "U17", boulderScores: [
                    b1.id: .init(zone: true, top: true, attempts: 1),
                    b2.id: .init(zone: true, top: true, attempts: 2),
                    b3.id: .init(zone: true, top: true, attempts: 2),
                    b4.id: .init(zone: false, top: false, attempts: 2),
                ]),
                MockCompAthleteScore(athleteName: "Noah Chen", athleteHandle: "noah_c", ageGroup: "U17", boulderScores: [
                    b1.id: .init(zone: true, top: true, attempts: 2),
                    b2.id: .init(zone: true, top: true, attempts: 1),
                    b3.id: .init(zone: true, top: false, attempts: 4),
                    b4.id: .init(zone: false, top: false, attempts: 1),
                ]),
                MockCompAthleteScore(athleteName: "Lucas Tremblay", athleteHandle: "lucas_t", ageGroup: "U15", boulderScores: [
                    b1.id: .init(zone: true, top: true, attempts: 1),
                    b2.id: .init(zone: true, top: true, attempts: 2),
                    b3.id: .init(zone: true, top: false, attempts: 3),
                ]),
                MockCompAthleteScore(athleteName: "Mila Chen", athleteHandle: "mila_c", ageGroup: "U15", boulderScores: [
                    b1.id: .init(zone: true, top: true, attempts: 1),
                    b2.id: .init(zone: true, top: false, attempts: 2),
                ]),
            ]
        )
        ctx.insert(comp1)

        // Live Mock Comp #2 (athletes self-score on their phones)
        let lb1 = MockCompBoulder(id: "mc2-b1", code: "M1", routeName: "Dual-Tex Step-Up", grade: "V3")
        let lb2 = MockCompBoulder(id: "mc2-b2", code: "M2", routeName: "Heel Hook Arête", grade: "V4")
        let lb3 = MockCompBoulder(id: "mc2-b3", code: "M3", routeName: "Dynamic Paddle", grade: "V5")
        let lb4 = MockCompBoulder(id: "mc2-b4", code: "M4", routeName: "Overhang Crimp Rail", grade: "V6")
        let comp2 = MockCompEvent(
            gymName: gymName,
            title: "Mock Comp #2 — Mid-Season Qualifier",
            seasonName: "Winter 2026 Season",
            date: now,
            status: "Live",
            visibleToFamilies: true,
            ageGroups: ["U15", "U17"],
            boulders: [lb1, lb2, lb3, lb4],
            scores: [
                MockCompAthleteScore(athleteName: "Ariana Cruz", athleteHandle: "cozyyyaria", ageGroup: "U17", boulderScores: [
                    lb1.id: .init(zone: true, top: true, attempts: 1),
                    lb2.id: .init(zone: true, top: true, attempts: 2),
                ]),
                MockCompAthleteScore(athleteName: "Zara Okafor", athleteHandle: "zara_o", ageGroup: "U17", boulderScores: [
                    lb1.id: .init(zone: true, top: true, attempts: 1),
                    lb2.id: .init(zone: true, top: false, attempts: 2),
                ]),
                MockCompAthleteScore(athleteName: "Noah Chen", athleteHandle: "noah_c", ageGroup: "U17", boulderScores: [
                    lb1.id: .init(zone: true, top: true, attempts: 2),
                ]),
                MockCompAthleteScore(athleteName: "Mila Chen", athleteHandle: "mila_c", ageGroup: "U15", boulderScores: [
                    lb1.id: .init(zone: true, top: true, attempts: 1),
                    lb2.id: .init(zone: true, top: true, attempts: 1),
                ]),
                MockCompAthleteScore(athleteName: "Lucas Tremblay", athleteHandle: "lucas_t", ageGroup: "U15", boulderScores: [
                    lb1.id: .init(zone: true, top: true, attempts: 1),
                ]),
            ]
        )
        ctx.insert(comp2)

        // Calendar Events (Practices & Team Night with RSVPs and attendance)
        let ev1 = TeamCalendarEvent(
            gymName: gymName,
            title: "Comp Team Practice — Power & Coordination",
            kind: "Practice",
            startDate: now.addingTimeInterval(3600),
            endDate: now.addingTimeInterval(3600 * 3),
            location: "Main Comp Wall & Cave",
            notes: "Bring comp shoes + tape. 20 min structured warmup followed by 4-on-4-off mock finals simulation.",
            rsvps: [
                EventRSVP(athleteName: "Ariana Cruz", athleteHandle: "cozyyyaria", response: .going, reason: ""),
                EventRSVP(athleteName: "Zara Okafor", athleteHandle: "zara_o", response: .going, reason: ""),
                EventRSVP(athleteName: "Noah Chen", athleteHandle: "noah_c", response: .going, reason: "May be 10 min late from band"),
                EventRSVP(athleteName: "Mila Chen", athleteHandle: "mila_c", response: .going, reason: ""),
                EventRSVP(athleteName: "Lucas Tremblay", athleteHandle: "lucas_t", response: .cantMakeIt, reason: "Physio appointment"),
            ],
            attendance: [
                "cozyyyaria": .present,
                "zara_o": .present,
                "noah_c": .late,
                "mila_c": .present,
                "lucas_t": .absent,
            ]
        )
        let ev2 = TeamCalendarEvent(
            gymName: gymName,
            title: "Provincial Qualifier Travel Briefing & Team Night",
            kind: "Team Night",
            startDate: now + 3 * day,
            endDate: now + 3 * day + 7200,
            location: "Mezzanine Lounge",
            notes: "Parents & athletes welcome — itinerary, carpool sheet, and emergency forms.",
            rsvps: [
                EventRSVP(athleteName: "Ariana Cruz", athleteHandle: "cozyyyaria", response: .going, reason: ""),
                EventRSVP(athleteName: "Lucas Tremblay", athleteHandle: "lucas_t", response: .going, reason: ""),
            ]
        )
        ctx.insert(ev1)
        ctx.insert(ev2)

        // Pending Online Registration Requests with Signed Liability Waivers
        let reg1 = TeamRegistrationRequest(
            gymName: gymName,
            athleteName: "Ethan Park",
            ageGroup: "U15",
            parentName: "Grace Park",
            parentEmail: "grace.park@example.com",
            parentPhone: "(416) 555-0163",
            emergencyContact: "Grace Park · (416) 555-0163",
            medicalNotes: "None reported",
            waiverSigned: true,
            waiverSignerName: "Grace Park",
            waiverSignedAt: now - 1 * day
        )
        let reg2 = TeamRegistrationRequest(
            gymName: gymName,
            athleteName: "Maya Patel",
            ageGroup: "U17",
            parentName: "Raj Patel",
            parentEmail: "raj.patel@example.com",
            parentPhone: "(647) 555-0177",
            emergencyContact: "Raj Patel · (647) 555-0177",
            medicalNotes: "Mild latex sensitivity",
            waiverSigned: true,
            waiverSignerName: "Raj Patel",
            waiverSignedAt: now - 6 * 3600
        )
        ctx.insert(reg1)
        ctx.insert(reg2)

        // Team News, Files & Read Receipts (e.g. 4 of 5 said "Got it" -> 1-tap remind the 1 who hasn't)
        let news1 = TeamNewsItem(
            gymName: gymName,
            title: "Regional Comp Rules & Isolation Check-In Schedule",
            body: "Isolation opens at 8:00 AM sharp for U15 & U17. Please review the attached comp rules PDF and tap Got It once you've read it.",
            authorName: "Coach Maya",
            attachmentTitle: "2026_Regional_Boulder_Rules.pdf",
            attachmentKind: "Comp Rules PDF",
            readByHandles: ["cozyyyaria", "noah_c", "zara_o", "lucas_t"],
            createdAt: now - 1 * day
        )
        let news2 = TeamNewsItem(
            gymName: gymName,
            title: "Away Trip Carpool & Hotel Permission Form",
            body: "All families traveling to Ottawa next weekend must review the trip itinerary and confirm emergency contacts in their athlete profile.",
            authorName: "Coach Devon",
            attachmentTitle: "Ottawa_Trip_Itinerary_Form.pdf",
            attachmentKind: "Trip Form",
            readByHandles: ["cozyyyaria", "zara_o", "mila_c"],
            createdAt: now - 3 * day
        )
        ctx.insert(news1)
        ctx.insert(news2)
    }

    /// Seeds default account profile, starter home-gym membership, per-gym blackboard notices,
    /// and gym competitions (safe to run on upgrades from V2 stores too).
    @MainActor
    static func seedCommunityIfNeeded(_ ctx: ModelContext) {
        let profileCount = (try? ctx.fetchCount(FetchDescriptor<ClimberProfile>())) ?? 0
        if profileCount == 0 {
            ctx.insert(ClimberProfile(
                displayName: "Ariana",
                handle: "cozyyyaria",
                homeCity: "Toronto, ON",
                homeGymName: "The Rock Oasis",
                homeLat: 43.6655,
                homeLon: -79.3407
            ))
        }

        let membershipCount = (try? ctx.fetchCount(FetchDescriptor<GymMembership>())) ?? 0
        if membershipCount == 0 {
            let existingProfile = (try? ctx.fetch(FetchDescriptor<ClimberProfile>()))?.first
            ctx.insert(GymMembership(
                gymName: existingProfile?.homeGymName ?? "The Rock Oasis",
                memberHandle: existingProfile?.handle ?? "cozyyyaria",
                memberDisplayName: existingProfile?.displayName ?? "Ariana",
                isHomeGym: true,
                role: "Member",
                joinedAt: Date().addingTimeInterval(-30 * 24 * 60 * 60)
            ))
        }

        let postCount = (try? ctx.fetchCount(FetchDescriptor<GymBlackboardPost>())) ?? 0
        if postCount == 0 {
            let day: TimeInterval = 24 * 60 * 60
            let now = Date()
            let starterPosts: [GymBlackboardPost] = [
                GymBlackboardPost(
                    gymName: "The Rock Oasis",
                    authorName: "Head Setter Maya",
                    authorHandle: "mayasets",
                    category: "Reset",
                    title: "Comp Wall & Cave Fresh Set — 18 New Boulders",
                    body: "Fresh dual-tex volumes and green/black circuit problems are up on the main cave. Tag your custom spray-wall climbs in Custom Climbs!",
                    isPinned: true,
                    createdAt: now - 1 * day
                ),
                GymBlackboardPost(
                    gymName: "The Rock Oasis",
                    authorName: "Front Desk",
                    authorHandle: "rockoasis",
                    category: "Comp",
                    title: "Winter Send Fest Registration Open",
                    body: "Sign up directly in the Competitions tab. Redpoint scramble across 8 featured boulders — flash bonuses count toward the gym leaderboard.",
                    isPinned: false,
                    createdAt: now - 3 * day
                ),
                GymBlackboardPost(
                    gymName: "Basecamp Queen West",
                    authorName: "Queen W Crew",
                    authorHandle: "basecampqw",
                    category: "Reset",
                    title: "Slab Wall Reset This Thursday",
                    body: "Slab & arête panels strip at 9 AM Thursday and reopen at 4 PM with fresh balance problems from V1 to V8.",
                    isPinned: true,
                    createdAt: now - 2 * day
                ),
                GymBlackboardPost(
                    gymName: "Joe Rockhead's",
                    authorName: "Setting Team",
                    authorHandle: "rockheads",
                    category: "Setter Note",
                    title: "New Kilter & Spray Wall Circuit Added",
                    body: "Snap any wall section and annotate holds with the Magic Wand tool to share your custom problems with other Liberty Village members.",
                    isPinned: true,
                    createdAt: now - 2 * day
                ),
            ]
            for post in starterPosts { ctx.insert(post) }
        }

        let compCount = (try? ctx.fetchCount(FetchDescriptor<GymCompetition>())) ?? 0
        if compCount == 0 {
            let day: TimeInterval = 24 * 60 * 60
            let now = Date()
            let rockOasisComp = GymCompetition(
                gymName: "The Rock Oasis",
                title: "Winter Send Fest",
                subtitle: "Monthly Redpoint Scramble · All Grades",
                format: "Redpoint Scramble",
                startDate: now - 5 * day,
                endDate: now + 12 * day,
                rules: "Log Zones, Tops, and Flashes on all 6 comp boulders. Flash adds +25 bonus points. Top 5 climbers earn a spot on the Gym Blackboard.",
                isJoined: true,
                problems: [
                    CompProblem(code: "B1", name: "Warmup Slab", grade: "V2", zonePoints: 40, topPoints: 100, flashBonus: 25, outcome: .flash),
                    CompProblem(code: "B2", name: "Dual-Tex Pinch", grade: "V3", zonePoints: 60, topPoints: 150, flashBonus: 25, outcome: .top),
                    CompProblem(code: "B3", name: "Leslieville Dyno", grade: "V4", zonePoints: 80, topPoints: 200, flashBonus: 25, outcome: .zone),
                    CompProblem(code: "B4", name: "Pink Arête Redux", grade: "V5", zonePoints: 100, topPoints: 260, flashBonus: 25, outcome: .none),
                    CompProblem(code: "B5", name: "Cave Roof Compression", grade: "V6", zonePoints: 120, topPoints: 320, flashBonus: 25, outcome: .none),
                    CompProblem(code: "B6", name: "Carlaw Crimp Rail", grade: "V7", zonePoints: 150, topPoints: 400, flashBonus: 25, outcome: .none),
                ]
            )
            let basecampComp = GymCompetition(
                gymName: "Basecamp Queen West",
                title: "Queen West Flash Night",
                subtitle: "One-Night Flash Challenge",
                format: "Flash Fest",
                startDate: now + 4 * day,
                endDate: now + 10 * day,
                rules: "First-try sends earn double points. Open to all signed-up Basecamp Queen West members.",
                isJoined: false,
                problems: [
                    CompProblem(code: "F1", name: "Spadina Step-Up", grade: "V2", zonePoints: 40, topPoints: 100, flashBonus: 50),
                    CompProblem(code: "F2", name: "Volume Mantle", grade: "V4", zonePoints: 80, topPoints: 200, flashBonus: 50),
                    CompProblem(code: "F3", name: "Overhang Paddle", grade: "V5", zonePoints: 100, topPoints: 260, flashBonus: 50),
                    CompProblem(code: "F4", name: "Micro Crimp Tension", grade: "V6", zonePoints: 130, topPoints: 340, flashBonus: 50),
                ]
            )
            let rockheadsComp = GymCompetition(
                gymName: "Joe Rockhead's",
                title: "Liberty Boulder League",
                subtitle: "Season 4 Circuit Standings",
                format: "Monthly League",
                startDate: now - 2 * day,
                endDate: now + 20 * day,
                rules: "Top 4 sends count toward your league total. Climb with friends and drop beta tips!",
                isJoined: false,
                problems: [
                    CompProblem(code: "L1", name: "Fraser Warmup", grade: "V2", zonePoints: 40, topPoints: 100, flashBonus: 20),
                    CompProblem(code: "L2", name: "Sloper Rail", grade: "V4", zonePoints: 80, topPoints: 200, flashBonus: 25),
                    CompProblem(code: "L3", name: "Heel Hook Corner", grade: "V5", zonePoints: 100, topPoints: 260, flashBonus: 25),
                    CompProblem(code: "L4", name: "The Liberty Roof", grade: "V7", zonePoints: 150, topPoints: 380, flashBonus: 30),
                ]
            )
            ctx.insert(rockOasisComp)
            ctx.insert(basecampComp)
            ctx.insert(rockheadsComp)
        }
    }

    @MainActor
    private static func route(_ ctx: ModelContext, _ name: String, _ gym: Gym?, _ grade: String, _ tags: String,
                              _ rating: Int, _ notes: String, _ createdAt: Date) -> Route {
        let r = Route(name: name, gym: gym, grade: grade, tags: tags, rating: rating, notes: notes, createdAt: createdAt)
        ctx.insert(r)
        return r
    }

    @MainActor
    private static func attempt(_ ctx: ModelContext, _ route: Route, _ sent: Bool, _ note: String,
                                _ durationMs: Int, _ createdAt: Date, isFlash: Bool = false) {
        let a = Attempt(sent: sent, note: note, durationMs: durationMs, videoFileName: nil, source: "Logged",
                        createdAt: createdAt, isFlash: isFlash)
        ctx.insert(a)
        a.route = route
    }

    // Weekday numbers: 1 = Sunday, 2 = Monday, 3 = Tuesday, 4 = Wednesday, 5 = Thursday, 6 = Friday, 7 = Saturday
    private static func makeGyms() -> [Gym] {
        [
            Gym(sortOrder: 0, name: "The Rock Oasis", chipLabel: "Rock Oasis", area: "Leslieville",
                address: "204-388 Carlaw Ave, Toronto, ON", lat: 43.6655, lon: -79.3407,
                types: "Bouldering · Top rope · Lead · Auto-belay · Speed", dayPass: "$28",
                weekdayOpen: 9.0, weekdayClose: 23.0, weekendOpen: 9.0, weekendClose: 22.0),
            Gym(sortOrder: 1, name: "Basecamp Bloor West", chipLabel: "Basecamp Bloor", area: "Bloor West",
                address: "677 Bloor St W, Toronto, ON", lat: 43.6644, lon: -79.4176,
                types: "Bouldering · Top rope · Lead · Auto-belay", dayPass: "$28",
                weekdayOpen: 10.0, weekdayClose: 23.0, weekendOpen: 10.0, weekendClose: 22.0,
                dayOverrides: "3:7.0-23.0;5:7.0-23.0"),
            Gym(sortOrder: 2, name: "Basecamp Queen West", chipLabel: "Basecamp Queen W", area: "Queen West",
                address: "186 Spadina Ave, Toronto, ON", lat: 43.6497, lon: -79.3967,
                types: "Bouldering", dayPass: "$28",
                weekdayOpen: 10.0, weekdayClose: 23.0, weekendOpen: 10.0, weekendClose: 22.0),
            Gym(sortOrder: 3, name: "Joe Rockhead's", chipLabel: "Joe Rockhead's", area: "Liberty Village",
                address: "29 Fraser Ave, Toronto, ON", lat: 43.6380, lon: -79.4256,
                types: "Bouldering · Top rope · Lead · Auto-belay", dayPass: "$28",
                weekdayOpen: 7.0, weekdayClose: 23.0, weekendOpen: 9.0, weekendClose: 22.0),
            Gym(sortOrder: 4, name: "Boulderz Junction", chipLabel: "Boulderz Junction", area: "The Junction",
                address: "1444 Dupont St Unit 16, Toronto, ON", lat: 43.6668, lon: -79.4470,
                types: "Bouldering · Auto-belay", dayPass: "$28",
                weekdayOpen: 9.0, weekdayClose: 23.0, weekendOpen: 9.0, weekendClose: 21.0),
            Gym(sortOrder: 5, name: "Boulderz Etobicoke", chipLabel: "Boulderz Etobicoke", area: "Etobicoke",
                address: "80 The East Mall Unit 9, Etobicoke, ON", lat: 43.6222, lon: -79.5603,
                types: "Bouldering · Top rope · Lead · Auto-belay", dayPass: "$32",
                weekdayOpen: 9.0, weekdayClose: 23.0, weekendOpen: 9.0, weekendClose: 21.0),
            Gym(sortOrder: 6, name: "Rock On Climbing", chipLabel: "Rock On", area: "Canary District",
                address: "474 Front St E, Toronto, ON", lat: 43.6526, lon: -79.3555,
                types: "Bouldering", dayPass: "$24",
                weekdayOpen: 16.0, weekdayClose: 22.0, weekendOpen: 10.0, weekendClose: 20.0),
            Gym(sortOrder: 7, name: "Ethos Climbing", chipLabel: "Ethos", area: "Waterfront",
                address: "128 Queens Quay E, Toronto, ON", lat: 43.6449, lon: -79.3678,
                types: "Bouldering", dayPass: "$30",
                weekdayOpen: 7.5, weekdayClose: 23.0, weekendOpen: 7.5, weekendClose: 22.0,
                dayOverrides: "2:16.0-23.0;3:16.0-23.0"),
            Gym(sortOrder: 8, name: "Toronto Climbing Academy", chipLabel: "Climbing Academy", area: "East York",
                address: "11 Curity Ave Unit 3, Toronto, ON", lat: 43.7069, lon: -79.3090,
                types: "Bouldering · Top rope · Lead · Auto-belay", dayPass: "$31",
                weekdayOpen: 10.0, weekdayClose: 23.0, weekendOpen: 10.0, weekendClose: 20.0),
            Gym(sortOrder: 9, name: "Hogtown Boulders", chipLabel: "Hogtown", area: "Don Mills",
                address: "238 Lesmill Rd Unit A, Toronto, ON", lat: 43.7593, lon: -79.3530,
                types: "Bouldering", dayPass: "$30",
                weekdayOpen: 10.0, weekdayClose: 23.0, weekendOpen: 10.0, weekendClose: 23.0),
            Gym(sortOrder: 10, name: "True North Climbing", chipLabel: "True North", area: "North York",
                address: "75 Carl Hall Rd Unit 14, North York, ON", lat: 43.7488, lon: -79.4703,
                types: "Bouldering · Top rope · Lead · Auto-belay", dayPass: "$30",
                weekdayOpen: 10.0, weekdayClose: 22.0, weekendOpen: 10.0, weekendClose: 22.0),
            Gym(sortOrder: 11, name: "Boulder Parc", chipLabel: "Boulder Parc", area: "Scarborough",
                address: "1415 Morningside Ave Unit 2, Scarborough, ON", lat: 43.8033, lon: -79.2101,
                types: "Bouldering", dayPass: "$29",
                weekdayOpen: 12.0, weekdayClose: 23.0, weekendOpen: 10.0, weekendClose: 20.0)
        ]
    }
}
