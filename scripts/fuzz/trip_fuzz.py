#!/usr/bin/env python3
"""Server-side trip scenario fuzzer.

Drives the real SQL (every migration) through the public RPCs as several signed-in "phones" (one
PostgreSQL connection each), with a Python reference model predicting every outcome. After each step
it checks invariants against the raw tables:

  * every trip's derived balances (public.trip_balances, as a member) sum to exactly zero and equal an
    independent recomputation from the ledger rows;
  * each live expense/settlement's base-currency amounts are an exact, lossless conversion of the
    original (half away from zero) and its payment/share lines sum to the total;
  * the server's expenses, settlements, revisions and activity log match the model;
  * non-members and removed members can read and write nothing; deleted trips leave no rows behind;
  * suggested settlements clear every balance.

Concurrency scenarios use two connections with the first transaction held open, so the race is
deterministic (the second call blocks on the first one's locks or sees its uncommitted state).

Usage:
  python3 scripts/fuzz/trip_fuzz.py --dsn "host=... port=... dbname=... user=postgres" \
      --seed 1 --sequences 200 --steps 40
Exit code 1 on any mismatch; each failure prints the seed/sequence/step to replay.
"""
from __future__ import annotations

import argparse
import json
import random
import sys
import threading
import time
import uuid
from collections import Counter, defaultdict
from dataclasses import dataclass, field
from decimal import ROUND_HALF_UP, Decimal

import psycopg2
import psycopg2.extras

psycopg2.extras.register_uuid()

# ---------------------------------------------------------------------------
# Database access
# ---------------------------------------------------------------------------


class RPCError(Exception):
    def __init__(self, code: str, sqlstate: str, detail: str = ""):
        super().__init__(f"{code} ({sqlstate}) {detail}")
        self.code, self.sqlstate, self.detail = code, sqlstate, detail


class Phone:
    """One device: its own connection, acting as one user."""

    def __init__(self, dsn: str, user: uuid.UUID | None, name: str):
        self.conn = psycopg2.connect(dsn)
        self.user, self.name = user, name

    def _auth(self, cur):
        cur.execute("select set_config('role', 'authenticated', true), set_config('request.jwt.claims', %s, true)",
                    (json.dumps({"sub": str(self.user), "role": "authenticated"}),))

    def call(self, sql: str, params=(), *, hold: bool = False):
        """Runs one RPC in its own transaction. hold=True leaves the transaction open (commit via finish())."""
        cur = self.conn.cursor()
        try:
            self._auth(cur)
            cur.execute(sql, params)
            rows = cur.fetchall() if cur.description else []
        except psycopg2.Error as e:
            self.conn.rollback()
            raise RPCError(e.diag.message_primary or str(e), e.pgcode or "", e.diag.message_detail or "") from None
        if not hold:
            self.conn.commit()
        return rows

    def finish(self, commit: bool = True):
        (self.conn.commit if commit else self.conn.rollback)()

    def one(self, sql: str, params=()):
        rows = self.call(sql, params)
        return rows[0][0] if rows else None


class Admin:
    """Superuser connection for setup and for reading raw tables (bypasses RLS)."""

    def __init__(self, dsn: str):
        self.conn = psycopg2.connect(dsn)
        self.conn.autocommit = True

    def q(self, sql: str, params=()):
        cur = self.conn.cursor()
        cur.execute(sql, params)
        return cur.fetchall() if cur.description else []

    def create_user(self, name: str) -> uuid.UUID:
        uid = uuid.uuid4()
        self.q("insert into auth.users (id, email, raw_user_meta_data) values (%s, %s, %s)",
               (uid, f"{name.lower()}-{uid.hex[:8]}@fuzz.test", json.dumps({"display_name": name})))
        return uid


# ---------------------------------------------------------------------------
# Money helpers (independent of the SQL implementation)
# ---------------------------------------------------------------------------

def half_away(x: Decimal) -> int:
    return int(x.copy_abs().quantize(Decimal(1), rounding=ROUND_HALF_UP)) * (1 if x >= 0 else -1)


def convert(minor: int, frm: str, to: str, rate: Decimal, digits: dict[str, int]) -> int:
    if frm == to:
        return minor
    return half_away(Decimal(minor) * rate * Decimal(10) ** digits[to] / Decimal(10) ** digits[frm])


def apportion(total: int, weights: dict[uuid.UUID, int]) -> dict[uuid.UUID, int]:
    """Largest remainder, ties by ascending id (as uuid text) — mirrors the documented rule."""
    ws = sum(weights.values())
    a = abs(total)
    floors, rems = {}, {}
    for pid, w in weights.items():
        floors[pid], rems[pid] = (a * w) // ws, (a * w) % ws
    left = a - sum(floors.values())
    order = sorted((pid for pid, w in weights.items() if w > 0), key=lambda p: (-rems[p], str(p)))
    out = dict(floors)
    for pid in order[:left]:
        out[pid] += 1
    sign = 1 if total >= 0 else -1
    return {pid: sign * v for pid, v in out.items()}


def split_amount(total: int, pids: list[uuid.UUID], rnd: random.Random) -> dict[uuid.UUID, int]:
    weights = {p: rnd.choice([1, 1, 1, 2, 3, 7]) for p in pids}
    return apportion(total, weights)


# ---------------------------------------------------------------------------
# Reference model
# ---------------------------------------------------------------------------

@dataclass
class MExpense:
    id: uuid.UUID
    key: uuid.UUID
    payload: dict
    revision: int = 1
    deleted: bool = False


@dataclass
class MSettlement:
    id: uuid.UUID
    key: uuid.UUID
    payload: dict
    revision: int = 1
    deleted: bool = False


