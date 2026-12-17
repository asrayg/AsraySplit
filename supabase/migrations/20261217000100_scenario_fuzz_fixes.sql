-- Fixes found by the server scenario fuzzer (scripts/fuzz/trip_fuzz.py, docs/SERVER_SCENARIOS.md).
--
-- 1. Deleting a trip that had any expense or payment failed with a foreign-key violation: the
--    participant FKs from ledger rows were checked in the middle of the trips -> participants cascade,
--    before the trips -> expenses cascade had removed those rows. This also broke account deletion
--    (prepare_account_deletion deletes trips the user owns alone). The FKs are now checked at commit.
--    Deleting one participant that still has money lines is still rejected (at commit).
-- 2. Two phones retrying the same offline expense or payment at the same moment: the second call hit a
--    raw unique-key error instead of returning the saved record. Creates now serialize on the
--    idempotency key and on the record id, so a concurrent replay returns the original and a
--    different request reusing the id gets id_conflict.
-- 3. Two admins saving the first itinerary at once: both passed the "revision 0" check (no row to
--    lock yet) and the second silently overwrote the first. Saves now serialize per trip.
-- 4. Tags: the app keeps any letter ("café", "東京") and spaces could reach the server, which then failed
--    the insert with a raw check-constraint error that a queued offline expense would hit on every
--    retry. Tags are now normalized (trimmed, lowercased, spaces -> "-") and anything else is a clear
--    invalid_tag validation error.
-- 5. A trip's base currency could change when it had settlements but no expenses, leaving those
--    payments' base amounts in the old currency. Settlements now lock the currency too.

-- 1 -------------------------------------------------------------------------
alter table public.trip_members alter constraint trip_members_trip_id_participant_id_fkey deferrable initially deferred;
alter table public.expense_payments alter constraint expense_payments_trip_id_participant_id_fkey deferrable initially deferred;
alter table public.expense_allocations alter constraint expense_allocations_trip_id_participant_id_fkey deferrable initially deferred;
alter table public.expense_item_assignees alter constraint expense_item_assignees_trip_id_participant_id_fkey deferrable initially deferred;
alter table public.settlements alter constraint settlements_trip_id_from_participant_id_fkey deferrable initially deferred;
alter table public.settlements alter constraint settlements_trip_id_to_participant_id_fkey deferrable initially deferred;

-- 4 -------------------------------------------------------------------------
create or replace function private.normalize_expense_tags(p_payload jsonb) returns jsonb
language plpgsql immutable set search_path = '' as $$
declare
  v_tags jsonb := '[]'::jsonb;
  v_raw text;
  v_tag text;
begin
  if p_payload -> 'tags' is null or jsonb_typeof(p_payload -> 'tags') <> 'array' then return p_payload; end if;
  for v_raw in select jsonb_array_elements_text(p_payload -> 'tags') loop
    v_tag := regexp_replace(lower(btrim(v_raw)), '\s+', '-', 'g');
    continue when v_tag = '';
    if v_tag !~ '^[a-z0-9][a-z0-9_-]{0,31}$' then
      perform private.fail('invalid_tag', 'Tags can use letters a–z, numbers, - and _ (up to 32 characters).');
    end if;
    v_tags := v_tags || to_jsonb(v_tag);
  end loop;
  return jsonb_set(p_payload, '{tags}', v_tags);
end $$;
revoke all on function private.normalize_expense_tags(jsonb) from public;

