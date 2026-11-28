-- Full-quality album copies. Each photo keeps its ≤2048 px display copy ({trip}/{id}.jpg, registered in
-- trip_photos) and may also have a full-resolution copy at {trip}/{id}-full.jpg (location data removed),
-- used when someone saves the photo to their phone. The full copy is not registered separately.

create or replace function private.photo_path_trip(p_name text) returns uuid
language sql immutable set search_path = '' as $$
  select case when p_name ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}(-full)?\.jpg$'
    then split_part(p_name, '/', 1)::uuid end
$$;

create or replace function public.delete_trip_photo(p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_row public.trip_photos;
begin
  perform private.require_user();
  select * into v_row from public.trip_photos where id = p_id;
  if not found then perform private.fail('not_found', 'Photo not found.', 'PT404'); end if;
  if v_row.uploader_id is distinct from auth.uid() then
    perform private.require_role(v_row.trip_id, 'admin');
  else
    perform private.require_role(v_row.trip_id, 'member');
  end if;
  delete from public.trip_photos where id = p_id;
  insert into private.storage_cleanup_queue (bucket_id, object_path, reason) values
    ('trip-photos', v_row.object_path, 'photo_deleted'),
    ('trip-photos', replace(v_row.object_path, '.jpg', '-full.jpg'), 'photo_deleted');
end $$;
