#!/usr/bin/env python3
"""Generates docs/SERVER_SCENARIOS.md: concrete server-side trip scenarios (families x variations), each
tagged with how it is covered. Run: python3 scripts/fuzz/scenarios.py > docs/SERVER_SCENARIOS.md"""
import itertools
from collections import Counter

FIX = "20261217000100_scenario_fuzz_fixes"
FZ = "fuzzer"
rows = []


def add(family, text, status):
    rows.append((family, text, status))


def st(s):
    return s if s.startswith(("bug", "not")) else f"covered ({s})"


ACTORS = {
    "owner": None, "admin": None, "member": None,
    "removed member": "rejected: not_trip_member", "member who left": "rejected: not_trip_member",
    "outsider": "rejected: not_trip_member",
}
CURRENCIES = ["base currency", "EUR→USD (2 decimals)", "JPY (0 decimals)", "KWD (3 decimals)"]
SPLITS = ["equal", "exact", "percentage", "shares", "adjustment", "itemized + tax + tip"]

# 1. Creating expenses
for split, cur, sign, payers, (actor, outcome) in itertools.product(
        SPLITS, CURRENCIES, ["charge", "refund"], ["one payer", "two payers"], ACTORS.items()):
    expect = outcome or "accepted; base amounts lossless, lines sum exactly, balances sum to 0"
    add("Create expense", f"{actor} adds a {split} {sign} in {cur} with {payers} → {expect}", st(FZ))
for actor in ["owner", "admin", "member"]:
    add("Create expense", f"{actor} adds an expense while the trip is archived → rejected: trip_archived", st(FZ))
    add("Create expense", f"{actor} adds an expense whose converted amount rounds to 0 → rejected: invalid_amount", st(FZ))

# 2. Tags
for tag, outcome, status in [
    ("dinner", "stored as dinner", FZ), ("Dinner", "stored as dinner", FZ),
    ("  Late   Night ", "stored as late-night (was a raw constraint error)", f"bug fixed in {FIX}"),
    ("dinner + Dinner", "one tag", FZ), ("a_b", "stored", FZ),
    ("café", "rejected: invalid_tag (was a raw constraint error)", f"bug fixed in {FIX}"),
    ("東京", "rejected: invalid_tag (was a raw constraint error)", f"bug fixed in {FIX}"),
    ("-x", "rejected: invalid_tag", f"bug fixed in {FIX}"), ("_x", "rejected: invalid_tag", f"bug fixed in {FIX}"),
    ("33 characters", "rejected: invalid_tag", f"bug fixed in {FIX}"), ("50%", "rejected: invalid_tag", f"bug fixed in {FIX}"),
    ("21 tags", "rejected: too_many_tags", "021")]:
    for op in ["create", "update"]:
        add("Tags", f"{op} with tag '{tag}' → {outcome}", st(status))

# 3. Idempotent replays (offline outbox, flaky network, two phones)
for entity, variant, role in itertools.product(
        ["expense", "settlement"],
        ["exact replay after success", "replay after the response was lost", "replay with a changed payload",
         "replay after someone edited it", "replay after it was deleted", "replay by the same user on a second phone",
         "replay from two phones at the same moment", "new key reusing the same id", "new key reusing the same id at the same moment"],
        ["owner", "admin", "member"]):
    if entity == "settlement" and "edited" in variant:
        continue
    status = f"bug fixed in {FIX} (was a raw duplicate-key error)" if "same moment" in variant else FZ
    expect = {"replay with a changed payload": "rejected: idempotency_key_reused", "new key reusing the same id": "rejected: id_conflict",
              "new key reusing the same id at the same moment": "one wins, the other gets id_conflict"}.get(variant, "returns the original, no duplicate row")
    add("Replays", f"{role}: {entity} {variant} → {expect}", st(status))
for role in ["owner", "admin", "member"]:
    add("Replays", f"{role} replays a create after being removed → rejected: not_trip_member", st(FZ))

# 4. Edits, deletes, restores and conflicts
for op, state, (actor, outcome) in itertools.product(
        ["update", "delete", "restore"],
        ["current revision", "stale revision", "same revision from two phones at once", "already deleted", "trip archived", "trip deleted"],
        ACTORS.items()):
    if state == "trip deleted":
        expect = "rejected: not_found"
    elif outcome:
        expect = outcome
    elif state == "stale revision":
        expect = "rejected: revision_conflict"
    elif state == "same revision from two phones at once":
        expect = "first wins, second gets revision_conflict (no lost update)"
    elif state == "already deleted":
        expect = {"update": "rejected: expense_deleted", "delete": "no-op, returns the expense", "restore": "restored"}[op]
    elif state == "trip archived":
        expect = "rejected: trip_archived"
    else:
        expect = "accepted, revision +1, activity logged"
    add("Edit/delete/restore", f"{actor} {op}s an expense ({state}) → {expect}", st(FZ))
add("Edit/delete/restore", "update racing a delete on the same revision → one wins, the other conflicts", st(FZ))

