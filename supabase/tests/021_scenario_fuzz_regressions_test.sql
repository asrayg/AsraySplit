-- Regressions found by scripts/fuzz/trip_fuzz.py (fixed in 20261217000100_scenario_fuzz_fixes.sql).
-- The concurrency fixes (same-key replays from two phones, first itinerary save from two admins) need two
-- sessions, so they are exercised by the fuzzer itself; this file covers the single-session ones.
begin;
\ir helpers/test_helpers.psql
select plan(14);

select tests.create_user('o@example.com', 'Own') as uo \gset
select tests.create_user('m@example.com', 'Mem') as um \gset
select gen_random_uuid() as trip \gset

select tests.authenticate_as(:'uo');
select public.create_trip(:'trip', 'Porto', 'EUR', '🍷', '23C58A', null, null, 'Europe/Lisbon', null, array['Guest']) is not null;
select (select id from public.trip_participants where trip_id = :'trip' and user_id = :'uo') as po \gset
select (select id from public.trip_participants where trip_id = :'trip' and user_id is null) as pg \gset

-- Tags: spaces become "-", case folds; non-ASCII or a leading "-" is a clear validation error.
select public.create_expense(:'trip', tests.expense_payload(:'po', 1000, jsonb_build_array(
  jsonb_build_object('participant_id', :'po', 'amount_minor', 500), jsonb_build_object('participant_id', :'pg', 'amount_minor', 500)),
  'EUR', '{"tags": ["  Late   Night ", "Dinner", "dinner"]}'::jsonb)) as e1 \gset
select is(:'e1'::jsonb -> 'tags', '["dinner", "late-night"]'::jsonb, 'tags are trimmed, lowercased, spaces become -, duplicates merge');
select throws_ok(format($$ select public.create_expense(%L, tests.expense_payload(%L, 100, jsonb_build_array(jsonb_build_object('participant_id', %L, 'amount_minor', 100)), 'EUR', '{"tags": ["café"]}')) $$, :'trip', :'po', :'po'),
  '22023', 'invalid_tag', 'non-ASCII tag is a validation error, not a constraint violation');
select throws_ok(format($$ select public.create_expense(%L, tests.expense_payload(%L, 100, jsonb_build_array(jsonb_build_object('participant_id', %L, 'amount_minor', 100)), 'EUR', '{"tags": ["-x"]}')) $$, :'trip', :'po', :'po'),
  '22023', 'invalid_tag', 'tag starting with - is a validation error');
select throws_ok(format($$ select public.update_expense(%L, 1, tests.expense_payload(%L, 100, jsonb_build_array(jsonb_build_object('participant_id', %L, 'amount_minor', 100)), 'EUR', '{"tags": ["東京"]}')) $$, :'e1'::jsonb ->> 'id', :'po', :'po'),
  '22023', 'invalid_tag', 'update validates tags too');
select throws_ok(format($$ select public.create_expense(%L, tests.expense_payload(%L, 100, jsonb_build_array(jsonb_build_object('participant_id', %L, 'amount_minor', 100)), 'EUR', jsonb_build_object('tags', (select jsonb_agg('t' || g) from generate_series(1, 21) g)))) $$, :'trip', :'po', :'po'),
  '22023', 'too_many_tags', 'at most 20 tags');

-- A second person can't claim a guest someone already claimed.
select public.create_invite(:'trip', 'member', 24, 5, null) ->> 'token' as tok \gset
select tests.authenticate_as(:'um');
select is(public.accept_invite(:'tok', :'pg') ->> 'error', null, 'first claim of the guest works');
select tests.create_user('z@example.com', 'Zed') as uz \gset
select tests.authenticate_as(:'uz');
select is(public.accept_invite(:'tok', :'pg') ->> 'error', 'participant_unavailable', 'second claim of the same guest is refused');
select tests.authenticate_as(:'uo');

