import SwiftUI
import SwiftData

/// Add (existing == nil) or edit a route. [onDelete] adds a Delete button when editing.
struct RouteFormView: View {
    let existing: Route?
    var onSaved: ((Route) -> Void)? = nil
    var onDelete: (() -> Void)? = nil

    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Gym.sortOrder) private var gyms: [Gym]

    @State private var name = ""
    @State private var gymID: PersistentIdentifier?   // nil = "Other gym"
    @State private var grade = "V3"
    @State private var gradeScale: Grades.Scale = .vScale
    @State private var tags: Set<String> = []
    @State private var rating = 3
    @State private var notes = ""
    @State private var showNameError = false
    @State private var confirmDelete = false
    @State private var loaded = false


    /// The style tags, plus any other tag the route already had.
    private var tagOptions: [String] {
        RouteStyle.styleTags + (existing?.tagList.filter { !RouteStyle.styleTags.contains($0) } ?? [])
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField("e.g. The Pink Arête", text: $name)
                        .textInputAutocapitalization(.words)
                        .onChange(of: name) { _, _ in showNameError = false }
                    if showNameError {
                        Text("Give your route a name").font(.footnote).foregroundStyle(Color.danger)
                    }
                }
                Section("Where & how hard") {
                    Picker("Gym", selection: $gymID) {
                        ForEach(gyms) { gym in
                            Text(gym.label).tag(Optional(gym.persistentModelID))
                        }
                        Text("Other gym").tag(PersistentIdentifier?.none)
                    }
                    Picker("Grading", selection: $gradeScale) {
                        ForEach(Grades.Scale.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: gradeScale) { _, scale in
                        // Keep roughly the same difficulty when switching scales
                        let v = Grades.approxV(grade)
                        switch scale {
                        case .vScale:
                            grade = "V\(Grades.bucket(grade))"
                        case .circuit where Grades.circuit(grade) == nil:
                            grade = Grades.circuits.min { abs($0.approxV - v) < abs($1.approxV - v) }?.name ?? "Yellow"
                        default: break
                        }
                    }
                    Picker("Grade", selection: $grade) {
                        if gradeScale == .vScale {
                            ForEach(Grades.vGrades, id: \.self) { Text($0).tag($0) }
                        } else {
                            ForEach(Grades.circuits) { c in
                                Label { Text("\(c.name)  \(c.rangeLabel)") } icon: {
                                    Image(uiImage: c.swatch)
                                }
                                .tag(c.name)
                            }
                        }
                    }
                }
                Section("Style") {
                    FlowLayout {
                        ForEach(tagOptions, id: \.self) { tag in
                            Button {
                                if tags.contains(tag) { tags.remove(tag) } else { tags.insert(tag) }
                            } label: {
                                ChipLabel(text: tag, selected: tags.contains(tag))
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    .padding(.vertical, 4)
                }
                Section("Rating") {
                    StarPicker(rating: $rating)
                }
                Section("Notes & cues") {
                    TextField("Your beta, cues, reminders…", text: $notes, axis: .vertical)
                        .lineLimit(3...8)
                }
                if existing != nil && onDelete != nil {
                    Section {
                        Button("Delete route", role: .destructive) { confirmDelete = true }
                    }
                }
            }
            .navigationTitle(existing == nil ? "New route" : "Edit route")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(existing == nil ? "Add route" : "Save") { save() }.fontWeight(.bold)
                }
            }
            .alert("Delete \"\(existing?.name ?? "")\"?", isPresented: $confirmDelete) {
                Button("Delete", role: .destructive) {
                    dismiss()
                    onDelete?()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This also deletes all of its attempts and saved videos.")
            }
            .onAppear(perform: load)
        }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        if let existing {
            name = existing.name
            gymID = existing.gym?.persistentModelID
            grade = existing.grade
            gradeScale = Grades.scale(of: existing.grade)
            tags = Set(existing.tagList)
            rating = min(max(existing.rating, 1), 5)
            notes = existing.notes
        } else {
            gymID = gyms.first?.persistentModelID
        }
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            showNameError = true
            return
        }
        let tagString = tagOptions.filter { tags.contains($0) }.joined(separator: ",")
        let gym = gyms.first { $0.persistentModelID == gymID }
        let cleanNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)

        let route: Route
        if let existing {
            existing.name = trimmed
            existing.gym = gym
            existing.grade = grade
            existing.tags = tagString
            existing.rating = rating
            existing.notes = cleanNotes
            route = existing
        } else {
            route = Route(name: trimmed, gym: gym, grade: grade, tags: tagString, rating: rating, notes: cleanNotes)
            ctx.insert(route)
        }
        // Saving right away gives a new route its permanent id (pickers select it by id)
        try? ctx.save()
        Toast.show(existing == nil ? "Route added" : "Route updated")
        dismiss()
        onSaved?(route)
    }
}

