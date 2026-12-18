begin;
\ir helpers/test_helpers.psql
select plan(9);

select tests.create_user('ld-owner@example.com', 'Asray') as owner \gset
select tests.create_user('ld-member@example.com', 'Maya') as member \gset
select '99999999-0000-0000-0000-0000000005ee'::uuid as trip \gset
select 'b0000000-0000-4000-8000-000000000002'::uuid as p1 \gset

select tests.authenticate_as(:'owner');
select public.create_trip(:'trip', 'Lisbon', 'EUR') as t \gset
select public.create_invite(:'trip', 'member', 24, 5) as invite \gset
select tests.authenticate_as(:'member');
select public.accept_invite(:'invite'::jsonb ->> 'token') as joined \gset
select tests.reset_role();
insert into public.devices (user_id, apns_token, environment, bundle_id) values (:'member', repeat('cd', 32), 'sandbox', 'com.test');
insert into public.trip_photos (id, trip_id, uploader_id, uploader_name, object_path, width, height, byte_size) values
  (:'p1', :'trip', :'owner', 'Asray', :'trip' || '/' || :'p1' || '.jpg', 10, 10, 100);

-- Week-ahead warning first.
update public.trips set start_date = current_date - 15, end_date = current_date - 10 where id = :'trip';
select is(public.expire_trip_photos() ->> 'warned', '1', 'week-ahead warning sent');

-- Still days away: no last-day push yet.
update public.trips set photos_expire_at = now() + interval '3 days' where id = :'trip';
select is(public.expire_trip_photos() ->> 'last_day', '0', 'no last-day push three days out');

-- About a day away: last-day push, once.
update public.trips set photos_expire_at = now() + interval '20 hours' where id = :'trip';
select is(public.expire_trip_photos() ->> 'last_day', '1', 'last-day push the day before');
select is((select count(*)::int from public.push_jobs where trip_id = :'trip' and dedupe_key like 'photos-last-day:%'), 1,
  'members get the last-day push');
select ok((select payload ->> 'body' from public.push_jobs where trip_id = :'trip' and dedupe_key like 'photos-last-day:%' limit 1) like 'Last day%',
  'last-day push says so');
select is(public.expire_trip_photos() ->> 'last_day', '0', 'last-day push is sent once');
select is((select count(*)::int from public.trip_photos where trip_id = :'trip'), 1, 'photos still there on the last day');

-- Extending the trip clears both warnings.
update public.trips set end_date = current_date + 1 where id = :'trip';
select is(public.expire_trip_photos() ->> 'cleared', '1', 'extending the trip clears the warnings');
select is((select photos_final_warned_at from public.trips where id = :'trip'), null, 'last-day flag reset');

select * from finish();
rollback;