@dataclass
class MTrip:
    id: uuid.UUID
    base: str
    owner: uuid.UUID
    members: dict = field(default_factory=dict)      # user -> {"role", "status", "pid"}
    participants: set = field(default_factory=set)
    archived: bool = False
    revision: int = 1
    expenses: dict = field(default_factory=dict)
    settlements: dict = field(default_factory=dict)
    activity: Counter = field(default_factory=Counter)
    itinerary_rev: int = 0
    messages: set = field(default_factory=set)
    invites: list = field(default_factory=list)       # (token, role, participant_id or None, max_uses, uses)
    deleted: bool = False

    def role(self, user):
        m = self.members.get(user)
        return m["role"] if m and m["status"] == "active" else None


ROLE_RANK = {"member": 1, "admin": 2, "owner": 3}


class Failure(Exception):
    pass


class Fuzzer:
    CURRENCIES = ["USD", "EUR", "JPY", "KWD", "GBP", "MXN"]

    def __init__(self, dsn: str, seed: int, verbose: bool = False):
        self.dsn, self.seed, self.verbose = dsn, seed, verbose
        self.rnd = random.Random(seed)
        self.admin = Admin(dsn)
        self.digits = dict(self.admin.q("select code, fraction_digits from public.currencies"))
        self.counts = Counter()
        self.failures: list[str] = []

    # -- expectations ------------------------------------------------------
    def expect(self, label: str, fn, ok: bool, code: str | None = None):
        """Runs fn; checks success/failure (and the error code) against the model's prediction."""
        self.counts[label] += 1
        try:
            result = fn()
        except RPCError as e:
            if ok:
                raise Failure(f"{label}: expected success, got {e}")
            if code and e.code != code:
                raise Failure(f"{label}: expected error {code}, got {e}")
            return None
        if not ok:
            raise Failure(f"{label}: expected error {code}, got success: {str(result)[:200]}")
        return result

    @staticmethod
    def need(t: MTrip, user, minimum: str, allow_archived: bool = True) -> str | None:
        """The error require_role would raise, or None."""
        if t.deleted:
            return "not_trip_member"
        r = t.role(user)
        if r is None:
            return "not_trip_member"
        if ROLE_RANK[r] < ROLE_RANK[minimum]:
            return "owner_required" if minimum == "owner" else "admin_required"
        if not allow_archived and t.archived:
            return "trip_archived"
        return None

    # -- payload builders ----------------------------------------------------
    def expense_payload(self, t: MTrip, *, eid=None, key=None) -> dict:
        rnd = self.rnd
        pids = sorted(t.participants, key=str)
        currency = t.base if rnd.random() < 0.6 else rnd.choice(self.CURRENCIES)
        refund = rnd.random() < 0.08
        total = rnd.choice([1, 3, 99, 100, 1001, 2500, 33333, 999999, 10 ** 9]) * (-1 if refund else 1)
        payers = rnd.sample(pids, k=1 if rnd.random() < 0.8 else min(2, len(pids)))
        sharers = rnd.sample(pids, k=rnd.randint(1, len(pids)))
        payments = split_amount(total, payers, rnd)
        shares = split_amount(total, sharers, rnd)
        p = {
            "id": str(eid or uuid.uuid4()), "idempotency_key": str(key or uuid.uuid4()),
            "description": rnd.choice(["Dinner", "Taxi", "Hotel 🏨", "  Groceries  ", "Ferry"]),
            "category": rnd.choice(["food", "transport", "lodging", "other"]), "payment_method": "card",
            "spent_at": "2026-12-10T19:00:00Z",
            "split_method": rnd.choice(["equal", "exact", "percentage", "shares", "adjustment"]),
            "amount_minor": total, "currency": currency,
            "payments": [{"participant_id": str(k), "amount_minor": v} for k, v in payments.items() if v != 0 or len(payments) == 1],
            "allocations": [{"participant_id": str(k), "amount_minor": v} for k, v in shares.items()],
            "tags": rnd.sample(["dinner", "Shared", "cash", "night-out", "  Late   Night ", "a_b"], k=rnd.randint(0, 2)),
        }
        if rnd.random() < 0.04:
            p["tags"] = p["tags"] + [rnd.choice(["café", "東京", "-x", "_x", "a" * 33, "50%"])]
        if not p["payments"]:
            p["payments"] = [{"participant_id": str(payers[0]), "amount_minor": total}]
        if currency != t.base:
            p["exchange_rate"] = str(Decimal(rnd.choice(["0.0067", "1.0842", "149.5", "0.30711", "18.123456", "1"])))
            p["rate_provider"] = "ecb"
            p["rate_date"] = "2026-12-09T00:00:00Z"
        if rnd.random() < 0.1 and total > 10:
            # Itemized with tax and tip: items + extras reconcile to the total.
            tax, tip = total // 10, total // 20
            items_total = total - tax - tip
            a = items_total // 2
            p.update(split_method="itemized", tax_minor=tax, tip_minor=tip, items=[
                {"id": str(uuid.uuid4()), "name": "Item A", "quantity": 1, "amount_minor": a,
                 "assignees": [{"participant_id": str(sharers[0]), "weight": 1}]},
                {"id": str(uuid.uuid4()), "name": "Item B", "quantity": 2, "amount_minor": items_total - a,
                 "assignees": [{"participant_id": str(s), "weight": 1} for s in sharers]}])
        return p

    @staticmethod
    def tag_error(p: dict) -> str | None:
        import re
        for raw in p.get("tags", []):
            tag = re.sub(r"\s+", "-", raw.strip().lower())
            if tag and not re.fullmatch(r"[a-z0-9][a-z0-9_-]{0,31}", tag):
                return "invalid_tag"
        return None

    @staticmethod
    def normalized_tags(p: dict) -> list:
        import re
        return sorted({re.sub(r"\s+", "-", raw.strip().lower()) for raw in p.get("tags", []) if raw.strip()})

    def base_of(self, t: MTrip, p: dict) -> int:
        return convert(p["amount_minor"], p["currency"], t.base, Decimal(p.get("exchange_rate", "1")), self.digits)

    def settlement_payload(self, t: MTrip) -> dict:
        rnd = self.rnd
        a, b = rnd.sample(sorted(t.participants, key=str), 2)
        currency = t.base if rnd.random() < 0.75 else rnd.choice(self.CURRENCIES)
        p = {"id": str(uuid.uuid4()), "idempotency_key": str(uuid.uuid4()), "from_participant_id": str(a),
             "to_participant_id": str(b), "amount_minor": rnd.choice([1, 50, 1234, 99999]), "currency": currency,
             "method": rnd.choice(["cash", "venmo", "bank_transfer", "paypal"])}
        if currency != t.base:
            p["exchange_rate"] = rnd.choice(["0.0067", "1.0842", "149.5", "0.5"])
        return p

    # -- invariants ----------------------------------------------------------
    def check(self, t: MTrip, phones: dict):
        a = self.admin
        if t.deleted:
            for (table,) in a.q("""select c.table_name from information_schema.columns c
                                   join information_schema.tables tb using (table_schema, table_name)
                                   where c.table_schema = 'public' and c.column_name = 'trip_id' and tb.table_type = 'BASE TABLE'"""):
                n = a.q(f"select count(*) from public.{table} where trip_id = %s", (t.id,))[0][0]
                if n:
                    raise Failure(f"orphans: {n} rows left in public.{table} after the trip was deleted")
            return

        # Expenses and settlements match the model (ids, revisions, deleted flags).
        rows = {r[0]: (r[1], r[2] is not None) for r in a.q("select id, revision, deleted_at from public.expenses where trip_id = %s", (t.id,))}
        want = {e.id: (e.revision, e.deleted) for e in t.expenses.values()}
        if rows != want:
            raise Failure(f"expenses differ from model: server={len(rows)} model={len(want)} diff={set(rows.items()) ^ set(want.items())}")
        rows = {r[0]: (r[1], r[2] is not None) for r in a.q("select id, revision, deleted_at from public.settlements where trip_id = %s", (t.id,))}
        want = {s.id: (s.revision, s.deleted) for s in t.settlements.values()}
        if rows != want:
            raise Failure(f"settlements differ from model: {set(rows.items()) ^ set(want.items())}")

        # Lossless amounts: base = conversion of original; lines sum exactly.
        base = a.q("select base_currency from public.trips where id = %s", (t.id,))[0][0]
        for eid, orig, cur, rate, bmin in a.q(
                "select id, original_minor, original_currency, exchange_rate, base_minor from public.expenses where trip_id = %s", (t.id,)):
            expected = convert(orig, cur, base, Decimal(rate), self.digits)
            if bmin != expected:
                raise Failure(f"expense {eid}: base {bmin} != {orig} {cur} x {rate} -> {expected} {base}")
            for table in ("expense_payments", "expense_allocations"):
                s_o, s_b = a.q(f"select coalesce(sum(amount_minor),0), coalesce(sum(base_amount_minor),0) from public.{table} where expense_id = %s", (eid,))[0]
                if s_o != orig or s_b != bmin:
                    raise Failure(f"expense {eid}: {table} sum {s_o}/{s_b} != {orig}/{bmin}")
        for sid, amt, cur, rate, bmin in a.q(
                "select id, amount_minor, currency, exchange_rate, base_amount_minor from public.settlements where trip_id = %s", (t.id,)):
            if bmin != convert(amt, cur, base, Decimal(rate), self.digits):
                raise Failure(f"settlement {sid}: base {bmin} is not {amt} {cur} at {rate} in {base}")

        # Independent balance recomputation from the raw ledger.
        net = defaultdict(int)
        for pid, v in a.q("""select p.participant_id, p.base_amount_minor from public.expense_payments p
                             join public.expenses e on e.id = p.expense_id where e.trip_id = %s and e.deleted_at is null""", (t.id,)):
            net[pid] += v
        for pid, v in a.q("""select x.participant_id, x.base_amount_minor from public.expense_allocations x
                             join public.expenses e on e.id = x.expense_id where e.trip_id = %s and e.deleted_at is null""", (t.id,)):
            net[pid] -= v
        for f, to, v in a.q("select from_participant_id, to_participant_id, base_amount_minor from public.settlements where trip_id = %s and deleted_at is null", (t.id,)):
            net[f] += v
            net[to] -= v
        member = next((u for u, m in t.members.items() if m["status"] == "active"), None)
        if member is not None:
            server = {r[0]: r[5] for r in phones[member].call("select * from public.trip_balances(%s)", (t.id,))}
            if sum(server.values()) != 0:
                raise Failure(f"balances sum to {sum(server.values())}, not 0")
            for pid in set(server) | set(net):
                if server.get(pid, 0) != net.get(pid, 0):
                    raise Failure(f"balance for {pid}: server {server.get(pid)} != recomputed {net.get(pid)}")
            transfers = phones[member].call("select * from public.suggested_settlements(%s)", (t.id,))
            left = dict(server)
            for f, to, amt in transfers:
                if amt <= 0:
                    raise Failure(f"suggested transfer of {amt}")
                left[f] = left.get(f, 0) + amt
                left[to] = left.get(to, 0) - amt
            if any(left.values()):
                raise Failure(f"suggested settlements leave balances {[v for v in left.values() if v]}")
            nonzero = sum(1 for v in server.values() if v)
            if len(transfers) > max(nonzero - 1, 0):
                raise Failure(f"{len(transfers)} suggested transfers for {nonzero} unsettled people")

        # Activity log counts.
        got = Counter(dict(a.q("select kind, count(*) from public.activity_events where trip_id = %s group by kind", (t.id,))))
        for kind, n in t.activity.items():
            if got[kind] != n:
                raise Failure(f"activity '{kind}': server {got[kind]} != model {n}")

        # Outsiders and removed/left members see nothing.
        for user, phone in phones.items():
            if t.role(user) is not None:
                continue
            for table in ("expenses", "settlements", "trip_participants", "activity_events", "trip_messages", "expense_allocations"):
                n = phone.one(f"select count(*) from public.{table} where trip_id = %s", (t.id,))
                if n:
                    raise Failure(f"{phone.name} (not a member) can read {n} rows of {table}")
            if phone.call("select * from public.trip_balances(%s)", (t.id,)):
                raise Failure(f"{phone.name} (not a member) can read balances")

    # -- one randomized trip ---------------------------------------------------
    def sequence(self, n: int, steps: int):
        rnd = self.rnd
        users = {name: self.admin.create_user(name) for name in ("Ana", "Ben", "Cam", "Xan")}
        phones = {uid: Phone(self.dsn, uid, name) for name, uid in users.items()}
        ana, ben, cam, xan = users["Ana"], users["Ben"], users["Cam"], users["Xan"]
        base = rnd.choice(["USD", "EUR", "JPY", "KWD"])
        tid = uuid.uuid4()
        trip_json = phones[ana].one("select public.create_trip(%s, %s, %s, '🏝️', '23C58A', null, null, 'Europe/Lisbon', null, %s)",
                                    (tid, f"Fuzz {n}", base, ["Dee", "Eli"]))
        t = MTrip(tid, base, ana)
        t.activity["trip_created"] += 1
        for p in trip_json["participants"]:
            t.participants.add(uuid.UUID(p["id"]))
            if p.get("user_id"):
                t.members[ana] = {"role": "owner", "status": "active", "pid": uuid.UUID(p["id"])}
        placeholders = [uuid.UUID(p["id"]) for p in trip_json["participants"] if not p.get("user_id")]
        # Ben joins as admin by claiming a placeholder; Cam joins as a member with a new participant.
        inv = phones[ana].one("select public.create_invite(%s, 'admin', 24, 5, %s)", (tid, placeholders[0]))
        joined = phones[ben].one("select public.accept_invite(%s, null)", (inv["token"],))
        assert "error" not in joined, joined
        t.members[ben] = {"role": "admin", "status": "active", "pid": placeholders[0]}
        t.activity["member_joined"] += 1
        inv = phones[ana].one("select public.create_invite(%s, 'member', 24, 5, null)", (tid,))
        t.invites.append([inv["token"], "member", None, 5, 0])
        joined = phones[cam].one("select public.accept_invite(%s, null)", (inv["token"],))
        cam_pid = next(uuid.UUID(p["id"]) for p in joined["participants"] if p.get("user_id") == str(cam))
        t.participants.add(cam_pid)
        t.members[cam] = {"role": "member", "status": "active", "pid": cam_pid}
        t.invites[-1][4] += 1
        t.activity["member_joined"] += 1
        self.check(t, phones)

        ops = [
            (22, self.op_create_expense), (8, self.op_replay_create), (10, self.op_update_expense),
            (5, self.op_stale_update), (6, self.op_delete_expense), (4, self.op_restore_expense),
            (8, self.op_settle), (3, self.op_replay_settle), (2, self.op_delete_settlement),
            (3, self.op_remove_member), (2, self.op_rejoin), (2, self.op_leave), (3, self.op_archive),
            (2, self.op_role), (2, self.op_transfer), (3, self.op_message), (3, self.op_itinerary),
            (2, self.op_add_participant), (2, self.op_update_trip), (2, self.op_outsider_write),
            (2, self.op_concurrent), (1, self.op_delete_trip),
        ]
        weights = [w for w, _ in ops]
        try:
            for step in range(steps):
                if t.deleted:
                    break
                op = rnd.choices([f for _, f in ops], weights)[0]
                actor = rnd.choice([ana, ben, cam, cam, ben, xan])
                try:
                    op(t, phones, actor)
                    self.check(t, phones)
                except Failure as f:
                    raise Failure(f"seed={self.seed} sequence={n} step={step} op={op.__name__} actor={phones[actor].name}: {f}")
        finally:
            for p in phones.values():
                p.conn.close()

    # -- operations ---------------------------------------------------------
    def op_create_expense(self, t, phones, actor):
        p = self.expense_payload(t)
        err = self.need(t, actor, "member", False)
        # The server normalizes (and rejects bad) tags before write_expense validates the amount.
        if err is None:
            err = self.tag_error(p)
        if err is None and self.base_of(t, p) == 0:
            err = "invalid_amount"
        r = self.expect("create_expense", lambda: phones[actor].one("select public.create_expense(%s, %s)", (t.id, json.dumps(p))),
                        err is None, err)
        if r:
            e = MExpense(uuid.UUID(p["id"]), uuid.UUID(p["idempotency_key"]), p)
            t.expenses[e.id] = e
            t.activity["expense_created"] += 1
            if r["tags"] != self.normalized_tags(p):
                raise Failure(f"tags stored as {r['tags']}, expected {self.normalized_tags(p)}")
            if r["base_minor"] != self.base_of(t, p):
                raise Failure(f"create returned base {r['base_minor']}, expected {self.base_of(t, p)}")

    def op_replay_create(self, t, phones, actor):
        if not t.expenses:
            return self.op_create_expense(t, phones, actor)
        e = self.rnd.choice(list(t.expenses.values()))
        err = self.need(t, actor, "member", False)
        changed = self.rnd.random() < 0.4
        p = dict(e.payload, description="Changed by retry") if changed else e.payload
        r = self.expect("replay_create" + ("_changed" if changed else ""),
                        lambda: phones[actor].one("select public.create_expense(%s, %s)", (t.id, json.dumps(p))),
                        err is None and not changed, err or "idempotency_key_reused")
        if r and (uuid.UUID(r["id"]) != e.id or r["revision"] != e.revision):
            raise Failure(f"replay returned {r['id']} rev {r['revision']}, expected {e.id} rev {e.revision}")

    def op_update_expense(self, t, phones, actor, stale=False):
        if not t.expenses:
            return self.op_create_expense(t, phones, actor)
        e = self.rnd.choice(list(t.expenses.values()))
        p = self.expense_payload(t, eid=e.id, key=e.key)
        err = self.need(t, actor, "member", False)
        if err is None and e.deleted:
            err = "expense_deleted"
        if err is None and stale:
            err = "revision_conflict"
        # The server normalizes (and rejects bad) tags before write_expense validates the amount.
        if err is None:
            err = self.tag_error(p)
        if err is None and self.base_of(t, p) == 0:
            err = "invalid_amount"
        rev = e.revision - 1 if stale else e.revision
        r = self.expect("update_expense_stale" if stale else "update_expense",
                        lambda: phones[actor].one("select public.update_expense(%s, %s, %s)", (e.id, rev, json.dumps(p))),
                        err is None, err)
        if r:
            e.revision += 1
            e.payload = dict(p, idempotency_key=str(e.key)) if False else e.payload  # creation payload stays the replay key
            t.activity["expense_updated"] += 1

    def op_stale_update(self, t, phones, actor):
        if any(e.revision > 1 and not e.deleted for e in t.expenses.values()):
            return self.op_update_expense(t, phones, actor, stale=True)
        return self.op_update_expense(t, phones, actor)

    def op_delete_expense(self, t, phones, actor):
        if not t.expenses:
            return
        e = self.rnd.choice(list(t.expenses.values()))
        err = self.need(t, actor, "member", False)
        r = self.expect("delete_expense", lambda: phones[actor].one("select public.delete_expense(%s, %s)", (e.id, e.revision)),
                        err is None, err)
        if r and not e.deleted:
            e.deleted, e.revision = True, e.revision + 1
            t.activity["expense_deleted"] += 1

    def op_restore_expense(self, t, phones, actor):
        deleted = [e for e in t.expenses.values() if e.deleted]
        if not deleted:
            return self.op_delete_expense(t, phones, actor)
        e = self.rnd.choice(deleted)
        err = self.need(t, actor, "member", False)
        r = self.expect("restore_expense", lambda: phones[actor].one("select public.restore_expense(%s, %s)", (e.id, e.revision)),
                        err is None, err)
        if r:
            e.deleted, e.revision = False, e.revision + 1
            t.activity["expense_restored"] += 1

    def settle_err(self, t, p, actor):
        err = self.need(t, actor, "member", False)
        if err is None and convert(p["amount_minor"], p["currency"], t.base, Decimal(p.get("exchange_rate", "1")), self.digits) <= 0:
            err = "invalid_amount"
        return err

    def op_settle(self, t, phones, actor):
        p = self.settlement_payload(t)
        err = self.settle_err(t, p, actor)
        r = self.expect("record_settlement", lambda: phones[actor].one("select public.record_settlement(%s, %s)", (t.id, json.dumps(p))),
                        err is None, err)
        if r:
            s = MSettlement(uuid.UUID(p["id"]), uuid.UUID(p["idempotency_key"]), p)
            t.settlements[s.id] = s
            t.activity["settlement_recorded"] += 1

    def op_replay_settle(self, t, phones, actor):
        if not t.settlements:
            return self.op_settle(t, phones, actor)
        s = self.rnd.choice(list(t.settlements.values()))
        changed = self.rnd.random() < 0.4
        p = dict(s.payload, amount_minor=s.payload["amount_minor"] + 1) if changed else s.payload
        err = self.need(t, actor, "member", False)
        r = self.expect("replay_settlement" + ("_changed" if changed else ""),
                        lambda: phones[actor].one("select public.record_settlement(%s, %s)", (t.id, json.dumps(p))),
                        err is None and not changed, err or "idempotency_key_reused")
        if r and uuid.UUID(r["id"]) != s.id:
            raise Failure("settlement replay returned a different payment")

    def op_delete_settlement(self, t, phones, actor):
        if not t.settlements:
            return self.op_settle(t, phones, actor)
        s = self.rnd.choice(list(t.settlements.values()))
        err = self.need(t, actor, "member", False)
        r = self.expect("delete_settlement", lambda: phones[actor].one("select public.delete_settlement(%s, %s)", (s.id, s.revision)),
                        err is None, err)
        if r and not s.deleted:
            s.deleted, s.revision = True, s.revision + 1
            t.activity["settlement_deleted"] += 1

    def op_remove_member(self, t, phones, actor):
        target = self.rnd.choice([u for u in t.members if u != actor] or [actor])
        err = self.need(t, actor, "admin")
        tr = t.role(target)
        if err is None:
            if tr is None:
                err = "not_found"
            elif tr == "owner":
                err = "owner_required"
            elif tr == "admin" and t.role(actor) != "owner":
                err = "owner_required"
        r = self.expect("remove_member", lambda: phones[actor].one("select public.remove_member(%s, %s)", (t.id, target)), err is None, err)
        if r:
            t.members[target]["status"] = "removed"
            t.activity["member_removed"] += 1
            # The removed phone now tries to write and read: every attempt must fail.
            self.expect("removed_member_writes", lambda: phones[target].one(
                "select public.create_expense(%s, %s)", (t.id, json.dumps(self.expense_payload(t)))), False, "not_trip_member")

    def op_rejoin(self, t, phones, actor):
        gone = [u for u, m in t.members.items() if m["status"] != "active"]
        admins = [u for u in t.members if t.role(u) in ("owner", "admin")]
        if not gone or not admins or t.archived:
            return
        user = self.rnd.choice(gone)
        inv = phones[admins[0]].one("select public.create_invite(%s, 'member', 24, 1, null)", (t.id,))
        r = phones[user].one("select public.accept_invite(%s, null)", (inv["token"],))
        self.counts["rejoin"] += 1
        if "error" in r:
            raise Failure(f"rejoin failed: {r}")
        pid = next(uuid.UUID(p["id"]) for p in r["participants"] if p.get("user_id") == str(user))
        t.participants.add(pid)
        t.members[user] = {"role": "member", "status": "active", "pid": pid}
        t.activity["member_joined"] += 1
        # The invite was single-use: a second person can't use it.
        other = next((u for u in phones if u not in t.members), None)
        if other:
            r2 = phones[other].one("select public.accept_invite(%s, null)", (inv["token"],))
            self.counts["exhausted_invite"] += 1
            if "error" not in r2:
                raise Failure(f"a used single-use invite let another person join: {r2}")

    def op_leave(self, t, phones, actor):
        err = self.need(t, actor, "member")
        if err is None and t.role(actor) == "owner":
            err = "owner_must_transfer"
        ack = self.rnd.random() < 0.6
        if err is None and not ack:
            bal = dict((r[0], r[5]) for r in phones[actor].call("select * from public.trip_balances(%s)", (t.id,)))
            if bal.get(t.members[actor]["pid"], 0) != 0:
                err = "unsettled_balance"
        r = self.expect("leave_trip", lambda: phones[actor].call("select public.leave_trip(%s, %s)", (t.id, ack)), err is None, err)
        if r is not None:
            t.members[actor]["status"] = "left"
            t.activity["member_left"] += 1

    def op_archive(self, t, phones, actor):
        target = not t.archived
        err = self.need(t, actor, "admin")
        r = self.expect("archive", lambda: phones[actor].one("select public.set_trip_archived(%s, %s)", (t.id, target)), err is None, err)
        if r is not None:
            if target != t.archived:
                t.activity["trip_archived" if target else "trip_unarchived"] += 1
            t.archived = target
            t.revision += 1
            if target:
                # Writes on an archived trip must fail for everyone.
                self.expect("archived_write", lambda: phones[actor].one(
                    "select public.create_expense(%s, %s)", (t.id, json.dumps(self.expense_payload(t)))), False, "trip_archived")

    def op_role(self, t, phones, actor):
        target = self.rnd.choice(list(t.members))
        role = self.rnd.choice(["admin", "member"])
        err = self.need(t, actor, "owner")
        if err is None and target == actor:
            err = "invalid_role"
        elif err is None and t.role(target) is None:
            err = "not_found"
        r = self.expect("set_member_role", lambda: phones[actor].one("select public.set_member_role(%s, %s, %s)", (t.id, target, role)),
                        err is None, err)
        if r:
            t.members[target]["role"] = role
            t.activity["member_role_changed"] += 1

    def op_transfer(self, t, phones, actor):
        target = self.rnd.choice(list(t.members))
        err = self.need(t, actor, "owner")
        if err is None and t.role(target) is None:
            err = "not_found"
        r = self.expect("transfer_ownership", lambda: phones[actor].one("select public.transfer_ownership(%s, %s)", (t.id, target)),
                        err is None, err)
        if r and target != actor:
            t.members[actor]["role"], t.members[target]["role"] = "admin", "owner"
            t.owner = target
            t.revision += 1
            t.activity["ownership_transferred"] += 1

    def op_message(self, t, phones, actor):
        mid = self.rnd.choice(list(t.messages)) if t.messages and self.rnd.random() < 0.3 else uuid.uuid4()
        err = self.need(t, actor, "member")
        if err is None and mid in t.messages and self.admin.q(
                "select sender_id from public.trip_messages where id = %s", (mid,))[0][0] != actor:
            err = "message_id_conflict"
        r = self.expect("post_message", lambda: phones[actor].one("select public.post_trip_message(%s, %s, %s)", (t.id, mid, "On my way 🚕")),
                        err is None, err)
        if r:
            t.messages.add(mid)

    def op_itinerary(self, t, phones, actor):
        stale = self.rnd.random() < 0.2
        rev = t.itinerary_rev - 1 if stale else t.itinerary_rev
        days = [{"date": "2026-12-14", "items": [{"title": "Tram 28", "time": "09:00"}]}]
        err = self.need(t, actor, "admin", False)
        if err is None and stale:
            err = "revision_conflict"
        r = self.expect("save_itinerary", lambda: phones[actor].one("select public.save_trip_itinerary(%s, %s, %s, 'manual')",
                                                                    (t.id, rev, json.dumps(days))), err is None, err)
        if r:
            t.itinerary_rev += 1
            if r["revision"] != t.itinerary_rev:
                raise Failure(f"itinerary revision {r['revision']} != {t.itinerary_rev}")

    def op_add_participant(self, t, phones, actor):
        pid = uuid.uuid4()
        err = self.need(t, actor, "member", False)
        r = self.expect("add_participant", lambda: phones[actor].one("select public.add_participant(%s, %s, 'Fay')", (t.id, pid)),
                        err is None, err)
        if r:
            t.participants.add(pid)
            t.activity["participant_added"] += 1

    def op_update_trip(self, t, phones, actor):
        stale = self.rnd.random() < 0.2
        switch = self.rnd.random() < 0.3
        currency = self.rnd.choice([c for c in ["USD", "EUR", "JPY", "KWD"] if c != t.base]) if switch else t.base
        err = self.need(t, actor, "admin")
        if err is None and stale:
            err = "revision_conflict"
        # Money already recorded in the old currency (expenses or settlements) pins it.
        if err is None and switch and (t.expenses or t.settlements):
            err = "base_currency_locked"
        rev = t.revision - 1 if stale else t.revision
        r = self.expect("update_trip" + ("_currency" if switch else ""), lambda: phones[actor].one(
            "select public.update_trip(%s, %s, 'Renamed', '🏝️', '23C58A', null, null, 'Europe/Lisbon', %s, null)",
            (t.id, rev, currency)), err is None, err)
        if r:
            t.revision += 1
            t.base = currency
            t.activity["trip_updated"] += 1

    def op_outsider_write(self, t, phones, actor):
        outsider = next(u for u in phones if u not in t.members or t.role(u) is None)
        e = next(iter(t.expenses.values()), None)
        self.expect("outsider_create", lambda: phones[outsider].one(
            "select public.create_expense(%s, %s)", (t.id, json.dumps(self.expense_payload(t)))), False, "not_trip_member")
        if e:
            self.expect("outsider_update", lambda: phones[outsider].one(
                "select public.update_expense(%s, %s, %s)", (e.id, e.revision, json.dumps(self.expense_payload(t, eid=e.id)))),
                False, "not_trip_member")
            self.expect("outsider_delete", lambda: phones[outsider].one(
                "select public.delete_expense(%s, %s)", (e.id, e.revision)), False, "not_trip_member")
        self.expect("outsider_settle", lambda: phones[outsider].one(
            "select public.record_settlement(%s, %s)", (t.id, json.dumps(self.settlement_payload(t)))), False, "not_trip_member")
        self.expect("outsider_message", lambda: phones[outsider].one(
            "select public.post_trip_message(%s, %s, 'hi')", (t.id, uuid.uuid4())), False, "not_trip_member")

    def op_delete_trip(self, t, phones, actor):
        err = self.need(t, actor, "owner")
        r = self.expect("delete_trip", lambda: phones[actor].call("select public.delete_trip(%s)", (t.id,)), err is None, err)
        if r is not None:
            t.deleted = True

    # -- concurrency (two connections, first transaction held open) ----------
    def race(self, first, second):
        """Runs `first` with its transaction held, starts `second` on another connection (which may block),
        commits the first, then returns both outcomes."""
        out = {}

        def run_second():
            try:
                out["second"] = second()
            except RPCError as e:
                out["second"] = e

        try:
            out["first"] = first()
        except RPCError as e:
            out["first"] = e
        th = threading.Thread(target=run_second)
        th.start()
        time.sleep(0.15)
        return out, th

    def op_concurrent(self, t, phones, actor):
        members = [u for u in t.members if t.role(u) is not None]
        if len(members) < 2 or t.archived:
            return
        a, b = self.rnd.sample(members, 2)
        # Fresh connections so a held transaction never blocks the invariant checks' phones.
        pa, pb = Phone(self.dsn, a, phones[a].name + "'"), Phone(self.dsn, b, phones[b].name + "'")
        kind = self.rnd.choice(["same_create", "same_settlement", "update_update", "update_delete", "first_itinerary", "same_id_new_key"])
        try:
            getattr(self, "race_" + kind)(t, pa, pb)
        finally:
            pa.conn.close()
            pb.conn.close()

    def _finish(self, pa, out, th):
        if not isinstance(out["first"], RPCError):
            pa.finish(True)
        th.join(10)
        if th.is_alive():
            raise Failure("second call still blocked 10 s after the first committed (deadlock?)")
        return out["first"], out["second"]

    def race_same_create(self, t, pa, pb):
        """The same offline expense is retried by two phones at once (e.g. outbox replay + a second device)."""
        self.counts["race_same_create"] += 1
        p = self.expense_payload(t)
        if self.base_of(t, p) == 0 or self.tag_error(p):
            return
        sql = "select public.create_expense(%s, %s)"
        out, th = self.race(lambda: pa.call(sql, (t.id, json.dumps(p)), hold=True), lambda: pb.one(sql, (t.id, json.dumps(p))))
        first, second = self._finish(pa, out, th)
        if isinstance(first, RPCError):
            raise Failure(f"race create: first call failed {first}")
        e = MExpense(uuid.UUID(p["id"]), uuid.UUID(p["idempotency_key"]), p)
        t.expenses[e.id] = e
        t.activity["expense_created"] += 1
        if isinstance(second, RPCError):
            raise Failure(f"race create: concurrent replay with the same key failed with {second} instead of returning the expense")
        if uuid.UUID(second["id"]) != e.id:
            raise Failure("race create: replay returned a different expense")

    def race_same_settlement(self, t, pa, pb):
        self.counts["race_same_settlement"] += 1
        p = self.settlement_payload(t)
        if self.settle_err(t, p, pa.user):
            return
        sql = "select public.record_settlement(%s, %s)"
        out, th = self.race(lambda: pa.call(sql, (t.id, json.dumps(p)), hold=True), lambda: pb.one(sql, (t.id, json.dumps(p))))
        first, second = self._finish(pa, out, th)
        if isinstance(first, RPCError):
            raise Failure(f"race settle: first call failed {first}")
        s = MSettlement(uuid.UUID(p["id"]), uuid.UUID(p["idempotency_key"]), p)
        t.settlements[s.id] = s
        t.activity["settlement_recorded"] += 1
        if isinstance(second, RPCError):
            raise Failure(f"race settle: concurrent replay failed with {second} instead of returning the payment")

    def race_same_id_new_key(self, t, pa, pb):
        """Two different requests claim the same expense id: exactly one wins, the other gets id_conflict."""
        self.counts["race_same_id_new_key"] += 1
        p1 = self.expense_payload(t)
        p2 = dict(p1, idempotency_key=str(uuid.uuid4()), description="Other phone")
        if self.base_of(t, p1) == 0 or self.tag_error(p1):
            return
        sql = "select public.create_expense(%s, %s)"
        out, th = self.race(lambda: pa.call(sql, (t.id, json.dumps(p1)), hold=True), lambda: pb.one(sql, (t.id, json.dumps(p2))))
        first, second = self._finish(pa, out, th)
        if isinstance(first, RPCError):
            raise Failure(f"race id: first failed {first}")
        t.expenses[uuid.UUID(p1["id"])] = MExpense(uuid.UUID(p1["id"]), uuid.UUID(p1["idempotency_key"]), p1)
        t.activity["expense_created"] += 1
        if not isinstance(second, RPCError) or second.code != "id_conflict":
            raise Failure(f"race id: second request should get id_conflict, got {second}")

    def _live_expense(self, t):
        live = [e for e in t.expenses.values() if not e.deleted]
        return self.rnd.choice(live) if live else None

    def race_update_update(self, t, pa, pb):
        """Two phones edit the same expense from the same revision: one wins, the other must get revision_conflict."""
        self.counts["race_update_update"] += 1
        e = self._live_expense(t)
        if not e:
            return
        p1, p2 = self.expense_payload(t, eid=e.id), self.expense_payload(t, eid=e.id)
        if self.base_of(t, p1) == 0 or self.base_of(t, p2) == 0 or self.tag_error(p1) or self.tag_error(p2):
            return
        sql = "select public.update_expense(%s, %s, %s)"
        out, th = self.race(lambda: pa.call(sql, (e.id, e.revision, json.dumps(p1)), hold=True),
                            lambda: pb.one(sql, (e.id, e.revision, json.dumps(p2))))
        first, second = self._finish(pa, out, th)
        if isinstance(first, RPCError):
            raise Failure(f"race update: first failed {first}")
        e.revision += 1
        t.activity["expense_updated"] += 1
        if not isinstance(second, RPCError) or second.code != "revision_conflict":
            raise Failure(f"race update: lost update — second edit should conflict, got {second}")

    def race_update_delete(self, t, pa, pb):
        self.counts["race_update_delete"] += 1
        e = self._live_expense(t)
        if not e:
            return
        p = self.expense_payload(t, eid=e.id)
        if self.base_of(t, p) == 0 or self.tag_error(p):
            return
        out, th = self.race(lambda: pa.call("select public.update_expense(%s, %s, %s)", (e.id, e.revision, json.dumps(p)), hold=True),
                            lambda: pb.one("select public.delete_expense(%s, %s)", (e.id, e.revision)))
        first, second = self._finish(pa, out, th)
        if isinstance(first, RPCError):
            raise Failure(f"race update/delete: update failed {first}")
        e.revision += 1
        t.activity["expense_updated"] += 1
        if not isinstance(second, RPCError) or second.code != "revision_conflict":
            raise Failure(f"race update/delete: delete of a just-edited expense should conflict, got {second}")

    def race_first_itinerary(self, t, pa, pb):
        """Two admins import the first itinerary at once: one must win and the other get revision_conflict."""
        if t.itinerary_rev != 0 or self.need(t, pa.user, "admin", False) or self.need(t, pb.user, "admin", False):
            return
        self.counts["race_first_itinerary"] += 1
        sql = "select public.save_trip_itinerary(%s, 0, %s, 'text')"
        d1 = json.dumps([{"date": "2026-12-14", "items": [{"title": "From phone A"}]}])
        d2 = json.dumps([{"date": "2026-12-14", "items": [{"title": "From phone B"}]}])
        out, th = self.race(lambda: pa.call(sql, (t.id, d1), hold=True), lambda: pb.one(sql, (t.id, d2)))
        first, second = self._finish(pa, out, th)
        if isinstance(first, RPCError):
            raise Failure(f"race itinerary: first failed {first}")
        t.itinerary_rev = 1
        if not isinstance(second, RPCError) or second.code != "revision_conflict":
            t.itinerary_rev = self.admin.q("select revision from public.trip_itineraries where trip_id = %s", (t.id,))[0][0]
            raise Failure(f"race itinerary: second import silently overwrote the first (got {str(second)[:120]})")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dsn", required=True)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--sequences", type=int, default=100)
    ap.add_argument("--steps", type=int, default=40)
    ap.add_argument("--max-failures", type=int, default=20)
    args = ap.parse_args()

    started = time.time()
    fz = Fuzzer(args.dsn, args.seed)
    failures = []
    for n in range(args.sequences):
        fz.rnd.seed(args.seed * 1_000_003 + n)
        try:
            fz.sequence(n, args.steps)
        except Failure as f:
            failures.append(str(f))
            print("FAIL", f, flush=True)
            if len(failures) >= args.max_failures:
                break
    total = sum(fz.counts.values())
    print(f"\n{args.sequences} trip sequences, {total} operations in {time.time() - started:.1f}s")
    for k, v in sorted(fz.counts.items()):
        print(f"  {k:32s} {v}")
    if failures:
        print(f"\n{len(failures)} failure(s)")
        kinds = Counter(f.split(": ", 1)[1].split(":")[0] if ": " in f else f for f in failures)
        for k, v in kinds.most_common():
            print(f"  {v:4d}  {k[:150]}")
        sys.exit(1)
    print("all invariants held")


if __name__ == "__main__":
    main()
