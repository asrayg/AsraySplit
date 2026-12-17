import SwiftUI
import UIKit

extension Color {
    /// Builds a color that adapts to light/dark mode and increased contrast.
    static func adaptive(light: UInt32, dark: UInt32, highContrastLight: UInt32? = nil, highContrastDark: UInt32? = nil) -> Color {
        Color(UIColor { traits in
            let isDark = traits.userInterfaceStyle == .dark
            let highContrast = traits.accessibilityContrast == .high
            let hex = isDark ? (highContrast ? highContrastDark ?? dark : dark) : (highContrast ? highContrastLight ?? light : light)
            return UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }

    init(hex: String) {
        let value = UInt32(hex.replacingOccurrences(of: "#", with: ""), radix: 16) ?? 0x23C58A
        self.init(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }

    /// iOS's own grouped backgrounds (Settings, Wallet), so screens feel native rather than themed.
    static let canvas = Color(uiColor: .systemGroupedBackground)
    static let surface = Color(uiColor: .secondarySystemGroupedBackground)
    static let surfaceRaised = Color(uiColor: .tertiarySystemFill)
    /// Brand mint. The light variant is darkened to keep 4.5:1 contrast on white.
    static let brand = Color.adaptive(light: 0x0B7F57, dark: 0x6EEDB5, highContrastLight: 0x065F40, highContrastDark: 0x9BF5CD)
    static let onBrand = Color.adaptive(light: 0xFFFFFF, dark: 0x062018)
    static let positive = Color.adaptive(light: 0x0B7F57, dark: 0x6EEDB5)
    static let negative = Color.adaptive(light: 0xB4471A, dark: 0xFFA36B)
    static let warning = Color.adaptive(light: 0x8A5A00, dark: 0xFFC857)
}

/// Positive/negative money styling never relies on color alone: callers also use words or signs.
@MainActor
struct BalanceText: View {
    let minor: Int64
    let currency: CurrencyCode
    var font: Font = .headline

    var body: some View {
        Text(Money(minorUnits: abs(minor), currency: currency).formatted())
            .font(font.monospacedDigit())
            .amountStyle()
            .foregroundStyle(minor > 0 ? Color.positive : minor < 0 ? Color.negative : Color.secondary)
    }
}

@MainActor
struct Avatar: View {
    let name: String
    var size: CGFloat = 36
    /// Nil gives each person their own steady color (like Contacts), from their name.
    var tint: Color? = nil
    @ScaledMetric private var scale: CGFloat = 1

    var body: some View {
        Text(Self.initials(name))
            .font(.system(size: size * scale * 0.38, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size * scale, height: size * scale)
            .background(tint ?? Self.color(for: name), in: Circle())
            .accessibilityHidden(true)
    }

    private static let palette: [Color] = [
        Color(uiColor: .systemBlue), Color(uiColor: .systemIndigo), Color(uiColor: .systemOrange), Color(uiColor: .systemPink),
        Color(uiColor: .systemTeal), Color(uiColor: .systemPurple), Color(uiColor: .systemBrown), Color(red: 0.04, green: 0.5, blue: 0.34),
    ]

    static func color(for name: String) -> Color {
        let hash = name.lowercased().unicodeScalars.reduce(UInt32(5381)) { ($0 &* 33) &+ $1.value }
        return palette[Int(hash % UInt32(palette.count))]
    }

    static func initials(_ name: String) -> String {
        let letters = name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
        return letters.isEmpty ? "?" : letters
    }
}

struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 50)
            .padding(.horizontal, 16)
            .background(Color.brand.opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.4), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .foregroundStyle(Color.onBrand)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 50)
            .padding(.horizontal, 16)
            .background(Color.surfaceRaised.opacity(configuration.isPressed ? 0.7 : 1), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .foregroundStyle(Color.primary)
    }
}

@MainActor
struct SyncStateBadge: View {
    let state: SyncState

    var body: some View {
        switch state {
        case .synced: EmptyView()
        case .pending:
            Label("Waiting to sync", systemImage: "icloud.and.arrow.up")
                .labelStyle(.iconOnly).foregroundStyle(.secondary)
                .accessibilityLabel(Text("Waiting to sync"))
        case .failed:
            Label("Sync failed", systemImage: "exclamationmark.icloud.fill")
                .labelStyle(.iconOnly).foregroundStyle(Color.negative)
                .accessibilityLabel(Text("Sync failed"))
        case .conflict:
            Label("Needs review", systemImage: "exclamationmark.triangle.fill")
                .labelStyle(.iconOnly).foregroundStyle(Color.warning)
                .accessibilityLabel(Text("Changed on another device, needs review"))
        }
    }
}

@MainActor
struct ErrorBanner: View {
    let error: AppError
    var retry: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: error == .offline ? "wifi.slash" : "exclamationmark.triangle.fill")
                .foregroundStyle(error == .offline ? Color.secondary : Color.warning)
            VStack(alignment: .leading, spacing: 2) {
                Text(error.title).font(.subheadline.bold())
                Text(error.message).font(.footnote).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if let retry { Button("Retry", action: retry).font(.subheadline.bold()) }
        }
        .padding(12)
        .background(Color.surfaceRaised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

@MainActor
struct ToastView: View {
    let toast: Toast
    var dismiss: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: toast.style == .success ? "checkmark.circle.fill" : toast.style == .warning ? "exclamationmark.circle.fill" : "info.circle.fill")
                .foregroundStyle(toast.style == .warning ? Color.warning : Color.brand)
            Text(toast.message).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            if let undo = toast.undo {
                Button("Undo") { Task { await undo(); dismiss() } }.font(.subheadline.bold())
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
        .padding(.horizontal)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isStaticText)
    }
}

extension View {
    /// Standard screen background.
    func screenBackground() -> some View {
        scrollContentBackground(.hidden).background(Color.canvas.ignoresSafeArea())
    }
}

extension Date {
    var shortDay: String { formatted(.dateTime.month(.abbreviated).day()) }
}

/// Horizontal at regular text sizes, vertical at accessibility sizes so text never squeezes into
/// one-word columns.
@MainActor
struct AdaptiveStack<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var size
    var spacing: CGFloat? = nil
    var horizontalAlignment: VerticalAlignment = .center
    @ViewBuilder var content: Content

    var body: some View {
        let layout = size.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: spacing))
            : AnyLayout(HStackLayout(alignment: horizontalAlignment, spacing: spacing))
        layout { content }
    }
}

extension Trip {
    /// "You pay Maya" / "Sam pays you" / "Sam pays Maya".
    func transferSentence(from: ParticipantID, to: ParticipantID, me: ParticipantID?) -> String {
        if from == me { return String(localized: "You pay \(name(of: to))") }
        if to == me { return String(localized: "\(name(of: from)) pays you") }
        return String(localized: "\(name(of: from)) pays \(name(of: to))")
    }
}

extension View {
    /// A money amount: stays on one line (shrinking rather than breaking "€46.45" in two at large text sizes)
    /// and keeps its width while the label beside it wraps.
    func amountStyle() -> some View { lineLimit(1).minimumScaleFactor(0.5).layoutPriority(1) }
}
