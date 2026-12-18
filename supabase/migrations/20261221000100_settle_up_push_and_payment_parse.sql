-- Settle-up helpers:
-- 1. private.format_money: amounts in push text use the real currency and its decimals (was always "$" / 2 digits).
-- 2. Activity pushes: "Asray recorded that Maya paid Sam €40.00" when someone records a payment for others.
-- 3. request_payment_reminder also pushes the debtor ("Asray: you owe Sam €42.10 for Lisbon"), keeping one
--    reminder per debtor per trip per day and the same return values ({queued, reason}) plus `channels`.
-- 4. begin_payment_parse: membership + per-user quota for the parse-payments AI function (metered in ai_usage).

-- ---------------------------------------------------------------------------
-- 1. Money text for notifications
-- ---------------------------------------------------------------------------
create or replace function private.format_money(p_minor bigint, p_currency text) returns text
language plpgsql stable security definer set search_path = '' as $$
declare
  v_digits integer := coalesce((select fraction_digits from public.currencies where code = upper(p_currency)), 2);
  v_pattern text := 'FM999,999,999,990' || case when v_digits > 0 then '.' || repeat('0', v_digits) else '' end;
  v_number text;
begin
  if p_minor is null or p_currency is null then return null; end if;
  v_number := to_char(abs(p_minor) / power(10::numeric, v_digits), v_pattern);
  return case when p_minor < 0 then '-' else '' end || case upper(p_currency)
    when 'USD' then '$' when 'EUR' then '€' when 'GBP' then '£' when 'JPY' then '¥' when 'INR' then '₹'
    when 'CAD' then 'CA$' when 'AUD' then 'A$' when 'MXN' then 'MX$'
    else upper(p_currency) || ' ' end || v_number;