# 5. Settlements
for size, cur, parties, (actor, outcome) in itertools.product(
        ["partial", "exact full balance", "overpayment", "1 minor unit"], CURRENCIES,
        ["member → member", "placeholder → member", "removed member's person → owner"], ACTORS.items()):
    add("Settlements", f"{actor} records a {size} payment in {cur}, {parties} → {outcome or 'accepted; balances move by the base amount, still sum to 0'}", st(FZ))
for case, expect, s in [("same person both sides", "rejected: invalid_parties", "004"), ("amount 0", "rejected: invalid_amount", "004"),
                        ("foreign currency without a rate", "rejected: exchange_rate_required", "021"),
                        ("rate rounds to 0", "rejected: invalid_amount", FZ),
                        ("delete a payment (current revision)", "deleted, balances revert", FZ),
                        ("delete a payment (stale)", "rejected: revision_conflict", "004"),
                        ("delete an already deleted payment", "no-op", FZ)]:
    add("Settlements", f"{case} → {expect}", st(s))
add("Settlements", "suggested payments always clear every balance with at most n−1 transfers", st(f"{FZ}, every step"))

# 6. Membership
for inviter, role, claim in itertools.product(["owner", "admin", "member", "outsider"], ["member", "admin"], ["new person", "claims a guest placeholder"]):
    ok = inviter in ("owner", "admin")
    add("Membership", f"{inviter} invites a {role} who {claim} → {'joins' if ok else 'rejected: ' + ('admin_required' if inviter == 'member' else 'not_trip_member')}",
        st(f"002, {FZ}"))
for case, expect, s in [
    ("single-use invite used twice", "second person gets invite_exhausted", FZ),
    ("two people claim the same placeholder one after the other", "second gets participant_unavailable", "002, 021"),
    ("removed member rejoins with a new invite", "active again, old balances intact", FZ),
    ("member who left rejoins", "active again", FZ),
    ("expired invite", "invite_expired", "002"), ("revoked invite", "invite_revoked", "002"),
    ("already-active member opens an invite again", "no-op, trip returned", "002")]:
    add("Membership", f"{case} → {expect}", st(s))
for actor, target in itertools.product(["owner", "admin", "member", "outsider"], ["owner", "admin", "member", "already removed"]):
    if actor == "outsider":
        e = "not_trip_member"
    elif actor == "member":
        e = "admin_required"
    elif target == "already removed":
        e = "not_found"
    elif target == "owner" or (target == "admin" and actor != "owner"):
        e = "owner_required"
    else:
        e = None
    add("Membership", f"{actor} removes {target} → {'removed; their phone can no longer read or write' if not e else 'rejected: ' + e}", st(FZ))
for who, bal, ack in itertools.product(["owner", "admin", "member"], ["zero balance", "unsettled balance"], ["acknowledged", "not acknowledged"]):
    e = ("rejected: owner_must_transfer" if who == "owner" else
         "rejected: unsettled_balance" if bal == "unsettled balance" and ack == "not acknowledged" else "left; balance stays in the trip")
    add("Membership", f"{who} leaves with {bal} ({ack}) → {e}", st(FZ))
for actor, target, role in itertools.product(["owner", "admin", "member"], ["admin", "member", "self"], ["admin", "member"]):
    e = "updated" if actor == "owner" and target != "self" else ("rejected: invalid_role" if actor == "owner" else "rejected: owner_required")
    add("Membership", f"{actor} sets {target}'s role to {role} → {e}", st(FZ))
for actor, target in itertools.product(["owner", "admin", "member"], ["admin", "member", "self", "removed member"]):
    e = (("transferred" if target in ("admin", "member") else "no-op" if target == "self" else "rejected: not_found")
         if actor == "owner" else "rejected: owner_required")
    add("Membership", f"{actor} transfers ownership to {target} → {e}", st(FZ))

# 7. Trip lifecycle
for content in ["nothing", "expenses", "deleted expenses", "settlements", "itemized expenses", "messages", "an itinerary", "receipts", "photos"]:
    money = content in ("expenses", "deleted expenses", "settlements", "itemized expenses")
    s = f"bug fixed in {FIX} (failed with an FK violation)" if money else f"{FZ}, 006, 018"
    add("Trip lifecycle", f"owner deletes a trip with {content} → deleted, no rows left, files queued for cleanup", st(s))
    add("Trip lifecycle", f"owner whose solo trip has {content} deletes their account → trip deleted", st(s if money else "018"))
for actor in ["admin", "member", "outsider"]:
    add("Trip lifecycle", f"{actor} tries to delete the trip → rejected", st(FZ))
for contents, expect, s in [("nothing", "currency changes", FZ), ("expenses", "rejected: base_currency_locked", FZ),
                            ("only deleted expenses", "rejected: base_currency_locked", FZ),
                            ("only settlements", "rejected: base_currency_locked (was allowed, leaving payments in the old currency)", f"bug fixed in {FIX}")]:
    add("Trip lifecycle", f"admin changes the base currency of a trip with {contents} → {expect}", st(s))
