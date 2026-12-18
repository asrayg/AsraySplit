-- Trip photos expire 14 days after the trip ends, with at least 7 days' notice.
--
--   trip end   = end_date, or (no end date) the day of the newest photo + 16 days, so undated trips keep
--                photos for 30 days after the last upload.
--   warning    = once now() >= end + 7 days: photos_warned_at is set, photos_expire_at is fixed at
--                greatest(end + 14 days, now() + 7 days), and members get a push.
--   purge      = once now() >= photos_expire_at: rows deleted, both storage copies queued for removal.
--   extension  = if the leader moves the end date later so the warning no longer applies, it's cleared.
-- Uploads are refused once a trip's photos have expired.
--
-- Also: the trip leader can choose the home-screen app icon members' phones switch to (trips.app_icon).

alter table public.trips
  add column photos_warned_at timestamptz,
  add column photos_expire_at timestamptz,
  add column photos_purged_at timestamptz,
  add column app_icon text check (app_icon is null or app_icon ~ '^[A-Za-z0-9]{1,40}$');

create or replace function private.trip_photo_end(p_trip_id uuid) returns timestamptz
language sql stable security definer set search_path = '' as $$
  select coalesce(
    (t.end_date + 1)::timestamptz,
    (select (max(p.created_at)::date + 16)::timestamptz from public.trip_photos p where p.trip_id = t.id))
  from public.trips t where t.id = p_trip_id
$$;

-- Daily: warn, extend, purge. Returns counts.
create or replace function public.expire_trip_photos() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_trip record;
  v_end timestamptz;
  v_warned integer := 0;
  v_cleared integer := 0;
  v_purged integer := 0;
  v_photos integer := 0;
  v_n integer;
begin
  for v_trip in
    select t.id, t.name, t.photos_warned_at, t.photos_expire_at from public.trips t
    where t.photos_expire_at is not null or exists (select 1 from public.trip_photos p where p.trip_id = t.id)
  loop
    v_end := private.trip_photo_end(v_trip.id);
    continue when v_end is null;

    -- The end date moved later: take the warning back.
    if v_trip.photos_warned_at is not null and now() < v_end + interval '7 days' then
      update public.trips set photos_warned_at = null, photos_expire_at = null where id = v_trip.id;
      v_cleared := v_cleared + 1;
      continue;
    end if;

    if v_trip.photos_warned_at is null then
      if now() >= v_end + interval '7 days' then
        update public.trips
        set photos_warned_at = now(), photos_expire_at = greatest(v_end + interval '14 days', now() + interval '7 days')
        where id = v_trip.id returning photos_expire_at into v_trip.photos_expire_at;
        perform private.push_to_trip(v_trip.id, null, 'photos_expiring', v_trip.name,
          'Trip photos will be removed on ' || to_char(v_trip.photos_expire_at at time zone 'UTC', 'FMMon FMDD')
            || '. Save the ones you want to your phone.',
          v_trip.id, 'photos-expiring:' || v_trip.id);
        v_warned := v_warned + 1;
      end if;
      continue;
    end if;

    if now() >= v_trip.photos_expire_at then
      with gone as (
        delete from public.trip_photos where trip_id = v_trip.id returning object_path
      ), queued as (
        insert into private.storage_cleanup_queue (bucket_id, object_path, reason)
        select 'trip-photos', object_path, 'photos_expired' from gone
        union all
        select 'trip-photos', replace(object_path, '.jpg', '-full.jpg'), 'photos_expired' from gone
        returning 1
      )
      select count(*) / 2 into v_n from queued;
      update public.trips set photos_purged_at = now() where id = v_trip.id;
      v_purged := v_purged + 1;
      v_photos := v_photos + v_n;
    end if;
  end loop;
  return jsonb_build_object('warned', v_warned, 'cleared', v_cleared, 'trips_purged', v_purged, 'photos_purged', v_photos);
end $$;

-- Refuse new photos once a trip's photos have expired (only after the warning and notice period ran out).
create or replace function private.photos_closed(p_trip_id uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((select t.photos_expire_at <= now() from public.trips t where t.id = p_trip_id), false)
$$;

create or replace function private.block_expired_photo_upload() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if private.photos_closed(new.trip_id) then
    perform private.fail('photos_expired', 'Photos for this trip have been removed. Trips keep photos for 14 days after they end.');
  end if;
  return new;
end $$;
create trigger trip_photos_block_expired before insert on public.trip_photos
  for each row execute function private.block_expired_photo_upload();

-- Leader picks the app icon members' phones switch to. Null = no trip icon.
create or replace function public.set_trip_app_icon(p_trip_id uuid, p_icon text) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform private.require_role(p_trip_id, 'admin');
  if p_icon is not null and p_icon !~ '^[A-Za-z0-9]{1,40}$' then
    perform private.fail('invalid_icon', 'That icon isn’t available.');
  end if;
  update public.trips set app_icon = p_icon where id = p_trip_id;
  return private.trip_json(p_trip_id);
end $$;

revoke all on function public.expire_trip_photos(), public.set_trip_app_icon(uuid, text), private.trip_photo_end(uuid),
  private.photos_closed(uuid), private.block_expired_photo_upload() from public, anon, authenticated;
grant execute on function public.expire_trip_photos() to service_role;
grant execute on function public.set_trip_app_icon(uuid, text) to authenticated;

do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('expire-trip-photos', '23 4 * * *', 'select public.expire_trip_photos()');
  end if;
end $$;
