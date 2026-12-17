import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Quick suggestions for a day of the plan. Gaps are found by simple rules (no lunch yet, a free evening);
/// Apple Intelligence on the iPhone, when it's there, adds ideas that fit the day. Either way the ideas are
/// only search phrases: Apple Maps turns them into real places nearby, so nothing suggested is made up.
struct PlanIdea: Identifiable, Equatable, Sendable {
    var id: String { label }
    /// Chip text, e.g. "Lunch".
    var label: String
    var symbol: String
    /// What Apple Maps is asked for.
    var search: String
    var category: PlaceCategory?
    /// Time given to the stop when it's added.
    var time: String
}

enum PlanSuggestions {
    /// Rule-based gaps in a day, in the order they happen.
    static func gaps(in day: ItineraryDay) -> [PlanIdea] {
        let items = day.items
        let words = items.map { [$0.title, $0.place ?? "", $0.notes ?? ""].joined(separator: " ").lowercased() }
        let times = items.compactMap { $0.time.flatMap(ItineraryClock.minutes) }
        func mentions(_ list: [String]) -> Bool { words.contains { text in list.contains { text.contains($0) } } }
        func busy(_ from: Int, _ to: Int) -> Bool { times.contains { $0 >= from && $0 < to } }
        var ideas: [PlanIdea] = []
        if !mentions(["breakfast", "brunch", "coffee", "café", "cafe", "bakery", "pastéis"]) && !busy(7 * 60, 10 * 60) {
            ideas.append(PlanIdea(label: String(localized: "Breakfast"), symbol: "cup.and.saucer.fill", search: "breakfast", category: .cafes, time: "9:00 AM"))
        }
        if !mentions(["lunch", "brunch"]) && !busy(12 * 60, 14 * 60) {
            ideas.append(PlanIdea(label: String(localized: "Lunch"), symbol: "fork.knife", search: "lunch", category: .restaurants, time: "1:00 PM"))
        }
        if !mentions(["dinner", "supper"]) && !busy(18 * 60 + 30, 21 * 60) {
            ideas.append(PlanIdea(label: String(localized: "Dinner"), symbol: "fork.knife", search: "dinner restaurant", category: .restaurants, time: "7:30 PM"))
        }
        if !mentions(["bar", "drinks", "club", "show", "concert", "night"]) && !busy(21 * 60, 24 * 60) {
            ideas.append(PlanIdea(label: String(localized: "Drinks"), symbol: "wineglass.fill", search: "cocktail bar", category: .bars, time: "9:30 PM"))
        }
        if items.count < 3 && !mentions(["museum", "tour", "park", "beach", "viewpoint"]) {
            ideas.append(PlanIdea(label: String(localized: "Something to do"), symbol: "star.fill", search: "things to do", category: .attractions, time: "3:00 PM"))
        }
        return ideas
    }

    /// Gaps plus up to three ideas from Apple Intelligence (when available) that fit what's already planned.
    static func ideas(for day: ItineraryDay, tripName: String, ai: Bool = OnDeviceItineraryAI.isAvailable) async -> [PlanIdea] {
        var ideas = gaps(in: day)
        #if canImport(FoundationModels)
        if ai, #available(iOS 26.0, *) {
            for extra in await FoundationPlanIdeas.ideas(for: day, tripName: tripName) where !ideas.contains(where: { $0.label.lowercased() == extra.label.lowercased() }) {
                ideas.append(extra)
            }
        }
        #endif
        return ideas
    }

    /// A short, safe chip label from model text (letters, digits, spaces; at most 24 characters).
    static func cleanLabel(_ text: String) -> String? {
        let kept = text.filter { $0.isLetter || $0.isNumber || $0 == " " || $0 == "&" || $0 == "-" }
            .trimmingCharacters(in: .whitespaces)
        guard kept.count >= 3 else { return nil }
        return String(kept.prefix(24))
    }
}

#if canImport(FoundationModels)
@available(iOS 26.0, *)
@Generable
struct GeneratedPlanIdea {
    @Guide(description: "A 1-3 word activity type, like Sunset viewpoint or Seafood dinner. Not a business name.")
    var label: String
    @Guide(description: "What to search for on a map to find it, like viewpoint or seafood restaurant")
    var search: String
    @Guide(description: "Suggested start time, like 6:30 PM")
    var time: String
}

@available(iOS 26.0, *)
@Generable
struct GeneratedPlanIdeas {
    @Guide(description: "Up to 3 ideas")
    var ideas: [GeneratedPlanIdea]
}

