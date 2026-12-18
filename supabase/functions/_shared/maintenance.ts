import type { SupabaseClient } from "jsr:@supabase/supabase-js@2";
import { apnsJWT, buildAPNsPayload, buildFCMMessage, fcmAssertion, inQuietHours, isDeadFCMToken, isDeadToken, type FCMServiceAccount, type PushJob } from "./push.ts";
import { log } from "./http.ts";
import { renderEmail, sendWithResend, unsubscribeURL, type EmailJob } from "./email.ts";
import { optionalEnv } from "./supabase.ts";

/** Deletes storage objects whose database rows are gone (receipt/trip/account deletion). */
export async function drainStorageCleanup(admin: SupabaseClient, limit = 200): Promise<number> {
  const { data, error } = await admin.rpc("claim_storage_cleanup", { p_limit: limit });
  if (error || !data?.length) return 0;
  const rows = data as { id: number; bucket_id: string; object_path: string }[];
  const byBucket = new Map<string, typeof rows>();
  for (const row of rows) byBucket.set(row.bucket_id, [...(byBucket.get(row.bucket_id) ?? []), row]);
  let removed = 0;
  for (const [bucket, items] of byBucket) {
    const result = await admin.storage.from(bucket).remove(items.map((item) => item.object_path));
    await admin.rpc("finish_storage_cleanup", { p_ids: items.map((item) => item.id), p_error: result.error ? "remove_failed" : null });
    if (!result.error) removed += items.length;
  }
  return removed;
}

let cachedToken: { value: string; issuedAt: number } | null = null;

async function providerToken(): Promise<string | null> {
  const key = optionalEnv("APNS_PRIVATE_KEY"), keyId = optionalEnv("APNS_KEY_ID"), teamId = optionalEnv("APNS_TEAM_ID");
  if (!key || !keyId || !teamId) return null;
  const now = Math.floor(Date.now() / 1000);
  if (!cachedToken || now - cachedToken.issuedAt > 40 * 60) cachedToken = { value: await apnsJWT(key, keyId, teamId, now), issuedAt: now };
  return cachedToken.value;
}

let cachedFCM: { value: string; expiresAt: number; project: string } | null = null;

/** OAuth access token for FCM from the FCM_SERVICE_ACCOUNT_B64 secret, or null when Android push isn't configured. */
async function fcmToken(): Promise<{ token: string; project: string } | null> {
  const encoded = optionalEnv("FCM_SERVICE_ACCOUNT_B64");
  if (!encoded) return null;
  const now = Math.floor(Date.now() / 1000);
  if (cachedFCM && cachedFCM.expiresAt - now > 300) return { token: cachedFCM.value, project: cachedFCM.project };
  const account = JSON.parse(atob(encoded)) as FCMServiceAccount;
  const response = await fetch(account.token_uri ?? "https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({ grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer", assertion: await fcmAssertion(account, now) }),
  });
  if (!response.ok) { log("fcm_token_failed", { status: response.status }); return null; }
  const body = await response.json() as { access_token: string; expires_in: number };
  cachedFCM = { value: body.access_token, expiresAt: now + body.expires_in, project: account.project_id };
  return { token: cachedFCM.value, project: cachedFCM.project };
}