-- 2 + 4 ---------------------------------------------------------------------
create or replace function public.create_expense(p_trip_id uuid, p_payload jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_key uuid := (p_payload ->> 'idempotency_key')::uuid;
  v_id uuid := (p_payload ->> 'id')::uuid;
  v_raw_hash text := private.request_hash(p_payload);
  v_existing public.expenses;
begin
  perform private.require_role(p_trip_id, 'member', false);
  if v_key is null or v_id is null then perform private.fail('idempotency_key_required', 'Missing request identifiers.'); end if;
  -- Serialize concurrent requests for the same key, then for the same id (always in this order).
  perform pg_advisory_xact_lock(hashtextextended('expense-key:' || p_trip_id::text || ':' || v_key::text, 0));
  perform pg_advisory_xact_lock(hashtextextended('expense-id:' || v_id::text, 0));

  select * into v_existing from public.expenses where trip_id = p_trip_id and idempotency_key = v_key;
  if found then
    -- Accept the hash of the payload as sent or as normalized (rows written before tag normalization).
    if v_existing.request_hash not in (v_raw_hash, private.request_hash(private.normalize_expense_tags(p_payload))) then
      perform private.fail('idempotency_key_reused', 'This request was already used for a different expense.', 'PT409');
    end if;
    return public.expense_json(v_existing.id);
  end if;
  if exists (select 1 from public.expenses where id = v_id) then
    perform private.fail('id_conflict', 'This expense ID is already in use.', 'PT409');
  end if;

  p_payload := private.normalize_expense_tags(p_payload);
  perform private.write_expense(p_trip_id, v_id, p_payload, false);
  perform private.log_activity(p_trip_id, 'expense_created', v_id, jsonb_build_object(
    'description', btrim(p_payload ->> 'description'), 'amount_minor', (p_payload ->> 'amount_minor')::bigint,
    'currency', upper(p_payload ->> 'currency')));
  return public.expense_json(v_id);
end $$;

create or replace function public.update_expense(p_expense_id uuid, p_expected_revision integer, p_payload jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_expense public.expenses;
begin
  select * into v_expense from public.expenses where id = p_expense_id for update;
  if not found then perform private.fail('not_found', 'This expense no longer exists.', 'PT404'); end if;
  perform private.require_role(v_expense.trip_id, 'member', false);
  if v_expense.deleted_at is not null then perform private.fail('expense_deleted', 'This expense was deleted.', 'PT409'); end if;
  if v_expense.revision <> p_expected_revision then
    raise exception using errcode = 'PT409', message = 'revision_conflict',
      hint = 'Someone else edited this expense. Review their changes before saving yours.',
      detail = jsonb_build_object('current_revision', v_expense.revision)::text;
  end if;
  p_payload := private.normalize_expense_tags(p_payload);
  perform private.write_expense(v_expense.trip_id, p_expense_id, p_payload, true);
  perform private.log_activity(v_expense.trip_id, 'expense_updated', p_expense_id, jsonb_build_object(
    'description', btrim(p_payload ->> 'description'),
    'amount_minor', (p_payload ->> 'amount_minor')::bigint, 'currency', upper(p_payload ->> 'currency'),
    'previous_amount_minor', v_expense.original_minor, 'previous_description', v_expense.description));
  return public.expense_json(p_expense_id);
end $$;

create or replace function public.record_settlement(p_trip_id uuid, p_payload jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_trip public.trips;
  v_key uuid := (p_payload ->> 'idempotency_key')::uuid;
  v_id uuid := (p_payload ->> 'id')::uuid;
  v_amount bigint := (p_payload ->> 'amount_minor')::bigint;
  v_currency char(3) := upper(coalesce(p_payload ->> 'currency', ''));
  v_rate numeric := coalesce((p_payload ->> 'exchange_rate')::numeric, 1);
  v_from uuid := (p_payload ->> 'from_participant_id')::uuid;
  v_to uuid := (p_payload ->> 'to_participant_id')::uuid;
  v_existing public.settlements;
  v_base bigint;
begin
  perform private.require_role(p_trip_id, 'member', false);
  select * into v_trip from public.trips where id = p_trip_id;
  if v_key is null or v_id is null then perform private.fail('idempotency_key_required', 'Missing request identifiers.'); end if;
  perform pg_advisory_xact_lock(hashtextextended('settlement-key:' || p_trip_id::text || ':' || v_key::text, 0));
  perform pg_advisory_xact_lock(hashtextextended('settlement-id:' || v_id::text, 0));
  select * into v_existing from public.settlements where trip_id = p_trip_id and idempotency_key = v_key;
  if found then
    if v_existing.request_hash <> private.request_hash(p_payload) then
      perform private.fail('idempotency_key_reused', 'This request was already used for a different payment.', 'PT409');
    end if;
    return to_jsonb(v_existing) - 'request_hash';
  end if;
  if exists (select 1 from public.settlements where id = v_id) then perform private.fail('id_conflict', 'This payment ID is already in use.', 'PT409'); end if;
  if v_amount is null or v_amount <= 0 then perform private.fail('invalid_amount', 'Enter an amount greater than zero.'); end if;
  if v_from is null or v_to is null or v_from = v_to then perform private.fail('invalid_parties', 'Choose two different people.'); end if;
  if (select count(*) from public.trip_participants where trip_id = p_trip_id and id in (v_from, v_to)) <> 2 then
    perform private.fail('unknown_participant', 'Both people must be part of the trip.');
  end if;
  if not exists (select 1 from public.currencies where code = v_currency) then perform private.fail('unsupported_currency', 'That currency is not supported.'); end if;
  if v_currency = v_trip.base_currency then v_rate := 1;
  elsif (p_payload ->> 'exchange_rate') is null or v_rate <= 0 then
    perform private.fail('exchange_rate_required', 'An exchange rate is required for foreign-currency payments.');
  end if;
  v_base := private.convert_minor(v_amount, v_currency, v_trip.base_currency, v_rate);
  if v_base <= 0 then perform private.fail('invalid_amount', 'The converted amount rounds to zero.'); end if;

  insert into public.settlements (id, trip_id, from_participant_id, to_participant_id, amount_minor, currency, base_amount_minor,
    exchange_rate, rate_provider, rate_date, method, reference, note, settled_at, idempotency_key, request_hash, created_by)
  values (v_id, p_trip_id, v_from, v_to, v_amount, v_currency, v_base, v_rate, p_payload ->> 'rate_provider',
    (p_payload ->> 'rate_date')::timestamptz, coalesce(p_payload ->> 'method', 'cash'), nullif(btrim(p_payload ->> 'reference'), ''),
    nullif(btrim(p_payload ->> 'note'), ''), coalesce((p_payload ->> 'settled_at')::timestamptz, now()), v_key,
    private.request_hash(p_payload), auth.uid())
  returning * into v_existing;

  update public.receipts set settlement_id = v_id
  where trip_id = p_trip_id and deleted_at is null
    and id in (select (r)::uuid from jsonb_array_elements_text(coalesce(p_payload -> 'receipt_ids', '[]'::jsonb)) as ri(r));

  perform private.log_activity(p_trip_id, 'settlement_recorded', v_id, jsonb_build_object(
    'from_participant_id', v_from, 'to_participant_id', v_to, 'amount_minor', v_amount, 'currency', v_currency));
  return to_jsonb(v_existing) - 'request_hash';
end $$;

-- 3 -------------------------------------------------------------------------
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

  -- The first save has no row to lock, so serialize saves per trip before reading the revision.
  perform pg_advisory_xact_lock(hashtextextended('itinerary:' || p_trip_id::text, 0));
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

-- 5 -------------------------------------------------------------------------
create or replace function public.update_trip(
  p_trip_id uuid,
  p_expected_revision integer,
  p_name text,
  p_emoji text,
  p_color_hex text,
  p_start_date date,
  p_end_date date,
  p_timezone text,
  p_base_currency text,
  p_budget_minor bigint
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_trip public.trips;
begin
  perform private.require_role(p_trip_id, 'admin');
  select * into v_trip from public.trips where id = p_trip_id for update;
  if v_trip.revision <> p_expected_revision then
    perform private.fail('revision_conflict', 'Someone else changed this trip. Review the latest version and try again.', 'PT409');
  end if;
  perform private.validate_timezone(p_timezone);
  if upper(p_base_currency) <> v_trip.base_currency and (
       exists (select 1 from public.expenses where trip_id = p_trip_id)
       or exists (select 1 from public.settlements where trip_id = p_trip_id))
     then perform private.fail('base_currency_locked', 'The trip currency cannot change after expenses or payments are added.', 'PT409');
  end if;
  update public.trips set
    name = btrim(p_name), emoji = p_emoji, color_hex = p_color_hex, start_date = p_start_date, end_date = p_end_date,
    timezone = p_timezone, base_currency = upper(p_base_currency), budget_minor = p_budget_minor, revision = revision + 1
  where id = p_trip_id;
  perform private.log_activity(p_trip_id, 'trip_updated', p_trip_id, jsonb_build_object('name', btrim(p_name)));
  return private.trip_json(p_trip_id);
end $$;
