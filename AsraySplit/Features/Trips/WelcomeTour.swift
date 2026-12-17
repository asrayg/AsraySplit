import SwiftUI

/// First-launch tour: four short pages on what AsraySplit does, then straight into the app.
/// Shown once per phone (UI tests opt in with `-showTour`).
@MainActor
struct WelcomeTourView: View {
    static let seenKey = "tour.welcome.v1"
    @Environment(\.dismiss) private var dismiss
    @AppStorage(WelcomeTourView.seenKey) private var seen = false
    @State private var page = 0

    struct Page: Identifiable {
        let id: Int
        let symbol: String
        let title: LocalizedStringKey
        let body: LocalizedStringKey
    }

    private let pages: [Page] = [
        Page(id: 0, symbol: "creditcard", title: "Split as you go",
             body: "Add an expense in seconds. Split it evenly, by shares, or item by item from a scanned receipt."),
        Page(id: 1, symbol: "equal.circle", title: "Everyone sees the same numbers",
             body: "Balances are worked out on the server, so every phone agrees to the cent. Settle up in the fewest payments."),
        Page(id: 2, symbol: "map", title: "The whole trip in one place",
             body: "A group chat, a shared photo album, the day-by-day plan and a live map of your crew."),
        Page(id: 3, symbol: "person.2", title: "Bring your people",
             body: "Send an invite link. Friends without the app can install it and land right in your trip."),
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                if page < pages.count - 1 {
                    Button("Skip") { finish() }
                        .font(.body.weight(.medium))
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("tourSkip")
                }
            }
            .frame(height: 44)
            .padding(.horizontal, 20)

            TabView(selection: $page) {
                ForEach(pages) { item in
                    VStack(alignment: .leading, spacing: 18) {
                        Spacer()
                        Image(systemName: item.symbol)
                            .font(.system(size: 44, weight: .regular))
                            .foregroundStyle(Color.brand)
                            .frame(width: 88, height: 88)
                            .background(Color.brand.opacity(0.1), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                            .accessibilityHidden(true)
                        Text(item.title)
                            .font(.largeTitle.weight(.bold))
                            .fixedSize(horizontal: false, vertical: true)
                        Text(item.body)
                            .font(.title3)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Spacer()
                    }
                    .padding(.horizontal, 28)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .tag(item.id)
                    .accessibilityElement(children: .combine)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))

            HStack(spacing: 6) {
                ForEach(pages) { item in
                    Capsule()
                        .fill(item.id == page ? Color.brand : Color.secondary.opacity(0.3))
                        .frame(width: item.id == page ? 20 : 7, height: 7)
                }
            }
            .animation(.snappy(duration: 0.2), value: page)
            .accessibilityHidden(true)
            .padding(.bottom, 24)

            Button {
                if page < pages.count - 1 { withAnimation { page += 1 } } else { finish() }
            } label: {
                Text(page < pages.count - 1 ? "Next" : "Get started").frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimaryButtonStyle())
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
            .accessibilityIdentifier("tourNext")
        }
        .background(Color.canvas.ignoresSafeArea())
        .interactiveDismissDisabled()
    }

    private func finish() {
        seen = true
        dismiss()
    }

    static func shouldShow(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
        if arguments.contains("-showTour") { return true }
        if arguments.contains("-uiTesting") || BuildFlavor.isCrew { return false }
        return !UserDefaults.standard.bool(forKey: seenKey)
    }
}

/// "Get <trip> ready": the first steps for a new trip, each ticking itself off when done. Hidden once
/// everything is done or the person hides it (remembered per trip on this phone).
@MainActor
struct TripSetupCard: View {
    let trip: Trip
    let hasExpenses: Bool
    @Environment(AppModel.self) private var app
    @AppStorage("tour.setupHidden") private var hiddenTrips = ""
    @State private var hasPlan = false

    struct Step: Identifiable {
        let id: String
        let symbol: String
        let title: LocalizedStringKey
        let done: Bool
        let action: () -> Void
    }

    private var steps: [Step] {
        let joined = trip.participants.filter { $0.userId != nil && $0.archivedAt == nil }.count
        var list: [Step] = []
        if trip.canManage() {
            list.append(Step(id: "invite", symbol: "person.badge.plus", title: "Invite your group", done: joined > 1) {
                app.path.append(.tripSettings(trip.id))
            })
            list.append(Step(id: "plan", symbol: "calendar", title: "Add the plan", done: hasPlan) { app.tab = .plan })
        }
        list.append(Step(id: "expense", symbol: "plus.circle", title: "Add the first expense", done: hasExpenses) {
            app.sheet = .addExpense(trip.id)
        })
        list.append(Step(id: "location", symbol: "location", title: "Share your location", done: app.env.location.sharingTripID == trip.id) {
            app.tab = .map
        })
        return list
    }

    private var isHidden: Bool { hiddenTrips.split(separator: ",").contains(Substring(trip.id.uuidString)) }

    static func isEnabled(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
        !arguments.contains("-uiTesting") || arguments.contains("-showSetup")
    }

    var body: some View {
        let steps = steps
        let remaining = steps.filter { !$0.done }.count
        if !isHidden, remaining > 0, !trip.isArchived {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Get \(trip.name) ready").font(.headline)
                        Text("\(steps.count - remaining) of \(steps.count) done").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Hide") { hiddenTrips = (hiddenTrips.split(separator: ",").map(String.init) + [trip.id.uuidString]).joined(separator: ",") }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("hideSetup")
                }
                .padding(.bottom, 6)
                ForEach(steps) { step in
                    Button(action: step.action) {
                        HStack(spacing: 12) {
                            Image(systemName: step.done ? "checkmark.circle.fill" : step.symbol)
                                .font(.body)
                                .foregroundStyle(step.done ? Color.brand : Color.primary)
                                .frame(width: 24)
                            Text(step.title)
                                .strikethrough(step.done)
                                .foregroundStyle(step.done ? .secondary : .primary)
                            Spacer()
                            if !step.done { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary) }
                        }
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(step.done)
                    .accessibilityIdentifier("setup-\(step.id)")
                }
            }
            .padding(16)
            .background(Color.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .task(id: trip.id) {
                if trip.canManage(), let plan = try? await app.env.backend.itinerary.fetchItinerary(tripID: trip.id) { hasPlan = !plan.days.isEmpty }
            }
        }
    }
}
