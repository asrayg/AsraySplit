// Run with: node --test supabase/functions/tests/   (Node 22.6+ strips TypeScript types)
// or:       deno test supabase/functions/tests/
import { test } from "node:test";
import assert from "node:assert/strict";
import {
  foldName, InvalidPayments, matchPerson, normalizeMethod, normalizePayments, paymentMessages, peopleForModel, readPayments,
  validatePaymentText, type ParseContext,
} from "../_shared/payments.ts";
import { buildAPNsPayload, buildFCMMessage } from "../_shared/push.ts";

const ME = "00000000-0000-4000-8000-000000000001";
const MAYA = "00000000-0000-4000-8000-000000000002";
const SAM = "00000000-0000-4000-8000-000000000003";
const JORDAN = "00000000-0000-4000-8000-000000000004";
const SAMIR = "00000000-0000-4000-8000-000000000005";

const context: ParseContext = {
  participants: [
    { id: ME, display_name: "Asray Gopa" },
    { id: MAYA, display_name: "Maya" },
    { id: SAM, display_name: "Sam" },
    { id: JORDAN, display_name: "Jordan Lee" },
  ],
  me: ME,
  baseCurrency: "EUR",
  currencies: new Set(["EUR", "USD", "GBP", "JPY"]),
};

const item = (overrides: Record<string, unknown>) => ({
  from: "P2", to: "P3", from_name: "maya", to_name: "sam", amount: "40", currency: "", method: "venmo", note: "",
  source_text: "maya venmo'd sam 40", confidence: "high", ...overrides,
});

test("the model sees short references with the caller marked, never ids", () => {
  const { text, refs } = peopleForModel(context);
  assert.equal(text, "P1: Asray Gopa (ME)\nP2: Maya\nP3: Sam\nP4: Jordan Lee");
  assert.equal(refs.get("P2"), MAYA);
  assert.equal(refs.get("ME"), ME);
  const { system, user } = paymentMessages("maya paid sam 40", context);
  assert.match(system, /currency is EUR/);
  assert.ok(!user.includes(MAYA));
  assert.match(user, /Notes:\nmaya paid sam 40/);
});

test("a clean item becomes a payment in minor units with the trip currency", () => {
  const result = normalizePayments({ items: [item({})], unparsed: [] }, context);
  assert.deepEqual(result, {
    items: [{ from_participant_id: MAYA, to_participant_id: SAM, amount_minor: 4000, currency: "EUR", method: "venmo", note: null,
              source_text: "maya venmo'd sam 40", confidence: "high" }],
    unparsed: [],
  });
});

test("me resolves to the caller", () => {
  const result = normalizePayments({ items: [item({ from: "P4", to: "ME", from_name: "jordan", to_name: "me", amount: "25", method: "cash" })], unparsed: [] }, context);
  assert.equal(result.items[0].from_participant_id, JORDAN);
  assert.equal(result.items[0].to_participant_id, ME);
  assert.equal(result.items[0].amount_minor, 2500);
  assert.equal(result.items[0].confidence, "high");
});

test("invalid items go to unparsed", () => {
  const result = normalizePayments({
    items: [
      item({ from: "P9", from_name: "", source_text: "ghost paid sam 5" }), // unknown reference, no name
      item({ to: "P2", to_name: "maya", source_text: "maya paid maya 5" }), // same person
      item({ amount: "0", source_text: "maya paid sam 0" }),
      item({ amount: "-12", source_text: "maya paid sam -12" }),
      item({ amount: "lots", source_text: "maya paid sam lots" }),
      item({ currency: "XYZ", source_text: "maya paid sam 5 xyz" }), // not a currency the database accepts
      item({ currency: "euros!", source_text: "maya paid sam 5 euros!" }),
      item({ from: "00000000-0000-4000-8000-0000000000ff", from_name: "Zed", source_text: "zed paid sam 5" }), // invented id
      "not an object",
    ],
    unparsed: ["thanks everyone", "  ", 42],
  }, context);
  assert.equal(result.items.length, 0);
  assert.deepEqual(result.unparsed, [
    "ghost paid sam 5", "maya paid maya 5", "maya paid sam 0", "maya paid sam -12", "maya paid sam lots", "maya paid sam 5 xyz",
    "maya paid sam 5 euros!", "zed paid sam 5", "thanks everyone",
  ]);
});

test("missing items is invalid output", () => {
  assert.throws(() => normalizePayments({ unparsed: [] }, context), InvalidPayments);
  assert.throws(() => normalizePayments(null, context), InvalidPayments);
});

test("amounts use the currency's decimals", () => {
  const result = normalizePayments({ items: [
    item({ amount: "12,50" }), item({ amount: "1500", currency: "jpy" }), item({ amount: "$19.999", currency: "USD" }),
  ], unparsed: [] }, context);
  assert.deepEqual(result.items.map((i) => [i.amount_minor, i.currency]), [[1250, "EUR"], [1500, "JPY"], [2000, "USD"]]);
  assert.equal(result.items[1].confidence, "low", "another currency needs a look");
});

