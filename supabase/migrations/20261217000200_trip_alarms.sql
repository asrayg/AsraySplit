-- Trip alarms. Two kinds:
--   group    – set by the trip owner or an admin for everyone or for chosen members ("Airport shuttle 5:30!").
--   personal – any member's own alarm; private to its creator (not even the owner sees it).
-- Each phone schedules the alarms that apply to its user. A target can mute their own copy or mark it
-- acknowledged ("I'm up"), stored per user in trip_alarm_acks, but only leaders can change or delete a
-- group alarm. Writes go through RPCs only; create is idempotent on the client-generated id.

create table public.trip_alarms (
  id uuid primary key,
  trip_id uuid not null references public.trips(id) on delete cascade,
  created_by uuid not null references auth.users(id) on delete cascade,
  kind text not null check (kind in ('group', 'personal')),
  label text not null check (char_length(label) between 1 and 120),
  note text check (char_length(note) <= 500),
  -- Wall-clock time in `timezone`. Exactly one of a one-off date or weekly repeat days (ISO 1=Mon … 7=Sun).
  alarm_date date,
  alarm_time time(0) not null,
  repeat_days smallint[] not null default '{}'
    check (repeat_days <@ array[1, 2, 3, 4, 5, 6, 7]::smallint[] and cardinality(repeat_days) <= 7),
  timezone text not null check (char_length(timezone) between 1 and 64),
  sound text not null default 'beacon' check (sound in ('beacon', 'siren', 'chime')),
  target_all boolean not null default false,
  target_user_ids uuid[] not null default '{}' check (cardinality(target_user_ids) <= 100),
  enabled boolean not null default true,
  revision integer not null default 1 check (revision >= 1),
  request_hash text not null,
  updated_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check ((alarm_date is null) <> (cardinality(repeat_days) = 0)),
  check (kind = 'group' or (not target_all and target_user_ids = array[created_by])),
  check (kind = 'personal' or target_all or cardinality(target_user_ids) >= 1)
);
create index trip_alarms_trip_idx on public.trip_alarms(trip_id);
create index trip_alarms_created_by_idx on public.trip_alarms(created_by);
create index trip_alarms_updated_by_idx on public.trip_alarms(updated_by);
create index trip_alarms_targets_idx on public.trip_alarms using gin (target_user_ids);

