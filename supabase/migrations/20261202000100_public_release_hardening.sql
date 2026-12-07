-- Public App Store release: the crew TestFlight build and the public app share this project, so anything that
-- was safe only because four friends had the build must now hold against any signed-in stranger.
--
-- 1. join_crew_trip: claiming a name you don't already hold needs the crew code. Before this, any
--    authenticated user could call join_crew_trip('Asray') and take over that person's expenses, chat,
--    photos and location. Phones that already hold their name keep working with no code (installed crew
--    builds send only p_name). With no code configured, new claims are refused (fail closed).
--    Set or rotate the code with:  select private.set_crew_join_code('<code>');   (service role / SQL editor)
-- 2. Announcements: the trip owner may send them on any trip; the crew trip keeps "Asray only".
-- 3. Push fan-out for activity honours the per-category preferences again (expenses, payments, membership,
--    receipt scans) and covers membership/receipt events, which the crew trigger had dropped. Readable text is
--    still written to the job; the dispatcher shows it only to people who allowed lock-screen details
--    (supabase/functions/_shared/push.ts). Crew members get lock-screen details on, as before.

-- ---------------------------------------------------------------------------
-- 1. Crew join code
-- ---------------------------------------------------------------------------
create table private.crew_settings (
  id boolean primary key default true check (id),
  join_code_hash bytea,
  updated_at timestamptz not null default now()
);
revoke all on private.crew_settings from public, anon, authenticated;

create table private.crew_join_attempts (
  user_id uuid not null,
  attempted_at timestamptz not null default now()
);
create index crew_join_attempts_user_time_idx on private.crew_join_attempts(user_id, attempted_at);
revoke all on private.crew_join_attempts from public, anon, authenticated;

create or replace function private.set_crew_join_code(p_code text) returns void
language sql security definer set search_path = '' as $$
  insert into private.crew_settings (id, join_code_hash, updated_at)
  values (true, case when nullif(btrim(p_code), '') is null then null
                     else extensions.digest(convert_to(btrim(p_code), 'UTF8'), 'sha256') end, now())
  on conflict (id) do update set join_code_hash = excluded.join_code_hash, updated_at = now()
$$;
revoke all on function private.set_crew_join_code(text) from public, anon, authenticated;

