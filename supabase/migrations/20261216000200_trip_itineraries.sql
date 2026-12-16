-- Per-trip itinerary (days → items). One row per trip, replaced as a whole with an optimistic revision,
-- like trips. Members read; owners/admins write through save_trip_itinerary only. The text the plan was
-- imported from (a Google Doc export, PDF text or screenshot OCR) is kept next to it so an imported plan
-- can always be checked against its original.

create table public.trip_itineraries (
  trip_id uuid primary key references public.trips(id) on delete cascade,
  days jsonb not null default '[]'::jsonb check (jsonb_typeof(days) = 'array' and octet_length(days::text) <= 400000),
  source_kind text check (source_kind in ('google_doc', 'pdf', 'images', 'text', 'manual')),
  source_ref text check (char_length(source_ref) <= 2000),
  source_text text check (char_length(source_text) <= 200000),
  revision integer not null default 1 check (revision >= 1),
  updated_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index trip_itineraries_updated_by_idx on public.trip_itineraries(updated_by);

alter table public.trip_itineraries enable row level security;
revoke all on public.trip_itineraries from public, anon, authenticated;
grant select on public.trip_itineraries to authenticated;

create policy trip_itineraries_member_read on public.trip_itineraries
  for select to authenticated using (private.is_trip_member(trip_id));

-- Shape check for client (and AI-derived) input. Returns the normalized days array.
create or replace function private.normalize_itinerary_days(p_days jsonb) returns jsonb
language plpgsql set search_path = '' as $$
declare
  v_day jsonb;
  v_item jsonb;
  v_items jsonb;
  v_out jsonb := '[]'::jsonb;
  v_date text;
begin
  if p_days is null or jsonb_typeof(p_days) <> 'array' then
    perform private.fail('invalid_itinerary', 'The itinerary must be a list of days.');
  end if;
  if jsonb_array_length(p_days) > 90 then
    perform private.fail('itinerary_too_large', 'An itinerary can have at most 90 days.');
  end if;
  for v_day in select value from jsonb_array_elements(p_days) loop
    if jsonb_typeof(v_day) <> 'object' or jsonb_typeof(coalesce(v_day -> 'items', '[]'::jsonb)) <> 'array' then
      perform private.fail('invalid_itinerary', 'Each day needs a list of items.');
    end if;
    v_date := nullif(v_day ->> 'date', '');
    if v_date is not null then
      begin
        if v_date !~ '^\d{4}-\d{2}-\d{2}$' or to_char(v_date::date, 'YYYY-MM-DD') <> v_date then
          raise exception 'bad date';
        end if;
      exception when others then
        perform private.fail('invalid_itinerary', 'Day dates must be real calendar dates.');
      end;
    end if;
    if char_length(coalesce(v_day ->> 'title', '')) > 200 then
      perform private.fail('invalid_itinerary', 'Day titles must be 200 characters or fewer.');
    end if;
    v_items := coalesce(v_day -> 'items', '[]'::jsonb);
    if jsonb_array_length(v_items) > 60 then
      perform private.fail('itinerary_too_large', 'A day can have at most 60 items.');
    end if;
    for v_item in select value from jsonb_array_elements(v_items) loop
      if jsonb_typeof(v_item) <> 'object' or char_length(btrim(coalesce(v_item ->> 'title', ''))) not between 1 and 200
         or char_length(coalesce(v_item ->> 'time', '')) > 20 or char_length(coalesce(v_item ->> 'place', '')) > 300
         or char_length(coalesce(v_item ->> 'notes', '')) > 2000 then
        perform private.fail('invalid_itinerary', 'Each item needs a title (200 characters max), and short time, place and notes.');
      end if;
    end loop;
    v_out := v_out || jsonb_build_array(jsonb_build_object(
      'id', case when (v_day ->> 'id') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then v_day ->> 'id' else gen_random_uuid()::text end,
      'date', v_date,
      'title', nullif(btrim(coalesce(v_day ->> 'title', '')), ''),
      'items', (select coalesce(jsonb_agg(jsonb_build_object(
                  'id', case when (i ->> 'id') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then i ->> 'id' else gen_random_uuid()::text end,
                  'time', nullif(btrim(coalesce(i ->> 'time', '')), ''),
                  'title', btrim(i ->> 'title'),
                  'place', nullif(btrim(coalesce(i ->> 'place', '')), ''),
                  'notes', nullif(btrim(coalesce(i ->> 'notes', '')), '')) order by ord), '[]'::jsonb)
                from jsonb_array_elements(v_items) with ordinality as e(i, ord))));
  end loop;
  return v_out;
end $$;

create or replace function private.itinerary_json(p_trip_id uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(
    (select to_jsonb(i) from public.trip_itineraries i where i.trip_id = p_trip_id),
    jsonb_build_object('trip_id', p_trip_id, 'days', '[]'::jsonb, 'source_kind', null, 'source_ref', null,
                       'source_text', null, 'revision', 0, 'updated_by', null, 'created_at', null, 'updated_at', null))
$$;

-- Revision 0 means "no itinerary yet".
create or replace function public.get_trip_itinerary(p_trip_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_role(p_trip_id, 'member');
  return private.itinerary_json(p_trip_id);
end $$;

-- Replaces the whole itinerary. p_expected_revision must match the stored revision (0 when none exists).
-- Retrying an identical save after a lost response is harmless: it fails with revision_conflict and the
-- client re-reads the already-saved plan.
create or replace function public.save_trip_itinerary(
  p_trip_id uuid, p_expected_revision integer, p_days jsonb,
  p_source_kind text default null, p_source_ref text default null, p_source_text text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_current integer;
  v_days jsonb;
begin
  perform private.require_role(p_trip_id, 'admin', false);
  if p_source_kind is not null and p_source_kind not in ('google_doc', 'pdf', 'images', 'text', 'manual') then
    perform private.fail('invalid_itinerary', 'Unknown itinerary source.');
  end if;
  if char_length(p_source_ref) > 2000 or char_length(p_source_text) > 200000 then
    perform private.fail('itinerary_too_large', 'The imported source is too long to keep.');
  end if;
  v_days := private.normalize_itinerary_days(p_days);
  if octet_length(v_days::text) > 400000 then
    perform private.fail('itinerary_too_large', 'This itinerary is too large.');
  end if;

  select revision into v_current from public.trip_itineraries where trip_id = p_trip_id for update;
  if coalesce(v_current, 0) <> coalesce(p_expected_revision, -1) then
    raise exception using errcode = 'PT409', message = 'revision_conflict',
      hint = 'Someone else changed this itinerary. Review the latest version and try again.',
      detail = jsonb_build_object('current_revision', coalesce(v_current, 0))::text;
  end if;

  insert into public.trip_itineraries as i (trip_id, days, source_kind, source_ref, source_text, updated_by)
  values (p_trip_id, v_days, p_source_kind, nullif(btrim(p_source_ref), ''), p_source_text, auth.uid())
  on conflict (trip_id) do update set
    days = excluded.days,
    -- A manual edit keeps the original import source; a new import replaces it.
    source_kind = coalesce(excluded.source_kind, i.source_kind),
    source_ref = case when excluded.source_kind is null then i.source_ref else excluded.source_ref end,
    source_text = case when excluded.source_kind is null then i.source_text else excluded.source_text end,
    revision = i.revision + 1,
    updated_by = auth.uid(),
    updated_at = now();

  return private.itinerary_json(p_trip_id);
end $$;

revoke all on function private.normalize_itinerary_days(jsonb), private.itinerary_json(uuid) from public;
revoke all on function public.get_trip_itinerary(uuid), public.save_trip_itinerary(uuid, integer, jsonb, text, text, text)
  from public, anon;
grant execute on function public.get_trip_itinerary(uuid), public.save_trip_itinerary(uuid, integer, jsonb, text, text, text)
  to authenticated;

-- Data export now includes each trip's itinerary.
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
        'balances', (select jsonb_agg(to_jsonb(b)) from public.trip_balances(t.id) b),
        'itinerary', (select to_jsonb(i) from public.trip_itineraries i where i.trip_id = t.id)) order by t.created_at)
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