create table public.trip_alarm_acks (
  alarm_id uuid not null references public.trip_alarms(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  trip_id uuid not null references public.trips(id) on delete cascade,
  muted boolean not null default false,
  -- "I'm up": when, and which ring (the occurrence's scheduled time) it stopped.
  acknowledged_at timestamptz,
  acknowledged_occurrence timestamptz,
  updated_at timestamptz not null default now(),
  primary key (alarm_id, user_id)
);
create index trip_alarm_acks_user_idx on public.trip_alarm_acks(user_id);
create index trip_alarm_acks_trip_idx on public.trip_alarm_acks(trip_id);

-- Who may see an alarm: its creator; for group alarms also its targets and the trip's leaders.
create or replace function private.can_see_alarm(p_alarm public.trip_alarms) returns boolean
language sql stable security definer set search_path = '' as $$
  select private.is_trip_member(p_alarm.trip_id) and (
    p_alarm.created_by = auth.uid()
    or (p_alarm.kind = 'group' and (p_alarm.target_all or p_alarm.target_user_ids @> array[auth.uid()]
                                    or private.trip_role(p_alarm.trip_id) in ('owner', 'admin'))))
$$;

-- Whether the alarm rings for p_user (ignoring their mute).
create or replace function private.alarm_targets_user(p_alarm public.trip_alarms, p_user uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select case when p_alarm.kind = 'personal' then p_alarm.created_by = p_user
              else p_alarm.target_all or p_alarm.target_user_ids @> array[p_user] end
$$;

alter table public.trip_alarms enable row level security;
alter table public.trip_alarm_acks enable row level security;
revoke all on public.trip_alarms, public.trip_alarm_acks from public, anon, authenticated;
grant select on public.trip_alarms, public.trip_alarm_acks to authenticated;

create policy trip_alarms_visible_read on public.trip_alarms
  for select to authenticated using ((select private.can_see_alarm(trip_alarms)));

create policy trip_alarm_acks_read on public.trip_alarm_acks
  for select to authenticated using (
    user_id = (select auth.uid())
    or exists (select 1 from public.trip_alarms a
               where a.id = trip_alarm_acks.alarm_id and a.kind = 'group'
                 and (a.created_by = (select auth.uid()) or private.trip_role(a.trip_id) in ('owner', 'admin'))));

-- JSON for one alarm as seen by the caller. Leaders and the creator of a group alarm get everyone's
-- acknowledgements; everybody else only their own.
create or replace function private.alarm_json(p_alarm public.trip_alarms) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'id', p_alarm.id, 'trip_id', p_alarm.trip_id, 'created_by', p_alarm.created_by, 'kind', p_alarm.kind,
    'label', p_alarm.label, 'note', p_alarm.note,
    'alarm_date', to_char(p_alarm.alarm_date, 'YYYY-MM-DD'), 'alarm_time', to_char(p_alarm.alarm_time, 'HH24:MI'),
    'repeat_days', to_jsonb(p_alarm.repeat_days), 'timezone', p_alarm.timezone, 'sound', p_alarm.sound,
    'target_all', p_alarm.target_all, 'target_user_ids', to_jsonb(p_alarm.target_user_ids),
    'enabled', p_alarm.enabled, 'revision', p_alarm.revision,
    'created_at', p_alarm.created_at, 'updated_at', p_alarm.updated_at,
    'acks', coalesce((
      select jsonb_agg(jsonb_build_object('user_id', k.user_id, 'muted', k.muted, 'acknowledged_at', k.acknowledged_at,
                                          'acknowledged_occurrence', k.acknowledged_occurrence) order by k.updated_at)
      from public.trip_alarm_acks k
      where k.alarm_id = p_alarm.id
        and (k.user_id = auth.uid()
             or (p_alarm.kind = 'group' and (p_alarm.created_by = auth.uid()
                                             or private.trip_role(p_alarm.trip_id) in ('owner', 'admin'))))), '[]'::jsonb))
$$;

create or replace function public.list_trip_alarms(p_trip_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_role(p_trip_id, 'member');
  return coalesce((select jsonb_agg(private.alarm_json(a) order by a.alarm_date nulls last, a.alarm_time, a.created_at)
                   from public.trip_alarms a where a.trip_id = p_trip_id and private.can_see_alarm(a)), '[]'::jsonb);
end $$;

-- Push to the people a group alarm targets (not the leader who set it).
create or replace function private.push_alarm(p_alarm public.trip_alarms, p_changed boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_actor text;
  v_when text;
begin
  select coalesce(p.display_name, 'Your trip leader') into v_actor
  from public.trip_participants p where p.trip_id = p_alarm.trip_id and p.user_id = auth.uid();
  v_when := case when p_alarm.alarm_date is not null
                 then to_char(p_alarm.alarm_date, 'Dy, Mon FMDD') || ' at ' || to_char(p_alarm.alarm_time, 'FMHH12:MI AM')
                 else to_char(p_alarm.alarm_time, 'FMHH12:MI AM') || ', repeating' end;
  insert into public.push_jobs (user_id, trip_id, kind, payload, dedupe_key)
  select m.user_id, p_alarm.trip_id, case when p_changed then 'alarm_changed' else 'alarm_set' end,
         jsonb_build_object('trip_id', p_alarm.trip_id, 'entity_id', p_alarm.id,
                            'kind', case when p_changed then 'alarm_changed' else 'alarm_set' end,
                            'title', left('⏰ ' || coalesce(v_actor, 'Your trip leader')
                                          || case when p_changed then ' changed an alarm' else ' set an alarm for you' end, 80),
                            'body', left(p_alarm.label || ' · ' || v_when, 180)),
         'alarm:' || p_alarm.id || ':' || p_alarm.revision || ':' || m.user_id
  from public.trip_members m
  left join public.notification_preferences np on np.user_id = m.user_id
  left join public.trip_notification_settings ts on ts.user_id = m.user_id and ts.trip_id = p_alarm.trip_id
  where m.trip_id = p_alarm.trip_id and m.status = 'active' and m.user_id is distinct from auth.uid()
    and private.alarm_targets_user(p_alarm, m.user_id)
    and coalesce(np.push_enabled, true)
    and coalesce(ts.muted, false) = false
    and exists (select 1 from public.devices d where d.user_id = m.user_id)
  on conflict (dedupe_key) do nothing;
end $$;

-- Creates (p_expected_revision = 0) or updates an alarm. Payload keys: id, kind, label, note, alarm_date,
-- alarm_time ("HH:MM"), repeat_days, timezone, sound, target_all, target_user_ids, enabled.
-- Group alarms need owner/admin; personal alarms always target only their creator. Replaying a create with
-- the same id and payload returns the saved alarm; a different payload under the same id is a conflict.
create or replace function public.save_trip_alarm(p_trip_id uuid, p_alarm jsonb, p_expected_revision integer)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := private.require_user();
  v_id uuid;
  v_kind text := p_alarm ->> 'kind';
  v_label text := btrim(coalesce(p_alarm ->> 'label', ''));
  v_note text := nullif(btrim(coalesce(p_alarm ->> 'note', '')), '');
  v_date date;
  v_time time(0);
  v_repeat smallint[];
  v_tz text := coalesce(nullif(p_alarm ->> 'timezone', ''), (select t.timezone from public.trips t where t.id = p_trip_id));
  v_sound text := coalesce(nullif(p_alarm ->> 'sound', ''), 'beacon');
  v_all boolean := coalesce((p_alarm ->> 'target_all')::boolean, false);
  v_targets uuid[];
  v_enabled boolean := coalesce((p_alarm ->> 'enabled')::boolean, true);
  v_hash text;
  v_existing public.trip_alarms;
  v_saved public.trip_alarms;
begin
  begin
    v_id := (p_alarm ->> 'id')::uuid;
  exception when others then
    perform private.fail('invalid_alarm', 'This alarm has an invalid identifier.');
  end;
  if v_id is null then perform private.fail('idempotency_key_required', 'Missing request identifiers.'); end if;
  if v_kind is null or v_kind not in ('group', 'personal') then
    perform private.fail('invalid_alarm', 'Choose whether this alarm is for you or for the group.');
  end if;
  perform private.require_role(p_trip_id, case when v_kind = 'group' then 'admin' else 'member' end, false);

  if char_length(v_label) not between 1 and 120 then
    perform private.fail('invalid_alarm', 'Give the alarm a short name (120 characters max).');
  end if;
  if char_length(v_note) > 500 then perform private.fail('invalid_alarm', 'The note must be 500 characters or fewer.'); end if;
  begin
    v_date := nullif(p_alarm ->> 'alarm_date', '')::date;
    v_time := (p_alarm ->> 'alarm_time')::time(0);
    v_repeat := coalesce((select array_agg(distinct x::smallint order by x::smallint)
                          from jsonb_array_elements_text(coalesce(p_alarm -> 'repeat_days', '[]'::jsonb)) x), '{}');
  exception when others then
    perform private.fail('invalid_alarm', 'Choose a real date and time.');
  end;
  if v_time is null then perform private.fail('invalid_alarm', 'Choose a time.'); end if;
  if not (v_repeat <@ array[1, 2, 3, 4, 5, 6, 7]::smallint[]) then
    perform private.fail('invalid_alarm', 'Repeat days must be Monday to Sunday.');
  end if;
  if (v_date is null) = (cardinality(v_repeat) = 0) then
    perform private.fail('invalid_alarm', 'Pick a date, or the days it repeats on.');
  end if;
  perform private.validate_timezone(v_tz);
  if v_sound not in ('beacon', 'siren', 'chime') then perform private.fail('invalid_alarm', 'Unknown alarm sound.'); end if;

  if v_kind = 'personal' then
    v_all := false;
    v_targets := array[v_uid];
  else
    v_targets := coalesce((select array_agg(distinct x::uuid) from jsonb_array_elements_text(coalesce(p_alarm -> 'target_user_ids', '[]'::jsonb)) x), '{}');
    if v_all then v_targets := '{}'; end if;
    if not v_all and cardinality(v_targets) = 0 then
      perform private.fail('invalid_alarm', 'Choose who this alarm is for.');
    end if;
    if exists (select 1 from unnest(v_targets) t(user_id)
               where not exists (select 1 from public.trip_members m
                                 where m.trip_id = p_trip_id and m.user_id = t.user_id and m.status = 'active')) then
      perform private.fail('invalid_alarm', 'Alarms can only be set for people in this trip.');
    end if;
  end if;

  v_hash := encode(extensions.digest(convert_to(jsonb_build_object(
    'kind', v_kind, 'label', v_label, 'note', v_note, 'date', v_date, 'time', v_time, 'repeat', v_repeat, 'tz', v_tz,
    'sound', v_sound, 'all', v_all, 'targets', v_targets, 'enabled', v_enabled)::text, 'UTF8'), 'sha256'), 'hex');

  select * into v_existing from public.trip_alarms where id = v_id for update;

  if coalesce(p_expected_revision, 0) = 0 then
    if found then
      if v_existing.trip_id = p_trip_id and v_existing.created_by = v_uid and v_existing.request_hash = v_hash then
        return private.alarm_json(v_existing); -- harmless replay after a lost response
      end if;
      perform private.fail('idempotency_key_reused', 'This alarm was already saved with different details.', 'PT409');
    end if;
    insert into public.trip_alarms (id, trip_id, created_by, kind, label, note, alarm_date, alarm_time, repeat_days, timezone,
                                    sound, target_all, target_user_ids, enabled, request_hash, updated_by)
    values (v_id, p_trip_id, v_uid, v_kind, v_label, v_note, v_date, v_time, v_repeat, v_tz,
            v_sound, v_all, v_targets, v_enabled, v_hash, v_uid)
    returning * into v_saved;
    if v_kind = 'group' and v_enabled then perform private.push_alarm(v_saved, false); end if;
    return private.alarm_json(v_saved);
  end if;

  if not found or v_existing.trip_id <> p_trip_id or not private.can_see_alarm(v_existing) then
    perform private.fail('not_found', 'This alarm no longer exists.', 'PT404');
  end if;
  if v_existing.kind <> v_kind then
    perform private.fail('invalid_alarm', 'An alarm can’t switch between personal and group.');
  end if;
  if v_kind = 'personal' and v_existing.created_by <> v_uid then
    perform private.fail('not_found', 'This alarm no longer exists.', 'PT404');
  end if;
  if v_existing.revision <> p_expected_revision then
    raise exception using errcode = 'PT409', message = 'revision_conflict',
      hint = 'Someone else changed this alarm. Review the latest version and try again.',
      detail = jsonb_build_object('current_revision', v_existing.revision)::text;
  end if;
  if v_existing.request_hash = v_hash then
    return private.alarm_json(v_existing); -- nothing changed
  end if;

  update public.trip_alarms set
    label = v_label, note = v_note, alarm_date = v_date, alarm_time = v_time, repeat_days = v_repeat, timezone = v_tz,
    sound = v_sound, target_all = v_all, target_user_ids = case when v_kind = 'personal' then target_user_ids else v_targets end,
    enabled = v_enabled, request_hash = v_hash, revision = revision + 1, updated_by = v_uid, updated_at = now()
  where id = v_id returning * into v_saved;
  -- A changed group alarm needs everyone's attention again: clear "I'm up" and mutes.
  if v_kind = 'group' then
    update public.trip_alarm_acks set muted = false, acknowledged_at = null, acknowledged_occurrence = null, updated_at = now()
    where alarm_id = v_id;
    if v_enabled then perform private.push_alarm(v_saved, true); end if;
  end if;
  return private.alarm_json(v_saved);
end $$;

-- Deletes an alarm. Personal: its creator. Group: the trip's owner/admins (targets can only mute).
-- Deleting an alarm that's already gone succeeds, so retries are harmless.
create or replace function public.delete_trip_alarm(p_alarm_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := private.require_user();
  v_alarm public.trip_alarms;
begin
  select * into v_alarm from public.trip_alarms where id = p_alarm_id for update;
  if not found then return; end if;
  if not private.can_see_alarm(v_alarm) then
    perform private.fail('not_found', 'This alarm no longer exists.', 'PT404');
  end if;
  if v_alarm.kind = 'personal' then
    if v_alarm.created_by <> v_uid then perform private.fail('not_found', 'This alarm no longer exists.', 'PT404'); end if;
  else
    perform private.require_role(v_alarm.trip_id, 'admin');
  end if;
  delete from public.trip_alarms where id = p_alarm_id;
end $$;

-- A target's own state for an alarm: mute it on their phone, or mark the ring they stopped ("I'm up").
-- Pass null to leave a field unchanged.
create or replace function public.set_trip_alarm_ack(p_alarm_id uuid, p_muted boolean default null,
  p_acknowledged boolean default null, p_occurrence timestamptz default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := private.require_user();
  v_alarm public.trip_alarms;
begin
  select * into v_alarm from public.trip_alarms where id = p_alarm_id;
  if not found or not private.can_see_alarm(v_alarm) then
    perform private.fail('not_found', 'This alarm no longer exists.', 'PT404');
  end if;
  if not private.alarm_targets_user(v_alarm, v_uid) then
    perform private.fail('not_alarm_target', 'This alarm isn’t set for you.', '42501');
  end if;
  insert into public.trip_alarm_acks as k (alarm_id, user_id, trip_id, muted, acknowledged_at, acknowledged_occurrence)
  values (p_alarm_id, v_uid, v_alarm.trip_id, coalesce(p_muted, false),
          case when p_acknowledged then now() end, case when p_acknowledged then p_occurrence end)
  on conflict (alarm_id, user_id) do update set
    muted = coalesce(p_muted, k.muted),
    acknowledged_at = case when p_acknowledged is null then k.acknowledged_at when p_acknowledged then now() else null end,
    acknowledged_occurrence = case when p_acknowledged is null then k.acknowledged_occurrence when p_acknowledged then p_occurrence else null end,
    updated_at = now();
  return private.alarm_json(v_alarm);
end $$;

revoke all on function private.can_see_alarm(public.trip_alarms), private.alarm_targets_user(public.trip_alarms, uuid),
  private.alarm_json(public.trip_alarms), private.push_alarm(public.trip_alarms, boolean) from public;
grant execute on function private.can_see_alarm(public.trip_alarms) to authenticated;
revoke all on function public.list_trip_alarms(uuid), public.save_trip_alarm(uuid, jsonb, integer),
  public.delete_trip_alarm(uuid), public.set_trip_alarm_ack(uuid, boolean, boolean, timestamptz) from public, anon;
grant execute on function public.list_trip_alarms(uuid), public.save_trip_alarm(uuid, jsonb, integer),
  public.delete_trip_alarm(uuid), public.set_trip_alarm_ack(uuid, boolean, boolean, timestamptz) to authenticated;

-- Phones re-read alarms when either table changes (RLS limits each subscriber to rows they can see).
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    alter publication supabase_realtime add table public.trip_alarms, public.trip_alarm_acks;
  end if;
end $$;

-- Account export: the alarms this person can see, with their own acknowledgements.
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
    'alarms', coalesce((select jsonb_agg(jsonb_build_object('trip_id', a.trip_id, 'kind', a.kind, 'label', a.label, 'note', a.note,
                          'alarm_date', a.alarm_date, 'alarm_time', a.alarm_time, 'repeat_days', a.repeat_days, 'timezone', a.timezone,
                          'created_by_me', a.created_by = auth.uid(), 'created_at', a.created_at,
                          'my_ack', (select jsonb_build_object('muted', k.muted, 'acknowledged_at', k.acknowledged_at)
                                     from public.trip_alarm_acks k where k.alarm_id = a.id and k.user_id = auth.uid())) order by a.created_at)
                        from public.trip_alarms a), '[]'::jsonb),
    'ai_usage', coalesce((select jsonb_agg(jsonb_build_object('feature', u.feature, 'outcome', u.outcome, 'created_at', u.created_at))
                          from public.ai_usage u where u.user_id = auth.uid()), '[]'::jsonb))
$$;