/** Sends due push jobs. Claiming uses SKIP LOCKED, and dedupe keys make replays harmless. */
export async function dispatchPush(admin: SupabaseClient, limit = 100): Promise<{ sent: number; failed: number; skipped: number }> {
  const stats = { sent: 0, failed: 0, skipped: 0 };
  const [token, fcm] = await Promise.all([providerToken(), fcmToken()]);
  const { data, error } = await admin.rpc("claim_push_jobs", { p_limit: limit });
  if (error || !data?.length) return stats;
  for (const job of data as PushJob[]) {
    if (!token && !fcm) {
      await admin.rpc("finish_push_job", { p_job_id: job.id, p_status: "skipped", p_error: "push_not_configured" });
      stats.skipped++;
      continue;
    }
    const [{ data: allDevices }, { data: prefs }, { data: trip }] = await Promise.all([
      admin.from("devices").select("apns_token, environment, bundle_id, platform").eq("user_id", job.user_id),
      admin.from("notification_preferences").select("show_details_on_lock_screen, quiet_hours_start, quiet_hours_end, timezone, push_enabled").eq("user_id", job.user_id).maybeSingle(),
      job.trip_id ? admin.from("trips").select("name").eq("id", job.trip_id).maybeSingle() : Promise.resolve({ data: null }),
    ]);
    // Only devices we can actually reach with the credentials configured.
    const devices = (allDevices ?? []).filter((d) => (d.platform === "android" ? !!fcm : !!token));
    const quiet = prefs?.quiet_hours_start && prefs?.quiet_hours_end ? { start: prefs.quiet_hours_start, end: prefs.quiet_hours_end, timezone: prefs.timezone ?? "UTC" } : null;
    if (prefs?.push_enabled === false || !devices.length || inQuietHours(new Date(), quiet)) {
      await admin.rpc("finish_push_job", { p_job_id: job.id, p_status: "skipped", p_error: null });
      stats.skipped++;
      continue;
    }
    const context = { tripName: trip?.name, showDetails: prefs?.show_details_on_lock_screen === true };
    const payload = buildAPNsPayload(job, context);
    let delivered = false, lastError: string | null = null;
    for (const device of devices) {
      if (device.platform === "android" && fcm) {
        const response = await fetch(`https://fcm.googleapis.com/v1/projects/${fcm.project}/messages:send`, {
          method: "POST",
          headers: { authorization: `Bearer ${fcm.token}`, "content-type": "application/json" },
          body: JSON.stringify(buildFCMMessage(device.apns_token, job, context)),
        });
        if (response.ok) { delivered = true; continue; }
        const body = await response.json().catch(() => ({})) as { error?: { status?: string; details?: { errorCode?: string }[] } };
        const code = body.error?.details?.find((d) => d.errorCode)?.errorCode ?? body.error?.status;
        if (isDeadFCMToken(response.status, code)) await admin.from("devices").delete().eq("apns_token", device.apns_token);
        lastError = code ?? `fcm_status_${response.status}`;
        continue;
      }
      const host = device.environment === "production" ? "https://api.push.apple.com" : "https://api.sandbox.push.apple.com";
      const response = await fetch(`${host}/3/device/${device.apns_token}`, {
        method: "POST",
        headers: {
          authorization: `bearer ${token}`, "apns-topic": device.bundle_id, "apns-push-type": "alert",
          "apns-collapse-id": `${job.kind}:${job.payload.entity_id ?? job.id}`.slice(0, 64), "content-type": "application/json",
        },
        body: JSON.stringify(payload),
      });
      if (response.ok) { delivered = true; continue; }
      const reason = (await response.json().catch(() => ({}))).reason as string | undefined;
      if (isDeadToken(response.status, reason)) await admin.from("devices").delete().eq("apns_token", device.apns_token);
      lastError = reason ?? `status_${response.status}`;
    }
    await admin.rpc("finish_push_job", { p_job_id: job.id, p_status: delivered ? "sent" : "failed", p_error: delivered ? null : lastError });
    delivered ? stats.sent++ : stats.failed++;
  }
  log("push_dispatch", stats);
  return stats;
}

/** Sends due reminder emails through Resend. Skipped (not failed) when Resend isn't configured. */
export async function dispatchEmail(admin: SupabaseClient, limit = 50): Promise<{ sent: number; failed: number; skipped: number }> {
  const stats = { sent: 0, failed: 0, skipped: 0 };
  const apiKey = optionalEnv("RESEND_API_KEY"), from = optionalEnv("EMAIL_FROM"), secret = optionalEnv("EMAIL_LINK_SECRET");
  const { data, error } = await admin.rpc("claim_email_jobs", { p_limit: limit });
  if (error || !data?.length) return stats;
  const webBase = `https://${optionalEnv("INVITE_HOST") ?? "asraysplit.asraygopa.com"}`;
  const functionsBase = `${optionalEnv("SUPABASE_URL")}/functions/v1`;
  for (const job of data as EmailJob[]) {
    if (!apiKey || !from || !secret) {
      await admin.rpc("finish_email_job", { p_job_id: job.id, p_status: "skipped", p_error: "email_not_configured" });
      stats.skipped++;
      continue;
    }
    const { data: user } = await admin.auth.admin.getUserById(job.user_id);
    const { data: prefs } = await admin.from("notification_preferences").select("email_reminders").eq("user_id", job.user_id).maybeSingle();
    const email = user?.user?.email;
    // Apple "Hide My Email" relay addresses work; users without an email (none today) are skipped.
    if (!email || prefs?.email_reminders === false) {
      await admin.rpc("finish_email_job", { p_job_id: job.id, p_status: "skipped", p_error: email ? "opted_out" : "no_email" });
      stats.skipped++;
      continue;
    }
    const unsubscribe = await unsubscribeURL(`${functionsBase}/email-unsubscribe`, job.user_id, secret);
    const rendered = renderEmail(job, { trip: `${webBase}/trip/${job.trip_id}/balances`, unsubscribe });
    const result = await sendWithResend(apiKey, {
      from, to: email, ...rendered, unsubscribe, idempotencyKey: `email-job-${job.id}`, tags: { kind: job.kind },
    });
    if (result.ok) {
      await admin.rpc("finish_email_job", { p_job_id: job.id, p_status: "sent", p_error: null, p_provider_id: result.id });
      stats.sent++;
    } else {
      await admin.rpc("finish_email_job", { p_job_id: job.id, p_status: result.retryable ? "failed" : "skipped", p_error: result.error });
      result.retryable ? stats.failed++ : stats.skipped++;
    }
  }
  log("email_dispatch", stats);
  return stats;
}