test("fuzzy names map to the closest person, ambiguity is low confidence or rejected", () => {
  assert.deepEqual(matchPerson("Mya", context), { id: MAYA, certain: false });
  assert.deepEqual(matchPerson("jordan", context), { id: JORDAN, certain: true });
  assert.deepEqual(matchPerson("Jord", context), { id: JORDAN, certain: false });
  assert.deepEqual(matchPerson("I", context), { id: ME, certain: true });
  assert.equal(matchPerson("Bob", context), null);
  const twoSams: ParseContext = { ...context, participants: [...context.participants, { id: SAMIR, display_name: "Samir" }] };
  assert.deepEqual(matchPerson("sam", twoSams), { id: SAM, certain: true }, "an exact first name wins over a prefix");
  assert.equal(matchPerson("sa", twoSams), null, "two people fit");
  assert.equal(foldName("Zoë-Ann"), "zoeann");
});

test("the model's reference is checked against the name it read", () => {
  // The model said P3 (Sam) but the text says Jordan: trust the name, mark it for review.
  const result = normalizePayments({ items: [item({ to: "P3", to_name: "jordan" })], unparsed: [] }, context);
  assert.equal(result.items[0].to_participant_id, JORDAN);
  assert.equal(result.items[0].confidence, "low");
  // A misspelt name the model matched correctly is kept but flagged.
  const typo = normalizePayments({ items: [item({ from_name: "mya" })], unparsed: [] }, context);
  assert.equal(typo.items[0].from_participant_id, MAYA);
  assert.equal(typo.items[0].confidence, "low");
  // Model unsure → low.
  assert.equal(normalizePayments({ items: [item({ confidence: "low" })], unparsed: [] }, context).items[0].confidence, "low");
});

test("methods map to the settlement method values", () => {
  assert.equal(normalizeMethod("venmo"), "venmo");
  assert.equal(normalizeMethod("Zelle"), "bank_transfer");
  assert.equal(normalizeMethod("bank_transfer"), "bank_transfer");
  assert.equal(normalizeMethod("cash app"), "other");
  assert.equal(normalizeMethod(""), "cash");
  assert.equal(normalizeMethod(undefined), "cash");
});

test("notes and source text are trimmed and capped", () => {
  const result = normalizePayments({ items: [item({ note: "  for\ndinner  ", source_text: "x".repeat(500) })], unparsed: [] }, context);
  assert.equal(result.items[0].note, "for dinner");
  assert.equal(result.items[0].source_text.length, 300);
});

test("text limits", () => {
  assert.equal(validatePaymentText("  maya paid sam 40 "), "maya paid sam 40");
  assert.throws(() => validatePaymentText("hi"), InvalidPayments);
  assert.throws(() => validatePaymentText("x".repeat(4001)), InvalidPayments);
  assert.throws(() => validatePaymentText(12), InvalidPayments);
});

test("readPayments runs the (mocked) model and validates its answer", async () => {
  let seen = "";
  const result = await readPayments("maya venmo'd sam 40, jordan paid me back 25 cash, thanks all", context, async (_system, user) => {
    seen = user;
    return {
      items: [
        item({}),
        item({ from: "P4", to: "ME", from_name: "jordan", to_name: "me", amount: "25", method: "cash", source_text: "jordan paid me back 25 cash" }),
      ],
      unparsed: ["thanks all"],
    };
  });
  assert.match(seen, /jordan paid me back 25 cash/);
  assert.equal(result.items.length, 2);
  assert.deepEqual(result.unparsed, ["thanks all"]);
  await assert.rejects(readPayments("x", context, async () => ({ items: [] })), InvalidPayments);
  await assert.rejects(readPayments("maya paid sam 4", context, async () => ({ nope: true })), InvalidPayments);
});

test("payment reminder pushes hide the amount unless lock-screen details are on", () => {
  const job = { id: 9, user_id: "u", trip_id: "t", kind: "payment_reminder",
    payload: { trip_id: "t", kind: "payment_reminder", title: "Payment reminder", body: "Asray: you owe me €42.10 for Lisbon", safe_body: "Asray reminded you to settle up" } };
  const hidden = buildAPNsPayload(job, { tripName: "Lisbon", showDetails: false });
  assert.equal((hidden.aps as any).alert.body, "Asray reminded you to settle up");
  assert.equal((hidden.aps as any).alert.title, "Lisbon");
  assert.ok(!JSON.stringify(hidden).includes("42.10"));
  const shown = buildAPNsPayload(job, { tripName: "Lisbon", showDetails: true });
  assert.equal((shown.aps as any).alert.body, "Asray: you owe me €42.10 for Lisbon");
  assert.equal((shown.aps as any).alert.title, "Payment reminder");
  const android = buildFCMMessage("tok", job, { tripName: "Lisbon", showDetails: false }) as any;
  assert.equal(android.message.notification.body, "Asray reminded you to settle up");
  assert.equal(android.message.data.kind, "payment_reminder");
  // Without safe_body (older rows) the generic text is used.
  const generic = buildAPNsPayload({ ...job, payload: { ...job.payload, safe_body: undefined } }, { showDetails: false });
  assert.equal((generic.aps as any).alert.body, "You have a payment reminder");
});
