// Reminder emails rendered from email_jobs.data and sent through Resend.
// Pure helpers (rendering, signing) are unit-tested; `sendWithResend` does the network call.

import { fractionDigits } from "./money.ts";

export interface EmailJob {
  id: number;
  user_id: string;
  trip_id: string | null;
  kind: "settle_up_reminder" | "payment_request";
  data: {
    trip_id?: string; trip_name?: string; trip_emoji?: string; currency?: string; amount_minor?: number;
    pay_to?: { name: string; amount_minor: number }[]; requested_by?: string;
  };
}

export interface RenderedEmail { subject: string; html: string; text: string }

export function formatMoney(minor: number, currency: string, locale = "en-US"): string {
  const digits = fractionDigits(currency);
  return new Intl.NumberFormat(locale, { style: "currency", currency, minimumFractionDigits: digits, maximumFractionDigits: digits })
    .format(minor / 10 ** digits);
}

const escapeHTML = (value: string) =>
  value.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;").replace(/'/g, "&#39;");

const ICON = "https://asraysplit.asraygopa.com/img/icon.png";
const FONT = "-apple-system,BlinkMacSystemFont,'SF Pro Text','Segoe UI',Roboto,Helvetica,Arial,sans-serif";

/** The branded frame every AsraySplit email uses (same look as supabase/templates/*.html). `body` and `note` are trusted HTML. */
export function emailLayout(parts: { preheader: string; eyebrow: string; title: string; body: string; note: string }): string {
  return `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="color-scheme" content="light dark"><meta name="supported-color-schemes" content="light dark"><title>${escapeHTML(parts.title)}</title>
<style>@media (prefers-color-scheme: dark){.bg{background:#07110d!important}.card{background:#0f1f18!important}.ink{color:#eaf3ef!important}.muted{color:#9db3aa!important}}
@media (max-width:520px){.pad{padding-left:22px!important;padding-right:22px!important}}</style></head>
<body class="bg" style="margin:0;padding:0;background:#eef3f1;-webkit-text-size-adjust:100%">
<div style="display:none;max-height:0;overflow:hidden;opacity:0;color:transparent">${escapeHTML(parts.preheader)}</div>
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" class="bg" style="background:#eef3f1"><tr><td align="center" style="padding:32px 12px">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="max-width:520px">
<tr><td class="card" style="background:#ffffff;border-radius:24px;overflow:hidden;box-shadow:0 12px 40px rgba(6,61,43,.12)">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0">
<tr><td class="pad" bgcolor="#063d2b" style="background:#063d2b;background-image:linear-gradient(135deg,#041f16 0%,#075a3e 55%,#0fa36f 100%);padding:28px 32px 30px">
<table role="presentation" cellpadding="0" cellspacing="0" border="0"><tr>
<td style="vertical-align:middle"><img src="${ICON}" width="40" height="40" alt="" style="display:block;border-radius:10px;border:0"></td>
<td style="vertical-align:middle;padding-left:12px;font-family:${FONT};font-size:18px;font-weight:700;color:#ffffff">AsraySplit</td></tr></table>
<p style="margin:28px 0 6px;font-family:${FONT};font-size:12px;font-weight:700;letter-spacing:1.6px;text-transform:uppercase;color:#8ff0c6">${escapeHTML(parts.eyebrow)}</p>
<h1 style="margin:0;font-family:${FONT};font-size:28px;line-height:1.2;font-weight:800;letter-spacing:-.6px;color:#ffffff">${escapeHTML(parts.title)}</h1>
</td></tr>
<tr><td class="pad" style="padding:30px 32px 32px;font-family:${FONT}">${parts.body}</td></tr>
</table></td></tr>
<tr><td align="center" class="muted" style="padding:22px 24px 0;font-family:${FONT};font-size:12px;line-height:1.6;color:#6b7f77">${parts.note}<br>
<strong style="color:#0b7f57">AsraySplit</strong> &middot; Split the trip, not the friendship.</td></tr>
</table></td></tr></table></body></html>`;
}

