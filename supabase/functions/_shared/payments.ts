// Free text ("maya venmo'd sam 40, jordan paid me back 25 cash") → payments to review, for "Record several
// payments". The model output is untrusted: `normalizePayments` checks every id, amount, currency and method,
// and the app shows the result for review before anything is recorded through record_settlement.
import { isCurrencyCode, toMinorUnits } from "./money.ts";

/** settlements.method values (supabase/migrations/20261020000300_ledger.sql). */
export const PAYMENT_METHODS = ["cash", "card", "bank_transfer", "venmo", "paypal", "other"] as const;
export type PaymentMethod = (typeof PAYMENT_METHODS)[number];

export const MAX_PAYMENT_TEXT = 4000;
export const MAX_PAYMENT_ITEMS = 50;

export interface TripPerson { id: string; display_name: string }

export interface ParseContext {
  participants: TripPerson[];
  /** The caller's participant id ("me", "I"). */
  me: string | null;
  baseCurrency: string;
  /** Currencies the database accepts (public.currencies). Empty = only check the shape. */
  currencies?: Set<string>;
}

export interface ParsedPayment {
  from_participant_id: string;
  to_participant_id: string;
  amount_minor: number;
  currency: string;
  method: PaymentMethod;
  note: string | null;
  source_text: string;
  confidence: "high" | "low";
}

export interface ParsedPayments { items: ParsedPayment[]; unparsed: string[] }

export const PAYMENTS_PROMPT = `You read notes about money people in a travel group already paid each other back, and list each payment.
You get the people in the trip as references like "P1" with their names; "ME" is the person writing.
Rules:
- One item per payment: who paid ("from") and who received it ("to"), as references from the list. Use "ME" for I/me/my.
- "X paid Y", "X venmo'd Y", "X sent Y", "X paid Y back" → from X to Y. "X got 20 from Y" → from Y to X.
- Match nicknames, typos and first names to the closest person. If you are not sure which person is meant, still pick the closest one and set confidence "low".
- "amount" is the number exactly as written, like "40" or "12.50". "currency" is the ISO code only if the text names one (€, euros → EUR; $ → USD; £ → GBP), else "".
- "method": venmo, paypal, cash, card, bank_transfer (Zelle, bank, wire, transfer, Revolut, Wise) or other (Cash App, Apple Cash, anything else). Use "cash" if none is mentioned.
- "note": a short note only if the text says what it was for (like "for dinner"), else "".
- "source_text": the words this payment came from, copied from the text.
- Text you can't turn into a payment between two people with an amount goes in "unparsed", copied as written. Never invent people, amounts or payments.`;

export const PAYMENTS_SCHEMA = {
  type: "object",
  additionalProperties: false,
  required: ["items", "unparsed"],
  properties: {
    items: {
      type: "array",
      items: {
        type: "object",
        additionalProperties: false,
        required: ["from", "to", "from_name", "to_name", "amount", "currency", "method", "note", "source_text", "confidence"],
        properties: {
          from: { type: "string" },
          to: { type: "string" },
          from_name: { type: "string" },
          to_name: { type: "string" },
          amount: { type: "string" },
          currency: { type: "string" },
          method: { type: "string", enum: [...PAYMENT_METHODS] },
          note: { type: "string" },
          source_text: { type: "string" },
          confidence: { type: "string", enum: ["high", "low"] },
        },
      },
    },
    unparsed: { type: "array", items: { type: "string" } },
  },
} as const;

export class InvalidPayments extends Error {}

/** The people list the model sees: short references instead of ids, so it can't invent an id. */
export function peopleForModel(context: ParseContext): { text: string; refs: Map<string, string> } {
  const refs = new Map<string, string>();
  const lines = context.participants.map((person, index) => {
    const ref = `P${index + 1}`;
    refs.set(ref, person.id);
    return `${ref}: ${person.display_name.replace(/[\r\n]+/g, " ").slice(0, 60)}${person.id === context.me ? " (ME)" : ""}`;
  });
  if (context.me) refs.set("ME", context.me);
  return { text: lines.join("\n"), refs };
}

