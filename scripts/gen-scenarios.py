#!/usr/bin/env python3
"""Writes docs/SCENARIOS.md: the concrete trip scenarios the two-phone simulation covers.

Each family below is a cross product of the things people actually vary on a trip. The simulation
(AsraySplitTests/Simulation) draws its random steps from the same families, so a row marked "covered"
is exercised by the seeded run and checked against the invariants listed at the top of the document.

    python3 scripts/gen-scenarios.py            # rewrites docs/SCENARIOS.md
"""
from itertools import product
from pathlib import Path

SIM = "TwoPhoneSimulationTests.testRandomTripsConverge"
REG = "TwoPhoneRegressionTests"

# Bugs the simulation found. Keys are referenced by rows below; commits are filled in after they land.
FIXES = {
    "lost-reply": ("An edit or delete made after a create whose reply was lost rewrote the queued create, so the retry "
                   "was rejected as `idempotency_key_reused` and the edit was dropped (or the delete cancelled locally "
                   "while the expense stayed on the server).", "Outbox: operations already sent are never rewritten; "
                   "later changes queue behind them", "c-outbox"),
    "undo-delete": ("Edit offline → delete → undo silently threw the edit away and marked the expense synced.",
                    "Outbox keeps the edit with the delete; undo turns it back into the edit", "c-outbox"),
    "unread-skew": ("Unread counts compared the sender's clock with the reader's, so messages from a phone whose clock "
                    "was behind never showed as unread.", "Chat unread uses local arrival time", "c-chat"),
    "removed-chat": ("A removed member's unsent messages, edits, reactions and photos retried forever with no error.",
                     "Permanent errors mark the message “Not sent” and drop the queued change", "c-chat"),
    "demo-global": ("Demo chat and photos lived in process-wide singletons with no membership checks, so separate "
                    "accounts (and tests) saw each other's messages.", "In-memory server owns chat/photos with the SQL rules", "c-server"),
    "double-save": ("Double-tapping Save queued two creates for one expense; editing it afterwards changed only the second, "
                    "so the server rejected it as `idempotency_key_reused`.", "Outbox treats a repeated create as one create "
                    "(or as an edit once the first was sent)", "c-outbox"),
    "fast-clock": ("A phone whose clock ran fast kept its own future send times after the server capped them, so the "
                   "conversation read in a different order on each phone (and it queued a no-op edit).",
                   "Server copies win on send time when the content matches", "c-chat"),
    "long-text": ("Long messages were silently cut at 2,000 characters, and emoji-heavy text under that limit was rejected "
                  "because the server counts Unicode scalars, not characters.", "Long messages go out whole as several "
                  "messages split by the server's count", "c-chat"),
    "chat-lost-delete": ("Deleting a message that still showed the clock (its reply was lost but the server had it) removed "
                         "it only on that phone; everyone else kept seeing it.", "Deleting an unsent message also asks "
                         "the server to delete it", "c-chat"),
    "chat-refused": ("When the server refused an edit or delete (sender had been removed), the phone kept its own version "
                     "forever, even after rejoining.", "The next server copy replaces a refused change", "c-chat"),
    "lost-silently": ("Someone removed from a trip while they had offline changes lost those changes with the trip and "
                      "were never told.", "The app keeps a list of what couldn't be saved, says so (“You’re no longer on "
                      "<trip>. N changes you made offline couldn’t be saved.”) and offers Copy details", "c-lost"),
    "plan-stuck": ("Saving the plan by hand after someone else saved failed with a conflict every time until the screen "
                   "was closed.", "Manual plan editor reloads the revision on conflict and keeps the edits", "c-plan"),
}

NOT_SIMULATED = {
    "mesh": "Nearby (Multipeer) delivery needs two radios; the server path and de-duplication by id are simulated.",
    "push": "APNs delivery is outside the app process; the reminder request itself is covered by unit tests.",
    "ocr": "Receipt OCR/AI parsing runs on device models and an edge function; covered by ReceiptParsing tests.",
    "sql": "Runs against the in-memory server; the SQL/RLS fuzzer (separate branch) covers the database.",
    "photo-dedupe": "Same photo from two phones is stored twice: dedupe is per phone; cross-phone needs a content hash on the server.",
    "realtime": "Realtime push is replaced by explicit syncs; ordering after a push is the same code path.",
}

rows = []  # (family, scenario, phones, test, status)


def add(family, scenario, phones="2", test=SIM, status="covered"):
    rows.append((family, scenario, phones, test, status))


def fixed(key, test=REG):
    return f"found bug → fixed in {{{FIXES[key][2]}}}"


