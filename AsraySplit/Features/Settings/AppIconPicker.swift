import SwiftUI
import UIKit

/// The home-screen icons people can pick. Each alternate needs an `AppIcon-<Name>.appiconset` (listed in
/// `ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES` in project.yml) and an `IconPreview-<Name>` image for the picker.
/// Regenerate the artwork with `sh scripts/make-app-icons.sh`.
enum AppIconChoice: String, CaseIterable, Identifiable {
    /// The crew group photo (the App Store icon).
    case standard = "Default"
    /// Cats holding a mimosa.
    case midnight = "Midnight"
    case brunch = "Brunch"
    case sunset = "Sunset"
    case line = "Line"
    /// The earlier coral ticket icon.
    case classic = "Classic"

    var id: String { rawValue }

    /// The name passed to `setAlternateIconName`; nil restores the primary icon.
    var alternateIconName: String? { self == .standard ? nil : "AppIcon-\(rawValue)" }
    var previewImageName: String { "IconPreview-\(rawValue)" }
    /// The crew build's primary icon is the group photo, so its "default" is called Crew.
    var title: LocalizedStringKey { self == .standard ? "Crew" : LocalizedStringKey(rawValue) }

    /// The primary icon as compiled into this build (the photo in the crew build), else the bundled preview.
    var previewImage: Image {
        if self == .standard, let icon = Self.primaryIcon { return Image(uiImage: icon) }
        return Image(previewImageName)
    }

    private static let primaryIcon: UIImage? = {
        guard let icons = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any],
              let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
              let name = (primary["CFBundleIconFiles"] as? [String])?.last ?? primary["CFBundleIconName"] as? String
        else { return nil }
        return UIImage(named: name)
    }()

    init(alternateIconName: String?) {
        self = Self.allCases.first { $0.alternateIconName == alternateIconName } ?? .standard
    }
}

/// Wraps UIApplication so the picker can be driven from tests without touching the real home screen.
@MainActor
protocol AppIconSetting {
    var supportsAlternateIcons: Bool { get }
    var alternateIconName: String? { get }
    func setAlternateIconName(_ name: String?) async throws
}

extension UIApplication: AppIconSetting {}

@MainActor
struct AppIconPicker: View {
    @Environment(AppModel.self) private var app
    private let setting: any AppIconSetting
    @State private var selected: AppIconChoice
    @State private var changing = false
    @AppStorage(TripAppIconFollower.followKey) private var followTrip = true

    init(setting: (any AppIconSetting)? = nil) {
        let setting = setting ?? UIApplication.shared
        self.setting = setting
        _selected = State(initialValue: AppIconChoice(alternateIconName: setting.alternateIconName))
    }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 18)], spacing: 22) {
                ForEach(AppIconChoice.allCases) { choice in
                    Button { Task { await pick(choice) } } label: {
                        VStack(spacing: 8) {
                            choice.previewImage
                                .resizable().scaledToFill()
                                .frame(width: 76, height: 76)
                                .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 17, style: .continuous)
                                        .strokeBorder(selected == choice ? Color.brand : Color.secondary.opacity(0.25),
                                                      lineWidth: selected == choice ? 3 : 1)
                                }
                                .padding(3)
                            Text(choice.title).font(.footnote)
                                .foregroundStyle(selected == choice ? Color.brand : .primary)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(changing)
                    .accessibilityLabel(Text(choice.title))
                    .accessibilityAddTraits(selected == choice ? .isSelected : [])
                    .accessibilityIdentifier("appIcon-\(choice.rawValue)")
                }
            }
            .padding(20)
            Toggle("Use my trip leader’s icon", isOn: $followTrip)
                .padding(.horizontal, 20)
                .accessibilityIdentifier("followTripIcon")
            Text("When a trip leader picks an icon, your phone switches to it when you open that trip.")
                .font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20).padding(.top, 4)
        }
        .background(Color.canvas.ignoresSafeArea())
        .navigationTitle("App icon")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func pick(_ choice: AppIconChoice) async {
        guard choice != selected, setting.supportsAlternateIcons else { return }
        changing = true
        defer { changing = false }
        do {
            try await setting.setAlternateIconName(choice.alternateIconName)
            selected = choice
            // Picking your own icon means you don't want trips changing it.
            followTrip = false
        } catch {
            app.report(error)
        }
    }
}
