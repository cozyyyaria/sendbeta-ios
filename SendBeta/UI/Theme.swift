import SwiftUI

// SendBeta palette (same values as the Android colors.xml)
extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }

    static let ink = Color(hex: 0x18201D)
    static let muted = Color(hex: 0x69736E)
    static let line = Color(hex: 0xDDE3DF)
    static let paper = Color(hex: 0xF5F7F4)
    static let lime = Color(hex: 0xD9FF52)
    static let limeDark = Color(hex: 0xB9E72A)
    static let coral = Color(hex: 0xFF7F66)
    static let sbBlue = Color(hex: 0x79B9FF)
    static let violet = Color(hex: 0xB69AFF)
    static let sbGreen = Color(hex: 0x1A7F55)
    static let danger = Color(hex: 0xCF4F49)
    static let gold = Color(hex: 0xEDAF27)
}

/// Shared helpers for showing routes (colours, stars, grades).
enum RouteStyle {
    static let styleTags = ["Overhang", "Crimps", "Slab", "Dynamic", "Balance", "Slopers", "Arête"]
    static let grades = Grades.vGrades

    /// Light badge colour for a route colour bucket.
    static func fill(_ color: String) -> Color {
        switch color {
        case "coral": .coral
        case "lime": .lime
        case "blue": .sbBlue
        default: .violet
        }
    }

    /// Stronger tint for icons on a light background.
    static func tint(_ color: String) -> Color {
        switch color {
        case "coral": .coral
        case "lime": .limeDark
        case "blue": .sbBlue
        default: .violet
        }
    }

    static func stars(_ rating: Int) -> String {
        let r = min(max(rating, 0), 5)
        return String(repeating: "★", count: r) + String(repeating: "☆", count: 5 - r) + " \(r).0"
    }
}

enum Fmt {
    private static let shortFormatter: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMMd")
        return f
    }()
    private static let longFormatter: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEEEMMMMd")
        return f
    }()
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()

    static func shortDate(_ date: Date) -> String { shortFormatter.string(from: date) }
    static func longDate(_ date: Date) -> String { longFormatter.string(from: date) }
    static func timeOfDay(_ date: Date) -> String { timeFormatter.string(from: date) }
    static func seconds(_ ms: Int) -> String { "\(ms / 1000)s" }

    /// 75_000 -> "01:15"
    static func clock(_ ms: Int) -> String {
        let s = max(ms, 0) / 1000
        return String(format: "%02d:%02d", s / 60, s % 60)
    }

    /// 7.5 -> "7:30 AM", 23.0 -> "11 PM"
    static func hour(_ value: Double) -> String {
        let h = Int(value)
        let minutes = Int(((value - Double(h)) * 60).rounded())
        let hour12 = (h == 0 || h == 24) ? 12 : (h > 12 ? h - 12 : h)
        let suffix = (12...23).contains(h) ? "PM" : "AM"
        return minutes == 0 ? "\(hour12) \(suffix)" : String(format: "%d:%02d %@", hour12, minutes, suffix)
    }
}

// MARK: - Components

/// Small uppercase label above a title ("ROUTE LIBRARY").
struct Eyebrow: View {
    let text: String
    var color: Color = .muted

    init(_ text: String, color: Color = .muted) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(text.uppercased())
            .font(.caption2.weight(.bold))
            .tracking(1.4)
            .foregroundStyle(color)
    }
}

struct CardBackground: ViewModifier {
    var padding: CGFloat = 16
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Color.line, lineWidth: 1))
    }
}

extension View {
    func card(padding: CGFloat = 16) -> some View { modifier(CardBackground(padding: padding)) }
}

struct GradeBadge: View {
    let grade: String
    let color: String
    var large = false

    var body: some View {
        // Circuit grades are drawn in the hold colour itself (a yellow badge for "Yellow")
        let circuit = Grades.circuit(grade)
        let veryLight = (circuit?.luminance ?? 0) > 0.9
        Text(grade)
            .font(.system(size: large ? 22 : 13, weight: .heavy, design: .rounded))
            .foregroundStyle(circuit?.onColor ?? Color.ink)
            .padding(.horizontal, large ? 14 : 9)
            .padding(.vertical, large ? 8 : 4)
            .background(circuit?.color ?? RouteStyle.fill(color), in: Capsule())
            .overlay(Capsule().stroke(Color.ink.opacity(veryLight ? 0.25 : 0), lineWidth: 1))
    }
}

struct ChipLabel: View {
    let text: String
    var selected = false
    var dot: Color? = nil
    var dark = false

