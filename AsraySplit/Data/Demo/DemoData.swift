import Foundation
import UIKit

/// Sample content for demo mode (App Review, previews, first-run exploration).
/// It is written only into an `InMemoryServer`; there is no code path that uploads it to Supabase.
enum DemoData {
    static let demoUserID = UUID(uuidString: "00000000-DE30-4000-8000-000000000001")!
    static let mayaUserID = UUID(uuidString: "00000000-DE30-4000-8000-000000000002")!

    static func seed(_ server: InMemoryServer, user: UserID = demoUserID, now: Date = .now) async {
        await server.ensureProfile(user, name: String(localized: "You"))
        guard (try? await server.trips(for: user).isEmpty) == true else { return }

        var draft = TripDraft()
        draft.name = "Lisbon Escape"
        draft.emoji = "🌊"
        draft.baseCurrency = .eur
        draft.timezone = "Europe/Lisbon"
        draft.startDate = now.addingTimeInterval(-3 * 86_400)
        draft.endDate = now.addingTimeInterval(4 * 86_400)
        draft.budgetMinor = 200_000
        draft.guestNames = ["Sam", "Maya", "Jordan"]
        guard let trip = try? await server.createTrip(draft, by: user) else { return }
        let ids = trip.participants.map(\.id)
        let me = trip.participant(forUser: user)!.id
        // Maya has the app and joined, so group features (alarms for chosen people, chat) have someone to point at.
        if let maya = trip.participants.first(where: { $0.displayName == "Maya" }),
           let invite = try? await server.createInvite(trip.id, role: .member, hours: 1, maxUses: 1, participantID: maya.id, by: user) {
            await server.ensureProfile(mayaUserID, name: "Maya")
            _ = try? await server.acceptInvite(invite.code, claim: nil, by: mayaUserID)
        }

        func equal(_ title: String, _ amount: Int64, payer: ParticipantID, category: ExpenseCategory, hoursAgo: Double, method: PaymentMethod = .card) async {
            guard let shares = try? SplitRule.equal(ids).allocate(total: amount) else { return }
            let payload = ExpensePayload(title: title, category: category, paymentMethod: method, spentAt: now.addingTimeInterval(-hoursAgo * 3600),
                                         splitMethod: .equal, amountMinor: amount, currency: .eur,
                                         payments: [.init(participantId: payer, amountMinor: amount)],
                                         allocations: shares.map { .init(participantId: $0.key, amountMinor: $0.value) },
                                         tags: method == .cash ? ["cash"] : [])
            if let data = try? JSONCoding.encoder.encode(payload) { _ = try? await server.createExpense(trip.id, payload: data, by: user) }
        }
        await equal("Taberna da Rua", 18_640, payer: me, category: .food, hoursAgo: 2)
        await equal("Airport transfer", 5_400, payer: ids[1], category: .transport, hoursAgo: 50)
        await equal("Alfama apartment", 96_000, payer: ids[2], category: .lodging, hoursAgo: 70)
        await equal("Pastéis de Belém", 1_260, payer: ids[3], category: .food, hoursAgo: 26, method: .cash)
        await equal("Tram 28 tickets", 1_200, payer: me, category: .transport, hoursAgo: 24, method: .cash)

        // A short conversation so the chat isn't empty in the demo.
        func say(_ body: String, from sender: UserID, minutesAgo: Double) async -> ChatMessage? {
            let message = ChatMessage(id: UUID(), tripId: trip.id, senderId: sender, senderName: "", body: body,
                                      sentAt: now.addingTimeInterval(-minutesAgo * 60))
            return try? await server.postMessage(message, by: sender)
        }
        _ = await say(String(localized: "Landed! Grabbing a taxi to the apartment"), from: mayaUserID, minutesAgo: 60 * 26)
        _ = await say(String(localized: "Pastéis de Belém tomorrow morning?"), from: mayaUserID, minutesAgo: 60 * 26 - 1)
        if let yes = await say(String(localized: "Yes!! I’m in"), from: user, minutesAgo: 60 * 25) {
            try? await server.setReaction(yes.id, emoji: "❤️", on: true, by: mayaUserID)
        }
        _ = await say(String(localized: "Dinner at Taberna da Rua was so good"), from: mayaUserID, minutesAgo: 95)
        _ = await say("🔥🔥", from: mayaUserID, minutesAgo: 94)
        _ = await say(String(localized: "I put it in the app, it’s split four ways"), from: user, minutesAgo: 90)

        // The demo trip shows a plan and an album. UI tests start from an empty plan and album unless they ask
        // for the full showcase (screenshots), since they test adding those themselves.
        let arguments = ProcessInfo.processInfo.arguments
        if !arguments.contains("-uiTesting") || arguments.contains("-demoShowcase") {
            await seedPlan(server, trip: trip, user: user, now: now)
            await seedPhotos(server, trip: trip, user: user, now: now)
            if let icon = tripPhoto() { _ = try? await server.setTripIcon(trip.id, jpeg: icon, by: user) }
        }
    }

