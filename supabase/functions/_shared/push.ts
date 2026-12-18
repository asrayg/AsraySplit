// APNs payloads and provider-token signing. Payloads are privacy-safe by default: no amounts or
// merchants unless the user enabled lock-screen details.

export interface PushJob {
  id: number;
  user_id: string;
  trip_id: string | null;
  kind: string;
  payload: { trip_id?: string; entity_id?: string | null; kind?: string; activity_id?: number; title?: string; body?: string; safe_body?: string };
}

export interface PushContext {
  tripName?: string;
  actorName?: string;
  description?: string;
  amountText?: string;
  showDetails: boolean;
  quietHours?: { start: string; end: string; timezone: string } | null;
}

const GENERIC: Record<string, string> = {
  expense_created: "A new expense was added",
  expense_updated: "An expense was edited",
  expense_deleted: "An expense was deleted",
  expense_restored: "An expense was restored",
  settlement_recorded: "A payment was recorded",
  settlement_deleted: "A payment was removed",
  member_joined: "Someone joined the trip",
  member_left: "Someone left the trip",
  member_removed: "A member was removed",
  receipt_scanned: "Your receipt is ready to review",
  receipt_scan_failed: "We couldn’t read your receipt",
  alarm_set: "Your trip leader set an alarm for you",
  alarm_changed: "Your trip leader changed an alarm",
  itinerary_updated: "The trip plan was updated",
  photos_expiring: "Trip photos will be removed soon",
  payment_reminder: "You have a payment reminder",
};

export function buildAPNsPayload(job: PushJob, context: PushContext): Record<string, unknown> {
  const generic = GENERIC[job.kind] ?? "Your trip was updated";
  // The database writes readable text into the job (who/what/how much for money, the message for chat).
  // Money text is shown only to people who allowed lock-screen details; chat and photo text always is.
  const isMoney = job.kind.startsWith("expense_") || job.kind.startsWith("settlement_") || job.kind === "payment_reminder";
  // `safe_body` is the database's detail-free wording (e.g. "Asray reminded you to settle up").
  let body = isMoney && !context.showDetails ? (job.payload.safe_body ?? generic) : (job.payload.body ?? generic);
  let title = isMoney && !context.showDetails ? (context.tripName ?? "AsraySplit") : (job.payload.title ?? context.tripName ?? "AsraySplit");
  if (context.showDetails && context.description) {
    body = `${context.actorName ?? "Someone"}: ${context.description}${context.amountText ? ` · ${context.amountText}` : ""}`;
  }
  // Alarm pushes also wake the app in the background so it reschedules the alarm on the phone.
  const isAlarm = job.kind.startsWith("alarm_");
  // A changed plan also wakes the app so it reschedules its "up next" reminders.
  const wakes = isAlarm || job.kind === "itinerary_updated";
  return {
    aps: {
      alert: { title, body },
      sound: "default",
      "thread-id": job.trip_id ?? "general",
      "mutable-content": 0,
      ...(wakes ? { "content-available": 1 } : {}),
      ...(isAlarm ? { "interruption-level": "time-sensitive" } : {}),
    },
    trip_id: job.payload.trip_id ?? job.trip_id,
    entity_id: job.payload.entity_id ?? null,
    kind: job.kind,
  };
}

/** True when `now` falls inside the user's quiet hours (which may wrap past midnight). */
export function inQuietHours(now: Date, quiet: { start: string; end: string; timezone: string } | null | undefined): boolean {
  if (!quiet) return false;
  const parts = new Intl.DateTimeFormat("en-GB", { timeZone: quiet.timezone, hour: "2-digit", minute: "2-digit", hourCycle: "h23" }).format(now);
  const minutes = (text: string) => { const [h, m] = text.split(":").map(Number); return h * 60 + m; };
  const current = minutes(parts), start = minutes(quiet.start.slice(0, 5)), end = minutes(quiet.end.slice(0, 5));
  return start <= end ? current >= start && current < end : current >= start || current < end;
}

