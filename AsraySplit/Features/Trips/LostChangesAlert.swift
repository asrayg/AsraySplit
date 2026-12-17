import SwiftUI
import UIKit

/// Tells the person when offline changes couldn't be saved because they lost access to a trip (removed by the
/// organizer, or the trip was deleted) before those changes synced, and lets them copy the details.
@MainActor
struct LostChangesAlert: ViewModifier {
    @Environment(AppModel.self) private var app

    private var current: LostTripChanges? { app.store.lostChanges.first }

    func body(content: Content) -> some View {
        content.alert(Self.title(for: current), isPresented: Binding(get: { current != nil }, set: { _ in })) {
            if let current {
                Button("Copy details") {
                    UIPasteboard.general.string = current.details
                    Task { await app.store.dismissLostChanges(current.tripId) }
                }
                Button("OK", role: .cancel) { Task { await app.store.dismissLostChanges(current.tripId) } }
            }
        } message: {
            Text(Self.message(for: current))
        }
    }

    nonisolated static func title(for lost: LostTripChanges?) -> String {
        guard let lost else { return "" }
        return String(localized: "You’re no longer on \(lost.tripName)")
    }

    nonisolated static func message(for lost: LostTripChanges?) -> String {
        guard let lost else { return "" }
        let count = lost.items.count
        return count == 1
            ? String(localized: "1 change you made offline couldn’t be saved. Copy the details to add it again somewhere else.")
            : String(localized: "\(count) changes you made offline couldn’t be saved. Copy the details to add them again somewhere else.")
    }
}
