begin;
\ir helpers/test_helpers.psql
select plan(27);

select tests.create_user('su-asray@example.com', 'Asray') as asray \gset
select tests.create_user('su-maya@example.com', 'Maya') as maya \gset
select tests.create_user('su-sam@example.com', 'Sam') as sam \gset
select tests.create_user('su-out@example.com', 'Out') as outsider \gset
select '99999999-0000-0000-0000-0000000003cc'::uuid as trip \gset

select tests.authenticate_as(:'asray');
select public.create_trip(:'trip', 'Lisbon', 'EUR') as t \gset
select public.register_device(repeat('d1', 32), 'sandbox', 'com.asray.AsraySplit') as d0 \gset
select public.create_invite(:'trip', 'member', 24, 5) as invite \gset
select tests.authenticate_as(:'maya');
select public.accept_invite(:'invite'::jsonb ->> 'token') as j1 \gset
select public.register_device(repeat('d2', 32), 'sandbox', 'com.asray.AsraySplit') as d1 \gset
select tests.authenticate_as(:'sam');
select public.accept_invite(:'invite'::jsonb ->> 'token') as j2 \gset
select public.register_device(repeat('d3', 32), 'sandbox', 'com.asray.AsraySplit') as d2 \gset

select tests.reset_role();
select (select id from public.trip_participants where trip_id = :'trip' and user_id = :'asray') as pa \gset
select (select id from public.trip_participants where trip_id = :'trip' and user_id = :'maya') as pm \gset
select (select id from public.trip_participants where trip_id = :'trip' and user_id = :'sam') as ps \gset

-- Asray pays €84.20 for Asray and Sam: Sam owes Asray €42.10.
select tests.authenticate_as(:'asray');
select public.create_expense(:'trip', tests.expense_payload(:'pa', 8420, jsonb_build_array(
  jsonb_build_object('participant_id', :'pa', 'amount_minor', 4210), jsonb_build_object('participant_id', :'ps', 'amount_minor', 4210)), 'EUR')) as e \gset

-- Remind: who may
select tests.authenticate_as(:'outsider');
select throws_ok(format($$ select public.request_payment_reminder(%L, %L) $$, :'trip', :'ps'), '42501', 'not_trip_member', 'non-members cannot remind');
select tests.authenticate_as(:'maya');
select throws_ok(format($$ select public.request_payment_reminder(%L, %L) $$, :'trip', :'ps'), 'PT409', 'nothing_owed', 'members cannot remind someone who owes them nothing');

-- Remind: push + email, once a day
select tests.authenticate_as(:'asray');
select public.request_payment_reminder(:'trip', :'ps') as r1 \gset
select is((:'r1'::jsonb ->> 'queued')::boolean, true, 'the person owed can remind');
select is(:'r1'::jsonb -> 'channels', '["email", "push"]'::jsonb, 'reminder goes out by email and push');
select is((public.request_payment_reminder(:'trip', :'ps') ->> 'reason'), 'already_reminded_today', 'one reminder per day');
select tests.reset_role();
select is((select count(*)::int from public.push_jobs where kind = 'payment_reminder'), 1, 'exactly one reminder push');
select is((select user_id from public.push_jobs where kind = 'payment_reminder'), :'sam'::uuid, 'the push goes to the debtor');
select is((select payload ->> 'body' from public.push_jobs where kind = 'payment_reminder'), 'Asray: you owe me €42.10 for Lisbon', 'push says who, how much and which trip');
select is((select payload ->> 'safe_body' from public.push_jobs where kind = 'payment_reminder'), 'Asray reminded you to settle up', 'lock-screen text without details has no amount');
select is((select payload ->> 'kind' from public.push_jobs where kind = 'payment_reminder'), 'payment_reminder', 'payload carries the kind for routing');
select is((select count(*)::int from public.email_jobs where kind = 'payment_request'), 1, 'one reminder email');

-- Email off but push on: push only.
delete from public.push_jobs where kind = 'payment_reminder';
delete from public.email_jobs;
update public.notification_preferences set email_reminders = false where user_id = :'sam';
select tests.authenticate_as(:'asray');
select is(public.request_payment_reminder(:'trip', :'ps') -> 'channels', '["push"]'::jsonb, 'email opt-out still pushes');