    var body: some View {
        HStack(spacing: 6) {
            if let dot {
                Circle().fill(dot)
                    .frame(width: 10, height: 10)
                    .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
            }
            Text(text)
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(Color.ink)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(selected ? Color.lime : (dark ? Color.paper : Color.white), in: Capsule())
        .overlay(Capsule().stroke(selected || dark ? Color.clear : Color.line, lineWidth: 1))
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    var compact = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(compact ? .subheadline.weight(.bold) : .headline)
            .foregroundStyle(Color.ink)
            .frame(maxWidth: .infinity)
            .padding(.vertical, compact ? 10 : 14)
            .background(Color.lime, in: Capsule())
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

struct DarkButtonStyle: ButtonStyle {
    var compact = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(compact ? .subheadline.weight(.bold) : .headline)
            .foregroundStyle(Color.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, compact ? 10 : 14)
            .background(Color.ink, in: Capsule())
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

struct OutlineButtonStyle: ButtonStyle {
    var compact = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(compact ? .subheadline.weight(.bold) : .headline)
            .foregroundStyle(Color.ink)
            .frame(maxWidth: .infinity)
            .padding(.vertical, compact ? 10 : 14)
            .background(Color.white, in: Capsule())
            .overlay(Capsule().stroke(Color.line, lineWidth: 1))
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

/// Reusable top-right profile avatar icon that navigates to the signed-in user's own profile.
struct ProfileNavButton: View {
    @Environment(AuthManager.self) private var auth
    var size: CGFloat = 34

    var body: some View {
        NavigationLink(value: AppRoute.profile(nil)) {
            Text(auth.currentUser?.initials ?? "AC")
                .font(.system(size: size * 0.40, weight: .heavy, design: .rounded))
                .foregroundStyle(Color.ink)
                .frame(width: size, height: size)
                .background(Color(hex: auth.currentUser?.avatarHex ?? 0xD9FF52), in: Circle())
                .overlay(Circle().stroke(Color.ink.opacity(0.18), lineWidth: 1))
        }
        .accessibilityLabel("My Profile")
    }
}

/// Tap-to-set 1–5 stars.
struct StarPicker: View {
    @Binding var rating: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(1...5, id: \.self) { value in
                Button {
                    rating = value
                } label: {
                    Image(systemName: value <= rating ? "star.fill" : "star")
                        .font(.title2)
                        .foregroundStyle(value <= rating ? Color.gold : Color.line)
                }
                .buttonStyle(.borderless)
            }
            Spacer()
            Text("\(rating).0").font(.headline).foregroundStyle(Color.muted)
        }
    }
}

/// Lays children out left to right and wraps onto new lines (tag chips).
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// Short message at the bottom of the screen. With an action (e.g. Undo) it becomes a snackbar:
/// it stays a little longer and the button can be tapped.
@MainActor
@Observable
final class Toast {
    static let shared = Toast()

    struct Action {
        let title: String
        let perform: @MainActor () -> Void
    }

    private(set) var message: String?
    private(set) var action: Action?
    /// Bumped for every message so a newer one is never hidden by an older timer.
    private(set) var serial = 0
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    /// Runs when a snackbar goes away without its action being tapped (e.g. really delete files).
    @ObservationIgnored private var onExpire: (@MainActor () -> Void)?

    static func show(_ message: String) { shared.present(message, action: nil, onExpire: nil) }

    /// Snackbar with a button. [onExpire] runs if the button wasn't tapped (or another message replaced it).
    static func show(_ message: String, actionTitle: String, action: @escaping @MainActor () -> Void,
                     onExpire: (@MainActor () -> Void)? = nil) {
        shared.present(message, action: Action(title: actionTitle, perform: action), onExpire: onExpire)
    }

    static func undo(_ message: String, undo: @escaping @MainActor () -> Void,
                     onExpire: (@MainActor () -> Void)? = nil) {
        show(message, actionTitle: "Undo", action: undo, onExpire: onExpire)
    }

    func tapAction() {
        guard let action else { return }
        onExpire = nil
        action.perform()
        dismiss()
    }

    private func present(_ text: String, action: Action?, onExpire: (@MainActor () -> Void)?) {
        // A previous snackbar that is replaced counts as expired: commit what it was holding back.
        let previous = self.onExpire
        self.onExpire = onExpire
        previous?()
        serial += 1
        withAnimation(.spring(duration: 0.3)) {
            message = text
            self.action = action
        }
        hideTask?.cancel()
        let duration: Duration = action == nil ? .seconds(2.2) : .seconds(5)
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self.dismiss()
        }
    }

    private func dismiss() {
        hideTask?.cancel()
        let expire = onExpire
        onExpire = nil
        expire?()
        withAnimation(.easeOut(duration: 0.3)) {
            message = nil
            action = nil
        }
    }
}

struct ToastOverlay: View {
    var body: some View {
        let toast = Toast.shared
        VStack {
            Spacer()
            if let message = toast.message {
                HStack(spacing: 14) {
                    Text(message)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(toast.action == nil ? .center : .leading)
                    if let action = toast.action {
                        Spacer(minLength: 0)
                        Button(action.title) { toast.tapAction() }
                            .font(.subheadline.weight(.heavy))
                            .foregroundStyle(Color.lime)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .frame(maxWidth: toast.action == nil ? nil : .infinity)
                .background(Color.ink.opacity(0.94), in: RoundedRectangle(cornerRadius: toast.action == nil ? 24 : 16, style: .continuous))
                .padding(.horizontal, toast.action == nil ? 24 : 16)
                .padding(.bottom, 64)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .id(toast.serial)
                .allowsHitTesting(toast.action != nil)
            }
        }
    }
}