-- Settlements alone lock the base currency.
select gen_random_uuid() as trip2 \gset
select public.create_trip(:'trip2', 'Loan', 'USD', '💸', '23C58A', null, null, 'UTC', null, array['Pal']) is not null;
select (select id from public.trip_participants where trip_id = :'trip2' and user_id = :'uo') as qo \gset
select (select id from public.trip_participants where trip_id = :'trip2' and user_id is null) as qp \gset
select public.record_settlement(:'trip2', jsonb_build_object('id', gen_random_uuid(), 'idempotency_key', gen_random_uuid(),
  'from_participant_id', :'qp', 'to_participant_id', :'qo', 'amount_minor', 2500, 'currency', 'USD')) is not null;
select throws_ok(format($$ select public.record_settlement(%L, jsonb_build_object('id', gen_random_uuid(), 'idempotency_key', gen_random_uuid(),
  'from_participant_id', %L, 'to_participant_id', %L, 'amount_minor', 100, 'currency', 'EUR')) $$, :'trip2', :'qp', :'qo'),
  '22023', 'exchange_rate_required', 'a foreign-currency payment needs a rate');
select throws_ok(format($$ select public.update_trip(%L, 1, 'Loan', '💸', '23C58A', null, null, 'UTC', 'EUR', null) $$, :'trip2'),
  'PT409', 'base_currency_locked', 'a recorded payment locks the trip currency');

-- Deleting a trip with expenses, settlements and itemized assignees works (it used to violate an FK).
select public.create_expense(:'trip', tests.expense_payload(:'pg', 3000, jsonb_build_array(
  jsonb_build_object('participant_id', :'po', 'amount_minor', 1500), jsonb_build_object('participant_id', :'pg', 'amount_minor', 1500)), 'EUR',
  jsonb_build_object('split_method', 'itemized', 'items', jsonb_build_array(jsonb_build_object('id', gen_random_uuid(), 'name', 'Wine', 'amount_minor', 3000,
    'assignees', jsonb_build_array(jsonb_build_object('participant_id', :'po'), jsonb_build_object('participant_id', :'pg'))))))) is not null;
select public.record_settlement(:'trip', jsonb_build_object('id', gen_random_uuid(), 'idempotency_key', gen_random_uuid(),
  'from_participant_id', :'pg', 'to_participant_id', :'po', 'amount_minor', 500, 'currency', 'EUR')) is not null;
select lives_ok(format($$ select public.delete_trip(%L) $$, :'trip'), 'owner can delete a trip that has expenses and payments');
select tests.reset_role();
select is((select count(*)::int from public.expenses where trip_id = :'trip') + (select count(*)::int from public.settlements where trip_id = :'trip')
  + (select count(*)::int from public.trip_participants where trip_id = :'trip'), 0, 'nothing of the deleted trip is left');

-- Account deletion removes a solo trip that has expenses (it used to fail on the same FK).
select tests.authenticate_as(:'um');
select gen_random_uuid() as trip3 \gset
select public.create_trip(:'trip3', 'Solo', 'USD', '🎒', '23C58A', null, null, 'UTC', null, array['Friend']) is not null;
select (select id from public.trip_participants where trip_id = :'trip3' and user_id = :'um') as so \gset
select public.create_expense(:'trip3', tests.expense_payload(:'so', 4200, jsonb_build_array(jsonb_build_object('participant_id', :'so', 'amount_minor', 4200)))) is not null;
select lives_ok($$ select public.prepare_account_deletion() $$, 'account deletion works when the user owns a solo trip with expenses');
select tests.reset_role();
select is((select count(*)::int from public.trips where id = :'trip3'), 0, 'the solo trip was deleted with the account');

-- A participant that still has money lines can't be deleted on its own (the deferred FK still holds).
select throws_ok(format($$ set constraints all immediate; delete from public.trip_participants where id = %L $$, :'qp'),
  '23503', null, 'deleting a participant with payments is still rejected');