-- Payments notifications off (and no email): opted out.
select tests.reset_role();
delete from public.push_jobs where kind = 'payment_reminder';
update public.notification_preferences set settlements = false where user_id = :'sam';
select tests.authenticate_as(:'asray');
select is(public.request_payment_reminder(:'trip', :'ps') ->> 'reason', 'opted_out', 'no channel left → opted_out');
select tests.reset_role();
select is((select count(*)::int from public.push_jobs where kind = 'payment_reminder'), 0, 'opted-out debtor gets no push');

-- Trip muted (email back on): email only.
update public.notification_preferences set settlements = true, email_reminders = true where user_id = :'sam';
insert into public.trip_notification_settings (user_id, trip_id, muted) values (:'sam', :'trip', true);
select tests.authenticate_as(:'asray');
select is(public.request_payment_reminder(:'trip', :'ps') -> 'channels', '["email"]'::jsonb, 'a muted trip gets no reminder push');
select tests.reset_role();
delete from public.trip_notification_settings where user_id = :'sam';

-- Admin reminding on someone else's behalf names the payee.
delete from public.email_jobs;
update public.trip_members set role = 'admin' where trip_id = :'trip' and user_id = :'maya';
select tests.authenticate_as(:'maya');
select is((public.request_payment_reminder(:'trip', :'ps') ->> 'queued')::boolean, true, 'admins can remind for others');
select tests.reset_role();
select is((select payload ->> 'body' from public.push_jobs where kind = 'payment_reminder'), 'Maya: you owe Asray €42.10 for Lisbon', 'admin reminder names who is owed');
update public.trip_members set role = 'member' where trip_id = :'trip' and user_id = :'maya';

-- Recorded payments: everyone else hears about it, with the real currency; the recorder hears nothing.
select tests.authenticate_as(:'asray');
select public.record_settlement(:'trip', jsonb_build_object('id', gen_random_uuid(), 'idempotency_key', gen_random_uuid(),
  'from_participant_id', :'pm', 'to_participant_id', :'ps', 'amount_minor', 4000, 'currency', 'EUR', 'method', 'venmo')) as s1 \gset
select tests.reset_role();
select is((select payload ->> 'body' from public.push_jobs where kind = 'settlement_recorded' and user_id = :'maya'),
          'Asray recorded that Maya paid Sam €40.00', 'payer is told who recorded it');
select is((select payload ->> 'body' from public.push_jobs where kind = 'settlement_recorded' and user_id = :'sam'),
          'Asray recorded that Maya paid Sam €40.00', 'receiver is told who recorded it');
select is((select count(*)::int from public.push_jobs where kind = 'settlement_recorded' and user_id = :'asray'), 0, 'the recorder gets no push');

select tests.authenticate_as(:'sam');
select public.record_settlement(:'trip', jsonb_build_object('id', gen_random_uuid(), 'idempotency_key', gen_random_uuid(),
  'from_participant_id', :'ps', 'to_participant_id', :'pa', 'amount_minor', 1000, 'currency', 'EUR', 'method', 'cash')) as s2 \gset
select tests.reset_role();
select is((select payload ->> 'body' from public.push_jobs where kind = 'settlement_recorded' and user_id = :'asray'),
          'Sam paid Asray €10.00', 'paying yourself reads plainly');

-- begin_payment_parse: members only, metered, returns the people to match.
select tests.authenticate_as(:'outsider');
select throws_ok(format($$ select public.begin_payment_parse(%L) $$, :'trip'), '42501', 'not_trip_member', 'non-members cannot read payments with AI');
select tests.authenticate_as(:'maya');
select public.begin_payment_parse(:'trip') as job \gset
select ok((:'job'::jsonb ->> 'usage_id')::uuid is not null, 'members start a metered parse');
select is(:'job'::jsonb ->> 'base_currency', 'EUR', 'parse gets the base currency');
select is((:'job'::jsonb ->> 'me')::uuid, :'pm'::uuid, 'parse marks the caller');
select is(jsonb_array_length(:'job'::jsonb -> 'participants'), 3, 'parse gets every traveler');
select tests.reset_role();
update private.app_limits set value = 1 where key = 'payment_parses_per_day';
select tests.authenticate_as(:'maya');
select throws_ok(format($$ select public.begin_payment_parse(%L) $$, :'trip'), 'PT429', 'parse_quota_exceeded', 'daily parse limit enforced');

select * from finish();
rollback;
