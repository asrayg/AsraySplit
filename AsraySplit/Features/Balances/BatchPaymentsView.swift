import SwiftUI

/// "Record several payments": write or dictate who paid whom, review what was read, record them all.
@MainActor
struct BatchPaymentsView: View {
    @Environment(AppModel.self) private var app
    @Environment(TripStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let tripID: TripID
    @State private var model: BatchPaymentsModel?

    var body: some View {
        NavigationStack {
            Group {
                if let trip = store.trip(tripID), let model {
                    content(trip: trip, model: model)
                } else if store.trip(tripID) == nil {
                    ContentUnavailableView("Trip unavailable", systemImage: "suitcase")
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("Record several payments")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(model?.isRecording == true) }
            }
        }
        .interactiveDismissDisabled(model?.isRecording == true || model?.step == .review)
        .task {
            guard model == nil, let trip = store.trip(tripID) else { return }
            let ledger = app.env.backend.ledger
            let tripID = trip.id
            model = BatchPaymentsModel(
                tripID: tripID, baseCurrency: trip.baseCurrency,
                parse: { text in try await ledger.parsePayments(tripID: tripID, text: text) },
                record: { [store] payload in
                    guard let trip = store.trip(tripID) else { throw AppError.notFound }
                    try await store.recordSettlement(payload, in: trip)
                })
        }
    }

    @ViewBuilder private func content(trip: Trip, model: BatchPaymentsModel) -> some View {
        switch model.step {
        case .compose, .reading: BatchPaymentsComposeView(model: model)
        case .review: BatchPaymentsReviewView(model: model, trip: trip) { count in
            app.show(Toast(message: count == 1 ? String(localized: "1 payment recorded") : String(localized: "\(count) payments recorded"), style: .success))
            dismiss()
        }
        }
    }
}

@MainActor
private struct BatchPaymentsComposeView: View {
    @Bindable var model: BatchPaymentsModel
    @FocusState private var focused: Bool

    var body: some View {
        Form {
            if let error = model.error { Section { ErrorBanner(error: error) }.listRowBackground(Color.clear) }
            Section {
                ZStack(alignment: .topLeading) {
                    if model.text.isEmpty {
                        Text("maya venmo'd sam 40, jordan paid me back 25 cash, sam paid maya 12.50 for tapas")
                            .foregroundStyle(Color(uiColor: .placeholderText))
                            .padding(.top, 8).padding(.leading, 5)
                            .accessibilityHidden(true)
                    }
                    TextEditor(text: $model.text)
                        .focused($focused)
                        .frame(minHeight: 180)
                        .scrollContentBackground(.hidden)
                        .accessibilityLabel("Payments")
                        .accessibilityHint("Write who paid whom and how much, one payment per line or separated by commas.")
                }
            } header: {
                Text("Who paid whom?")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Write them however you like: names, amounts, Venmo or cash. “Me” and “I” mean you.")
                    Label("Tap the microphone on the keyboard to say them instead.", systemImage: "mic.fill")
                    if model.trimmedText.count > PaymentTextLimits.maxText {
                        Text("That’s too long. Keep it under \(PaymentTextLimits.maxText) characters.").foregroundStyle(Color.negative)
                    }
                }
            }
            Section {
                Button {
                    focused = false
                    Task { await model.read() }
                } label: {
                    HStack {
                        Spacer()
                        if model.step == .reading {
                            ProgressView().padding(.trailing, 4)
                            Text("Reading payments…")
                        } else {
                            Label("Read payments", systemImage: "sparkles")
                        }
                        Spacer()
                    }
                    .font(.headline)
                }
                .disabled(!model.canRead)
            } footer: {
                Text("You’ll check every payment before anything is recorded.")
            }
        }
        .screenBackground()
        .onAppear { if model.text.isEmpty { focused = true } }
    }
}

@MainActor
private struct BatchPaymentsReviewView: View {
    @Bindable var model: BatchPaymentsModel
    let trip: Trip
    var finished: (Int) -> Void

