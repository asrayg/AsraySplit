-- Photo folders ("Day 1", "Beach", "Best of"). The trip leader (owner/admins) creates, renames and deletes
-- them; anyone can file their own photos, and leaders can file anyone's. Deleting a folder never deletes
-- photos: they go back to "All photos". Members read folders like photos.

create table public.trip_photo_folders (
  id uuid primary key,
  trip_id uuid not null references public.trips(id) on delete cascade,
  name text not null check (char_length(btrim(name)) between 1 and 40),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index trip_photo_folders_name_idx on public.trip_photo_folders(trip_id, lower(btrim(name)));
create index trip_photo_folders_created_by_idx on public.trip_photo_folders(created_by);

alter table public.trip_photo_folders enable row level security;
revoke all on public.trip_photo_folders from public, anon, authenticated;
grant select on public.trip_photo_folders to authenticated;
create policy trip_photo_folders_member_read on public.trip_photo_folders
  for select to authenticated using (private.is_trip_member(trip_id));

alter table public.trip_photos add column folder_id uuid references public.trip_photo_folders(id) on delete set null;
create index trip_photos_folder_idx on public.trip_photos(folder_id);

create or replace function public.list_trip_photo_folders(p_trip_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_role(p_trip_id, 'member');
  return coalesce((select jsonb_agg(to_jsonb(f) order by f.created_at, f.id) from public.trip_photo_folders f where f.trip_id = p_trip_id), '[]'::jsonb);
end $$;

-- Creates (new id) or renames (existing id) a folder. Idempotent on id. Leaders only; at most 50 per trip.
create or replace function public.save_trip_photo_folder(p_trip_id uuid, p_id uuid, p_name text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_name text := btrim(coalesce(p_name, ''));
  v_row public.trip_photo_folders;
begin
  perform private.require_role(p_trip_id, 'admin', false);
  if char_length(v_name) not between 1 and 40 then
    perform private.fail('invalid_folder', 'Folder names are 1–40 characters.');
  end if;
  select * into v_row from public.trip_photo_folders where id = p_id;
  if found and v_row.trip_id <> p_trip_id then
    perform private.fail('not_found', 'Folder not found.', 'PT404');
  end if;
  if not found and (select count(*) from public.trip_photo_folders where trip_id = p_trip_id) >= 50 then
    perform private.fail('too_many_folders', 'A trip can have up to 50 folders.');
  end if;
  if exists (select 1 from public.trip_photo_folders where trip_id = p_trip_id and id <> p_id and lower(btrim(name)) = lower(v_name)) then
    perform private.fail('folder_exists', 'There’s already a folder with that name.', 'PT409');
  end if;
  insert into public.trip_photo_folders as f (id, trip_id, name, created_by) values (p_id, p_trip_id, v_name, auth.uid())
  on conflict (id) do update set name = excluded.name, updated_at = now()
  returning * into v_row;
  return to_jsonb(v_row);
end $$;

-- Leaders only. Photos in it go back to "All photos".
create or replace function public.delete_trip_photo_folder(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v_trip uuid;
begin
  perform private.require_user();
  select trip_id into v_trip from public.trip_photo_folders where id = p_id;
  if v_trip is null then return; end if; -- already gone: retries are harmless
  perform private.require_role(v_trip, 'admin', false);
  delete from public.trip_photo_folders where id = p_id;
end $$;

-- Files photos into a folder (or back to none with p_folder_id null). Members may move only their own
-- photos; leaders may move any. All-or-nothing. Returns the moved photos.
create or replace function public.move_trip_photos(p_trip_id uuid, p_photo_ids uuid[], p_folder_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_role text;
  v_found integer;
begin
  v_role := private.require_role(p_trip_id, 'member', false);
  if coalesce(array_length(p_photo_ids, 1), 0) = 0 then return '[]'::jsonb; end if;
  if array_length(p_photo_ids, 1) > 500 then perform private.fail('too_many_photos', 'Move up to 500 photos at a time.'); end if;
  if p_folder_id is not null and not exists (select 1 from public.trip_photo_folders where id = p_folder_id and trip_id = p_trip_id) then
    perform private.fail('not_found', 'Folder not found.', 'PT404');
  end if;
  select count(*) into v_found from public.trip_photos where trip_id = p_trip_id and id = any(p_photo_ids);
  if v_found <> (select count(distinct x) from unnest(p_photo_ids) as x) then
    perform private.fail('not_found', 'Photo not found.', 'PT404');
  end if;
  if v_role not in ('owner', 'admin') and exists (
    select 1 from public.trip_photos where trip_id = p_trip_id and id = any(p_photo_ids) and uploader_id is distinct from auth.uid()) then
    perform private.fail('admin_required', 'Only the trip leader can move other people’s photos.', '42501');
  end if;
  update public.trip_photos set folder_id = p_folder_id where trip_id = p_trip_id and id = any(p_photo_ids);
  return coalesce((select jsonb_agg(to_jsonb(p) order by p.id) from public.trip_photos p where p.trip_id = p_trip_id and p.id = any(p_photo_ids)), '[]'::jsonb);
end $$;

revoke all on function public.list_trip_photo_folders(uuid), public.save_trip_photo_folder(uuid, uuid, text),
  public.delete_trip_photo_folder(uuid), public.move_trip_photos(uuid, uuid[], uuid) from public, anon, authenticated;
grant execute on function public.list_trip_photo_folders(uuid), public.save_trip_photo_folder(uuid, uuid, text),
  public.delete_trip_photo_folder(uuid), public.move_trip_photos(uuid, uuid[], uuid) to authenticated;
