import Foundation

enum ItineraryImportError: LocalizedError, Equatable {
    case invalidLink, driveFile, privateDoc, unreadable, nothingFound, tooLarge, network

    var errorDescription: String? {
        switch self {
        case .invalidLink: String(localized: "That isn’t a Google Docs link. Copy the link from the doc’s Share button.")
        case .driveFile: String(localized: "That’s a file in Google Drive, not a Google Doc. Download it and import it as a PDF.")
        case .privateDoc: String(localized: "We couldn’t open that doc. In Google Docs, tap Share and set General access to “Anyone with the link”, then try again.")
        case .unreadable: String(localized: "We couldn’t read any text from that file.")
        case .nothingFound: String(localized: "We couldn’t find any plans in that. Try a clearer screenshot, or add days by hand.")
        case .tooLarge: String(localized: "That document is too large to import.")
        case .network: String(localized: "Couldn’t reach Google Docs. Check your connection and try again.")
        }
    }
}

/// Turns a Google Docs share link into its plain-text export URL. Only docs readable by anyone with the
/// link can be fetched; nothing is sent to Google except the export request for that doc.
enum GoogleDocLink {
    enum Kind: Equatable { case document(id: String), published(id: String) }

    static func kind(from text: String) -> Kind? {
        var raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !raw.lowercased().hasPrefix("http") { raw = "https://" + raw }
        guard let components = URLComponents(string: raw), let host = components.host?.lowercased() else { return nil }
        let parts = components.path.split(separator: "/").map(String.init)
        func valid(_ id: String) -> Bool { id.count >= 20 && id.count <= 200 && id.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" } && id.allSatisfy(\.isASCII) }

        switch host {
        case "docs.google.com":
            // /document/d/<id>/edit, /document/u/0/d/<id>/..., /document/d/e/<published id>/pub
            guard parts.first == "document", let d = parts.firstIndex(of: "d"), d + 1 < parts.count else { return nil }
            if parts[d + 1] == "e", d + 2 < parts.count, valid(parts[d + 2]) { return .published(id: parts[d + 2]) }
            return valid(parts[d + 1]) ? .document(id: parts[d + 1]) : nil
        case "drive.google.com":
            if parts.first == "open", let id = components.queryItems?.first(where: { $0.name == "id" })?.value, valid(id) { return .document(id: id) }
            return nil
        default:
            return nil
        }
    }

    /// True for Drive file links (uploaded PDFs/Word files), which have no text export.
    static func isDriveFile(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.contains("drive.google.com/file/d/")
    }

    static func exportURL(from text: String) -> URL? {
        switch kind(from: text) {
        case .document(let id): URL(string: "https://docs.google.com/document/d/\(id)/export?format=txt")
        case .published(let id): URL(string: "https://docs.google.com/document/d/e/\(id)/pub?output=txt")
        case nil: nil
        }
    }

    static let maxBytes = 2_000_000

    /// Decides what a fetch response means. Private docs answer with a sign-in page (HTML) or 401/403/404.
    static func interpret(data: Data, statusCode: Int, mimeType: String?, finalHost: String?) throws -> String {
        if finalHost?.lowercased().hasPrefix("accounts.google.") == true { throw ItineraryImportError.privateDoc }
        if [401, 403, 404].contains(statusCode) { throw ItineraryImportError.privateDoc }
        guard (200..<300).contains(statusCode) else { throw ItineraryImportError.network }
        if mimeType?.lowercased().contains("html") == true { throw ItineraryImportError.privateDoc }
        guard data.count <= maxBytes else { throw ItineraryImportError.tooLarge }
        guard var text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { throw ItineraryImportError.unreadable }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ItineraryImportError.nothingFound }
        return text
    }

    static func fetchText(link: String, session: URLSession = .shared) async throws -> (url: URL, text: String) {
        if isDriveFile(link) { throw ItineraryImportError.driveFile }
        guard let url = exportURL(from: link) else { throw ItineraryImportError.invalidLink }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("text/plain", forHTTPHeaderField: "Accept")
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request) } catch { throw ItineraryImportError.network }
        let http = response as? HTTPURLResponse
        let text = try interpret(data: data, statusCode: http?.statusCode ?? 0, mimeType: response.mimeType, finalHost: response.url?.host)
        return (url, text)
    }
}
