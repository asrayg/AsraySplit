import Foundation
import UIKit
@testable import AsraySplit

/// The scenario families the generator draws from. `docs/SCENARIOS.md` is generated from these × their variations.
enum SimFamily: String, CaseIterable, Sendable {
    case expenses, edits, deletes, settlements, offline, faults, conflicts, membership, restarts, slips, chat, photos, itinerary, clocks
}

/// One thing a person (or their phone) does. Targets like "an expense" are picked when the step runs, from what
/// that phone can see, so a scenario stays meaningful after shrinking removes earlier steps.
enum SimStep: Sendable {
    case addExpense(phone: Int, seed: UInt64)
    case doubleTapSave(phone: Int, seed: UInt64)
    case editExpense(phone: Int, pick: Int, seed: UInt64)
    case deleteExpense(phone: Int, pick: Int)
    case restoreExpense(phone: Int, pick: Int)
    case deleteThenRestore(phone: Int, pick: Int)
    case wrongPayerThenFix(phone: Int, seed: UInt64)
    case settle(phone: Int, pick: Int, kind: Int)
    case undoSettlement(phone: Int, pick: Int)
    case offline(phone: Int)
    case online(phone: Int)
    case fault(phone: Int, SimFault)
    case sync(phone: Int)
    case restart(phone: Int)
    case renameSelf(phone: Int, seed: UInt64)
    case addPlaceholder(seed: UInt64)
    case archive(Bool)
    case removeMember(phone: Int)
    case leave(phone: Int)
    case rejoin(phone: Int, claim: Bool)
    case reuseInvite(phone: Int)
    case revokedInvite(phone: Int)
    case promote(phone: Int)
    case advanceClock(minutes: Int)
    case chatSend(phone: Int, kind: Int)
    case chatBurst(phone: Int, count: Int)
    case chatEdit(phone: Int, pick: Int)
    case chatDelete(phone: Int, pick: Int)
    case chatReact(phone: Int, pick: Int, emoji: Int)
    case chatRead(phone: Int)
    case announce(phone: Int)
    case photoAdd(phone: Int, count: Int, shared: Bool)
    case photoSync(phone: Int)
    case planEdit(phone: Int, seed: UInt64)

    var phone: Int? {
        switch self {
        case .addExpense(let p, _), .doubleTapSave(let p, _), .editExpense(let p, _, _), .deleteExpense(let p, _), .restoreExpense(let p, _),
             .deleteThenRestore(let p, _), .wrongPayerThenFix(let p, _), .settle(let p, _, _), .undoSettlement(let p, _), .offline(let p),
             .online(let p), .fault(let p, _), .sync(let p), .restart(let p), .renameSelf(let p, _), .removeMember(let p), .leave(let p),
             .rejoin(let p, _), .reuseInvite(let p), .revokedInvite(let p), .promote(let p), .chatSend(let p, _), .chatBurst(let p, _),
             .chatEdit(let p, _), .chatDelete(let p, _), .chatReact(let p, _, _), .chatRead(let p), .announce(let p),
             .photoAdd(let p, _, _), .photoSync(let p), .planEdit(let p, _):
            p
        case .addPlaceholder, .archive, .advanceClock: nil
        }
    }

    /// Readable form for failure messages, e.g. `editExpense(phone: 0, pick: 3, seed: 12)`.
    var label: String { String(reflecting: self).replacingOccurrences(of: "AsraySplitTests.SimStep.", with: "") }
}

struct SimConfig: Sendable {
    var phones = 2
    var baseCurrency: CurrencyCode = .eur
    var placeholders = 1
    var skews: [TimeInterval] = [0, 0, 0]
    var steps: [SimStep] = []
}

/// Builds a random trip: who's on it, the base currency, clock skews and a sequence of steps.
enum SimGenerator {
    static func make(seed: UInt64, length: ClosedRange<Int> = 20...60) -> SimConfig {
        var rng = SimRNG(seed: seed)
        var config = SimConfig()
        config.phones = rng.chance(0.3) ? 3 : 2
        config.baseCurrency = rng.pick([.eur, .usd, .jpy, .gbp, .kwd])!
        config.placeholders = rng.int(0...2)
        config.skews = (0..<3).map { _ in rng.chance(0.25) ? Double(rng.int(-7200...7200)) : 0 }
        let count = rng.int(length)
        for _ in 0..<count { config.steps.append(step(&rng, phones: config.phones)) }
        return config
    }

