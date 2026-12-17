// Itinerary text → days/items, for the cloud reader. The model output is untrusted: `normalizeItinerary`
// enforces the same limits as the database, and the app validates and shows it for review again.

export const ITINERARY_PROMPT = `You turn a travel itinerary into days and items, exactly as written.
Rules:
- One day per date or day heading, in the order given. Use YYYY-MM-DD dates; use the trip's years for dates without one. If a day has no date, use "".
- One item per activity. "time" is the start time as written (like "9:30 AM"), or "" if none.
- "place" is a specific venue, landmark or address if one is named, else "". Never guess a place.
- "notes" holds the extra lines under an item (details, bullet points), else "".
- Never invent days, times, places or activities that are not in the text. Leave out page numbers and headers.`;

export const ITINERARY_SCHEMA = {
  type: "object",
  additionalProperties: false,
  required: ["days"],
  properties: {
    days: {
      type: "array",
      items: {
        type: "object",
        additionalProperties: false,
        required: ["date", "title", "items"],
        properties: {
          date: { type: "string" },
          title: { type: "string" },
          items: {
            type: "array",
            items: {
              type: "object",
              additionalProperties: false,
              required: ["time", "title", "place", "notes"],
              properties: { time: { type: "string" }, title: { type: "string" }, place: { type: "string" }, notes: { type: "string" } },
            },
          },
        },
      },
    },
  },
} as const;

export class InvalidItinerary extends Error {}

export interface ItineraryItemOut { time: string | null; title: string; place: string | null; notes: string | null }
export interface ItineraryDayOut { date: string | null; title: string | null; items: ItineraryItemOut[] }

const clip = (value: unknown, max: number): string | null => {
  if (typeof value !== "string") return null;
  const trimmed = value.trim();
  return trimmed ? trimmed.slice(0, max) : null;
};

function realDate(value: unknown): string | null {
  const text = clip(value, 10);
  if (!text || !/^\d{4}-\d{2}-\d{2}$/.test(text)) return null;
  const date = new Date(`${text}T00:00:00Z`);
  return !Number.isNaN(date.getTime()) && date.toISOString().slice(0, 10) === text ? text : null;
}

/** Shapes and caps model output: ≤90 days, ≤60 items a day, the database's field lengths, no empty items. */
export function normalizeItinerary(output: unknown): ItineraryDayOut[] {
  const days = (output as { days?: unknown })?.days;
  if (!Array.isArray(days)) throw new InvalidItinerary("days missing");
  return days.slice(0, 90).flatMap((day) => {
    if (!day || typeof day !== "object") return [];
    const raw = day as Record<string, unknown>;
    const items = (Array.isArray(raw.items) ? raw.items : []).flatMap((item) => {
      if (!item || typeof item !== "object") return [];
      const i = item as Record<string, unknown>;
      const title = clip(i.title, 200);
      return title ? [{ time: clip(i.time, 20), title, place: clip(i.place, 300), notes: clip(i.notes, 2000) }] : [];
    }).slice(0, 60);
    const title = clip(raw.title, 200);
    return items.length || title ? [{ date: realDate(raw.date), title, items }] : [];
  });
}
