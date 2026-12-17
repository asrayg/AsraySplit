begin;
\ir helpers/test_helpers.psql
select plan(18);

select tests.create_user('pf-owner@example.com', 'Asray') as owner \gset
select tests.create_user('pf-member@example.com', 'Maya') as member \gset
select tests.create_user('pf-stranger@example.com', 'Eve') as stranger \gset
select '99999999-0000-0000-0000-0000000003cc'::uuid as trip \gset
select 'f0000000-0000-4000-8000-000000000001'::uuid as folder \gset
select 'f0000000-0000-4000-8000-000000000002'::uuid as folder2 \gset
select 'a0000000-0000-4000-8000-000000000001'::uuid as owner_photo \gset
select 'a0000000-0000-4000-8000-000000000002'::uuid as member_photo \gset

select ok(not has_table_privilege('authenticated', 'public.trip_photo_folders', 'insert'), 'folders are written only through RPCs');
select ok(not has_table_privilege('anon', 'public.trip_photo_folders', 'select'), 'anon reads no folders');
select ok((select relrowsecurity from pg_class where oid = 'public.trip_photo_folders'::regclass), 'RLS enabled');

select tests.authenticate_as(:'owner');
select public.create_trip(:'trip', 'Lisbon', 'EUR') as t \gset
select public.create_invite(:'trip', 'member', 24, 5) as invite \gset
select tests.reset_role();
insert into public.trip_photos (id, trip_id, uploader_id, uploader_name, object_path, width, height, byte_size) values
  (:'owner_photo', :'trip', :'owner', 'Asray', :'trip' || '/' || :'owner_photo' || '.jpg', 10, 10, 100),
  (:'member_photo', :'trip', :'member', 'Maya', :'trip' || '/' || :'member_photo' || '.jpg', 10, 10, 100);

select tests.authenticate_as(:'owner');
select is(public.save_trip_photo_folder(:'trip', :'folder', '  Beach day ') ->> 'name', 'Beach day', 'leader creates a folder (trimmed)');
select is(public.save_trip_photo_folder(:'trip', :'folder', 'Beach day') ->> 'name', 'Beach day', 'saving again is idempotent');
select throws_ok(format($$ select public.save_trip_photo_folder(%L, %L, 'beach DAY') $$, :'trip', :'folder2'), 'PT409', 'folder_exists', 'duplicate names rejected');
select throws_ok(format($$ select public.save_trip_photo_folder(%L, %L, '   ') $$, :'trip', :'folder2'), '22023', 'invalid_folder', 'blank names rejected');
select is(public.save_trip_photo_folder(:'trip', :'folder2', 'Dinners') ->> 'name', 'Dinners', 'second folder');
select is(jsonb_array_length(public.move_trip_photos(:'trip', array[:'owner_photo', :'member_photo']::uuid[], :'folder')), 2, 'leader files anyone''s photos');

select tests.authenticate_as(:'member');
select public.accept_invite(:'invite'::jsonb ->> 'token') as joined \gset
select is(jsonb_array_length(public.list_trip_photo_folders(:'trip')), 2, 'members see folders');
select is((select folder_id from public.trip_photos where id = :'member_photo'), :'folder'::uuid, 'members see which folder a photo is in');
select throws_ok(format($$ select public.save_trip_photo_folder(%L, gen_random_uuid(), 'Mine') $$, :'trip'), '42501', 'admin_required', 'members cannot create folders');
select is(public.move_trip_photos(:'trip', array[:'member_photo']::uuid[], :'folder2') #>> '{0,folder_id}', :'folder2'::text, 'members file their own photos');
select throws_ok(format($$ select public.move_trip_photos(%L, array[%L]::uuid[], null) $$, :'trip', :'owner_photo'), '42501', 'admin_required', 'members cannot move others'' photos');
select throws_ok(format($$ select public.delete_trip_photo_folder(%L) $$, :'folder'), '42501', 'admin_required', 'members cannot delete folders');

select tests.authenticate_as(:'stranger');
select throws_ok(format($$ select public.list_trip_photo_folders(%L) $$, :'trip'), '42501', 'not_trip_member', 'strangers see nothing');

select tests.authenticate_as(:'owner');
select public.delete_trip_photo_folder(:'folder2') as d \gset
select is((select folder_id from public.trip_photos where id = :'member_photo'), null, 'deleting a folder keeps its photos (back to All)');
select is((select count(*)::int from public.trip_photos where trip_id = :'trip'), 2, 'no photos deleted');

select * from finish();