    static func step(_ rng: inout SimRNG, phones: Int) -> SimStep {
        let p = rng.int(0...(phones - 1))
        let other = rng.int(1...(phones - 1))
        let s = rng.next()
        let pick = rng.int(0...50)
        switch rng.int(0...99) {
        case 0..<16: return .addExpense(phone: p, seed: s)
        case 16..<18: return .doubleTapSave(phone: p, seed: s)
        case 18..<26: return .editExpense(phone: p, pick: pick, seed: s)
        case 26..<31: return .deleteExpense(phone: p, pick: pick)
        case 31..<33: return .restoreExpense(phone: p, pick: pick)
        case 33..<35: return .deleteThenRestore(phone: p, pick: pick)
        case 35..<37: return .wrongPayerThenFix(phone: p, seed: s)
        case 37..<42: return .settle(phone: p, pick: pick, kind: rng.int(0...3))
        case 42..<44: return .undoSettlement(phone: p, pick: pick)
        case 44..<50: return .offline(phone: p)
        case 50..<55: return .online(phone: p)
        case 55..<60: return .fault(phone: p, rng.pick(SimFault.allCases)!)
        case 60..<65: return .sync(phone: p)
        case 65..<67: return .restart(phone: p)
        case 67: return .renameSelf(phone: p, seed: s)
        case 68: return .addPlaceholder(seed: s)
        case 69: return .archive(rng.chance(0.5))
        case 70: return .removeMember(phone: other)
        case 71: return .leave(phone: other)
        case 72..<74: return .rejoin(phone: other, claim: rng.chance(0.5))
        case 74: return rng.chance(0.5) ? .reuseInvite(phone: other) : .revokedInvite(phone: other)
        case 75: return .promote(phone: other)
        case 76..<78: return .advanceClock(minutes: rng.pick([1, 5, 30, 240, 24 * 60])!)
        case 78..<84: return .chatSend(phone: p, kind: rng.int(0...6))
        case 84: return .chatBurst(phone: p, count: rng.int(3...12))
        case 85: return .chatEdit(phone: p, pick: pick)
        case 86: return .chatDelete(phone: p, pick: pick)
        case 87..<89: return .chatReact(phone: p, pick: pick, emoji: rng.int(0...3))
        case 89..<91: return .chatRead(phone: p)
        case 91: return .announce(phone: p)
        case 92..<94: return .photoAdd(phone: p, count: rng.int(1...4), shared: rng.chance(0.3))
        case 94..<96: return .photoSync(phone: p)
        default: return .planEdit(phone: p, seed: s)
        }
    }