/// Quick log (existing == nil) or edit an attempt's result and note.
struct AttemptFormView: View {
    let route: Route
    let existing: Attempt?

    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    @State private var sent = false
    @State private var isFlash = false
    @State private var fellAtMove: Int = 0
    @State private var note = ""
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Result") {
                    Picker("Result", selection: $sent) {
                        Text("Sent").tag(true)
                        Text("Fell").tag(false)
                    }
                    .pickerStyle(.segmented)
                    if sent {
                        Toggle("Flash (first go)", isOn: $isFlash)
                    } else {
                        Stepper(fellAtMove == 0 ? "Fell at move: Not set" : "Fell at move #\(fellAtMove)",
                                value: $fellAtMove, in: 0...40)
                    }
                }
                Section("Note") {
                    TextField("e.g. fell at the crux", text: $note, axis: .vertical)
                        .lineLimit(2...5)
                }
            }
            .navigationTitle(existing == nil ? "Log attempt · \(route.name)" : "Edit attempt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(existing == nil ? "Log it" : "Save") { save() }.fontWeight(.bold)
                }
            }
            .onAppear {
                guard !loaded else { return }
                loaded = true
                if let existing {
                    sent = existing.sent
                    isFlash = existing.isFlash
                    fellAtMove = existing.fellAtMove ?? 0
                    note = existing.note
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func save() {
        let cleanNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let moveNumber: Int? = (!sent && fellAtMove > 0) ? fellAtMove : nil
        let flashFlag = sent && isFlash
        let outcome = flashFlag ? "flash" : (sent ? "send" : "attempt")
        if let existing {
            existing.sent = sent
            existing.isFlash = flashFlag
            existing.fellAtMove = moveNumber
            existing.outcome = outcome
            existing.note = cleanNote
            try? ctx.save()
            Toast.show("Attempt updated")
        } else {
            DataStore.logAttempt(on: route, sent: sent, note: cleanNote,
                                 fellAtMove: moveNumber, isFlash: flashFlag, outcome: outcome, in: ctx)
            Toast.show("Attempt logged")
        }
        dismiss()
    }
}

/// Which route + result, then the analyzer saves the attempt (and a copy of the video).
/// "New route" lets a climb on a route that isn't logged yet be saved right after recording.
struct SaveAttemptSheet: View {
    var preselected: Route?
    var onSave: (Route, Bool, String) -> Void

    @Query(sort: \Route.name) private var routes: [Route]
    @Environment(\.dismiss) private var dismiss
    @State private var selectedID: PersistentIdentifier?
    @State private var sent = false
    @State private var note = ""
    @State private var showNewRoute = false

    private var selectedRoute: Route? { routes.first { $0.persistentModelID == selectedID } }

    var body: some View {
        NavigationStack {
            Form {
                Section("Route") {
                    if routes.isEmpty {
                        Text("No routes yet. Create one to save this attempt.")
                            .foregroundStyle(Color.muted)
                    } else {
                        Picker("Route", selection: $selectedID) {
                            ForEach(routes) { route in
                                Text("\(route.name) (\(route.grade))").tag(Optional(route.persistentModelID))
                            }
                        }
                    }
                    Button {
                        showNewRoute = true
                    } label: {
                        Label("New route", systemImage: "plus.circle.fill")
                    }
                }
                Section("Result") {
                    Picker("Result", selection: $sent) {
                        Text("Sent").tag(true)
                        Text("Fell").tag(false)
                    }
                    .pickerStyle(.segmented)
                }
                Section("Note") {
                    TextField("What happened on this go?", text: $note, axis: .vertical)
                        .lineLimit(2...5)
                }
            }
            .navigationTitle("Save attempt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let route = selectedRoute else { return }
                        dismiss()
                        onSave(route, sent, note.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                    .fontWeight(.bold)
                    .disabled(selectedRoute == nil)
                }
            }
            .onAppear {
                if selectedID == nil { selectedID = (preselected ?? routes.first)?.persistentModelID }
            }
            .sheet(isPresented: $showNewRoute) {
                RouteFormView(existing: nil, onSaved: { route in selectedID = route.persistentModelID })
            }
        }
    }
}