# 1. Adding expenses
splits = ["equal", "exact amounts", "percentages", "shares", "adjustments", "itemized with tax/tip"]
amounts = ["1 minor unit", "odd cents (333)", "typical dinner", "huge (10^11)", "refund (negative)", "two-digit"]
currencies = ["trip currency", "foreign currency with rate"]
who = ["everyone", "a subset", "just one person"]
for s, a, c, w in product(splits, amounts, currencies, who):
    if s == "itemized with tax/tip" and a in ("1 minor unit", "huge (10^11)", "refund (negative)", "two-digit"):
        add("Adding expenses", f"{s} split, {a}, {c}, shared by {w}", status="covered (generator falls back to equal: itemized needs a positive receipt)")
        continue
    add("Adding expenses", f"{s} split, {a}, {c}, shared by {w}")

# 2. Editing
edits = ["amount", "payer", "split method", "who's included", "currency/rate", "title"]
states = ["synced", "still queued offline", "already sent, reply lost", "edited on the other phone first", "deleted on the other phone"]
for e, st in product(edits, states):
    status = fixed("lost-reply") if st == "already sent, reply lost" else "covered"
    add("Editing", f"change {e} while the expense is {st}", status=status)

# 3. Deleting and undo
for st, then in product(["synced", "queued create", "queued edit", "sent create, reply lost", "conflicting edit on other phone"],
                        ["leave deleted", "undo right away", "undo after syncing", "undo on the other phone", "edit on other phone meanwhile"]):
    status = "covered"
    if st == "queued edit" and then == "undo right away":
        status = fixed("undo-delete")
    if st == "sent create, reply lost":
        status = fixed("lost-reply")
    add("Deleting & undo", f"delete a {st} expense, then {then}", status=status)

# 4. Settling up
for kind, method, when in product(["full suggested amount", "half (partial)", "150% (over-pay)", "between two people who don't owe"],
                                  ["cash", "bank transfer", "venmo"],
                                  ["online", "offline then sync", "reply lost", "then undone", "then undone on other phone"]):
    status = fixed("lost-reply") if when == "reply lost" else "covered"
    add("Settling up", f"record {kind} via {method}, {when}", status=status)

# 5. Offline and flaky network
for span, burst, other in product(["a minute", "an hour", "a whole day (airplane mode)", "a week"],
                                  ["no edits", "a few adds", "a burst of 20 adds/edits/deletes", "settle-ups"],
                                  ["other phone idle", "other phone edits the same expenses", "other phone also offline"]):
    add("Offline & flaky network", f"offline for {span} with {burst}; {other}")
for fault, op in product(["dead zone (request never arrives)", "reply lost after commit", "server 503"],
                         ["add", "edit", "delete", "undo delete", "settle", "undo settle", "chat send", "photo upload", "join", "sync pull"]):
    status = fixed("lost-reply") if fault.startswith("reply lost") and op in ("edit", "delete", "undo settle") else "covered"
    add("Offline & flaky network", f"{fault} during {op}", status=status)

# 6. Conflicts
for a, b in product(["edit", "delete", "undo delete", "settle"], ["edit", "delete", "undo delete", "settle"]):
    for resolve in ["keep mine", "keep theirs (discard)"]:
        add("Conflicts", f"phone A {a}s while phone B {b}s the same item offline; A resolves with {resolve}")

# 7. Membership
for action, timing in product(["join with invite code", "join claiming a placeholder", "join the same invite twice",
                               "open a revoked invite", "leave the trip", "get removed by the organizer",
                               "leave and rejoin", "rejoin claiming a placeholder", "promoted to admin", "renamed themselves"],
                              ["online", "with queued expenses offline", "with unsent chat", "with photos uploading"]):
    status = "covered"
    if action in ("leave the trip", "get removed by the organizer") and timing in ("with unsent chat", "with photos uploading"):
        status = fixed("removed-chat")
    if action == "get removed by the organizer" and timing == "with queued expenses offline":
        status = fixed("lost-silently")
    add("Membership", f"{action} {timing}", "2–3", status=status)
for what in ["one new expense", "several new expenses", "an edit", "a delete", "a settle-up", "an expense saved after removal"]:
    add("Membership", f"removed while offline holding {what}; reconnect → told what couldn't be saved, can copy details",
        "2–3", REG, fixed("lost-silently"))
add("Membership", "leave the trip yourself with queued changes → no surprise notice", "2", REG)
for p in ["one guest", "two guests"]:
    for act in ["split with a guest who hasn't joined", "guest later joins and claims their spot", "guest never joins and pays nothing"]:
        add("Membership", f"{act} ({p})")

# 8. Restarts
for when in ["with nothing queued", "with queued adds", "mid-sync", "after a lost reply", "with a conflict showing",
             "with unsent chat", "with photos waiting to upload", "after being removed", "on a different day (clock moved)"]:
    for phone in ["the organizer's phone", "a member's phone"]:
        add("App restarts", f"kill and relaunch {phone} {when}")

