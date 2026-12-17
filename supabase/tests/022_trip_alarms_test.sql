begin;
\ir helpers/test_helpers.psql
select plan(48);

select tests.create_user('al-owner@example.com', 'Asray') as owner \gset
select tests.create_user('al-admin@example.com', 'Arjun') as admin \gset
select tests.create_user('al-member@example.com', 'Anoop') as member \gset
select tests.create_user('al-other@example.com', 'Justin') as other \gset
select tests.create_user('al-stranger@example.com', 'Eve') as stranger \gset
select '99999999-0000-0000-0000-0000000002aa'::uuid as trip \gset
select 'aaaaaaaa-0000-4000-8000-000000000001'::uuid as g1 \gset
select 'aaaaaaaa-0000-4000-8000-000000000002'::uuid as g2 \gset
select 'aaaaaaaa-0000-4000-8000-000000000003'::uuid as p1 \gset
select 'aaaaaaaa-0000-4000-8000-000000000004'::uuid as p2 \gset

-- Grants and RLS: reads only through RLS, writes only through RPCs, nothing for anon.
select ok(not has_table_privilege('authenticated', 'public.trip_alarms', 'insert')
       and not has_table_privilege('authenticated', 'public.trip_alarms', 'update')
       and not has_table_privilege('authenticated', 'public.trip_alarms', 'delete'), 'authenticated cannot write alarms directly');
select ok(not has_table_privilege('authenticated', 'public.trip_alarm_acks', 'insert')
       and not has_table_privilege('authenticated', 'public.trip_alarm_acks', 'update'), 'authenticated cannot write acks directly');
select ok(not has_table_privilege('anon', 'public.trip_alarms', 'select')
       and not has_table_privilege('anon', 'public.trip_alarm_acks', 'select'), 'anon cannot read alarms');
select ok(not has_function_privilege('anon', 'public.save_trip_alarm(uuid, jsonb, integer)', 'execute')
       and not has_function_privilege('anon', 'public.list_trip_alarms(uuid)', 'execute')
       and not has_function_privilege('anon', 'public.delete_trip_alarm(uuid)', 'execute')
       and not has_function_privilege('anon', 'public.set_trip_alarm_ack(uuid, boolean, boolean, timestamptz)', 'execute'), 'anon cannot call alarm RPCs');
select ok((select relrowsecurity from pg_class where oid = 'public.trip_alarms'::regclass)
      and (select relrowsecurity from pg_class where oid = 'public.trip_alarm_acks'::regclass), 'RLS enabled on both tables');

-- Trip with owner, admin and two members.
select tests.authenticate_as(:'owner');
select public.create_trip(:'trip', 'Lisbon', 'EUR') as t \gset
select public.create_invite(:'trip', 'member', 24, 10) as invite \gset
select tests.authenticate_as(:'admin');
select public.accept_invite(:'invite'::jsonb ->> 'token') as j1 \gset
select tests.authenticate_as(:'member');
select public.accept_invite(:'invite'::jsonb ->> 'token') as j2 \gset
select tests.authenticate_as(:'other');
select public.accept_invite(:'invite'::jsonb ->> 'token') as j3 \gset
select tests.authenticate_as(:'owner');
select public.set_member_role(:'trip', :'admin', 'admin') as r \gset
-- Devices so pushes are queued.
select tests.authenticate_as(:'member');
select public.register_device(repeat('a1', 32), 'sandbox', 'com.test') as d1 \gset
select tests.authenticate_as(:'other');
select public.register_device(repeat('a2', 32), 'sandbox', 'com.test') as d2 \gset

-- Owner sets a group alarm for one member.
select tests.authenticate_as(:'owner');
select is((public.save_trip_alarm(:'trip', jsonb_build_object('id', :'g1', 'kind', 'group', 'label', ' Airport shuttle ',
  'alarm_date', '2026-12-20', 'alarm_time', '05:30', 'timezone', 'Europe/Lisbon', 'target_user_ids', jsonb_build_array(:'member')), 0)
  ->> 'revision')::int, 1, 'owner creates a group alarm for one member');
select is((select label from public.trip_alarms where id = :'g1'), 'Airport shuttle', 'label is trimmed');
select is(public.save_trip_alarm(:'trip', jsonb_build_object('id', :'g1', 'kind', 'group', 'label', 'Airport shuttle',
  'alarm_date', '2026-12-20', 'alarm_time', '05:30', 'timezone', 'Europe/Lisbon', 'target_user_ids', jsonb_build_array(:'member')), 0) ->> 'id',
  :'g1'::text, 'replaying the same create returns the saved alarm');
select is((select count(*)::int from public.trip_alarms where id = :'g1'), 1, 'replay does not duplicate');
select throws_ok(format($$ select public.save_trip_alarm(%L, jsonb_build_object('id', %L, 'kind', 'group', 'label', 'Different',
  'alarm_date', '2026-12-20', 'alarm_time', '05:30', 'target_all', true), 0) $$, :'trip', :'g1'), 'PT409', 'idempotency_key_reused', 'same id with different details is a conflict');
