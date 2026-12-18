// POST { trip_id, text } -> { items, unparsed }. "Record several payments": turns typed or dictated notes into
// payments for the app to show for review. Nothing is recorded here; the app records each approved item with
// record_settlement. Members only (checked by begin_payment_parse with the caller's JWT), metered in ai_usage.
// The text is sent to the AI provider with store=false and never logged.
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { errorResponse, fromPostgrest, HttpError, json, log, readJson, UUID_PATTERN } from "../_shared/http.ts";
import { adminClient, optionalEnv, requireUser, userClient } from "../_shared/supabase.ts";
import { InvalidPayments, PAYMENTS_SCHEMA, readPayments, validatePaymentText, type TripPerson } from "../_shared/payments.ts";

const MODEL = optionalEnv("PAYMENTS_MODEL") ?? "gpt-4.1-mini";
const TIMEOUT_MS = 30_000;

interface Tokens { input?: number; output?: number }

async function callModel(system: string, user: string, usage: Tokens): Promise<unknown> {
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
        input: [{ role: "system", content: system }, { role: "user", content: user }],
        text: { format: { type: "json_schema", name: "payments", strict: true, schema: PAYMENTS_SCHEMA } },
      }),
    });
    if (response.status === 429 || response.status >= 500) throw new HttpError(503, "ai_unavailable", "The AI reader is busy. Try again in a moment.");
    if (!response.ok) throw new HttpError(502, "ai_rejected", "The AI reader couldn’t process this text.");
    const result = await response.json();
    usage.input = result.usage?.input_tokens;
    usage.output = result.usage?.output_tokens;
    const out = result.output?.flatMap((part: { content?: unknown[] }) => part.content ?? [])
      .find((content: { type?: string }) => content.type === "output_text")?.text;
    if (!out) throw new InvalidPayments("empty output");
    return JSON.parse(out);
  } catch (error) {
    if ((error as Error).name === "AbortError") throw new HttpError(504, "ai_timeout", "Reading the payments took too long.");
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
  const usage: Tokens = {};
  try {
    const client = userClient(request);
    const user = await requireUser(client);
    const body = await readJson<{ trip_id?: string; text?: unknown }>(request, 64 * 1024);
    if (!body.trip_id || !UUID_PATTERN.test(body.trip_id)) throw new HttpError(400, "invalid_trip", "A trip id is required.");
    let text: string;
    try {
      text = validatePaymentText(body.text);
    } catch {
      throw new HttpError(400, "invalid_text", "Write between 3 and 4,000 characters about who paid whom.");
    }

    const begin = await client.rpc("begin_payment_parse", { p_trip_id: body.trip_id });
    if (begin.error?.code === "PGRST202") throw new HttpError(503, "not_available", "Reading payments isn’t available yet.");
    const beginError = fromPostgrest(begin.error);
    if (beginError) throw beginError;
    const job = begin.data as { usage_id: string; base_currency: string; me: string | null; participants: TripPerson[] };
    usageId = job.usage_id;

    const { data: currencyRows } = await client.from("currencies").select("code");
    const currencies = new Set((currencyRows ?? []).map((row: { code: string }) => row.code.trim().toUpperCase()));
    const result = await readPayments(text, {
      participants: job.participants ?? [], me: job.me, baseCurrency: String(job.base_currency).trim(), currencies,
    }, (system, prompt) => callModel(system, prompt, usage));

    await admin.rpc("complete_ai_usage", {
      p_usage_id: usageId, p_outcome: "succeeded", p_model: MODEL, p_latency_ms: Date.now() - started,
      p_input_tokens: usage.input ?? null, p_output_tokens: usage.output ?? null, p_error_code: null,
    });
    log("payment_parse", { outcome: "succeeded", latency_ms: Date.now() - started, items: result.items.length, unparsed: result.unparsed.length, user: user.id });
    return json(result);
  } catch (error) {
    const code = error instanceof InvalidPayments || error instanceof SyntaxError ? "invalid_output" : error instanceof HttpError ? error.code : "internal_error";
    if (usageId) {
      await admin.rpc("complete_ai_usage", {
        p_usage_id: usageId, p_outcome: code === "ai_timeout" ? "timeout" : code === "invalid_output" ? "invalid_output" : "failed",
        p_model: MODEL, p_latency_ms: Date.now() - started, p_input_tokens: usage.input ?? null, p_output_tokens: usage.output ?? null, p_error_code: code,
      });
    }
    log("payment_parse", { outcome: "failed", code, latency_ms: Date.now() - started });
    if (code === "invalid_output") return json({ code, message: "The payments couldn’t be read reliably. Try shorter lines like “Maya paid Sam 40”." }, 422);
    return errorResponse(error);
  }
});
