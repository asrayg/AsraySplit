import Foundation

/// Build-time configuration injected through xcconfig -> Info.plist. No secrets live here:
/// only the Supabase URL and publishable (anon) key, which are safe to ship in the app.
struct AppConfig: Sendable {
    enum Environment: String, Sendable { case debug, staging, release }

    var environment: Environment
    var supabaseURL: URL?
    var supabasePublishableKey: String
    var inviteHost: String
    var apnsEnvironment: String
    var supportURL: URL
    var privacyURL: URL
    var termsURL: URL
    /// Crew build only: the code that lets a phone claim (or re-claim) a name on the built-in trip.
    /// Empty in the public build. Not a server secret: it only gates the crew trip's name picker.
    var crewJoinCode: String = ""
    /// Support address for reports and help; empty until configured (then reports open the support page).
    var supportEmail: String = ""

    var isBackendConfigured: Bool { supabaseURL != nil && !supabasePublishableKey.isEmpty }
    /// Demo mode is allowed in debug builds and, explicitly, for App Review in any build.
    var allowsDemoMode: Bool { true }

    static func load(bundle: Bundle = .main, processInfo: ProcessInfo = .processInfo) -> AppConfig {
        func value(_ key: String) -> String {
            (bundle.object(forInfoDictionaryKey: key) as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let host = value("SupabaseHost")
        let url: URL? = {
            guard !host.isEmpty, !host.hasPrefix("$(") else { return nil }
            if host.hasPrefix("http") { return URL(string: host) }
            // Local development (`supabase start`) uses http on 127.0.0.1.
            let scheme = host.hasPrefix("127.0.0.1") || host.hasPrefix("localhost") ? "http" : "https"
            return URL(string: "\(scheme)://\(host)")
        }()
        let key = value("SupabasePublishableKey")
        let inviteHost = value("InviteHost")
        let webBase = inviteHost.isEmpty || inviteHost.hasPrefix("$(") ? "asraysplit.asraygopa.com" : inviteHost
        var config = AppConfig(
            environment: Environment(rawValue: value("AppEnvironment")) ?? .debug,
            supabaseURL: url,
            supabasePublishableKey: key.hasPrefix("$(") ? "" : key,
            inviteHost: webBase,
            apnsEnvironment: value("APNSEnvironment") == "production" ? "production" : "sandbox",
            supportURL: URL(string: "https://\(webBase)/support")!,
            privacyURL: URL(string: "https://\(webBase)/privacy")!,
            termsURL: URL(string: "https://\(webBase)/terms")!)
        let email = value("SupportEmail")
        config.supportEmail = email.hasPrefix("$(") ? "" : email
        let crewCode = value("CrewJoinCode")
        config.crewJoinCode = crewCode.hasPrefix("$(") ? "" : crewCode
        // UI tests and previews always run against the in-memory backend.
        if processInfo.arguments.contains("-uiTesting") { config.supabaseURL = nil }
        return config
    }

    /// A pre-filled email reporting objectionable content (App Store Guideline 1.2). Contains only ids, never the content.
    func reportURL(kind: String, id: UUID, tripID: TripID) -> URL {
        guard !supportEmail.isEmpty else { return supportURL }
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = supportEmail
        components.queryItems = [
            URLQueryItem(name: "subject", value: "Report \(kind)"),
            URLQueryItem(name: "body", value: "Reported \(kind) id: \(id.uuidString)\nTrip id: \(tripID.uuidString)\n\nWhat's wrong with it:\n"),
        ]
        return components.url ?? supportURL
    }
}