end $$;
revoke all on function private.format_money(bigint, text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 2. Activity push fan-out (same rules as 20261202000100; only the money text changed)
-- ---------------------------------------------------------------------------
create or replace function private.enqueue_push_jobs() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_category text;
  v_actor text;
  v_actor_participant uuid;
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

  select coalesce(p.display_name, 'Someone'), p.id into v_actor, v_actor_participant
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
      || coalesce(' · ' || private.format_money(v_expense.amount_minor, v_expense.currency), '');
  elsif new.kind like 'settlement_%' then
    select s.amount_minor, s.currency, s.from_participant_id, s.to_participant_id,
           pf.display_name as from_name, pt.display_name as to_name into v_settlement
    from public.settlements s
    left join public.trip_participants pf on pf.id = s.from_participant_id
    left join public.trip_participants pt on pt.id = s.to_participant_id
    where s.id = new.entity_id;
    v_title := 'Payment';
    v_body := case
      when new.kind = 'settlement_deleted' then v_actor || ' removed a payment'
      else
        -- Someone recording a payment between two other people says so.
        case when v_actor_participant is not null
                  and v_actor_participant is distinct from v_settlement.from_participant_id
                  and v_actor_participant is distinct from v_settlement.to_participant_id
             then v_actor || ' recorded that ' else '' end
        || coalesce(v_settlement.from_name, 'Someone') || ' paid ' || coalesce(v_settlement.to_name, 'someone')
        || coalesce(' ' || private.format_money(v_settlement.amount_minor, v_settlement.currency), '')
      end;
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

-- ---------------------------------------------------------------------------
-- 3. "Remind": email and/or push, once per debtor per trip per day
-- ---------------------------------------------------------------------------
-- Returns {queued, reason, channels}. reason: null | no_account | settled | opted_out | already_reminded_today.
-- channels lists what was queued ('email', 'push'). opted_out means neither channel can reach the debtor
-- (reminder emails off, and push off / payments notifications off / trip muted / no device).
create or replace function public.request_payment_reminder(p_trip_id uuid, p_debtor_participant_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := private.require_user();
  v_role text;
  v_my_participant uuid;
  v_debtor_user uuid;
  v_owed_to_me bigint;
  v_summary jsonb;
  v_day text := to_char(now() at time zone 'utc', 'YYYY-MM-DD');
  v_email_key text;
  v_push_key text;
  v_email_ok boolean;
  v_push_ok boolean;
  v_requester text;
  v_payee text;
  v_amount bigint;
  v_body text;
  v_channels text[] := '{}';
  v_inserted integer;
begin
  v_role := private.require_role(p_trip_id, 'member');
  select participant_id into v_my_participant from public.trip_members where trip_id = p_trip_id and user_id = v_uid;
  select m.user_id into v_debtor_user from public.trip_members m where m.trip_id = p_trip_id and m.participant_id = p_debtor_participant_id and m.status = 'active';
  if v_debtor_user is null then return jsonb_build_object('queued', false, 'reason', 'no_account', 'channels', '[]'::jsonb); end if;
  if v_debtor_user = v_uid then perform private.fail('invalid_parties', 'You can’t remind yourself.'); end if;

  select coalesce(sum(s.amount_minor), 0) into v_owed_to_me from public.suggested_settlements(p_trip_id) s
  where s.from_participant_id = p_debtor_participant_id and s.to_participant_id = v_my_participant;
  if v_owed_to_me = 0 and v_role not in ('owner', 'admin') then
    perform private.fail('nothing_owed', 'This person doesn’t owe you anything.', 'PT409');
  end if;

  v_summary := private.debt_summary(p_trip_id, v_debtor_user);
  if coalesce((v_summary ->> 'amount_minor')::bigint, 0) = 0 then
    return jsonb_build_object('queued', false, 'reason', 'settled', 'channels', '[]'::jsonb);
  end if;

  select coalesce(np.email_reminders, true),
         coalesce(np.push_enabled, true) and coalesce(np.settlements, true)
           and not exists (select 1 from public.trip_notification_settings ts where ts.user_id = v_debtor_user and ts.trip_id = p_trip_id and ts.muted)
           and exists (select 1 from public.devices d where d.user_id = v_debtor_user)
    into v_email_ok, v_push_ok
  from (select 1) one left join public.notification_preferences np on np.user_id = v_debtor_user;
  if not v_email_ok and not v_push_ok then
    return jsonb_build_object('queued', false, 'reason', 'opted_out', 'channels', '[]'::jsonb);
  end if;

  -- One reminder a day, whichever channels it went out on.
  v_email_key := 'request:' || p_trip_id || ':' || v_debtor_user || ':' || v_day;
  v_push_key := 'reminder:' || p_trip_id || ':' || v_debtor_user || ':' || v_day;
  perform pg_advisory_xact_lock(hashtextextended(v_push_key, 0));
  if exists (select 1 from public.email_jobs where dedupe_key = v_email_key)
     or exists (select 1 from public.push_jobs where dedupe_key = v_push_key) then
    return jsonb_build_object('queued', false, 'reason', 'already_reminded_today', 'channels', '[]'::jsonb);
  end if;

  v_requester := coalesce((select display_name from public.trip_participants where trip_id = p_trip_id and user_id = v_uid),
                          (select display_name from public.profiles where id = v_uid), 'Someone');

  if v_email_ok then
    insert into public.email_jobs (user_id, trip_id, kind, data, dedupe_key, created_by)
    values (v_debtor_user, p_trip_id, 'payment_request',
            v_summary || jsonb_build_object('requested_by', (select display_name from public.profiles where id = v_uid)),
            v_email_key, v_uid)
    on conflict (dedupe_key) do nothing;
    get diagnostics v_inserted = row_count;
    if v_inserted > 0 then v_channels := array_append(v_channels, 'email'); end if;
  end if;

  if v_push_ok then
    -- "Asray: you owe me €42.10 for Lisbon" (the requester is owed), "Asray: you owe Sam €42.10 for Lisbon"
    -- (an admin reminding for someone else) or "Asray: you owe €80.00 for Lisbon" (several people).
    if jsonb_array_length(v_summary -> 'pay_to') = 1 then
      v_payee := case when v_owed_to_me > 0 then 'me' else (v_summary -> 'pay_to' -> 0 ->> 'name') end;
      v_amount := (v_summary -> 'pay_to' -> 0 ->> 'amount_minor')::bigint;
    else
      v_payee := null;
      v_amount := (v_summary ->> 'amount_minor')::bigint;
    end if;
    v_body := v_requester || ': you owe ' || coalesce(v_payee || ' ', '')
      || private.format_money(v_amount, v_summary ->> 'currency') || ' for ' || (v_summary ->> 'trip_name');
    insert into public.push_jobs (user_id, trip_id, kind, payload, dedupe_key)
    values (v_debtor_user, p_trip_id, 'payment_reminder',
            jsonb_build_object('trip_id', p_trip_id, 'kind', 'payment_reminder', 'title', 'Payment reminder',
                               'body', left(v_body, 180),
                               -- Lock-screen text when "show details" is off: no amounts.
                               'safe_body', left(v_requester || ' reminded you to settle up', 180)),
            v_push_key)
    on conflict (dedupe_key) do nothing;
    get diagnostics v_inserted = row_count;
    if v_inserted > 0 then v_channels := array_append(v_channels, 'push'); end if;
  end if;

  return jsonb_build_object('queued', cardinality(v_channels) > 0,
    'reason', case when cardinality(v_channels) > 0 then null else 'already_reminded_today' end,
    'channels', to_jsonb(v_channels));
end $$;

revoke all on function public.request_payment_reminder(uuid, uuid) from public, anon, authenticated;
grant execute on function public.request_payment_reminder(uuid, uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- 4. Metered "Record several payments" reading
-- ---------------------------------------------------------------------------
insert into private.app_limits (key, value) values ('payment_parses_per_day', 40), ('payment_parses_per_month', 400)
on conflict (key) do nothing;

-- Called by the parse-payments function with the user's JWT: any member who can record payments may use it.
-- Returns the usage row plus what the model needs: the trip's base currency and its people, with the caller marked.
create or replace function public.begin_payment_parse(p_trip_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := private.require_user();
  v_usage uuid;
  v_daily integer;
  v_monthly integer;
  v_global integer;
begin
  perform private.require_role(p_trip_id, 'member', false);
  select count(*) into v_daily from public.ai_usage
   where user_id = v_uid and feature = 'payment_parse' and created_at > now() - interval '1 day' and outcome <> 'quota_exceeded';
  select count(*) into v_monthly from public.ai_usage
   where user_id = v_uid and feature = 'payment_parse' and created_at > now() - interval '30 days' and outcome <> 'quota_exceeded';
  select count(*) into v_global from public.ai_usage where created_at > now() - interval '1 day' and outcome <> 'quota_exceeded';
  if v_daily >= (select value from private.app_limits where key = 'payment_parses_per_day')
     or v_monthly >= (select value from private.app_limits where key = 'payment_parses_per_month')
     or v_global >= (select value from private.app_limits where key = 'receipt_scans_global_per_day') then
    perform private.fail('parse_quota_exceeded', 'You have reached today’s limit for reading payments with AI. You can still record them one by one.', 'PT429');
  end if;
  insert into public.ai_usage (user_id, trip_id, feature) values (v_uid, p_trip_id, 'payment_parse') returning id into v_usage;
  return jsonb_build_object(
    'usage_id', v_usage,
    'trip_name', (select name from public.trips where id = p_trip_id),
    'base_currency', (select base_currency from public.trips where id = p_trip_id),
    'me', (select id from public.trip_participants where trip_id = p_trip_id and user_id = v_uid),
    'participants', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'display_name', p.display_name) order by p.display_name, p.id)
                               from public.trip_participants p where p.trip_id = p_trip_id and p.archived_at is null), '[]'::jsonb));
end $$;

revoke all on function public.begin_payment_parse(uuid) from public, anon, authenticated;
grant execute on function public.begin_payment_parse(uuid) to authenticated;
