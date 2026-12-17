-- Itinerary follow-ups:
-- 1. Items may carry map coordinates (lat/lng), found once by whoever saves the plan, so every member's map
--    shows the same pins without geocoding on each phone.
-- 2. Saving the plan notifies the other members ("Maya updated the plan"), at most once per 15 minutes per
--    person, unless they turned "Plan changes" off or muted the trip.
-- 3. Cloud itinerary reading (when the iPhone's own model can't) is metered in ai_usage like receipt scans.

-- ---------------------------------------------------------------------------
-- 1. Coordinates on items
-- ---------------------------------------------------------------------------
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
                  'notes', nullif(btrim(coalesce(i ->> 'notes', '')), ''))
                  -- Coordinates are kept only as a valid pair of numbers; anything else is dropped, not an error.
                  || case when jsonb_typeof(i -> 'lat') = 'number' and jsonb_typeof(i -> 'lng') = 'number'
                               and (i ->> 'lat')::double precision between -90 and 90
                               and (i ->> 'lng')::double precision between -180 and 180
                          then jsonb_build_object('lat', round((i ->> 'lat')::numeric, 6), 'lng', round((i ->> 'lng')::numeric, 6))
                          else '{}'::jsonb end
                  order by ord), '[]'::jsonb)
                from jsonb_array_elements(v_items) with ordinality as e(i, ord))));
  end loop;
  return v_out;
end $$;

-- ---------------------------------------------------------------------------
-- 2. "Plan changes" push
-- ---------------------------------------------------------------------------
alter table public.notification_preferences add column plan_updates boolean not null default true;

create or replace function private.push_itinerary_saved() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_actor text;
  v_trip text;
begin
  -- Only real content changes; source-only rewrites are not news.
  if tg_op = 'UPDATE' and new.days is not distinct from old.days then return new; end if;
  select coalesce(p.display_name, 'Someone') into v_actor
  from public.trip_participants p where p.trip_id = new.trip_id and p.user_id = new.updated_by;
  select t.name into v_trip from public.trips t where t.id = new.trip_id;

  insert into public.push_jobs (user_id, trip_id, kind, payload, dedupe_key)
  select m.user_id, new.trip_id, 'itinerary_updated',
         jsonb_strip_nulls(jsonb_build_object('trip_id', new.trip_id, 'kind', 'itinerary_updated',
           'title', left(coalesce(v_trip, 'Your trip'), 80),
           'body', left(coalesce(v_actor, 'Someone') || case when tg_op = 'INSERT' then ' added the trip plan' else ' updated the plan' end, 180))),
         -- One push per person per trip per 15 minutes, however many saves happen in a burst.
         'itinerary:' || new.trip_id || ':' || m.user_id || ':' || floor(extract(epoch from now()) / 900)::bigint
  from public.trip_members m
  left join public.notification_preferences np on np.user_id = m.user_id
  left join public.trip_notification_settings ts on ts.user_id = m.user_id and ts.trip_id = new.trip_id
  where m.trip_id = new.trip_id and m.status = 'active'
    and m.user_id is distinct from new.updated_by
    and coalesce(np.push_enabled, true)
    and coalesce(np.plan_updates, true)
    and coalesce(ts.muted, false) = false
    and exists (select 1 from public.devices d where d.user_id = m.user_id)
  on conflict (dedupe_key) do nothing;
  return new;
end $$;

create trigger trip_itineraries_push after insert or update of days on public.trip_itineraries
  for each row execute function private.push_itinerary_saved();
revoke all on function private.push_itinerary_saved() from public;

-- ---------------------------------------------------------------------------
-- 3. Metered cloud itinerary reading
-- ---------------------------------------------------------------------------
insert into private.app_limits (key, value) values ('itinerary_parses_per_day', 15), ('itinerary_parses_per_month', 100)
on conflict (key) do nothing;

-- Called by the parse-itinerary function as the user: only people who can edit the plan may spend AI on it.
create or replace function public.begin_itinerary_parse(p_trip_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := private.require_user();
  v_usage uuid;
  v_daily integer;
  v_monthly integer;
  v_global integer;
begin
  perform private.require_role(p_trip_id, 'admin', false);
  select count(*) into v_daily from public.ai_usage
   where user_id = v_uid and feature = 'itinerary_parse' and created_at > now() - interval '1 day' and outcome <> 'quota_exceeded';
  select count(*) into v_monthly from public.ai_usage
   where user_id = v_uid and feature = 'itinerary_parse' and created_at > now() - interval '30 days' and outcome <> 'quota_exceeded';
  select count(*) into v_global from public.ai_usage where created_at > now() - interval '1 day' and outcome <> 'quota_exceeded';
  if v_daily >= (select value from private.app_limits where key = 'itinerary_parses_per_day')
     or v_monthly >= (select value from private.app_limits where key = 'itinerary_parses_per_month')
     or v_global >= (select value from private.app_limits where key = 'receipt_scans_global_per_day') then
    perform private.fail('parse_quota_exceeded', 'You have reached today’s limit for reading plans with AI. The basic reader still works.', 'PT429');
  end if;
  insert into public.ai_usage (user_id, trip_id, feature) values (v_uid, p_trip_id, 'itinerary_parse') returning id into v_usage;
  return jsonb_build_object('usage_id', v_usage,
    'start_date', (select start_date from public.trips where id = p_trip_id),
    'end_date', (select end_date from public.trips where id = p_trip_id));
end $$;

-- Service role only: records how the call went (never the plan's text).
create or replace function public.complete_ai_usage(
  p_usage_id uuid, p_outcome text, p_model text, p_latency_ms integer, p_input_tokens integer, p_output_tokens integer, p_error_code text
) returns void language sql security definer set search_path = '' as $$
  update public.ai_usage set outcome = p_outcome, model = p_model, latency_ms = p_latency_ms, input_tokens = p_input_tokens,
    output_tokens = p_output_tokens, error_code = p_error_code, completed_at = now()
  where id = p_usage_id and outcome = 'pending';
$$;

revoke all on function public.begin_itinerary_parse(uuid), public.complete_ai_usage(uuid, text, text, integer, integer, integer, text)
  from public, anon, authenticated;
grant execute on function public.begin_itinerary_parse(uuid) to authenticated;
grant execute on function public.complete_ai_usage(uuid, text, text, integer, integer, integer, text) to service_role;