select tests.as_service();
select is((select count(*)::int from public.push_jobs where kind = 'alarm_set' and user_id = :'member'), 1, 'target gets one push');
select is((select count(*)::int from public.push_jobs where kind like 'alarm_%' and user_id = :'other'), 0, 'non-target gets no push');
select ok((select payload ->> 'body' from public.push_jobs where kind = 'alarm_set' and user_id = :'member') like 'Airport shuttle · Sun, Dec 20 at 5:30 AM', 'push says what and when');
select tests.authenticate_as(:'owner');

-- Validation.
select throws_ok(format($$ select public.save_trip_alarm(%L, jsonb_build_object('id', gen_random_uuid(), 'kind', 'group', 'label', 'X',
  'alarm_time', '07:00', 'target_all', true), 0) $$, :'trip'), '22023', 'invalid_alarm', 'needs a date or repeat days');
select throws_ok(format($$ select public.save_trip_alarm(%L, jsonb_build_object('id', gen_random_uuid(), 'kind', 'group', 'label', 'X',
  'alarm_date', '2026-12-20', 'repeat_days', '[1]'::jsonb, 'alarm_time', '07:00', 'target_all', true), 0) $$, :'trip'), '22023', 'invalid_alarm', 'not both a date and repeat days');
select throws_ok(format($$ select public.save_trip_alarm(%L, jsonb_build_object('id', gen_random_uuid(), 'kind', 'group', 'label', 'X',
  'repeat_days', '[8]'::jsonb, 'alarm_time', '07:00', 'target_all', true), 0) $$, :'trip'), '22023', 'invalid_alarm', 'repeat days must be 1-7');
select throws_ok(format($$ select public.save_trip_alarm(%L, jsonb_build_object('id', gen_random_uuid(), 'kind', 'group', 'label', '   ',
  'alarm_date', '2026-12-20', 'alarm_time', '07:00', 'target_all', true), 0) $$, :'trip'), '22023', 'invalid_alarm', 'blank label rejected');
select throws_ok(format($$ select public.save_trip_alarm(%L, jsonb_build_object('id', gen_random_uuid(), 'kind', 'group', 'label', 'X',
  'alarm_date', '2026-12-20', 'alarm_time', '25:00', 'target_all', true), 0) $$, :'trip'), '22023', 'invalid_alarm', 'impossible time rejected');
select throws_ok(format($$ select public.save_trip_alarm(%L, jsonb_build_object('id', gen_random_uuid(), 'kind', 'group', 'label', 'X',
  'alarm_date', '2026-12-20', 'alarm_time', '07:00', 'target_user_ids', jsonb_build_array(%L)), 0) $$, :'trip', :'stranger'), '22023', 'invalid_alarm', 'targets must be trip members');
select throws_ok(format($$ select public.save_trip_alarm(%L, jsonb_build_object('id', gen_random_uuid(), 'kind', 'group', 'label', 'X',
  'alarm_date', '2026-12-20', 'alarm_time', '07:00', 'timezone', 'Mars/Olympus', 'target_all', true), 0) $$, :'trip'), '22023', 'invalid_timezone', 'bad time zone rejected');

-- Admin sets a repeating alarm for everyone.
select tests.authenticate_as(:'admin');
select is((public.save_trip_alarm(:'trip', jsonb_build_object('id', :'g2', 'kind', 'group', 'label', 'Breakfast',
  'repeat_days', '[1,2,3,4,5]'::jsonb, 'alarm_time', '08:00', 'target_all', true), 0) ->> 'timezone'), 'UTC', 'admin creates an everyone alarm; time zone defaults to the trip''s');

-- Members: personal alarms only, private to them.
select tests.authenticate_as(:'member');
select throws_ok(format($$ select public.save_trip_alarm(%L, jsonb_build_object('id', gen_random_uuid(), 'kind', 'group', 'label', 'X',
  'alarm_date', '2026-12-20', 'alarm_time', '07:00', 'target_all', true), 0) $$, :'trip'), '42501', 'admin_required', 'member cannot create a group alarm');
select is(public.save_trip_alarm(:'trip', jsonb_build_object('id', :'p1', 'kind', 'personal', 'label', 'Nap',
  'alarm_date', '2026-12-19', 'alarm_time', '15:00', 'target_all', true, 'target_user_ids', jsonb_build_array(:'other')), 0) -> 'target_user_ids',
  jsonb_build_array(:'member'::text), 'a personal alarm always targets only its creator');
