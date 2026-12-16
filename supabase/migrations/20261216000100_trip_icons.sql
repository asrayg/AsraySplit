-- Trip icons: the trip owner (or an admin) can pick any emoji or upload a square photo as the trip's icon.
-- Photos live in the private `trip-icons` bucket at <trip_id>/<uuid>.jpg. Members can read them; only owners and
-- admins can write or delete. `trips.icon_path` points at the current photo (null = show the emoji).

-- Any single emoji, including multi-code-point ZWJ sequences and flags (the app validates one grapheme).
alter table public.trips drop constraint if exists trips_emoji_check;
alter table public.trips add constraint trips_emoji_check check (char_length(btrim(emoji)) between 1 and 16);

alter table public.trips add column icon_path text
  check (icon_path is null or (private.photo_path_trip(icon_path) = id));

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('trip-icons', 'trip-icons', false, 2097152, array['image/jpeg'])
on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

create policy "members read trip icons" on storage.objects for select to authenticated
  using (bucket_id = 'trip-icons' and (select private.is_trip_member(private.photo_path_trip(name))));
create policy "admins upload trip icons" on storage.objects for insert to authenticated
  with check (bucket_id = 'trip-icons' and (select private.trip_role(private.photo_path_trip(name))) in ('owner', 'admin'));
create policy "admins delete trip icons" on storage.objects for delete to authenticated
  using (bucket_id = 'trip-icons' and (select private.trip_role(private.photo_path_trip(name))) in ('owner', 'admin'));

-- Sets (or clears, with null) the trip's photo icon. The object must already be uploaded under this trip's folder.
-- Bumps the trip revision so other devices refresh; the replaced photo is queued for storage cleanup.
create or replace function public.set_trip_icon(p_trip_id uuid, p_icon_path text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_old text;
begin
  perform private.require_role(p_trip_id, 'admin');
  if p_icon_path is not null then
    if private.photo_path_trip(p_icon_path) is distinct from p_trip_id then
      perform private.fail('invalid_icon', 'That icon does not belong to this trip.');
    end if;
    if not exists (select 1 from storage.objects o where o.bucket_id = 'trip-icons' and o.name = p_icon_path) then
      perform private.fail('icon_not_uploaded', 'Upload the icon before using it.');
    end if;
  end if;
  select icon_path into v_old from public.trips where id = p_trip_id for update;
  if v_old is not distinct from p_icon_path then return private.trip_json(p_trip_id); end if;
  update public.trips set icon_path = p_icon_path, revision = revision + 1, updated_at = now() where id = p_trip_id;
  if v_old is not null then
    insert into private.storage_cleanup_queue (bucket_id, object_path, reason) values ('trip-icons', v_old, 'trip_icon_replaced');
  end if;
  perform private.log_activity(p_trip_id, 'trip_updated', p_trip_id, jsonb_build_object('icon', p_icon_path is not null));
  return private.trip_json(p_trip_id);
end $$;
revoke all on function public.set_trip_icon(uuid, text) from public, anon;
grant execute on function public.set_trip_icon(uuid, text) to authenticated;

-- Trip deletion (and account deletion of a sole owner) also removes the icon photo.
create or replace function private.queue_trip_storage_cleanup(p_trip_id uuid, p_reason text) returns void
language sql security definer set search_path = '' as $$
  insert into private.storage_cleanup_queue (bucket_id, object_path, reason)
  select 'receipts', r.object_path, p_reason from public.receipts r where r.trip_id = p_trip_id
  union all
  select 'trip-photos', p.object_path, p_reason from public.trip_photos p where p.trip_id = p_trip_id
  union all
  select 'trip-photos', replace(p.object_path, '.jpg', '-full.jpg'), p_reason from public.trip_photos p where p.trip_id = p_trip_id
  union all
  select 'trip-icons', t.icon_path, p_reason from public.trips t where t.id = p_trip_id and t.icon_path is not null
$$;
revoke all on function private.queue_trip_storage_cleanup(uuid, text) from public, anon, authenticated;
