begin;
\ir helpers/test_helpers.psql
select plan(18);

select tests.create_user('px-owner@example.com', 'Asray') as owner \gset
select tests.create_user('px-member@example.com', 'Maya') as member \gset
select '99999999-0000-0000-0000-0000000004dd'::uuid as trip \gset
select 'b0000000-0000-4000-8000-000000000001'::uuid as p1 \gset

select tests.authenticate_as(:'owner');
select public.create_trip(:'trip', 'Old trip', 'EUR') as t \gset
select public.create_invite(:'trip', 'member', 24, 5) as invite \gset
select tests.authenticate_as(:'member');
select public.accept_invite(:'invite'::jsonb ->> 'token') as joined \gset
select tests.reset_role();
insert into public.devices (user_id, apns_token, environment, bundle_id) values (:'member', repeat('ab', 32), 'sandbox', 'com.test');
insert into public.trip_photos (id, trip_id, uploader_id, uploader_name, object_path, width, height, byte_size) values
  (:'p1', :'trip', :'owner', 'Asray', :'trip' || '/' || :'p1' || '.jpg', 10, 10, 100);

-- Trip still running: nothing happens.
update public.trips set start_date = current_date - 3, end_date = current_date + 2 where id = :'trip';
select is(public.expire_trip_photos() ->> 'warned', '0', 'ongoing trips are left alone');

-- Ended 20 days ago with no warning yet: warned now, removed no sooner than 7 days from now.
update public.trips set start_date = current_date - 25, end_date = current_date - 20 where id = :'trip';
select is(public.expire_trip_photos() ->> 'warned', '1', 'old trip gets its warning');
select ok((select photos_expire_at >= now() + interval '7 days' - interval '1 minute' from public.trips where id = :'trip'),
  'always at least 7 days notice, even past 14 days');
select is((select count(*)::int from public.push_jobs where trip_id = :'trip' and kind = 'photos_expiring'), 1, 'members get a push');
select is((select count(*)::int from public.trip_photos where trip_id = :'trip'), 1, 'nothing deleted at warning time');
select is(public.expire_trip_photos() ->> 'warned', '0', 'warning is sent once');

-- Leader extends the trip: the warning is taken back.
update public.trips set end_date = current_date + 1 where id = :'trip';
select is(public.expire_trip_photos() ->> 'cleared', '1', 'extending the trip clears the warning');
select is((select photos_expire_at from public.trips where id = :'trip'), null, 'no expiry while the trip runs');

-- Ended 10 days ago: warned (day 7+), expiry = end + 14 days (4 days away… but never < 7 days notice).
update public.trips set end_date = current_date - 10 where id = :'trip';
select is(public.expire_trip_photos() ->> 'warned', '1', 'warned a week after the end');

-- Time passes: expiry reached.
update public.trips set photos_expire_at = now() - interval '1 minute' where id = :'trip';
select is(public.expire_trip_photos() ->> 'photos_purged', '1', 'photos removed after the notice period');
select is((select count(*)::int from public.trip_photos where trip_id = :'trip'), 0, 'rows gone');
select is((select count(*)::int from private.storage_cleanup_queue where reason = 'photos_expired' and object_path like :'trip' || '/%'), 2,
  'both the album copy and the full-resolution copy are queued for deletion');
select ok((select photos_purged_at is not null from public.trips where id = :'trip'), 'trip marked purged');
select throws_ok(format($$ insert into public.trip_photos (id, trip_id, uploader_id, uploader_name, object_path, width, height, byte_size)
  values (gen_random_uuid(), %L, %L, 'Asray', 'x', 1, 1, 1) $$, :'trip', :'owner'), '22023', 'photos_expired', 'no uploads after expiry');

update public.trips set end_date = current_date + 3 where id = :'trip';
select public.expire_trip_photos() as again \gset
select lives_ok(format($$ insert into public.trip_photos (id, trip_id, uploader_id, uploader_name, object_path, width, height, byte_size)
  values (gen_random_uuid(), %L, %L, 'Asray', 'y', 1, 1, 1) $$, :'trip', :'owner'), 'extending an expired trip reopens uploads');

-- Leader-picked app icon.
select tests.authenticate_as(:'member');
select throws_ok(format($$ select public.set_trip_app_icon(%L, 'Ocean') $$, :'trip'), '42501', 'admin_required', 'members cannot set the trip icon');
select tests.authenticate_as(:'owner');
select public.set_trip_app_icon(:'trip', 'Ocean');
select is((select app_icon from public.trips where id = :'trip'), 'Ocean', 'leader sets the trip icon');
select throws_ok(format($$ select public.set_trip_app_icon(%L, '../x') $$, :'trip'), '22023', 'invalid_icon', 'bad icon names rejected');

select * from finish();