# 9. Human slips
slips = [
    "double-tap Save on a new expense", "enter the amount in the wrong currency, then fix it", "pick the wrong payer, then fix it",
    "delete by mistake, then undo", "settle with the wrong person, then undo", "join the same invite twice",
    "open an old or revoked invite", "rename yourself mid-trip", "two people add the same dinner",
    "split with someone who hasn't joined yet", "phone dies mid-sync", "airplane mode for a day, then a burst of edits",
    "switch trips mid-edit", "archive the trip by mistake, then unarchive", "type a blank chat message",
]
for slip, ctx in product(slips, ["online", "offline", "with the other phone editing"]):
    status = "covered"
    if slip == "delete by mistake, then undo" and ctx == "offline":
        status = fixed("undo-delete")
    if slip == "switch trips mid-edit":
        status = "covered (views hold their own draft; the store is trip-keyed — unit-tested by TripStoreTests)"
    if slip == "two people add the same dinner":
        status = "covered (two expenses by design — the app can't tell it's the same dinner; both show in the list)"
    add("Human slips", f"{slip} ({ctx})", status=status)

# 10. Chat
for kind, ctx in product(["plain text", "emoji only", "very long text (3,000+ chars)", "reply to a message", "location pin",
                          "announcement (organizer)", "announcement (member — refused)", "burst of 12 messages"],
                         ["online", "offline then sync", "reply lost then retried", "after an app restart", "sender's clock 2h behind"]):
    status = "covered"
    if ctx == "sender's clock 2h behind":
        status = fixed("unread-skew")
    if kind.startswith("very long"):
        status = fixed("long-text")
    add("Chat", f"send {kind}, {ctx}", status=status)
for ctx in ["reply lost", "reply lost, then restart", "reply lost, other phone already read it"]:
    add("Chat", f"delete a message that still shows the clock ({ctx})", status=fixed("chat-lost-delete"))
    add("Chat", f"edit a message that still shows the clock ({ctx})")
for act in ["delete own message after being removed, then rejoin", "edit own message after being removed, then rejoin"]:
    add("Chat", act, "2–3", status=fixed("chat-refused"))
for act in ["edit own message", "delete own message", "react ❤️", "remove a reaction", "both react at once",
            "read on one phone (other stays unread)", "removed member tries to post", "removed member's unsent messages"]:
    for ctx in ["online", "offline"]:
        status = fixed("removed-chat") if "removed" in act else "covered"
        if act.startswith("read on one phone"):
            status = fixed("unread-skew")
        add("Chat", f"{act} ({ctx})", status=status)
for text in ["1,500 thumbs-up emoji (3,000 scalars)", "flags only", "mixed text and emoji over 2,000 scalars"]:
    add("Chat", f"send {text}", status=fixed("long-text"))
add("Chat", "same message delivered by nearby mesh and by the server", status=f"not simulated: {NOT_SIMULATED['mesh']}")
add("Chat", "demo accounts on one device see only their own trips' messages", status=fixed("demo-global"))

# 11. Photos
for act, ctx in product(["add one photo", "add four photos", "add while offline then sync", "add from both phones at once",
                         "upload reply lost", "removed member's queued uploads"], ["Wi-Fi", "after a restart"]):
    status = fixed("removed-chat") if "removed" in act else "covered"
    add("Photos", f"{act} ({ctx})", status=status)
add("Photos", "same photo added from both phones", status=f"not simulated as an invariant: {NOT_SIMULATED['photo-dedupe']}")

# 12. Itinerary
for act, ctx in product(["add a stop", "import then edit", "both save at once", "save after someone else saved"],
                        ["organizer", "promoted admin", "member (refused)"]):
    status = "covered"
    if act == "save after someone else saved":
        status = fixed("plan-stuck")
    add("Itinerary", f"{act} as {ctx}", status=status)

# 13. Clocks
for skew, act in product(["phone 2h behind", "phone 2h ahead", "both skewed opposite ways", "phone 5 min ahead"],
                         ["add expenses", "send chat", "settle", "check unread", "restart overnight"]):
    status = fixed("unread-skew") if act == "check unread" else "covered"
    if act == "send chat" and "ahead" in skew + ("ahead" if "opposite" in skew else ""):
        status = fixed("fast-clock")
    add("Clocks", f"{skew}, {act}", status=status)

# 14. Mixed group trips (3 phones)
for base, first, second in product(["EUR", "USD", "JPY (no cents)", "GBP", "KWD (3 decimals)"],
                                   ["Ana pays dinner", "Ben pays taxi", "Cleo pays hotel", "a guest's share is paid by Ana"],
                                   ["everyone settles up", "one person settles partially", "nobody settles",
                                    "someone leaves first", "the organizer archives the trip"]):
    add("Group trips", f"trip in {base}: {first}, then {second}", "3")

