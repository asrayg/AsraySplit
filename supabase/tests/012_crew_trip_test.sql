begin;
\ir helpers/test_helpers.psql
select plan(16);

select 'c0ffee00-2026-4000-8000-00000000c0de'::uuid as trip \gset
select tests.create_user('c1@example.com', 'Asray') as u1 \gset
select tests.create_user('c2@example.com', 'Anoop') as u2 \gset
select tests.create_user('c3@example.com', 'Asray again') as u3 \gset
select tests.create_user('mallory@example.com', 'Mallory') as mallory \gset

select ok(not has_function_privilege('anon', 'public.join_crew_trip(text, text)', 'execute'), 'anon cannot join');
select ok(not has_function_privilege('authenticated', 'private.set_crew_join_code(text)', 'execute'), 'users cannot set the crew code');
select is((select count(*)::int from public.trip_participants where trip_id = :'trip'), 4, 'crew trip has four participants');

-- No code configured: nobody can claim a name (fail closed).
select tests.authenticate_as(:'u1');
select throws_ok($$ select public.join_crew_trip('Asray', 'anything') $$, '42501', 'crew_code_required', 'claims refused until a code is set');

select tests.reset_role();
select private.set_crew_join_code('sunny-coqui-42');

select tests.authenticate_as(:'u1');
select throws_ok($$ select public.join_crew_trip('Asray') $$, '42501', 'crew_code_required', 'claiming without the code is refused');
select throws_ok($$ select public.join_crew_trip('Asray', 'wrong') $$, '42501', 'crew_code_required', 'wrong code is refused');
select is(public.join_crew_trip('asray', 'sunny-coqui-42') ->> 'id', :'trip', 'joins by name with the code, case-insensitive');
select ok(public.join_crew_trip('Asray') is not null, 'the holder rejoins without the code (installed crew builds)');
select throws_ok($$ select public.join_crew_trip('Mallory', 'sunny-coqui-42') $$, '22023', 'unknown_crew_member', 'unknown names rejected');
select public.create_expense(:'trip', tests.expense_payload('c0ffee00-2026-4000-8000-000000000001', 1000,
  jsonb_build_array(jsonb_build_object('participant_id', 'c0ffee00-2026-4000-8000-000000000001', 'amount_minor', 1000)))) as e \gset

select tests.authenticate_as(:'u2');
select public.join_crew_trip('Anoop', 'sunny-coqui-42') as j \gset
select is(jsonb_array_length(public.list_expenses(:'trip')), 1, 'second crew member sees shared expenses');

-- A stranger with the public app cannot take over a crew member.
select tests.authenticate_as(:'mallory');
select throws_ok($$ select public.join_crew_trip('Asray') $$, '42501', 'crew_code_required', 'stranger cannot hijack a claimed name');
select throws_ok(format($$ select public.get_trip(%L) $$, :'trip'), '42501', 'not_trip_member', 'stranger has no access');

-- Reinstall: a new anonymous account with the code claims "Asray" and inherits that participant.
select tests.authenticate_as(:'u3');
select public.join_crew_trip('Asray', 'sunny-coqui-42') as j \gset
select tests.reset_role();
select is((select user_id from public.trip_participants where id = 'c0ffee00-2026-4000-8000-000000000001'), :'u3'::uuid,
  'participant moves to the new account');
select is((select status from public.trip_members where trip_id = :'trip' and user_id = :'u1'), 'left', 'old account membership retired');
select ok((select show_details_on_lock_screen from public.notification_preferences where user_id = :'u3'), 'crew members get readable notifications');

select tests.authenticate_as(:'u1');
select throws_ok(format($$ select public.get_trip(%L) $$, :'trip'), '42501', 'not_trip_member', 'old account loses access');

select * from finish();
rollback;