for actor, state in itertools.product(["owner", "admin", "member"], ["archive", "unarchive", "edit with stale revision", "edit"]):
    e = "rejected: admin_required" if actor == "member" else ("rejected: revision_conflict" if "stale" in state else "done, revision +1")
    add("Trip lifecycle", f"{actor}: {state} → {e}", st(FZ))
add("Trip lifecycle", "owner with shared trips deletes their account → ownership passes to the longest-standing member", st("006"))

# 8. Chat, itinerary
for actor, case in itertools.product(["owner", "admin", "member", "removed member", "outsider"],
                                     ["posts a message", "retries the same message id", "uses a message id another person used"]):
    e = ("rejected: not_trip_member" if actor in ("removed member", "outsider") else
         "rejected: message_id_conflict" if "another" in case else "stored once")
    add("Chat", f"{actor} {case} → {e}", st(f"{FZ}, 010"))
for actor, case in itertools.product(["owner", "admin", "member"], ["first save", "save with current revision", "save with stale revision",
                                                                   "first save by two admins at once", "save on an archived trip"]):
    if actor == "member":
        e, s = "rejected: admin_required", FZ
    elif "stale" in case:
        e, s = "rejected: revision_conflict", FZ
    elif "two admins" in case:
        e, s = "one wins, the other gets revision_conflict (was a silent overwrite)", f"bug fixed in {FIX}"
    elif "archived" in case:
        e, s = "rejected: trip_archived", "020"
    else:
        e, s = "saved, revision +1", FZ
    add("Itinerary", f"{actor}: {case} → {e}", st(s))

# 9. Precision
for amount, rate, frm in itertools.product(["1", "3", "99", "1,000,000,000", "10^13 (limit)", "10^13 + 1"],
                                           ["1", "0.0067", "149.5", "0.30711", "18.123456"], ["USD", "JPY", "KWD"]):
    expect = ("rejected: invalid_amount (too large)" if amount == "10^13 + 1" else
              "base = round half away from zero, shares by largest remainder, exact sums")
    add("Precision", f"{amount} {frm} at rate {rate} → {expect}", st(f"{FZ}, 003"))

# 10. Read isolation
for who, what in itertools.product(["outsider", "removed member", "member who left", "anonymous"],
                                   ["expenses", "expense lines", "settlements", "people", "activity", "messages", "balances",
                                    "suggested payments", "itinerary", "receipts", "photos"]):
    add("Isolation", f"{who} reads {what} of a trip → nothing", st(f"{FZ}, 001, 017"))

# 11. Not covered by the server fuzzer
for case, why in [
    ("phone clock hours off when recording spent_at", "client concern; the server stores what it is sent"),
    ("push notification delivery to a device", "needs APNs and a real device"),
    ("realtime events arriving out of order", "client merge logic; Swift two-phone simulation"),
    ("offline outbox ordering across app restarts", "client; Swift two-phone simulation"),
    ("receipt image upload interrupted midway", "storage + client retry; 005/008 cover the RPC side only"),
    ("location sharing while a member is removed", "covered statically by 013, not fuzzed"),
    ("exchange-rate provider outage", "edge function, outside the SQL fuzzer"),
    ("two people claim the same placeholder at the same instant", "accept_invite locks the participant row (for update); needs two sessions, not fuzzed yet"),
    ("two phones change the trip currency at the same moment", "update_trip locks the trip row; not fuzzed"),
    ("removed member writes in the same instant they are removed", "the write serializes before the removal; acceptable"),
    ("deleting a trip while another phone is adding an expense", "the add fails with an FK error after the delete; acceptable, the trip is gone"),
]:
    add("Not covered", case, f"not covered: {why}")

print("# Server scenarios\n")
print("Generated by `python3 scripts/fuzz/scenarios.py > docs/SERVER_SCENARIOS.md`. Each row is one concrete scenario a")
print("trip with two or more phones can produce, the expected server behaviour, and how it is checked.\n")
print("- **fuzzer**: `scripts/fuzz/trip_fuzz.py`, randomized sequences over the real migrations with a reference model;")
print("  invariants are checked after every step, and races use two connections with the first transaction held open.")
print("- **NNN**: `supabase/tests/NNN_*_test.sql` (pgTAP).")
print(f"- **bug fixed in {FIX}**: found by the fuzzer; regression tests in `021_scenario_fuzz_regressions_test.sql`.\n")
stat = Counter("bug fixed" if r[2].startswith("bug") else "not covered" if r[2].startswith("not") else "covered" for r in rows)
print(f"**{len(rows)} scenarios**: " + ", ".join(f"{v} {k}" for k, v in stat.most_common()) + ".\n")
print("| Family | Scenarios |\n|---|---|")
for f, n in Counter(r[0] for r in rows).items():
    print(f"| {f} | {n} |")
current = None
for i, (family, text, status) in enumerate(rows, 1):
    if family != current:
        print(f"\n## {family}\n\n| # | Scenario → expected | Status |\n|---|---|---|")
        current = family
    print(f"| S{i:04d} | {text} | {status} |")