export function renderEmail(job: EmailJob, links: { trip: string; unsubscribe: string }): RenderedEmail {
  const currency = job.data.currency ?? "USD";
  const trip = `${job.data.trip_emoji ?? ""} ${job.data.trip_name ?? "your trip"}`.trim();
  const total = formatMoney(job.data.amount_minor ?? 0, currency);
  const payTo = (job.data.pay_to ?? []).map((p) => ({ name: p.name, amount: formatMoney(p.amount_minor, currency) }));
  const subject = job.kind === "payment_request"
    ? `${job.data.requested_by ?? "A trip member"} sent a reminder for ${job.data.trip_name ?? "your trip"}`
    : `Time to settle up for ${job.data.trip_name ?? "your trip"}`;
  const intro = job.kind === "payment_request"
    ? `${job.data.requested_by ?? "A trip member"} asked for a reminder about ${trip}. You owe ${total}:`
    : `${trip} has ended. You still owe ${total}:`;
  const footer = "AsraySplit doesn’t move money. Pay by cash, bank transfer, Venmo or PayPal, then record the payment in the app.";

  const text = [
    intro,
    ...payTo.map((p) => `• ${p.name}: ${p.amount}`),
    "",
    `Open the trip: ${links.trip}`,
    "",
    footer,
    `Stop reminder emails: ${links.unsubscribe}`,
  ].join("\n");

  const eyebrow = job.kind === "payment_request" ? "Payment reminder" : "Trip wrapped";
  const rows = payTo.map((p) => `<tr>
<td class="ink" style="padding:14px 0;border-bottom:1px solid #e3ece8;font-size:16px;font-weight:600;color:#0b1a14">${escapeHTML(p.name)}</td>
<td class="ink" align="right" style="padding:14px 0;border-bottom:1px solid #e3ece8;font-size:16px;font-weight:700;color:#b4471c;font-variant-numeric:tabular-nums">${escapeHTML(p.amount)}</td>
</tr>`).join("");
  const body = `<p class="ink" style="margin:0 0 6px;font-size:16px;line-height:1.55;color:#0b1a14">${escapeHTML(intro)}</p>
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="margin:8px 0 0">${rows}</table>
<table role="presentation" cellpadding="0" cellspacing="0" border="0" style="margin:26px 0 0"><tr>
<td bgcolor="#0b7f57" style="border-radius:14px;background:#0b7f57"><a href="${escapeHTML(links.trip)}" style="display:inline-block;padding:14px 24px;font-size:16px;font-weight:700;color:#ffffff;text-decoration:none;border-radius:14px">Open the trip &rarr;</a></td>
</tr></table>
<p class="muted" style="margin:26px 0 0;font-size:13px;line-height:1.55;color:#6b7f77">${escapeHTML(footer)}</p>`;
  const html = emailLayout({
    preheader: `You owe ${total} for ${job.data.trip_name ?? "your trip"}`,
    eyebrow,
    title: `You owe ${total}`,
    body,
    note: `<a href="${escapeHTML(links.unsubscribe)}" style="color:#6b7f77">Stop reminder emails</a>`,
  });
  return { subject, html, text };
}

async function hmac(secret: string, message: string): Promise<string> {
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const signature = new Uint8Array(await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(message)));
  return Array.from(signature, (byte) => byte.toString(16).padStart(2, "0")).join("");
}

/** Signed one-click unsubscribe link (no login needed, can't be forged for other users). */
export async function unsubscribeURL(base: string, userId: string, secret: string): Promise<string> {
  return `${base}?u=${encodeURIComponent(userId)}&s=${await hmac(secret, `unsubscribe:${userId}`)}`;
}

export async function verifyUnsubscribe(userId: string, signature: string, secret: string): Promise<boolean> {
  const expected = await hmac(secret, `unsubscribe:${userId}`);
  if (expected.length !== signature.length) return false;
  let diff = 0;
  for (let i = 0; i < expected.length; i++) diff |= expected.charCodeAt(i) ^ signature.charCodeAt(i);
  return diff === 0;
}

/** Sends one email. The idempotency key makes a retried job a no-op at Resend for 24 hours. */
export async function sendWithResend(apiKey: string, message: {
  from: string; to: string; subject: string; html: string; text: string; unsubscribe: string; idempotencyKey: string; tags: Record<string, string>;
}): Promise<{ ok: true; id: string } | { ok: false; status: number; retryable: boolean; error: string }> {
  const response = await fetch("https://api.resend.com/emails", {
    method: "POST",
    headers: { Authorization: `Bearer ${apiKey}`, "Content-Type": "application/json", "Idempotency-Key": message.idempotencyKey },
    body: JSON.stringify({
      from: message.from,
      to: [message.to],
      subject: message.subject,
      html: message.html,
      text: message.text,
      headers: { "List-Unsubscribe": `<${message.unsubscribe}>`, "List-Unsubscribe-Post": "List-Unsubscribe=One-Click" },
      tags: Object.entries(message.tags).map(([name, value]) => ({ name, value })),
    }),
  });
  if (response.ok) return { ok: true, id: (await response.json()).id ?? "" };
  const body = await response.json().catch(() => ({})) as { name?: string; message?: string };
  return { ok: false, status: response.status, retryable: response.status === 429 || response.status >= 500, error: body.name ?? `status_${response.status}` };
}