select tests.as_service();
select is((select count(*)::int from public.push_jobs where kind like 'alarm_%' and payload ->> 'entity_id' = :'p1'), 0, 'personal alarms send no push');
select tests.authenticate_as(:'member');
select is((select array_agg(id order by id) from public.trip_alarms), array[:'g1'::uuid, :'g2'::uuid, :'p1'::uuid], 'member sees group alarms for them and their own');
select is(jsonb_array_length(public.list_trip_alarms(:'trip')), 3, 'list_trip_alarms matches what the member can see');
select throws_ok(format($$ select public.delete_trip_alarm(%L) $$, :'g1'), '42501', 'admin_required', 'a target cannot delete the leader''s alarm');
select throws_ok(format($$ select public.save_trip_alarm(%L, jsonb_build_object('id', %L, 'kind', 'group', 'label', 'Snooze',
  'alarm_date', '2026-12-20', 'alarm_time', '09:00', 'target_user_ids', jsonb_build_array(%L)), 1) $$, :'trip', :'g1', :'member'), '42501', 'admin_required', 'a target cannot edit the leader''s alarm');
select is(public.set_trip_alarm_ack(:'g1', true, null, null) #>> '{acks,0,muted}', 'true', 'a target can mute their own copy');
select ok(public.set_trip_alarm_ack(:'g1', null, true, '2026-12-20 05:30+00') #>> '{acks,0,acknowledged_at}' is not null, 'a target can say "I''m up"');
select is((select muted from public.trip_alarm_acks where alarm_id = :'g1' and user_id = :'member'), true, 'ack keeps the mute');

-- Another member: sees only alarms for everyone, not someone else's.
select tests.authenticate_as(:'other');
select is((select array_agg(id order by id) from public.trip_alarms), array[:'g2'::uuid], 'others see neither the targeted alarm nor personal ones');
select throws_ok(format($$ select public.set_trip_alarm_ack(%L, true) $$, :'g1'), 'PT404', 'not_found', 'a non-target cannot see or ack it');
select is((select count(*)::int from public.trip_alarm_acks), 0, 'others cannot read someone''s acks');
select throws_ok(format($$ select public.delete_trip_alarm(%L) $$, :'p1'), 'PT404', 'not_found', 'cannot delete someone else''s personal alarm');

-- Owner: sees all group alarms with acks, never personal ones.
select tests.authenticate_as(:'owner');
select is((select array_agg(id order by id) from public.trip_alarms), array[:'g1'::uuid, :'g2'::uuid], 'owner sees group alarms but not personal ones');
select is((public.list_trip_alarms(:'trip') -> 0 -> 'acks' -> 0 ->> 'user_id'), :'member'::text, 'leader sees who acknowledged');
-- Changing the alarm resets acks and pushes again.
select is((public.save_trip_alarm(:'trip', jsonb_build_object('id', :'g1', 'kind', 'group', 'label', 'Airport shuttle',
  'alarm_date', '2026-12-20', 'alarm_time', '05:15', 'timezone', 'Europe/Lisbon', 'target_user_ids', jsonb_build_array(:'member')), 1)
  ->> 'revision')::int, 2, 'leader moves the alarm earlier');
select is((select muted from public.trip_alarm_acks where alarm_id = :'g1' and user_id = :'member'), false, 'a change clears mutes and "I''m up"');
select tests.as_service();
select is((select count(*)::int from public.push_jobs where kind = 'alarm_changed' and user_id = :'member'), 1, 'target is told about the change');
select tests.authenticate_as(:'owner');
select throws_ok(format($$ select public.save_trip_alarm(%L, jsonb_build_object('id', %L, 'kind', 'group', 'label', 'Airport shuttle',
  'alarm_date', '2026-12-20', 'alarm_time', '05:00', 'target_user_ids', jsonb_build_array(%L)), 1) $$, :'trip', :'g1', :'member'), 'PT409', 'revision_conflict', 'stale revision rejected');

-- Stranger sees nothing.
select tests.authenticate_as(:'stranger');
select is((select count(*)::int from public.trip_alarms), 0, 'non-member reads no alarms');
select throws_ok(format($$ select public.list_trip_alarms(%L) $$, :'trip'), '42501', 'not_trip_member', 'non-member cannot list');

-- Removed member loses access.
select tests.authenticate_as(:'owner');
select public.remove_member(:'trip', :'member') as removed \gset
select tests.authenticate_as(:'member');
select is((select count(*)::int from public.trip_alarms), 0, 'removed member reads no alarms (not even their own)');

-- Delete is leader-only for group alarms and idempotent.
select tests.authenticate_as(:'admin');
select lives_ok(format($$ select public.delete_trip_alarm(%L) $$, :'g1'), 'admin deletes a group alarm');
select lives_ok(format($$ select public.delete_trip_alarm(%L) $$, :'g1'), 'deleting again is harmless');
select is((select count(*)::int from public.trip_alarm_acks where alarm_id = :'g1'), 0, 'acks go with the alarm');

-- Export includes alarms the caller can see.
select tests.authenticate_as(:'admin');
select is(jsonb_array_length(public.export_my_data() -> 'alarms'), 1, 'export includes the visible alarms');

select * from finish();
rollback;