    /// A drawn "group photo" for the trip (Lisbon rooftops at sunset), so the trip icon and widget show a picture.
    static func tripPhoto(side: CGFloat = 512) -> Data? {
        let size = CGSize(width: side, height: side)
        let image = UIGraphicsImageRenderer(size: size, format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; f.opaque = true; return f }()).image { ctx in
            let cg = ctx.cgContext
            let sky = [#colorLiteral(red: 0.36, green: 0.42, blue: 0.78, alpha: 1).cgColor, #colorLiteral(red: 0.98, green: 0.55, blue: 0.45, alpha: 1).cgColor, #colorLiteral(red: 1.0, green: 0.82, blue: 0.55, alpha: 1).cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: sky, locations: [0, 0.6, 1]) {
                cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: side * 0.62), options: [.drawsAfterEndLocation])
            }
            UIColor(red: 1, green: 0.93, blue: 0.75, alpha: 0.95).setFill()
            cg.fillEllipse(in: CGRect(x: side * 0.56, y: side * 0.3, width: side * 0.2, height: side * 0.2))
            // River
            UIColor(red: 0.29, green: 0.42, blue: 0.62, alpha: 1).setFill()
            cg.fill(CGRect(x: 0, y: side * 0.5, width: side, height: side * 0.12))
            UIColor.white.withAlphaComponent(0.35).setFill()
            for row in 0..<3 { cg.fill(CGRect(x: side * (0.55 + CGFloat(row) * 0.03), y: side * (0.52 + CGFloat(row) * 0.03), width: side * (0.22 - CGFloat(row) * 0.05), height: 3)) }
            // Hillside of houses with terracotta roofs, back rows first.
            let walls: [UIColor] = [#colorLiteral(red: 0.98, green: 0.88, blue: 0.62, alpha: 1), #colorLiteral(red: 0.95, green: 0.67, blue: 0.55, alpha: 1), #colorLiteral(red: 0.98, green: 0.96, blue: 0.9, alpha: 1), #colorLiteral(red: 0.62, green: 0.8, blue: 0.85, alpha: 1), #colorLiteral(red: 0.96, green: 0.78, blue: 0.45, alpha: 1)]
            let roof = #colorLiteral(red: 0.75, green: 0.33, blue: 0.2, alpha: 1)
            for row in 0..<4 {
                let baseY = side * (0.6 + CGFloat(row) * 0.11)
                let width = side * (0.13 + CGFloat(row) * 0.02)
                var x = -CGFloat(row % 2) * width * 0.5
                var index = row
                while x < side {
                    let height = width * (0.9 + CGFloat((index * 7) % 5) * 0.12)
                    walls[index % walls.count].setFill()
                    cg.fill(CGRect(x: x, y: baseY, width: width - 2, height: height + side * 0.2))
                    roof.setFill()
                    let peak = UIBezierPath()
                    peak.move(to: CGPoint(x: x - 3, y: baseY + 1)); peak.addLine(to: CGPoint(x: x + width / 2, y: baseY - width * 0.32))
                    peak.addLine(to: CGPoint(x: x + width + 1, y: baseY + 1)); peak.close(); peak.fill()
                    UIColor(red: 0.3, green: 0.3, blue: 0.4, alpha: 0.55).setFill()
                    cg.fill(CGRect(x: x + width * 0.22, y: baseY + width * 0.25, width: width * 0.18, height: width * 0.24))
                    cg.fill(CGRect(x: x + width * 0.58, y: baseY + width * 0.25, width: width * 0.18, height: width * 0.24))
                    x += width; index += 1
                }
            }
        }
        return image.jpegData(compressionQuality: 0.85)
    }

    /// A short Lisbon plan with map pins, so the Plan tab and the map aren't empty in the demo.
    private static func seedPlan(_ server: InMemoryServer, trip: Trip, user: UserID, now: Date) async {
        func day(_ offset: Int) -> String {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "Europe/Lisbon") ?? .current
            let date = calendar.date(byAdding: .day, value: offset, to: now) ?? now
            let parts = calendar.dateComponents([.year, .month, .day], from: date)
            return String(format: "%04d-%02d-%02d", parts.year ?? 2026, parts.month ?? 1, parts.day ?? 1)
        }
        let days = [
            ItineraryDay(date: day(-1), title: "Alfama & the castle", items: [
                ItineraryItem(time: "10:00", title: "Castelo de São Jorge", place: "Castelo de São Jorge, Lisbon", latitude: 38.7139, longitude: -9.1335),
                ItineraryItem(time: "13:00", title: "Lunch in Alfama", place: "Largo do Chafariz de Dentro", latitude: 38.7110, longitude: -9.1290),
                ItineraryItem(time: "20:30", title: "Dinner at Taberna da Rua", place: "Bairro Alto", latitude: 38.7128, longitude: -9.1447),
            ]),
            ItineraryDay(date: day(0), title: "Belém", items: [
                ItineraryItem(time: "09:30", title: "Pastéis de Belém", place: "Rua de Belém 84, Lisbon", latitude: 38.6975, longitude: -9.2032),
                ItineraryItem(time: "11:00", title: "Jerónimos Monastery", place: "Praça do Império, Lisbon", latitude: 38.6979, longitude: -9.2068),
                ItineraryItem(time: "16:00", title: "Sunset at LX Factory", place: "LX Factory, Lisbon", latitude: 38.7033, longitude: -9.1785),
            ]),
            ItineraryDay(date: day(1), title: "Day trip to Sintra", items: [
                ItineraryItem(time: "08:45", title: "Train from Rossio", place: "Rossio Station, Lisbon", latitude: 38.7144, longitude: -9.1410),
                ItineraryItem(time: "11:00", title: "Pena Palace", place: "Pena Palace, Sintra", latitude: 38.7876, longitude: -9.3906),
            ]),
        ]
        _ = try? await server.saveItinerary(ItinerarySave(tripID: trip.id, days: days, source: .init(kind: .manual, ref: nil, text: nil)),
                                            expectedRevision: 0, by: user)
    }

    /// Nine drawn "trip photos" (sky, sun, sea and hills in sunset colours), two of them filed in a folder.
    private static func seedPhotos(_ server: InMemoryServer, trip: Trip, user: UserID, now: Date) async {
        let palettes: [(UIColor, UIColor, UIColor, UIColor)] = [
            (#colorLiteral(red: 0.98, green: 0.62, blue: 0.38, alpha: 1), #colorLiteral(red: 0.99, green: 0.86, blue: 0.62, alpha: 1), #colorLiteral(red: 0.13, green: 0.42, blue: 0.62, alpha: 1), #colorLiteral(red: 0.55, green: 0.33, blue: 0.27, alpha: 1)),
            (#colorLiteral(red: 0.40, green: 0.70, blue: 0.95, alpha: 1), #colorLiteral(red: 0.85, green: 0.94, blue: 1.0, alpha: 1), #colorLiteral(red: 0.05, green: 0.47, blue: 0.70, alpha: 1), #colorLiteral(red: 0.86, green: 0.55, blue: 0.36, alpha: 1)),
            (#colorLiteral(red: 0.55, green: 0.35, blue: 0.72, alpha: 1), #colorLiteral(red: 0.98, green: 0.58, blue: 0.48, alpha: 1), #colorLiteral(red: 0.20, green: 0.24, blue: 0.45, alpha: 1), #colorLiteral(red: 0.18, green: 0.16, blue: 0.28, alpha: 1)),
            (#colorLiteral(red: 0.98, green: 0.80, blue: 0.45, alpha: 1), #colorLiteral(red: 1.0, green: 0.95, blue: 0.80, alpha: 1), #colorLiteral(red: 0.20, green: 0.60, blue: 0.62, alpha: 1), #colorLiteral(red: 0.36, green: 0.55, blue: 0.30, alpha: 1)),
        ]
        let folder = try? await server.savePhotoFolder(trip.id, id: UUID(), name: String(localized: "Sintra"), by: user)
        var sintra: [UUID] = []
        for index in 0..<9 {
            let (sky, glow, sea, land) = palettes[index % palettes.count]
            let size = CGSize(width: 900, height: index % 3 == 1 ? 1200 : 900)
            let image = UIGraphicsImageRenderer(size: size, format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }()).image { ctx in
                let cg = ctx.cgContext
                let colors = [sky.cgColor, glow.cgColor] as CFArray
                if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                    cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height * 0.62), options: [.drawsAfterEndLocation])
                }
                let horizon = size.height * (0.55 + CGFloat(index % 3) * 0.04)
                UIColor.white.withAlphaComponent(0.85).setFill()
                let sun = CGFloat(70 + (index * 23) % 60)
                cg.fillEllipse(in: CGRect(x: size.width * (0.2 + CGFloat(index % 4) * 0.17), y: horizon - sun * 1.6, width: sun, height: sun))
                sea.setFill(); cg.fill(CGRect(x: 0, y: horizon, width: size.width, height: size.height - horizon))
                land.setFill()
                let hill = UIBezierPath()
                hill.move(to: CGPoint(x: 0, y: size.height))
                hill.addLine(to: CGPoint(x: 0, y: horizon - 40 - CGFloat(index % 2) * 60))
                hill.addQuadCurve(to: CGPoint(x: size.width * 0.55, y: size.height * 0.82),
                                  controlPoint: CGPoint(x: size.width * 0.25, y: horizon - 140))
                hill.addLine(to: CGPoint(x: 0, y: size.height)); hill.close(); hill.fill()
                UIColor.white.withAlphaComponent(0.25).setFill()
                for row in 0..<4 { cg.fill(CGRect(x: size.width * 0.6, y: horizon + 30 + CGFloat(row) * 38, width: size.width * 0.3 - CGFloat(row) * 40, height: 4)) }
            }
            guard let data = image.jpegData(compressionQuality: 0.8) else { continue }
            let photo = TripPhoto(id: UUID(), tripId: trip.id, uploaderId: user, uploaderName: index % 2 == 0 ? "Maya" : "You",
                                  width: Int(size.width), height: Int(size.height), byteSize: data.count,
                                  takenAt: now.addingTimeInterval(-Double(index) * 3_600 * 7), createdAt: nil)
            let uploader = index % 2 == 0 ? mayaUserID : user
            if (try? await server.uploadPhoto(photo, data: data, by: uploader)) != nil, index >= 7 { sintra.append(photo.id) }
        }
        if let folder, !sintra.isEmpty { _ = try? await server.movePhotos(trip.id, photoIDs: sintra, to: folder.id, by: user) }
    }
}