function base64url(bytes: Uint8Array | string): string {
  const data = typeof bytes === "string" ? new TextEncoder().encode(bytes) : bytes;
  let binary = "";
  for (const byte of data) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

/** Signs an APNs provider token (ES256) from a .p8 key. Tokens are valid for up to an hour. */
export async function apnsJWT(keyPEM: string, keyId: string, teamId: string, issuedAt = Math.floor(Date.now() / 1000)): Promise<string> {
  const der = Uint8Array.from(atob(keyPEM.replace(/-----[^-]+-----/g, "").replace(/\s+/g, "")), (c) => c.charCodeAt(0));
  const key = await crypto.subtle.importKey("pkcs8", der, { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  const header = base64url(JSON.stringify({ alg: "ES256", kid: keyId }));
  const claims = base64url(JSON.stringify({ iss: teamId, iat: issuedAt }));
  const signature = new Uint8Array(await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, new TextEncoder().encode(`${header}.${claims}`)));
  return `${header}.${claims}.${base64url(signature)}`;
}

/** APNs responses that mean the token is permanently invalid and the device row should be deleted. */
export function isDeadToken(status: number, reason: string | undefined): boolean {
  return status === 410 || (status === 400 && (reason === "BadDeviceToken" || reason === "DeviceTokenNotForTopic"));
}

// ---- Android (Firebase Cloud Messaging HTTP v1) ----

/** Builds an FCM v1 message from the same title/body the APNs payload uses. Data values must be strings. */
export function buildFCMMessage(token: string, job: PushJob, context: PushContext): Record<string, unknown> {
  const apns = buildAPNsPayload(job, context) as { aps: { alert: { title: string; body: string } } };
  const isAlarm = job.kind.startsWith("alarm_");
  const wakes = isAlarm || job.kind === "itinerary_updated";
  return {
    message: {
      token,
      notification: { title: apns.aps.alert.title, body: apns.aps.alert.body },
      data: {
        kind: job.kind,
        trip_id: String(job.payload.trip_id ?? job.trip_id ?? ""),
        entity_id: String(job.payload.entity_id ?? ""),
        wake: wakes ? "1" : "0",
      },
      android: {
        priority: isAlarm ? "high" : "normal",
        collapse_key: `${job.kind}:${job.payload.entity_id ?? job.id}`.slice(0, 64),
        notification: { channel_id: isAlarm ? "trip_alarms_push" : "trip_updates", tag: job.trip_id ?? "general" },
      },
    },
  };
}

export interface FCMServiceAccount { client_email: string; private_key: string; project_id: string; token_uri?: string }

/** Signs the RS256 assertion exchanged for an OAuth access token with the FCM send scope. */
export async function fcmAssertion(account: FCMServiceAccount, issuedAt = Math.floor(Date.now() / 1000)): Promise<string> {
  const der = Uint8Array.from(atob(account.private_key.replace(/-----[^-]+-----/g, "").replace(/\s+/g, "")), (c) => c.charCodeAt(0));
  const key = await crypto.subtle.importKey("pkcs8", der, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["sign"]);
  const header = base64url(JSON.stringify({ alg: "RS256", typ: "JWT" }));
  const claims = base64url(JSON.stringify({
    iss: account.client_email, scope: "https://www.googleapis.com/auth/firebase.messaging",
    aud: account.token_uri ?? "https://oauth2.googleapis.com/token", iat: issuedAt, exp: issuedAt + 3600,
  }));
  const signature = new Uint8Array(await crypto.subtle.sign("RSASSA-PKCS1-v1_5", key, new TextEncoder().encode(`${header}.${claims}`)));
  return `${header}.${claims}.${base64url(signature)}`;
}

/** FCM responses that mean the registration token will never work again. */
export function isDeadFCMToken(status: number, errorCode: string | undefined): boolean {
  // INVALID_ARGUMENT can also mean our message was malformed, so it never deletes a device.
  return status === 404 || errorCode === "UNREGISTERED";
}