    var body: some View {
        Form {
            if let error = model.error { Section { ErrorBanner(error: error) }.listRowBackground(Color.clear) }
            if !model.unparsed.isEmpty {
                Section {
                    ForEach(Array(model.unparsed.enumerated()), id: \.offset) { _, line in
                        Label(line, systemImage: "questionmark.circle").foregroundStyle(Color(uiColor: .secondaryLabel))
                    }
                    Button("Edit text and read again") { model.editText() }.disabled(model.isRecording)
                } header: {
                    Text("Couldn’t read")
                } footer: {
                    Text("Fix these in your text, or add them below.")
                }
            }
            if model.rows.isEmpty {
                Section {
                    Text("No payments found. Try lines like “Maya paid Sam 40”.").foregroundStyle(Color(uiColor: .secondaryLabel))
                    Button("Edit text") { model.editText() }
                }
            }
            ForEach($model.rows) { $row in
                BatchPaymentRowEditor(row: $row, trip: trip, index: (model.rows.firstIndex { $0.id == row.id } ?? 0) + 1,
                                      locked: model.isRecording || row.isRecorded,
                                      edited: { model.markChecked(row.id) }, remove: { model.delete(row.id) })
            }
            Section {
                Button { model.addRow() } label: { Label("Add a payment", systemImage: "plus.circle") }.disabled(model.isRecording)
            }
        }
        .screenBackground()
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if model.isRecording {
                    ProgressView().accessibilityLabel("Recording payments")
                } else {
                    Button(recordTitle) {
                        Task {
                            if await model.recordAll() { finished(model.recordedThisRun) }
                        }
                    }
                    .bold()
                    .disabled(!model.canRecord)
                }
            }
            ToolbarItem(placement: .bottomBar) {
                if model.isRecording {
                    let done = model.rows.filter(\.isRecorded).count
                    Text("Recording \(done) of \(model.rows.count)…").font(.footnote)
                } else if !model.canRecord, !model.remaining.isEmpty {
                    Text("Fix the highlighted payments to record them.").font(.footnote).foregroundStyle(Color(uiColor: .secondaryLabel))
                }
            }
        }
    }

    private var recordTitle: String {
        let count = model.remaining.count
        return count == 1 ? String(localized: "Record 1 payment") : String(localized: "Record \(count) payments")
    }
}

@MainActor
private struct BatchPaymentRowEditor: View {
    @Binding var row: BatchPaymentsModel.Row
    let trip: Trip
    let index: Int
    let locked: Bool
    var edited: () -> Void
    var remove: () -> Void

    var body: some View {
        Section {
            if row.needsCheck && !row.isRecorded {
                Label("Check this one: the names or amount weren’t clear.", systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote).foregroundStyle(Color.warning)
            }
            Picker("From", selection: binding(\.from)) {
                Text("Choose").tag(ParticipantID?.none)
                ForEach(trip.participants) { Text($0.displayName).tag(ParticipantID?.some($0.id)) }
            }
            Picker("To", selection: binding(\.to)) {
                Text("Choose").tag(ParticipantID?.none)
                ForEach(trip.participants) { Text($0.displayName).tag(ParticipantID?.some($0.id)) }
            }
            MoneyField(title: "Amount", minorUnits: binding(\.amountMinor), currency: trip.baseCurrency, font: .body.bold())
            Picker("Method", selection: binding(\.method)) {
                ForEach(PaymentMethod.allCases) { Label($0.title, systemImage: $0.icon).tag($0) }
            }
            TextField("Note (optional)", text: binding(\.note))
            statusRow
        } header: {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Payment \(index)")
                    if !row.sourceText.isEmpty {
                        Text("“\(row.sourceText)”").textCase(nil).italic().lineLimit(3)
                    }
                }
                Spacer()
                if !locked {
                    Button(role: .destructive, action: remove) { Label("Remove", systemImage: "trash").labelStyle(.iconOnly) }
                        .accessibilityLabel("Remove payment \(index)")
                }
            }
        }
        .disabled(locked)
        .listRowBackground(row.needsCheck && !row.isRecorded ? Color.warning.opacity(0.12) : nil)
    }

    @ViewBuilder private var statusRow: some View {
        switch row.status {
        case .recorded:
            Label("Recorded", systemImage: "checkmark.circle.fill").foregroundStyle(Color.positive)
        case .recording:
            HStack { ProgressView(); Text("Recording…") }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.circle.fill").foregroundStyle(Color.negative)
        case .pending:
            if let problem = row.problem {
                Label(problem, systemImage: "info.circle").font(.footnote).foregroundStyle(Color(uiColor: .secondaryLabel))
            }
        }
    }

    /// A field binding that also tells the model the user looked at (and changed) this row.
    private func binding<Value: Equatable>(_ keyPath: WritableKeyPath<BatchPaymentsModel.Row, Value>) -> Binding<Value> {
        Binding(get: { row[keyPath: keyPath] }, set: { newValue in
            guard row[keyPath: keyPath] != newValue else { return }
            row[keyPath: keyPath] = newValue
            edited()
        })
    }
}
