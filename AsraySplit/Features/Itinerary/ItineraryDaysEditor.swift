import SwiftUI

/// Editable list of days and items, used to review an import and to edit the plan by hand.
struct ItineraryDaysEditor<Header: View, Footer: View>: View {
    @Binding var days: [ItineraryDay]
    let tripStart: Date?
    let tripEnd: Date?
    @ViewBuilder var header: () -> Header
    @ViewBuilder var footer: () -> Footer

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    /// Trip days (plus a little slack) offered in the date picker.
    private var dateChoices: [String] {
        guard let tripStart else { return [] }
        let start = Self.calendar.date(byAdding: .day, value: -ItineraryValidator.slackDays, to: tripStart)!
        let end = Self.calendar.date(byAdding: .day, value: ItineraryValidator.slackDays, to: tripEnd ?? tripStart)!
        var result: [String] = []
        var day = start
        while day <= end && result.count < ItineraryLimits.maxDays {
            result.append(PostgresDate.day(day))
            day = Self.calendar.date(byAdding: .day, value: 1, to: day)!
        }
        return result
    }

    var body: some View {
        List {
            header()
            ForEach($days) { $day in
                Section {
                    Picker("Date", selection: $day.date) {
                        Text("No date").tag(String?.none)
                        ForEach(choices(including: day.date), id: \.self) { Text(label($0)).tag(Optional($0)) }
                    }
                    TextField("Day title (optional)", text: optionalText($day.title))
                        .font(.headline)
                    ForEach($day.items) { $item in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                TextField("Time", text: optionalText($item.time)).frame(width: 96).foregroundStyle(.secondary)
                                TextField("What", text: $item.title)
                            }
                            TextField("Place", text: optionalText($item.place)).font(.subheadline)
                            TextField("Notes", text: optionalText($item.notes), axis: .vertical).font(.subheadline).lineLimit(1...6)
                        }
                        .padding(.vertical, 2)
                    }
                    .onDelete { day.items.remove(atOffsets: $0) }
                    .onMove { day.items.move(fromOffsets: $0, toOffset: $1) }
                    Button { day.items.append(ItineraryItem(title: "")) } label: { Label("Add item", systemImage: "plus") }
                    Button(role: .destructive) { days.removeAll { $0.id == day.id } } label: { Label("Remove day", systemImage: "trash") }
                        .font(.footnote)
                }
            }
            Section {
                Button { days.append(ItineraryDay(date: nextDate(), title: nil, items: [ItineraryItem(title: "")])) } label: {
                    Label("Add day", systemImage: "calendar.badge.plus")
                }
            }
            footer()
        }
        .environment(\.editMode, .constant(.inactive))
    }

    private func choices(including date: String?) -> [String] {
        var all = dateChoices
        if let date, !all.contains(date) { all.append(date); all.sort() }
        return all
    }

    private func nextDate() -> String? {
        guard let last = days.compactMap(\.date).max(), let day = PostgresDate.parse(last) else { return tripStart.map(PostgresDate.day) }
        return Self.calendar.date(byAdding: .day, value: 1, to: day).map(PostgresDate.day)
    }

    private func label(_ date: String) -> String {
        guard let day = PostgresDate.parse(date) else { return date }
        return day.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: TimeZone(identifier: "UTC")!).weekday(.abbreviated))
    }

    private func optionalText(_ binding: Binding<String?>) -> Binding<String> {
        Binding(get: { binding.wrappedValue ?? "" }, set: { binding.wrappedValue = $0.isEmpty ? nil : $0 })
    }
}
