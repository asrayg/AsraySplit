-- A second photo-expiry notification: "last day" roughly 24 hours before trip photos are removed.
-- The daily job runs at 04:23 UTC, so a 36-hour window catches exactly one run before removal.
-- It reuses the photos_expiring kind so both apps already route a tap to the Photos tab.

alter table public.trips add column photos_final_warned_at timestamptz;

create or replace function public.expire_trip_photos() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_trip record;
  v_end timestamptz;
  v_warned integer := 0;
  v_last_day integer := 0;
  v_cleared integer := 0;
  v_purged integer := 0;
  v_photos integer := 0;
  v_n integer;
begin
  for v_trip in
    select t.id, t.name, t.photos_warned_at, t.photos_expire_at, t.photos_final_warned_at from public.trips t
    where t.photos_expire_at is not null or exists (select 1 from public.trip_photos p where p.trip_id = t.id)
  loop
    v_end := private.trip_photo_end(v_trip.id);
    continue when v_end is null;

    -- The end date moved later: take the warnings back.
    if v_trip.photos_warned_at is not null and now() < v_end + interval '7 days' then
      update public.trips set photos_warned_at = null, photos_expire_at = null, photos_final_warned_at = null where id = v_trip.id;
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

    -- Last day: one more nudge before the photos go (only if any are left to save).
    if v_trip.photos_final_warned_at is null
       and now() < v_trip.photos_expire_at
       and now() >= v_trip.photos_expire_at - interval '36 hours'
       and exists (select 1 from public.trip_photos p where p.trip_id = v_trip.id) then
      update public.trips set photos_final_warned_at = now() where id = v_trip.id;
      perform private.push_to_trip(v_trip.id, null, 'photos_expiring', v_trip.name,
        'Last day to save the trip photos. They''ll be removed within 24 hours, so save the ones you want now.',
        v_trip.id, 'photos-last-day:' || v_trip.id);
      v_last_day := v_last_day + 1;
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
  return jsonb_build_object('warned', v_warned, 'last_day', v_last_day, 'cleared', v_cleared,
    'trips_purged', v_purged, 'photos_purged', v_photos);
end $$;

revoke all on function public.expire_trip_photos() from public, anon, authenticated;
grant execute on function public.expire_trip_photos() to service_role;
