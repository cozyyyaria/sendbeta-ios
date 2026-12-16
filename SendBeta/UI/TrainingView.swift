import SwiftUI
import SwiftData
import Combine
import AudioToolbox
import UIKit

struct TrainingView: View {
    @Environment(\.modelContext) private var ctx
    @Query(sort: \TrainingLog.createdAt, order: .reverse) private var logs: [TrainingLog]

    @State private var tab = 0 // 0 = Hangboard, 1 = Workouts
    @State private var hangSec = 7
    @State private var restSec = 3
    @State private var reps = 6
    @State private var sets = 4
    @State private var edgeMm = 20
    @State private var grip = "Half-Crimp"
    @State private var addedLbs = 0.0
    @State private var rpe = 8

    @State private var phase = "Ready"
    @State private var secondsLeft = 5
    @State private var currentRep = 1
    @State private var currentSet = 1
    @State private var running = false
    @State private var totalTut = 0

    let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    private let impact = UIImpactFeedbackGenerator(style: .medium)
    private let notifyHaptic = UINotificationFeedbackGenerator()

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Picker("Mode", selection: $tab) {
                    Text("Hangboard Timer").tag(0)
                    Text("Workout Sets").tag(1)
                }
                .pickerStyle(.segmented)

                if tab == 0 {
                    hangboardCard
                } else {
                    workoutTemplatesCard
                }

