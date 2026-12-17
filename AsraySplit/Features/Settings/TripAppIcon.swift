import SwiftUI
import UIKit

/// Members' phones follow the home-screen icon their trip leader picked. iOS only allows the switch while the
/// app is open and shows its own "You have changed the icon" alert; people can turn following off in Settings.
@MainActor
enum TripAppIconFollower {
    static let followKey = "icon.followTrip"

    static var isFollowing: Bool {
        UserDefaults.standard.object(forKey: followKey) as? Bool ?? true
    }

    /// The trip whose icon applies: the one being opened, else the one happening today.
    static func target(opened: Trip?, trips: [Trip], now: Date = .now) -> Trip? {
        if let opened { return opened }
        return trips.filter { !$0.isArchived && $0.isActive(on: now) }.max { $0.createdAt < $1.createdAt }
    }

    /// The alternate icon name to switch to, or nil when nothing should change.
    static func change(for trip: Trip?, current: String?) -> String?? {
        guard let raw = trip?.appIcon, let choice = AppIconChoice(rawValue: raw) else { return nil }
        let name = choice.alternateIconName
        return name == current ? nil : .some(name)
    }

    static func apply(opened: Trip? = nil, trips: [Trip], setting: (any AppIconSetting)? = nil) async {
        let setting = setting ?? UIApplication.shared
        guard isFollowing, setting.supportsAlternateIcons,
              !ProcessInfo.processInfo.arguments.contains("-uiTesting"),
              UIApplication.shared.applicationState == .active,
              case .some(let name) = change(for: target(opened: opened, trips: trips), current: setting.alternateIconName)
        else { return }
        try? await setting.setAlternateIconName(name)
    }
}

/// Trip settings row for leaders: pick the icon everyone's home screen switches to.
@MainActor
struct TripAppIconPicker: View {
    let trip: Trip
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var saving = false

    private var current: AppIconChoice? { trip.appIcon.flatMap(AppIconChoice.init(rawValue:)) }

    var body: some View {
        List {
            Section {
                row(nil, title: "Don’t change people’s icons")
                ForEach(AppIconChoice.allCases) { choice in row(choice, title: choice.title) }
            } footer: {
                Text("Everyone on the trip switches to this icon the next time they open the app. They can turn this off in Settings › App icon.")
            }
        }
        .navigationTitle("Trip app icon")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(saving)
    }

    private func row(_ choice: AppIconChoice?, title: LocalizedStringKey) -> some View {
        Button { Task { await pick(choice) } } label: {
            HStack(spacing: 14) {
                if let choice {
                    choice.previewImage.resizable().scaledToFill()
                        .frame(width: 44, height: 44)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.secondary.opacity(0.2)))
                } else {
                    Image(systemName: "nosign").font(.title3).foregroundStyle(.secondary).frame(width: 44, height: 44)
                }
                Text(title).foregroundStyle(Color.primary)
                Spacer()
                if choice == current { Image(systemName: "checkmark").foregroundStyle(Color.brand).fontWeight(.semibold) }
            }
        }
        .accessibilityAddTraits(choice == current ? .isSelected : [])
        .accessibilityIdentifier("tripIcon-\(choice?.rawValue ?? "none")")
    }

    private func pick(_ choice: AppIconChoice?) async {
        guard choice != current else { return }
        saving = true
        defer { saving = false }
        do {
            let updated = try await app.store.setTripAppIcon(trip.id, icon: choice?.rawValue)
            await TripAppIconFollower.apply(opened: updated, trips: app.store.allTrips)
            dismiss()
        } catch { app.report(error) }
    }
}