drop function public.join_crew_trip(text);
create function public.join_crew_trip(p_name text, p_code text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := private.require_user();
  v_trip uuid := 'c0ffee00-2026-4000-8000-00000000c0de';
  v_participant public.trip_participants;
  v_previous uuid;
  v_hash bytea;
begin
  select * into v_participant from public.trip_participants
  where trip_id = v_trip and lower(display_name) = lower(btrim(p_name)) and archived_at is null
  for update;
  if not found then perform private.fail('unknown_crew_member', 'That name is not on this trip.'); end if;

  -- Already this person on the trip: nothing to claim, no code needed (every launch of the crew app calls this).
  if v_participant.user_id = v_uid and exists (
    select 1 from public.trip_members m
    where m.trip_id = v_trip and m.user_id = v_uid and m.participant_id = v_participant.id and m.status = 'active') then
    return private.trip_json(v_trip);
  end if;

  -- Claiming (first time, new phone or reinstall) needs the crew code. Limit guesses per account.
  if (select count(*) from private.crew_join_attempts where user_id = v_uid and attempted_at > now() - interval '1 hour') >= 10 then
    perform private.fail('rate_limited', 'Too many attempts. Try again in an hour.', 'PT429');
  end if;
  select join_code_hash into v_hash from private.crew_settings where id;
  if v_hash is null or nullif(btrim(p_code), '') is null
     or extensions.digest(convert_to(btrim(p_code), 'UTF8'), 'sha256') <> v_hash then
    insert into private.crew_join_attempts (user_id) values (v_uid);
    perform private.fail('crew_code_required', 'This trip needs the crew code.', '42501');
  end if;

  v_previous := v_participant.user_id;
  if v_previous is distinct from v_uid then
    -- Release whatever this account held before, then take over the named participant.
    update public.trip_participants set user_id = null where trip_id = v_trip and user_id = v_uid and id <> v_participant.id;
    if v_previous is not null then
      update public.trip_members set status = 'left', status_changed_at = now()
      where trip_id = v_trip and user_id = v_previous and status = 'active';
    end if;
    update public.trip_participants set user_id = v_uid where id = v_participant.id;
  end if;

  insert into public.trip_members (trip_id, user_id, participant_id, role, status)
  values (v_trip, v_uid, v_participant.id, 'admin', 'active')
  on conflict (trip_id, user_id) do update
    set status = 'active', participant_id = excluded.participant_id, status_changed_at = now();

  -- The crew always had readable notifications (who added what, how much).
  insert into public.notification_preferences (user_id, show_details_on_lock_screen)
  values (v_uid, true)
  on conflict (user_id) do update set show_details_on_lock_screen = true, updated_at = now();

  if v_previous is distinct from v_uid then
    perform private.log_activity(v_trip, 'member_joined', v_participant.id, jsonb_build_object('participant_id', v_participant.id));
  end if;
  return private.trip_json(v_trip);
end $$;

revoke all on function public.join_crew_trip(text, text) from public, anon;
grant execute on function public.join_crew_trip(text, text) to authenticated;

-- ---------------------------------------------------------------------------
-- 2. Who may send announcements
-- ---------------------------------------------------------------------------
create or replace function private.is_crew_lead(p_trip_id uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select case
    when p_trip_id = 'c0ffee00-2026-4000-8000-00000000c0de' then exists (
      select 1 from public.trip_participants p
      where p.trip_id = p_trip_id and p.user_id = auth.uid() and p.id = 'c0ffee00-2026-4000-8000-000000000001')
    else exists (
      select 1 from public.trips t
      where t.id = p_trip_id and t.owner_id is not null and t.owner_id = auth.uid())
  end
$$;

-- ---------------------------------------------------------------------------
-- 3. Activity push fan-out with per-category preferences
-- ---------------------------------------------------------------------------
create or replace function private.enqueue_push_jobs() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_category text;
  v_actor text;
  v_title text;
  v_body text;
  v_expense record;
  v_settlement record;
begin
  v_category := case
    when new.kind like 'expense_%' then 'expense_changes'
    when new.kind like 'settlement_%' then 'settlements'
    when new.kind in ('member_joined', 'member_left', 'member_removed') then 'membership'
    when new.kind like 'receipt_%' then 'receipt_scans'
    else null end;
  if v_category is null then return new; end if;

  select coalesce(p.display_name, 'Someone') into v_actor
  from public.trip_participants p where p.trip_id = new.trip_id and p.user_id = new.actor_id;
  v_actor := coalesce(v_actor, 'Someone');

  if new.kind like 'expense_%' then
    select e.description, e.original_minor as amount_minor, e.original_currency as currency into v_expense
    from public.expenses e where e.id = new.entity_id;
    v_title := case when new.kind = 'expense_created' then 'New split' else 'Split updated' end;
    v_body := v_actor || case new.kind
        when 'expense_created' then ' added '
        when 'expense_updated' then ' edited '
        when 'expense_deleted' then ' removed '
        else ' restored ' end
      || coalesce(v_expense.description, 'an expense')
      || coalesce(' · ' || case when v_expense.currency = 'USD' then '$' else v_expense.currency || ' ' end
                  || to_char(v_expense.amount_minor / 100.0, 'FM999,999,990.00'), '');
  elsif new.kind like 'settlement_%' then
    select s.amount_minor, s.currency, pf.display_name as from_name, pt.display_name as to_name into v_settlement
    from public.settlements s
    left join public.trip_participants pf on pf.id = s.from_participant_id
    left join public.trip_participants pt on pt.id = s.to_participant_id
    where s.id = new.entity_id;
    v_title := 'Payment';
    v_body := case when new.kind = 'settlement_deleted' then v_actor || ' removed a payment'
      else coalesce(v_settlement.from_name, 'Someone') || ' paid ' || coalesce(v_settlement.to_name, 'someone')
           || coalesce(' $' || to_char(v_settlement.amount_minor / 100.0, 'FM999,999,990.00'), '') end;
  end if;
  -- Membership and receipt events carry no text: the dispatcher uses its generic wording.

  insert into public.push_jobs (user_id, trip_id, activity_id, kind, payload, dedupe_key)
  select m.user_id, new.trip_id, new.id, new.kind,
         jsonb_strip_nulls(jsonb_build_object('trip_id', new.trip_id, 'entity_id', new.entity_id, 'kind', new.kind,
                                              'activity_id', new.id, 'title', left(v_title, 80), 'body', left(v_body, 180))),
         'activity:' || new.id || ':' || m.user_id
  from public.trip_members m
  left join public.notification_preferences np on np.user_id = m.user_id
  left join public.trip_notification_settings ts on ts.user_id = m.user_id and ts.trip_id = new.trip_id
  where m.trip_id = new.trip_id and m.status = 'active'
    -- Scan results go to the requester; everything else to everyone except the actor.
    and ((new.kind like 'receipt_%' and m.user_id = new.actor_id) or (new.kind not like 'receipt_%' and m.user_id is distinct from new.actor_id))
    and coalesce(np.push_enabled, true)
    and coalesce(ts.muted, false) = false
    and case v_category
          when 'expense_changes' then coalesce(np.expense_changes, true)
          when 'settlements' then coalesce(np.settlements, true)
          when 'membership' then coalesce(np.membership, true)
          when 'receipt_scans' then coalesce(np.receipt_scans, true)
        end
    and exists (select 1 from public.devices d where d.user_id = m.user_id)
  on conflict (dedupe_key) do nothing;
  return new;
end $$;

-- Crew members who already joined keep the readable notifications they had.
insert into public.notification_preferences (user_id, show_details_on_lock_screen)
select distinct m.user_id, true
from public.trip_members m
where m.trip_id = 'c0ffee00-2026-4000-8000-00000000c0de' and m.status = 'active'
on conflict (user_id) do update set show_details_on_lock_screen = true, updated_at = now();
