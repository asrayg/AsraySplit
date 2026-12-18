# Operations runbook

## Environments

| | Bundle ID | Supabase project | Config |
| --- | --- | --- | --- |
| Debug | com.asray.AsraySplit.debug | local (`supabase start`) or none (demo) | `Config/Secrets.Debug.xcconfig` |
| Staging | com.asray.AsraySplit.staging | staging | `Config/Secrets.Staging.xcconfig` |
| Release | com.asray.AsraySplit | production | `Config/Secrets.Release.xcconfig` |

Only `SUPABASE_HOST` and the **publishable** key go in xcconfigs. Never the service-role key or AI keys.

## Deploying the backend

```sh
supabase link --project-ref <ref>
supabase db push                    # applies supabase/migrations in order
supabase functions deploy scan-receipt exchange-rates delete-account maintenance
supabase secrets set OPENAI_API_KEY=... RECEIPT_MODEL=gpt-4.1-mini \
  APNS_TEAM_ID=... APNS_KEY_ID=... APNS_PRIVATE_KEY="$(cat AuthKey.p8)" \
  APPLE_TEAM_ID=... APPLE_KEY_ID=... APPLE_CLIENT_ID=com.asray.AsraySplit APPLE_PRIVATE_KEY="$(cat SIWA.p8)"
```

### Email (Resend)

1. In Resend, add and verify your sending domain (SPF + DKIM DNS records; add a DMARC record too).
2. Create an API key with "Sending access" only.
3. Set function secrets and push auth config:

```sh
supabase secrets set RESEND_API_KEY=re_... EMAIL_FROM="Asray Split <asraysplit@asraygopa.com>" \
  EMAIL_LINK_SECRET="$(openssl rand -hex 32)" INVITE_HOST=asraysplit.asraygopa.com
# Auth emails (magic links): set SMTP in Dashboard → Authentication → Emails → SMTP (smtp.resend.com:465, user
# "resend", password = the API key). Avoid `supabase config push` unless APPLE_CLIENT_ID/APPLE_SIGNIN_SECRET hold
# the real values: it uploads the whole [auth] section and would overwrite Sign in with Apple.
supabase functions deploy email-unsubscribe maintenance
```

Reminder emails: a daily cron (`settle-up-reminders`, 17:00 UTC) queues one email every 3 days, at most 3
per trip, to members who still owe money a day after the trip ends. The "Remind" swipe action on Balances
queues one immediately (max once per debtor per trip per day). Emails carry a signed one-click unsubscribe
link (`List-Unsubscribe` + `email-unsubscribe` function) and respect the in-app "Email me settle-up
reminders" toggle. Without `RESEND_API_KEY` jobs are marked `skipped`, never retried forever.

Since migration 20261221000100 "Remind" also queues a `payment_reminder` push to the debtor ("Asray: you owe
me €42.10 for Lisbon"; "Asray reminded you to settle up" on the lock screen unless they show details). It
respects push on/off, the Payments category, trip mutes and quiet hours. One reminder per debtor per trip per
day across both channels; `opted_out` only when neither email nor push can reach them.

"Record several payments" uses the `parse-payments` function (POST `{trip_id, text}` with the user's JWT →
`{items, unparsed}`), metered by `begin_payment_parse` (`payment_parses_per_day`/`_per_month` in
`private.app_limits`). It needs `OPENAI_API_KEY` (optional `PAYMENTS_MODEL`); it records nothing itself.

One-time Vault setup so pg_cron can call the `maintenance` function (run in the SQL editor of each project;
these are secrets, so they are deliberately not in migrations):

```sql
select vault.create_secret('https://<ref>.supabase.co', 'project_url');
select vault.create_secret('<service-role-key>', 'service_role_key');
```

Auth settings live in `supabase/config.toml` (`supabase config push`): Apple provider, redirect
`asraysplit://auth-callback`, anonymous sign-ins disabled, rate limits. Configure custom SMTP before launch.

Host `web/` at the invite domain (rewrite `/join/*` → `/join/index.html` and `/trip/*` → `/trip/index.html`) (`INVITE_HOST`, default `asraysplit.asraygopa.com`), replacing `TEAMID` in
`web/.well-known/apple-app-site-association` and serving it as `application/json` without redirects.

## Crew TestFlight code

The public app and the crew TestFlight build share one Supabase project. Claiming a name on the built-in crew trip
needs a code. Phones that already hold their name never need it, so you only need one to let a crew member onto a
new or reinstalled phone. Until a code is set, new claims are refused.

1. In the SQL editor (as postgres): `select private.set_crew_join_code('<pick a code>');` Pass `''` to turn
   claiming off again.
2. In Xcode Cloud, open the crew workflow, then Environment, and add `CREW_JOIN_CODE` = the same code (mark it
   secret). `ci_post_clone.sh` writes it into the crew build only.

## Limits (tunable without deploys)

`private.app_limits`: `receipt_scans_per_day` (25), `receipt_scans_per_month` (300),
`receipt_scans_global_per_day` (20000 — the AI spend circuit breaker). Lower the global value to 0 to
pause AI scanning instantly; the app falls back to on-device OCR.

## Monitoring

- Edge Function logs are structured JSON (`event` field) and redacted; they never contain receipt
  contents, amounts, merchants, emails or tokens.
- Watch: `ai_usage` outcomes/latency, `push_jobs` with status `failed`, `private.storage_cleanup_queue`
  rows with `attempts >= 10`, auth error rates, RPC 5xx.
- Pause the phased release on balance inconsistencies (client logs "Local projection differs from server
  balances"), unauthorized access, data loss, crash regressions, or runaway AI usage.

## Incident playbooks

- **Runaway AI cost:** `update private.app_limits set value = 0 where key = 'receipt_scans_global_per_day';`
- **Email problem (bounces/complaints):** `update public.email_jobs set status = 'skipped' where status in ('pending','failed');`
  then check the Resend dashboard; pause the cron with `select cron.unschedule('settle-up-reminders');`.
- **Push storm:** `update public.push_jobs set status = 'skipped' where status in ('pending','failed');`
- **Bad migration:** migrations are forward-only; ship a forward-repair migration. Restore from PITR backup
  for data loss.
- **Leaked publishable key:** rotate in the dashboard and ship a config update; RLS limits exposure.
- **Leaked service-role key:** rotate immediately, redeploy functions, audit `auth.audit_log_entries`.