const clip = (value: unknown, max: number): string | null => {
  if (typeof value !== "string") return null;
  const trimmed = value.replace(/[\u0000-\u001f\u007f]+/g, " ").replace(/\s+/g, " ").trim();
  return trimmed ? trimmed.slice(0, max) : null;
};

/** Lowercase, no accents or punctuation: "Zoë-Ann" → "zoeann". */
export function foldName(value: string): string {
  return value.normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase().replace(/[^\p{L}\p{N}]+/gu, "");
}

function distance(a: string, b: string): number {
  const row = Array.from({ length: b.length + 1 }, (_, i) => i);
  for (let i = 1; i <= a.length; i++) {
    let previous = row[0];
    row[0] = i;
    for (let j = 1; j <= b.length; j++) {
      const current = row[j];
      row[j] = Math.min(row[j] + 1, row[j - 1] + 1, previous + (a[i - 1] === b[j - 1] ? 0 : 1));
      previous = current;
    }
  }
  return row[b.length];
}

const SELF = new Set(["me", "i", "myself", "my", "im"]);

/**
 * Matches a name as written to one trip participant. Returns the id and whether the match is certain
 * (exact full or first name) or a guess (prefix/typo); null when nobody or more than one person fits.
 */
export function matchPerson(written: string, context: ParseContext): { id: string; certain: boolean } | null {
  const name = foldName(written);
  if (!name) return null;
  if (SELF.has(name)) return context.me ? { id: context.me, certain: true } : null;
  const people = context.participants.map((p) => ({
    id: p.id, full: foldName(p.display_name), first: foldName(p.display_name.trim().split(/\s+/)[0] ?? ""),
  }));
  const unique = (list: typeof people) => (new Set(list.map((p) => p.id)).size === 1 ? list[0].id : null);
  const exact = people.filter((p) => p.full === name || p.first === name);
  if (exact.length) {
    const id = unique(exact);
    return id ? { id, certain: true } : null;
  }
  const prefix = people.filter((p) => name.length >= 2 && (p.full.startsWith(name) || p.first.startsWith(name) || (name.startsWith(p.first) && p.first.length >= 3)));
  if (prefix.length) {
    const id = unique(prefix);
    return id ? { id, certain: false } : null;
  }
  const budget = name.length <= 4 ? 1 : 2;
  const close = people.filter((p) => Math.min(distance(name, p.first), distance(name, p.full)) <= budget);
  const id = close.length ? unique(close) : null;
  return id ? { id, certain: false } : null;
}

function resolve(ref: unknown, written: unknown, refs: Map<string, string>, context: ParseContext): { id: string; certain: boolean } | null {
  const key = typeof ref === "string" ? ref.trim().toUpperCase() : "";
  const byRef = refs.get(key);
  // Trust the model's reference only if the name it read agrees with that person (or it named nobody).
  if (byRef) {
    const name = clip(written, 60);
    if (!name) return { id: byRef, certain: true };
    const check = matchPerson(name, context);
    if (!check || check.id === byRef) return { id: byRef, certain: !!check?.certain || key === "ME" };
    return { id: check.id, certain: false };
  }
  const name = clip(written, 60);
  return name ? matchPerson(name, context) : null;
}

const METHOD_ALIASES: Record<string, PaymentMethod> = {
  zelle: "bank_transfer", bank: "bank_transfer", "bank transfer": "bank_transfer", wire: "bank_transfer", transfer: "bank_transfer",
  revolut: "bank_transfer", wise: "bank_transfer", venmo: "venmo", paypal: "paypal", cash: "cash", card: "card",
};