@available(iOS 26.0, *)
enum FoundationPlanIdeas {
    static func ideas(for day: ItineraryDay, tripName: String) async -> [PlanIdea] {
        let plan = day.items.map { [$0.time, $0.title, $0.place].compactMap { $0 }.joined(separator: " ") }.joined(separator: "\n")
        let session = LanguageModelSession(instructions: """
            You suggest what else a group of friends could do on one day of a trip called \(tripName). \
            Suggest kinds of activities that fit the gaps in the day's plan, never specific business names. \
            Don't repeat anything already planned.
            """)
        do {
            let response = try await session.respond(to: "Today's plan:\n\(plan.isEmpty ? "(nothing yet)" : plan)", generating: GeneratedPlanIdeas.self)
            return response.content.ideas.prefix(3).compactMap { idea in
                guard let label = PlanSuggestions.cleanLabel(idea.label), let search = PlanSuggestions.cleanLabel(idea.search) else { return nil }
                let time = ItineraryClock.minutes(idea.time) != nil ? String(idea.time.prefix(ItineraryLimits.maxTime)) : "3:00 PM"
                return PlanIdea(label: label, symbol: "sparkles", search: search, category: nil, time: time)
            }
        } catch {
            Log.scan.notice("On-device plan ideas failed: \(String(describing: type(of: error)), privacy: .public)")
            return []
        }
    }
}
#endif

import MapKit
import SwiftUI

/// "Ideas" chips under a day of the plan (people who can edit it). Tapping one shows real places nearby.
@MainActor
struct PlanIdeaChips: View {
    let day: ItineraryDay
    let tripName: String
    let pick: (PlanIdea) -> Void
    @State private var ideas: [PlanIdea] = []
    @State private var askedAI = false
    @State private var thinking = false

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(ideas) { idea in
                    Button { pick(idea) } label: {
                        Label(idea.label, systemImage: idea.symbol)
                            .font(.footnote.weight(.medium))
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(Color.brand.opacity(0.1), in: Capsule())
                            .foregroundStyle(Color.brand)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Add \(idea.label)"))
                }
                if OnDeviceItineraryAI.isAvailable && !askedAI {
                    Button {
                        askedAI = true
                        thinking = true
                        Task {
                            ideas = await PlanSuggestions.ideas(for: day, tripName: tripName)
                            thinking = false
                        }
                    } label: {
                        Label("More ideas", systemImage: "sparkles")
                            .font(.footnote.weight(.medium))
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .overlay(Capsule().strokeBorder(Color.brand.opacity(0.4)))
                    }
                    .buttonStyle(.plain)
                }
                if thinking { ProgressView().controlSize(.small) }
            }
            .padding(.vertical, 2)
        }
        .onAppear { if ideas.isEmpty { ideas = PlanSuggestions.gaps(in: day) } }
        .accessibilityIdentifier("planIdeas")
    }
}

/// Real places for an idea, near the day's other stops (or the trip's area). Pick one to add it to the day.
@MainActor
struct PlanIdeaSheet: View {
    let idea: PlanIdea
    let day: ItineraryDay
    let trip: Trip
    let add: (ItineraryItem) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var results: [PlaceResult] = []
    @State private var loading = true
    @State private var adding: String?
    @State private var time: String
    private let service = PlaceSearchFactory.make()

    init(idea: PlanIdea, day: ItineraryDay, trip: Trip, add: @escaping (ItineraryItem) async -> Bool) {
        self.idea = idea
        self.day = day
        self.trip = trip
        self.add = add
        _time = State(initialValue: idea.time)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Time") {
                        TextField("Time", text: $time).multilineTextAlignment(.trailing).frame(maxWidth: 120)
                    }
                }
                Section {
                    if loading {
                        ProgressView().frame(maxWidth: .infinity)
                    } else if results.isEmpty {
                        Text("No places found nearby. Try again with a connection, or add it by hand.").foregroundStyle(.secondary)
                    }
                    ForEach(results) { place in
                        Button {
                            adding = place.id
                            Task {
                                let item = ItineraryItem(time: time.isEmpty ? nil : String(time.prefix(ItineraryLimits.maxTime)),
                                                         title: idea.label, place: String(place.name.prefix(ItineraryLimits.maxPlace)),
                                                         latitude: place.latitude, longitude: place.longitude)
                                if await add(item) { dismiss() }
                                adding = nil
                            }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(place.name).foregroundStyle(.primary)
                                    if let address = place.address { Text(address).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                                }
                                Spacer()
                                if adding == place.id { ProgressView() } else { Image(systemName: "plus.circle.fill").foregroundStyle(Color.brand) }
                            }
                        }
                        .disabled(adding != nil)
                    }
                } header: { Text("Near your plan") } footer: { Text("From Apple Maps.") }
            }
            .navigationTitle(idea.label)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .task { await load() }
        }
        .presentationDetents([.medium, .large])
    }

    private func load() async {
        defer { loading = false }
        let pins = day.items.compactMap { item -> CLLocationCoordinate2D? in
            guard let lat = item.latitude, let lng = item.longitude else { return nil }
            return CLLocationCoordinate2D(latitude: lat, longitude: lng)
        }
        var region = ItineraryPlaceLocator.region(around: pins)
        region?.span = MKCoordinateSpan(latitudeDelta: 0.04, longitudeDelta: 0.04)
        if region == nil { region = await TripArea.region(name: trip.name, timezone: trip.timezone) }
        guard let region, let query = PlaceQuery.make(text: idea.category == nil ? idea.search : "", category: idea.category, region: region) else { return }
        results = Array(((try? await service.search(query)) ?? []).prefix(12))
    }
}
