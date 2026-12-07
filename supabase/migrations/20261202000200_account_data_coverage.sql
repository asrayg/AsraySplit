-- Account deletion and data export cover everything added for the crew build (chat, photo album, location),
-- as App Store Guideline 5.1.1(v) and the privacy policy require:
--   * Deleting an account deletes the messages you sent, the photos you uploaded (display and full-quality
--     copies), and your shared location. Before this, messages kept your name and text, and photos stayed.
--   * Deleting a trip also deletes its photo files from storage (only receipt files were queued before).
--   * "Export my data" includes your messages, photo records and shared location.

create or replace function private.queue_trip_storage_cleanup(p_trip_id uuid, p_reason text) returns void
language sql security definer set search_path = '' as $$
  insert into private.storage_cleanup_queue (bucket_id, object_path, reason)
  select 'receipts', r.object_path, p_reason from public.receipts r where r.trip_id = p_trip_id
  union all
  select 'trip-photos', p.object_path, p_reason from public.trip_photos p where p.trip_id = p_trip_id
  union all
  select 'trip-photos', replace(p.object_path, '.jpg', '-full.jpg'), p_reason from public.trip_photos p where p.trip_id = p_trip_id
$$;

create or replace function public.prepare_account_deletion() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := private.require_user();
  v_trip record;
  v_successor uuid;
  v_deleted integer := 0;
  v_transferred integer := 0;
begin
  for v_trip in select m.trip_id from public.trip_members m where m.user_id = v_uid and m.role = 'owner' and m.status = 'active' loop
    select m.user_id into v_successor from public.trip_members m
    where m.trip_id = v_trip.trip_id and m.status = 'active' and m.user_id <> v_uid
    order by (m.role = 'admin') desc, m.joined_at asc limit 1;
    if v_successor is null then
      perform private.queue_trip_storage_cleanup(v_trip.trip_id, 'account_deleted');
      delete from public.trips where id = v_trip.trip_id;
      v_deleted := v_deleted + 1;
    else
      update public.trip_members set role = 'admin' where trip_id = v_trip.trip_id and user_id = v_uid;
      update public.trip_members set role = 'owner' where trip_id = v_trip.trip_id and user_id = v_successor;
      update public.trips set owner_id = v_successor, revision = revision + 1 where id = v_trip.trip_id;
      insert into public.activity_events (trip_id, actor_id, kind, data)
      values (v_trip.trip_id, null, 'ownership_transferred', jsonb_build_object('user_id', v_successor, 'reason', 'account_deleted'));
      v_transferred := v_transferred + 1;
    end if;
  end loop;

  insert into private.storage_cleanup_queue (bucket_id, object_path, reason)
  select 'receipts', r.object_path, 'account_deleted' from public.receipts r where r.uploaded_by = v_uid and r.deleted_at is null;
  update public.receipts set deleted_at = now(), scan_result = null where uploaded_by = v_uid and deleted_at is null;

  update public.trip_members set status = 'left', status_changed_at = now() where user_id = v_uid and status = 'active';
  update public.trip_participants set display_name = 'Former traveler', user_id = null where user_id = v_uid;
  -- Photos (album and chat) the person uploaded: both stored copies, then the rows.
  insert into private.storage_cleanup_queue (bucket_id, object_path, reason)
  select 'trip-photos', p.object_path, 'account_deleted' from public.trip_photos p where p.uploader_id = v_uid
  union all
  select 'trip-photos', replace(p.object_path, '.jpg', '-full.jpg'), 'account_deleted' from public.trip_photos p where p.uploader_id = v_uid;
  delete from public.trip_photos where uploader_id = v_uid;
  -- Messages they sent (reactions on them cascade; replies to them keep the reply, without the quote).
  delete from public.trip_messages where sender_id = v_uid;
  delete from public.member_locations where user_id = v_uid;
  delete from public.devices where user_id = v_uid;
  delete from public.notification_preferences where user_id = v_uid;

  return jsonb_build_object('user_id', v_uid, 'trips_deleted', v_deleted, 'trips_transferred', v_transferred);
end $$;


create or replace function public.export_my_data() returns jsonb
language sql stable security invoker set search_path = '' as $$
  select jsonb_build_object(
    'exported_at', now(),
    'profile', (select to_jsonb(p) from public.profiles p where p.id = auth.uid()),
    'notification_preferences', (select to_jsonb(n) from public.notification_preferences n where n.user_id = auth.uid()),
    'devices', coalesce((select jsonb_agg(jsonb_build_object('environment', d.environment, 'app_version', d.app_version, 'created_at', d.created_at, 'last_seen_at', d.last_seen_at))
                         from public.devices d where d.user_id = auth.uid()), '[]'::jsonb),
    'trips', coalesce((
      select jsonb_agg(jsonb_build_object(
        'trip', to_jsonb(t),
        'participants', (select jsonb_agg(to_jsonb(p) order by p.created_at) from public.trip_participants p where p.trip_id = t.id),
        'expenses', coalesce((select jsonb_agg(public.expense_json(e.id) order by e.spent_at) from public.expenses e where e.trip_id = t.id), '[]'::jsonb),
        'settlements', coalesce((select jsonb_agg(to_jsonb(s) order by s.settled_at) from public.settlements s where s.trip_id = t.id), '[]'::jsonb),
        'balances', (select jsonb_agg(to_jsonb(b)) from public.trip_balances(t.id) b)) order by t.created_at)
      from public.trips t), '[]'::jsonb),
    'messages_sent', coalesce((select jsonb_agg(jsonb_build_object('trip_id', m.trip_id, 'body', m.body, 'sent_at', m.sent_at,
                                 'edited_at', m.edited_at, 'deleted_at', m.deleted_at) order by m.sent_at)
                               from public.trip_messages m where m.sender_id = auth.uid()), '[]'::jsonb),
    'photos_uploaded', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'trip_id', p.trip_id, 'width', p.width, 'height', p.height,
                                   'taken_at', p.taken_at, 'created_at', p.created_at) order by p.created_at)
                                 from public.trip_photos p where p.uploader_id = auth.uid()), '[]'::jsonb),
    'shared_locations', coalesce((select jsonb_agg(jsonb_build_object('trip_id', l.trip_id, 'latitude', l.latitude, 'longitude', l.longitude,
                                    'recorded_at', l.recorded_at))
                                  from public.member_locations l where l.user_id = auth.uid()), '[]'::jsonb),
    'ai_usage', coalesce((select jsonb_agg(jsonb_build_object('feature', u.feature, 'outcome', u.outcome, 'created_at', u.created_at))
                          from public.ai_usage u where u.user_id = auth.uid()), '[]'::jsonb))
$$;

