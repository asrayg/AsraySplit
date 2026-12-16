begin;
\ir helpers/test_helpers.psql
select plan(14);

select tests.create_user('i1@example.com', 'Owner') as u1 \gset
select tests.create_user('i2@example.com', 'Member') as u2 \gset
select tests.create_user('i3@example.com', 'Stranger') as u3 \gset
select '99999999-0000-0000-0000-0000000000cc'::uuid as trip \gset
select '99999999-0000-0000-0000-0000000000c1'::uuid as icon1 \gset
select '99999999-0000-0000-0000-0000000000c2'::uuid as icon2 \gset

select ok(not has_function_privilege('anon', 'public.set_trip_icon(uuid, text)', 'execute'), 'anon cannot set trip icons');
select ok(has_function_privilege('authenticated', 'public.set_trip_icon(uuid, text)', 'execute'), 'authenticated can call set_trip_icon');

select tests.authenticate_as(:'u1');
select public.create_trip(:'trip', 'Icons', 'USD') as t \gset
select is((:'t'::jsonb ->> 'icon_path'), null, 'new trips have no photo icon');

-- Any single emoji, including ZWJ sequences, is accepted.
select is((public.update_trip(:'trip', 1, 'Icons', '👨‍👩‍👧‍👦', '23C58A', null, null, 'UTC', 'USD', null) ->> 'emoji'), '👨‍👩‍👧‍👦',
  'owner sets a multi-code-point emoji');

select throws_ok(format($$ select public.set_trip_icon(%L, %L) $$, :'trip', :'trip' || '/' || :'icon1' || '.jpg'), '22023', 'icon_not_uploaded',
  'cannot use an icon that was not uploaded');
select throws_ok(format($$ select public.set_trip_icon(%L, %L) $$, :'trip', '99999999-0000-0000-0000-0000000000dd/' || :'icon1' || '.jpg'), '22023', 'invalid_icon',
  'cannot use another trip''s folder');

-- Simulate the storage uploads.
select tests.reset_role();
insert into storage.objects (bucket_id, name, owner_id) values
  ('trip-icons', :'trip' || '/' || :'icon1' || '.jpg', :'u1'),
  ('trip-icons', :'trip' || '/' || :'icon2' || '.jpg', :'u1');

-- A plain member (joined via invite) can read the trip but not change its icon.
select tests.authenticate_as(:'u1');
select public.create_invite(:'trip', 'member', 24, 5) as invite \gset
select tests.authenticate_as(:'u2');
select public.accept_invite(:'invite'::jsonb ->> 'token') as joined \gset
select throws_ok(format($$ select public.set_trip_icon(%L, %L) $$, :'trip', :'trip' || '/' || :'icon1' || '.jpg'), '42501', 'admin_required',
  'members cannot change the icon');

select tests.authenticate_as(:'u3');
select throws_ok(format($$ select public.set_trip_icon(%L, null) $$, :'trip'), '42501', 'not_trip_member', 'non-members cannot change the icon');

select tests.authenticate_as(:'u1');
select is((public.set_trip_icon(:'trip', :'trip' || '/' || :'icon1' || '.jpg') ->> 'icon_path'), :'trip' || '/' || :'icon1' || '.jpg',
  'owner sets a photo icon');
select is((public.set_trip_icon(:'trip', :'trip' || '/' || :'icon2' || '.jpg') ->> 'revision')::int, 4, 'replacing the icon bumps the revision');

select tests.authenticate_as(:'u2');
select is((public.get_trip(:'trip') ->> 'icon_path'), :'trip' || '/' || :'icon2' || '.jpg', 'members see the current icon path');
select is((select count(*)::int from storage.objects where bucket_id = 'trip-icons' and name like :'trip' || '/%'), 2, 'members can read icon objects');

select tests.authenticate_as(:'u3');
select is((select count(*)::int from storage.objects where bucket_id = 'trip-icons'), 0, 'non-members read no icon objects');

select tests.reset_role();
select is((select count(*)::int from private.storage_cleanup_queue where bucket_id = 'trip-icons' and object_path = :'trip' || '/' || :'icon1' || '.jpg'), 1,
  'the replaced icon is queued for cleanup');

select * from finish();
rollback;
