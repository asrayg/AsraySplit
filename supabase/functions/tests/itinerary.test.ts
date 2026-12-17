import assert from "node:assert/strict";
import { InvalidItinerary, normalizeItinerary } from "../_shared/itinerary.ts";

Deno.test("itinerary output is shaped and capped", () => {
  const days = normalizeItinerary({
    days: [
      { date: "2026-12-18", title: " Belém ", items: [
        { time: "9:30 AM", title: " Pastéis ", place: "Pastéis de Belém", notes: "" },
        { time: "", title: "   ", place: "", notes: "" },
        { time: "x".repeat(40), title: "t".repeat(300), place: "", notes: "" },
      ] },
      { date: "2026-02-30", title: "", items: [{ time: "", title: "Bad date", place: "", notes: "" }] },
      { date: "", title: "", items: [] },
      "nonsense",
    ],
  });
  assert.equal(days.length, 2, "empty and non-object days dropped");
  assert.equal(days[0].title, "Belém");
  assert.equal(days[0].items.length, 2, "blank titles dropped");
  assert.equal(days[0].items[0].place, "Pastéis de Belém");
  assert.equal(days[0].items[0].notes, null);
  assert.equal(days[0].items[1].time?.length, 20);
  assert.equal(days[0].items[1].title.length, 200);
  assert.equal(days[1].date, null, "impossible dates become undated");
});

Deno.test("itinerary output without days is rejected", () => {
  assert.throws(() => normalizeItinerary({}), InvalidItinerary);
  assert.throws(() => normalizeItinerary(null), InvalidItinerary);
});

Deno.test("at most 90 days and 60 items a day", () => {
  const item = { time: "", title: "x", place: "", notes: "" };
  const days = normalizeItinerary({ days: Array.from({ length: 95 }, () => ({ date: "", title: "d", items: Array(70).fill(item) })) });
  assert.equal(days.length, 90);
  assert.equal(days[0].items.length, 60);
});
