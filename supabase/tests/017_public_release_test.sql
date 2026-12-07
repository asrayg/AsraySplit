-- Public App Store release: announcements and activity push preferences on an ordinary (non-crew) trip.
begin;
\ir helpers/test_helpers.psql
select plan(9);

select 'aaaaaaaa-0000-0000-0000-0000000000a1'::uuid as trip \gset
select tests.create_user('owner@example.com', 'Olive') as owner \gset
select tests.create_user('friend@example.com', 'Fred') as friend \gset
insert into public.devices (user_id, apns_token, environment, bundle_id) values
  (:'owner', repeat('a', 64), 'sandbox', 'com.asray.AsraySplit'),
  (:'friend', repeat('b', 64), 'sandbox', 'com.asray.AsraySplit');

select tests.authenticate_as(:'owner');
select public.create_trip(:'trip', 'Lisbon', 'EUR') as t \gset
select public.create_invite(:'trip', 'member', 24, 5) as invite \gset
select tests.authenticate_as(:'friend');
select public.accept_invite(:'invite'::jsonb ->> 'token') as j \gset

select tests.reset_role();
select is((select count(*)::int from public.push_jobs where kind = 'member_joined' and user_id = :'owner'), 1,
  'owner is told when someone joins');

-- Announcements: the owner of an ordinary trip may announce; other members may not.
select tests.authenticate_as(:'friend');
select throws_ok(format($$ select public.post_trip_message(%L, gen_random_uuid(), 'hi all', null, true) $$, :'trip'),
  '42501', 'announcements_restricted', 'members cannot announce');
select tests.authenticate_as(:'owner');
select ok((public.post_trip_message(:'trip', gen_random_uuid(), 'Dinner at 8', null, true) ->> 'is_announcement')::boolean,
  'the trip owner can announce');

-- Per-category preferences: the friend turns off expense notifications but keeps payments.
select tests.reset_role();
insert into public.notification_preferences (user_id, expense_changes, settlements) values (:'friend', false, true);
select participant_id as owner_p from public.trip_members where trip_id = :'trip' and user_id = :'owner' \gset
select participant_id as friend_p from public.trip_members where trip_id = :'trip' and user_id = :'friend' \gset

select tests.authenticate_as(:'owner');
select public.create_expense(:'trip', tests.expense_payload(:'owner_p', 5000,
  jsonb_build_array(jsonb_build_object('participant_id', :'owner_p', 'amount_minor', 2500),
                    jsonb_build_object('participant_id', :'friend_p', 'amount_minor', 2500)), 'EUR')) as e \gset
select tests.reset_role();
select is((select count(*)::int from public.push_jobs where kind = 'expense_created' and user_id = :'friend'), 0,
  'expense notifications respect the preference');

select tests.authenticate_as(:'owner');
select public.record_settlement(:'trip', jsonb_build_object('id', gen_random_uuid(), 'idempotency_key', gen_random_uuid(),
  'from_participant_id', :'friend_p', 'to_participant_id', :'owner_p', 'amount_minor', 2500, 'currency', 'EUR',
  'method', 'cash', 'settled_at', now())) as s \gset
select tests.reset_role();
select is((select count(*)::int from public.push_jobs where kind = 'settlement_recorded' and user_id = :'friend'), 1,
  'payment notifications still sent');
select ok((select payload ? 'body' from public.push_jobs where kind = 'settlement_recorded' and user_id = :'friend'),
  'readable text is stored for the dispatcher to show only with lock-screen details on');

-- Muting the trip stops everything from it.
insert into public.trip_notification_settings (user_id, trip_id, muted) values (:'friend', :'trip', true);
select tests.authenticate_as(:'owner');
select public.post_trip_message(:'trip', gen_random_uuid(), 'anyone up?') as m \gset
select tests.reset_role();
select is((select count(*)::int from public.push_jobs where kind = 'chat_message' and user_id = :'friend'), 0, 'muted trip sends no chat push');

-- The crew trip's join function can't be used to reach an ordinary trip, and no default code exists.
select is((select count(*)::int from private.crew_settings), 0, 'no crew code is set by migrations');
select tests.authenticate_as(:'friend');
select throws_ok($$ select public.join_crew_trip('Asray', '') $$, '42501', 'crew_code_required', 'public users cannot claim crew names');

select * from finish();
rollback;
