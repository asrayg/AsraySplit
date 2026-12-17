// POST { trip_id, text } -> { days }. The cloud fallback for "Import itinerary" when the iPhone's own model
// can't help. Only people who can edit the plan may call it, metered in ai_usage. The text is sent to the AI
// provider with store=false and never logged.
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { errorResponse, fromPostgrest, HttpError, json, log, readJson, UUID_PATTERN } from "../_shared/http.ts";
import { adminClient, optionalEnv, requireUser, userClient } from "../_shared/supabase.ts";
import { InvalidItinerary, ITINERARY_PROMPT, ITINERARY_SCHEMA, normalizeItinerary } from "../_shared/itinerary.ts";

const MODEL = optionalEnv("ITINERARY_MODEL") ?? "gpt-4.1-mini";
const TIMEOUT_MS = 60_000;
const MAX_TEXT = 40_000;

async function callModel(text: string, dates: string): Promise<{ output: unknown; inputTokens?: number; outputTokens?: number }> {
  const apiKey = optionalEnv("OPENAI_API_KEY");
  if (!apiKey) throw new HttpError(503, "ai_not_configured", "The AI reader isn’t set up.");
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), TIMEOUT_MS);
  try {
    const response = await fetch("https://api.openai.com/v1/responses", {
      method: "POST",
      signal: controller.signal,
      headers: { Authorization: `Bearer ${apiKey}`, "Content-Type": "application/json" },
      body: JSON.stringify({
        model: MODEL,
        store: false,
        input: [
          { role: "system", content: ITINERARY_PROMPT + (dates ? `\nThe trip runs ${dates}.` : "") },
          { role: "user", content: `Itinerary text:\n${text}` },
        ],
        text: { format: { type: "json_schema", name: "itinerary", strict: true, schema: ITINERARY_SCHEMA } },
      }),
    });
    if (response.status === 429 || response.status >= 500) throw new HttpError(503, "ai_unavailable", "The AI reader is busy.");
    if (!response.ok) throw new HttpError(502, "ai_rejected", "The AI reader couldn’t process this text.");
    const result = await response.json();
    const out = result.output?.flatMap((part: { content?: unknown[] }) => part.content ?? [])
      .find((content: { type?: string }) => content.type === "output_text")?.text;
    if (!out) throw new InvalidItinerary("empty output");
    return { output: JSON.parse(out), inputTokens: result.usage?.input_tokens, outputTokens: result.usage?.output_tokens };
  } catch (error) {
    if ((error as Error).name === "AbortError") throw new HttpError(504, "ai_timeout", "Reading the plan took too long.");
    throw error;
  } finally {
    clearTimeout(timer);
  }
}

Deno.serve(async (request) => {
  if (request.method !== "POST") return json({ code: "method_not_allowed", message: "Use POST." }, 405);
  const started = Date.now();
  let usageId: string | undefined;
  const admin = adminClient();
  try {
    const client = userClient(request);
    const user = await requireUser(client);
    const body = await readJson<{ trip_id?: string; text?: string }>(request, 256 * 1024);
    if (!body.trip_id || !UUID_PATTERN.test(body.trip_id)) throw new HttpError(400, "invalid_trip", "A trip id is required.");
    const text = typeof body.text === "string" ? body.text.trim().slice(0, MAX_TEXT) : "";
    if (text.length < 10) throw new HttpError(400, "invalid_text", "There’s no plan text to read.");

    const begin = await client.rpc("begin_itinerary_parse", { p_trip_id: body.trip_id });
    const beginError = fromPostgrest(begin.error);
    if (beginError) throw beginError;
    const job = begin.data as { usage_id: string; start_date?: string | null; end_date?: string | null };
    usageId = job.usage_id;

    const dates = [job.start_date, job.end_date].filter(Boolean).join(" to ");
    const { output, inputTokens, outputTokens } = await callModel(text, dates);
    const days = normalizeItinerary(output);
    await admin.rpc("complete_ai_usage", {
      p_usage_id: usageId, p_outcome: "succeeded", p_model: MODEL, p_latency_ms: Date.now() - started,
      p_input_tokens: inputTokens ?? null, p_output_tokens: outputTokens ?? null, p_error_code: null,
    });
    log("itinerary_parse", { outcome: "succeeded", latency_ms: Date.now() - started, days: days.length, user: user.id });
    return json({ days });
  } catch (error) {
    const code = error instanceof InvalidItinerary || error instanceof SyntaxError ? "invalid_output" : error instanceof HttpError ? error.code : "internal_error";
    if (usageId) {
      await admin.rpc("complete_ai_usage", {
        p_usage_id: usageId, p_outcome: code === "ai_timeout" ? "timeout" : code === "invalid_output" ? "invalid_output" : "failed",
        p_model: MODEL, p_latency_ms: Date.now() - started, p_input_tokens: null, p_output_tokens: null, p_error_code: code,
      });
    }
    log("itinerary_parse", { outcome: "failed", code, latency_ms: Date.now() - started });
    if (code === "invalid_output") return json({ code, message: "The plan couldn’t be read reliably." }, 422);
    return errorResponse(error);
  }
});
