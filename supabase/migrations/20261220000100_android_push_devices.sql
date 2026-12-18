-- Android push: devices can now hold a Firebase Cloud Messaging token as well as an APNs token.
-- The column keeps its historical name (apns_token) so existing readers keep working; `platform`
-- says which kind of token it is. APNs tokens are lowercase hex; FCM tokens are case-sensitive.

alter table public.devices add column platform text not null default 'ios' check (platform in ('ios', 'android'));
alter table public.devices drop constraint devices_apns_token_check;
alter table public.devices add constraint devices_token_format check (
  (platform = 'ios' and apns_token ~ '^[0-9a-f]{64,200}$')
  or (platform = 'android' and apns_token ~ '^[A-Za-z0-9_:\-]+$' and length(apns_token) between 100 and 4096)
);
comment on column public.devices.apns_token is 'Push token: APNs device token (platform ios) or FCM registration token (platform android).';

drop function public.register_device(text, text, text, text, text, text);

-- Registers (or moves) a push token to the calling user. iOS callers omit p_platform.
create function public.register_device(p_token text, p_environment text, p_bundle_id text,
  p_app_version text default null, p_locale text default null, p_timezone text default null,
  p_platform text default 'ios') returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := private.require_user();
  v_token text := case when p_platform = 'ios' then lower(p_token) else p_token end;
begin
  insert into public.devices (user_id, apns_token, environment, bundle_id, app_version, locale, timezone, platform)
  values (v_uid, v_token, p_environment, p_bundle_id, p_app_version, p_locale, p_timezone, p_platform)
  on conflict (apns_token) do update set user_id = v_uid, environment = excluded.environment, bundle_id = excluded.bundle_id,
    app_version = excluded.app_version, locale = excluded.locale, timezone = excluded.timezone,
    platform = excluded.platform, last_seen_at = now();
  insert into public.notification_preferences (user_id, timezone) values (v_uid, coalesce(p_timezone, 'UTC'))
  on conflict (user_id) do nothing;
end $$;

create or replace function public.unregister_device(p_token text) returns void
language sql security definer set search_path = '' as $$
  delete from public.devices where apns_token in (p_token, lower(p_token)) and user_id = auth.uid()
$$;

revoke all on function public.register_device(text, text, text, text, text, text, text) from public, anon;
grant execute on function public.register_device(text, text, text, text, text, text, text) to authenticated;
