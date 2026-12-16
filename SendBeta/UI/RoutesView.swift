import SwiftUI
import SwiftData

/// Routes: full CRUD, search by name/gym/grade/style, filter chips, swipe to edit or delete.
struct RoutesView: View {
    @Query(sort: \Route.createdAt, order: .reverse) private var routes: [Route]
    @Query(sort: \Gym.sortOrder) private var gyms: [Gym]
    @Environment(\.modelContext) private var ctx
    @State private var gymFilter: PersistentIdentifier?

    @State private var search = ""
    @State private var filter: String?
    @State private var showAdd = false
    @State private var editing: Route?
    @State private var deleting: Route?

    private let filters = ["Overhang", "Crimps", "Slab", "Dynamic"]

    private var filtered: [Route] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        return routes.filter { route in
            let matchesChip = filter.map { tag in route.tagList.contains { $0.caseInsensitiveCompare(tag) == .orderedSame } } ?? true
            let haystack = "\(route.name) \(route.gymLabel) \(route.grade) \(route.tags)".lowercased()
            let matchesGym = gymFilter == nil || route.gym?.persistentModelID == gymFilter
            return matchesChip && matchesGym && (query.isEmpty || haystack.contains(query))
        }
    }

    private var subtitle: String {
        if search.isEmpty && filter == nil && gymFilter == nil {
            let gyms = Set(routes.map(\.gymLabel)).count
            return "\(routes.count) routes saved across \(gyms) gyms"
        }
        return "\(filtered.count) routes found"
    }

    var body: some View {
        List {
            Section {
                ForEach(filtered) { route in
                    NavigationLink(value: AppRoute.routeDetail(route)) {
                        RouteRow(route: route)
                    }
                    .listRowBackground(Color.paper)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button { deleting = route } label: { Label("Delete", systemImage: "trash") }
                            .tint(.danger)
                        Button { editing = route } label: { Label("Edit", systemImage: "pencil") }
                            .tint(.ink)
                    }
                    .contextMenu {
                        Button { editing = route } label: { Label("Edit", systemImage: "pencil") }
                        Button(role: .destructive) { deleting = route } label: { Label("Delete", systemImage: "trash") }
                    }
                }

                if filtered.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").font(.title).foregroundStyle(Color.muted)
                        Text(routes.isEmpty ? "No routes yet. Tap + to add your first project." : "No routes match your search.")
                            .font(.subheadline)
                            .foregroundStyle(Color.muted)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
                    .listRowBackground(Color.paper)
                    .listRowSeparator(.hidden)
                }
            } header: {
                VStack(alignment: .leading, spacing: 10) {
                    Text(subtitle).font(.subheadline).foregroundStyle(Color.muted)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            Button { filter = nil } label: { ChipLabel(text: "All", selected: filter == nil) }
                            ForEach(filters, id: \.self) { tag in
                                Button { filter = (filter == tag ? nil : tag) } label: {
                                    ChipLabel(text: tag, selected: filter == tag)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .textCase(nil)
                .padding(.bottom, 4)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.paper)
        .navigationTitle("Routes")
        .searchable(text: $search, prompt: "Search routes or gyms…")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    Picker("Gym", selection: $gymFilter) {
                        Text("All gyms").tag(PersistentIdentifier?.none)
                        ForEach(gyms) { gym in
                            Text(gym.label).tag(Optional(gym.persistentModelID))
                        }
                    }
                } label: {
                    Image(systemName: gymFilter == nil
                          ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                }
                .accessibilityLabel("Filter by gym")
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                NavigationLink(value: AppRoute.wallScanner) {
                    Image(systemName: "camera.viewfinder")
                }
                .accessibilityLabel("Scan wall")
                Button { showAdd = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Add route")
                ProfileNavButton(size: 30)
            }
        }
        .sheet(isPresented: $showAdd) {
            RouteFormView(existing: nil)
        }
        .sheet(item: $editing) { route in
            RouteFormView(existing: route, onDelete: { DataStore.deleteSoon(route, in: ctx) })
        }
        .alert("Delete \"\(deleting?.name ?? "")\"?",
               isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { route in
            Button("Delete", role: .destructive) { DataStore.delete(route, in: ctx) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This also deletes all of its attempts and saved videos.")
        }
    }
}

struct RouteRow: View {
    let route: Route
    @Environment(\.modelContext) private var ctx

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                ZStack {
                    route.fillColor.opacity(0.25)
                    Image(systemName: "figure.climbing")
                        .font(.title2)
                        .foregroundStyle(route.tintColor)
                    if route.photoFileName != nil {
                        RoutePhotoThumb(fileName: route.photoFileName, maxPixel: 160)
                    }
                }
                .frame(width: 58, height: 58)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                VStack(alignment: .leading, spacing: 4) {
                    Text(route.name).font(.headline).foregroundStyle(Color.ink).lineLimit(1)
                    Text(route.gymLabel).font(.caption).foregroundStyle(Color.muted).lineLimit(1)
                    HStack(spacing: 6) {
                        ForEach(route.tagList.prefix(2), id: \.self) { tag in
                            Text(tag)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.ink)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.paper, in: Capsule())
                        }
                    }
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 6) {
                    GradeBadge(grade: route.grade, color: route.color)
                    if let label = route.sendStats.shortLabel {
                        Text(label)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(route.isSent ? Color.sbGreen : Color.muted)
                    } else {
                        Text(RouteStyle.stars(route.rating)).font(.caption2).foregroundStyle(Color.gold)
                    }
                }
            }

            // One-tap quick ticks directly on the route card
            HStack(spacing: 6) {
                Button {
                    DataStore.logQuickTick(on: route, outcome: .attempt, in: ctx)
                } label: {
                    Text("+1 Tick")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Color.ink)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.paper, in: Capsule())
                        .overlay(Capsule().stroke(Color.line, lineWidth: 1))
                }
                .buttonStyle(.borderless)

                Button {
                    DataStore.logQuickTick(on: route, outcome: .send, in: ctx)
                } label: {
                    Text("Send")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Color.ink)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.lime, in: Capsule())
                }
                .buttonStyle(.borderless)

                Button {
                    DataStore.logQuickTick(on: route, outcome: .flash, in: ctx)
                } label: {
                    Text("Flash ⚡")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.ink, in: Capsule())
                }
                .buttonStyle(.borderless)

                Spacer()
            }
        }
        .padding(12)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Color.line))
    }
}