# 15. Repeated saves and double delivery
for what, how in product(["new expense", "edit", "delete", "undo delete", "settle-up", "undo settle-up", "chat message", "reaction", "photo"],
                         ["double tap", "retry after a lost reply", "retry after a restart", "both phones at once"]):
    status = "covered"
    if what == "new expense" and how == "double tap":
        status = fixed("double-save")
    if what in ("edit", "delete") and how == "retry after a lost reply":
        status = fixed("lost-reply")
    if what == "chat message" and how == "both phones at once":
        status = f"covered (server path); nearby path not simulated: {NOT_SIMULATED['mesh']}"
    add("Repeats & retries", f"{what}: {how}", status=status)

# 16. Who pays
for payer, split, when in product(["the organizer", "a member", "a guest who hasn't joined", "someone not in the split"],
                                  splits, ["online", "offline", "reply lost", "edited on the other phone"]):
    add("Who pays", f"{payer} pays, {split} split, {when}")

# 17. Rounding (balances must still sum to exactly zero)
for split, size, scale, sign in product(splits, ["1 person", "2 people", "3 people", "4 people", "5 people"],
                                        ["0-decimal currency (JPY)", "2-decimal (EUR)", "3-decimal (KWD)"], ["charge", "refund"]):
    if split == "itemized with tax/tip" and sign == "refund":
        continue
    add("Rounding", f"{split} split among {size}, {scale}, {sign}")

# Out of scope for the in-process simulation.
for key in ["push", "ocr", "sql", "realtime"]:
    add("Not simulated", key, "–", "–", f"not simulated: {NOT_SIMULATED[key]}")

INVARIANTS = """\
After every run all phones come back online, retry, and resolve problems the way a person would (keep mine,
keep theirs, retry, discard). Then:

1. Every member phone's live expenses match the server's, with the same revisions and base amounts.
2. Balances on every phone equal the server's, sum to exactly zero (Int64), and aren't “projected”.
3. Every phone suggests the same settle-up payments.
4. Settlements on every phone match the server's.
5. No duplicates: one server expense per idempotency key, however often a request was retried.
6. Nothing anyone saved is lost, unless that person discarded or deleted it.
7. Nothing is deleted unless someone deleted it.
8. Every outbox drains. A problem left for the user carries a message and belongs to a trip they can see.
9. Removed members no longer see the trip, and their queued chat isn't retried forever.
10. Chat: same messages in the same order on every member phone, no stale edits, nothing stuck unsent, and a
    message from someone else shows as unread until that phone (not another one) reads it.
11. Photos: every phone ends up with the whole album and nothing stuck uploading.
12. Plan: no saved stop disappears.
13. Restarting the app never changes local data or the outbox.
"""


def main():
    families = []
    for r in rows:
        if r[0] not in families:
            families.append(r[0])
    out = ["# Two-phone trip scenarios", "",
           "Generated by `scripts/gen-scenarios.py` — don't edit by hand.", "",
           f"**{len(rows)} scenarios** in {len(families)} families. The seeded simulation "
           f"(`AsraySplitTests/Simulation`) runs random trips drawn from these families between two or three phones "
           "sharing one in-memory server; `TEST_RUNNER_SIM_SEEDS=<n>` runs more (default 200; 2,000 trips × 80k steps pass).", "",
           "## Invariants", "", INVARIANTS, "## Bugs found", "",
           "| Bug | Fix | Commit |", "|---|---|---|"]
    for key, (bug, fix, commit) in FIXES.items():
        out.append(f"| {bug} | {fix} | {{{commit}}} |")
    out.append("")
    n = 0
    for family in families:
        out += [f"## {family}", "", "| # | Scenario | Phones | Test | Status |", "|---|---|---|---|---|"]
        for r in rows:
            if r[0] != family:
                continue
            n += 1
            out.append(f"| {n} | {r[1]} | {r[2]} | `{r[3]}` | {r[4]} |" if r[3] != "–" else f"| {n} | {r[1]} | {r[2]} | – | {r[4]} |")
        out.append("")
    text = "\n".join(out)
    commits = {}
    commit_file = Path(__file__).with_name("scenario-commits.txt")
    if commit_file.exists():
        for line in commit_file.read_text().splitlines():
            if "=" in line:
                k, v = line.split("=", 1)
                commits[k.strip()] = v.strip()
    for k in {c for _, _, c in FIXES.values()}:
        text = text.replace("{" + k + "}", commits.get(k, "this branch"))
    Path(__file__).resolve().parent.parent.joinpath("docs/SCENARIOS.md").write_text(text)
    print(f"wrote {len(rows)} scenarios")


if __name__ == "__main__":
    main()