export function normalizeMethod(value: unknown): PaymentMethod {
  const text = typeof value === "string" ? value.trim().toLowerCase().replace(/_/g, " ") : "";
  if ((PAYMENT_METHODS as readonly string[]).includes(text.replace(/ /g, "_"))) return text.replace(/ /g, "_") as PaymentMethod;
  return METHOD_ALIASES[text] ?? (text ? "other" : "cash");
}

/** Validates model output against the trip. Anything that isn't a clean payment ends up in `unparsed`. */
export function normalizePayments(output: unknown, context: ParseContext): ParsedPayments {
  const raw = output as { items?: unknown; unparsed?: unknown } | null;
  if (!raw || typeof raw !== "object" || !Array.isArray(raw.items)) throw new InvalidPayments("items missing");
  const { refs } = peopleForModel(context);
  const ids = new Set(context.participants.map((p) => p.id));
  if (context.me) ids.add(context.me);
  const items: ParsedPayment[] = [];
  const unparsed: string[] = [];
  const reject = (source: string | null) => { if (source) unparsed.push(source); };

  for (const entry of raw.items.slice(0, MAX_PAYMENT_ITEMS * 2)) {
    if (!entry || typeof entry !== "object") continue;
    const item = entry as Record<string, unknown>;
    const source = clip(item.source_text, 300);
    const from = resolve(item.from, item.from_name, refs, context);
    const to = resolve(item.to, item.to_name, refs, context);
    if (!from || !to || !ids.has(from.id) || !ids.has(to.id) || from.id === to.id) { reject(source); continue; }

    const written = clip(item.currency, 8);
    const currency = written ? written.toUpperCase() : context.baseCurrency.toUpperCase();
    if (!isCurrencyCode(currency) || (context.currencies?.size && !context.currencies.has(currency))) { reject(source); continue; }
    const amount = toMinorUnits(typeof item.amount === "string" || typeof item.amount === "number" ? item.amount : null, currency);
    if (amount === null || amount <= 0) { reject(source); continue; }

    if (items.length >= MAX_PAYMENT_ITEMS) { reject(source); continue; }
    items.push({
      from_participant_id: from.id,
      to_participant_id: to.id,
      amount_minor: amount,
      currency,
      method: normalizeMethod(item.method),
      note: clip(item.note, 200),
      source_text: source ?? "",
      // Low when the model or the name match wasn't sure, or the amount isn't in the trip's currency.
      confidence: item.confidence === "high" && from.certain && to.certain && currency === context.baseCurrency.toUpperCase() ? "high" : "low",
    });
  }
  if (Array.isArray(raw.unparsed)) {
    for (const line of raw.unparsed) {
      const text = clip(line, 300);
      if (text && !unparsed.includes(text)) unparsed.push(text);
    }
  }
  return { items, unparsed: unparsed.slice(0, MAX_PAYMENT_ITEMS) };
}

/** Validates the request body; returns the trimmed text. */
export function validatePaymentText(value: unknown): string {
  if (typeof value !== "string") throw new InvalidPayments("text missing");
  const text = value.trim();
  if (text.length < 3) throw new InvalidPayments("text too short");
  if (text.length > MAX_PAYMENT_TEXT) throw new InvalidPayments("text too long");
  return text;
}

/** The model's messages for one request. */
export function paymentMessages(text: string, context: ParseContext): { system: string; user: string } {
  const { text: people } = peopleForModel(context);
  return {
    system: `${PAYMENTS_PROMPT}\nThe trip's currency is ${context.baseCurrency.toUpperCase()}.`,
    user: `People in the trip:\n${people}\n\nNotes:\n${text}`,
  };
}

/** Text → validated payments, with the model injected (tests pass a fake). */
export async function readPayments(
  text: string, context: ParseContext, model: (system: string, user: string) => Promise<unknown>,
): Promise<ParsedPayments> {
  const { system, user } = paymentMessages(validatePaymentText(text), context);
  return normalizePayments(await model(system, user), context);
}