                // Recent Training History
                VStack(alignment: .leading, spacing: 10) {
                    Text("Training Log").font(.headline).foregroundStyle(Color.ink)
                    if logs.isEmpty {
                        Text("Complete a hangboard protocol or workout set to log it here.")
                            .font(.caption).foregroundStyle(Color.muted)
                    } else {
                        ForEach(logs.prefix(10)) { log in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(log.title).font(.subheadline.weight(.bold)).foregroundStyle(Color.ink)
                                    Text("\(log.protocolName) · \(log.gripType ?? "Workout")")
                                        .font(.caption).foregroundStyle(Color.muted)
                                }
                                Spacer()
                                Text("RPE \(log.rpe)/10")
                                    .font(.caption.weight(.bold).monospacedDigit())
                                    .foregroundStyle(Color.ink)
                            }
                            .padding(.vertical, 6)
                            Divider()
                        }
                    }
                }
                .padding(16)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.line, lineWidth: 1))
            }
            .padding(16)
        }
        .background(Color.paper.ignoresSafeArea())
        .navigationTitle("Training")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ProfileNavButton(size: 30)
            }
        }
        .onReceive(timer) { _ in tickTimer() }
    }

    private var hangboardCard: some View {
        VStack(spacing: 16) {
            HStack(spacing: 8) {
                Button("7s/3s Repeaters") { apply(hang: 7, rest: 3, reps: 6, sets: 4) }
                    .buttonStyle(OutlineButtonStyle(compact: true))
                Button("10s Max Hang") { apply(hang: 10, rest: 120, reps: 1, sets: 5) }
                    .buttonStyle(OutlineButtonStyle(compact: true))
            }

            VStack(spacing: 6) {
                Text(phase.uppercased())
                    .font(.caption.weight(.heavy))
                    .foregroundStyle(phase == "Hang" ? Color.lime : Color.sbBlue)
                Text("\(secondsLeft)s")
                    .font(.system(size: 54, weight: .heavy, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)
                Text("Set \(currentSet)/\(sets) · Rep \(currentRep)/\(reps) · \(totalTut)s TUT")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.7))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
            .background(Color.ink, in: RoundedRectangle(cornerRadius: 20, style: .continuous))

            HStack(spacing: 10) {
                Button(running ? "Pause" : "Start Timer") {
                    if phase == "Ready" || phase == "Done" {
                        phase = "Prep"
                        secondsLeft = 5
                        currentRep = 1
                        currentSet = 1
                        totalTut = 0
                    }
                    running.toggle()
                    impact.prepare()
                }
                .buttonStyle(PrimaryButtonStyle(compact: true))

                Button("Log Session") {
                    let entry = TrainingLog(
                        category: "hangboard",
                        title: "\(hangSec)s/\(restSec)s Hangboard — \(edgeMm)mm",
                        protocolName: "\(hangSec)s hang / \(restSec)s rest × \(reps)",
                        edgeDepthMm: edgeMm,
                        gripType: grip,
                        addedWeightLbs: addedLbs,
                        setsCompleted: currentSet,
                        totalHangSeconds: max(totalTut, hangSec * reps * sets),
                        rpe: rpe
                    )
                    ctx.insert(entry)
                    try? ctx.save()
                    Toast.show("Hangboard session logged")
                }
                .buttonStyle(DarkButtonStyle(compact: true))
            }

            VStack(spacing: 10) {
                HStack {
                    Picker("Edge", selection: $edgeMm) {
                        ForEach([25, 20, 18, 15, 12, 10], id: \.self) { Text("\($0)mm").tag($0) }
                    }
                    Spacer()
                    Picker("Grip", selection: $grip) {
                        ForEach(["Half-Crimp", "Open-Hand 3F", "Pinch", "Sloper"], id: \.self) { Text($0).tag($0) }
                    }
                }
                Divider()
                Stepper("Load: \(addedLbs >= 0 ? "+" : "")\(Int(addedLbs)) lbs", value: $addedLbs, in: -60...120, step: 5)
                    .font(.subheadline.monospacedDigit())
                Stepper("RPE: \(rpe)/10", value: $rpe, in: 1...10)
                    .font(.subheadline.monospacedDigit())
            }
            .padding(14)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.line, lineWidth: 1))
        }
    }

    private var workoutTemplatesCard: some View {
        VStack(spacing: 12) {
            ForEach([
                ("4×4 Power Endurance", "4 boulders back-to-back × 4 sets · 3m rest", 4),
                ("Limit Bouldering", "3–5 move max crux burns · full 3m recovery", 4),
                ("Core & Antagonist Prehab", "Hanging leg raises + ring push-ups + reverse wrist curls", 3)
            ], id: \.0) { title, desc, count in
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.subheadline.weight(.bold)).foregroundStyle(Color.ink)
                        Text(desc).font(.caption).foregroundStyle(Color.muted)
                    }
                    Spacer()
                    Button("Log") {
                        ctx.insert(TrainingLog(category: "workout", title: title, protocolName: desc, setsCompleted: count, rpe: rpe))
                        try? ctx.save()
                        Toast.show("Logged \(title)")
                    }
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.lime, in: Capsule())
                    .foregroundStyle(Color.ink)
                }
                .padding(14)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.line, lineWidth: 1))
            }
        }
    }

    private func apply(hang: Int, rest: Int, reps: Int, sets: Int) {
        self.hangSec = hang
        self.restSec = rest
        self.reps = reps
        self.sets = sets
        running = false
        phase = "Ready"
        secondsLeft = 5
        currentRep = 1
        currentSet = 1
        totalTut = 0
    }

    private func tickTimer() {
        guard running, phase != "Ready", phase != "Done" else { return }
        if phase == "Hang" { totalTut += 1 }
        if secondsLeft > 1 {
            secondsLeft -= 1
            if secondsLeft <= 3 {
                AudioServicesPlaySystemSound(1104)
                impact.impactOccurred(intensity: 0.6)
            }
            return
        }
        if phase == "Prep" {
            AudioServicesPlaySystemSound(1057)
            notifyHaptic.notificationOccurred(.success)
            phase = "Hang"
            secondsLeft = hangSec
        } else if phase == "Hang" {
            if currentRep < reps {
                AudioServicesPlaySystemSound(1052)
                impact.impactOccurred(intensity: 1.0)
                phase = "Rest"
                secondsLeft = restSec
            } else if currentSet < sets {
                AudioServicesPlaySystemSound(1052)
                impact.impactOccurred(intensity: 1.0)
                phase = "Set Rest"
                secondsLeft = 120
            } else {
                AudioServicesPlaySystemSound(1025)
                notifyHaptic.notificationOccurred(.success)
                phase = "Done"
                running = false
                secondsLeft = 0
            }
        } else if phase == "Rest" {
            AudioServicesPlaySystemSound(1057)
            notifyHaptic.notificationOccurred(.warning)
            currentRep += 1
            phase = "Hang"
            secondsLeft = hangSec
        } else if phase == "Set Rest" {
            AudioServicesPlaySystemSound(1057)
            notifyHaptic.notificationOccurred(.warning)
            currentSet += 1
            currentRep = 1
            phase = "Hang"
            secondsLeft = hangSec
        }
    }
}