    /// A valid expense the way the editor builds one: a payer, a split method and its inputs, maybe a foreign currency.
    static func payload(seed: UInt64, trip: Trip, id: ExpenseID = UUID(), idempotencyKey: UUID = UUID(), title: String, now: Date,
                        payer forcedPayer: ParticipantID? = nil) -> ExpensePayload? {
        var rng = SimRNG(seed: seed)
        let people = trip.participants.map(\.id)
        guard !people.isEmpty else { return nil }
        let payer = forcedPayer ?? rng.pick(people)!
        var included = people.filter { _ in rng.chance(0.75) }
        if included.isEmpty { included = [rng.pick(people)!] }
        let foreign = rng.chance(0.2)
        let currency: CurrencyCode = foreign ? rng.pick([.usd, .eur, .jpy, .gbp, .kwd].filter { $0 != trip.baseCurrency })! : trip.baseCurrency
        let rate: Decimal? = foreign ? rng.pick([Decimal(string: "1.0837")!, Decimal(string: "0.0062")!, Decimal(string: "151.2")!, Decimal(string: "0.3071")!, 1])! : nil
        var amount: Int64 = {
            switch rng.int(0...9) {
            case 0: return 1
            case 1: return Int64(rng.int(1...99))
            case 2: return 100_000_000_000 + Int64(rng.int(0...999))
            case 3: return 333
            default: return Int64(rng.int(100...80_000))
            }
        }()
        if rng.chance(0.06) { amount = -amount } // a refund
        let methods: [SplitMethod] = [.equal, .equal, .exact, .percentage, .shares, .adjustment, .itemized]
        var method = rng.pick(methods)!
        var allocations: [ExpensePayload.Share] = []
        var items: [ExpenseItem] = []
        var extras: (tax: Int64?, tip: Int64?, discount: Int64?) = (nil, nil, nil)
        func build() throws {
            switch method {
            case .equal:
                let shares = try SplitRule.equal(included).allocate(total: amount)
                allocations = included.map { .init(participantId: $0, amountMinor: shares[$0] ?? 0) }
            case .exact:
                var remaining = amount
                var values: [UUID: Int64] = [:]
                for (index, id) in included.enumerated() {
                    if index == included.count - 1 { values[id] = remaining } else {
                        let part = remaining / Int64(included.count - index) + (amount > 0 ? Int64(rng.int(0...3)) : 0)
                        let bounded = amount > 0 ? min(max(part, 0), remaining) : max(min(part, 0), remaining)
                        values[id] = bounded
                        remaining -= bounded
                    }
                }
                let shares = try SplitRule.exact(values).allocate(total: amount)
                allocations = included.map { .init(participantId: $0, amountMinor: shares[$0] ?? 0) }
            case .percentage:
                var bps = included.map { _ in rng.int(1...100) }
                let sum = bps.reduce(0, +)
                bps = bps.map { $0 * 10_000 / sum }
                bps[0] += 10_000 - bps.reduce(0, +)
                let values = Dictionary(uniqueKeysWithValues: zip(included, bps.map { Decimal($0) / 100 }))
                let shares = try SplitRule.percentage(values).allocate(total: amount)
                allocations = included.map { .init(participantId: $0, amountMinor: shares[$0] ?? 0, inputValue: values[$0]) }
            case .shares:
                let values = Dictionary(uniqueKeysWithValues: included.map { ($0, rng.pick([Decimal(1), 2, 3, Decimal(string: "1.5")!])!) })
                let shares = try SplitRule.shares(values).allocate(total: amount)
                allocations = included.map { .init(participantId: $0, amountMinor: shares[$0] ?? 0, inputValue: values[$0]) }
            case .adjustment:
                let values = Dictionary(uniqueKeysWithValues: included.map { ($0, amount > 0 ? Int64(rng.int(0...200)) : 0) })
                let shares = try SplitRule.adjustment(values).allocate(total: amount)
                allocations = included.map { .init(participantId: $0, amountMinor: shares[$0] ?? 0, inputValue: Decimal(values[$0] ?? 0)) }
            case .itemized:
                guard amount > 1_000, amount < 10_000_000 else { throw SplitError.zeroAmount }
                let tax = amount / 10, tip = rng.chance(0.5) ? amount / 20 : 0
                var left = amount - tax - tip
                let count = rng.int(1...4)
                for index in 0..<count {
                    let price = index == count - 1 ? left : left / Int64(count - index)
                    left -= price
                    var who = included.filter { _ in rng.chance(0.6) }
                    if who.isEmpty { who = [rng.pick(included)!] }
                    items.append(ExpenseItem(name: "Item \(index + 1)", amountMinor: price, assignees: who.map { ItemAssignee(participantId: $0) }))
                }
                extras = (tax, tip == 0 ? nil : tip, nil)
                let split = ItemizedSplit(items: items.map { .init(id: $0.id, amountMinor: $0.amountMinor, assignees: Dictionary(uniqueKeysWithValues: $0.assignees.map { ($0.participantId, $0.weight) })) },
                                          taxMinor: tax, tipMinor: tip)
                let shares = try SplitRule.itemized(split).allocate(total: amount)
                allocations = shares.keys.sorted { $0.sortKey < $1.sortKey }.map { .init(participantId: $0, amountMinor: shares[$0] ?? 0) }
            }
        }
        do { try build() } catch {
            method = .equal
            items = []
            extras = (nil, nil, nil)
            guard (try? build()) != nil else { return nil }
        }
        let payload = ExpensePayload(id: id, idempotencyKey: idempotencyKey, title: title, category: rng.pick(ExpenseCategory.allCases)!,
                                     paymentMethod: rng.pick(PaymentMethod.allCases)!, spentAt: now, splitMethod: method,
                                     amountMinor: amount, currency: currency, exchangeRate: rate, rateProvider: rate == nil ? nil : "manual",
                                     rateDate: rate == nil ? nil : now, payments: [.init(participantId: payer, amountMinor: amount)],
                                     allocations: allocations, items: items, taxMinor: extras.tax, tipMinor: extras.tip, discountMinor: extras.discount)
        guard (try? payload.validate(baseCurrency: trip.baseCurrency, participants: Set(people))) != nil,
              (try? payload.optimisticExpense(tripID: trip.id, baseCurrency: trip.baseCurrency, revision: 1, createdBy: nil)) != nil
        else { return nil }
        return payload
    }

    /// A small real JPEG (the photo store re-encodes what it imports).
    static func jpeg(seed: UInt64) -> Data {
        var rng = SimRNG(seed: seed)
        let color = UIColor(red: CGFloat(rng.int(0...255)) / 255, green: CGFloat(rng.int(0...255)) / 255, blue: CGFloat(rng.int(0...255)) / 255, alpha: 1)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 16), format: format).image { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 24, height: 16))
            UIColor.white.setFill()
            context.fill(CGRect(x: rng.int(0...20), y: rng.int(0...12), width: 3, height: 3))
        }
        return image.jpegData(compressionQuality: 0.8)!
    }
}
