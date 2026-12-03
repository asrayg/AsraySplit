-- Account deletion and data export cover chat messages, trip photos and shared location.
begin;
\ir helpers/test_helpers.psql
select plan(10);

select 'aaaaaaaa-0000-0000-0000-0000000000b1'::uuid as trip \gset
select '99999999-0000-0000-0000-0000000000b1'::uuid as photo \gset
select tests.create_user('leaver@example.com', 'Lea') as leaver \gset
select tests.create_user('stayer@example.com', 'Sam') as stayer \gset

select tests.authenticate_as(:'stayer');
select public.create_trip(:'trip', 'Oslo', 'NOK') as t \gset
select public.create_invite(:'trip', 'member', 24, 5) as invite \gset
select tests.authenticate_as(:'leaver');
select public.accept_invite(:'invite'::jsonb ->> 'token') as j \gset

-- Lea chats, uploads a photo and shares her location.
select public.post_trip_message(:'trip', gen_random_uuid(), 'meet at the fjord') as m \gset
select tests.reset_role();
insert into storage.objects (bucket_id, name, owner_id) values ('trip-photos', :'trip' || '/' || :'photo' || '.jpg', :'leaver');
select tests.authenticate_as(:'leaver');
select public.register_trip_photo(:'trip', :'photo', 100, 100, 1000) as p \gset
select public.update_my_location(:'trip', 59.91, 10.75, 10, now()) as l \gset

select is(jsonb_array_length(public.export_my_data() -> 'messages_sent'), 1, 'export includes messages sent');
select is(jsonb_array_length(public.export_my_data() -> 'photos_uploaded'), 1, 'export includes photos uploaded');
select is(jsonb_array_length(public.export_my_data() -> 'shared_locations'), 1, 'export includes shared location');

select public.prepare_account_deletion() as del \gset
select tests.reset_role();
select is((select count(*)::int from public.trip_messages where sender_id = :'leaver'), 0, 'deletion removes their messages');
select is((select count(*)::int from public.trip_photos where uploader_id = :'leaver'), 0, 'deletion removes their photo records');
select is((select count(*)::int from private.storage_cleanup_queue where bucket_id = 'trip-photos' and reason = 'account_deleted'), 2,
  'both photo copies are queued for storage deletion');
select is((select count(*)::int from public.member_locations where user_id = :'leaver'), 0, 'deletion removes their location');
select is((select count(*)::int from public.trips where id = :'trip'), 1, 'the shared trip stays for the other member');

-- Deleting a trip queues its photo files too.
insert into storage.objects (bucket_id, name, owner_id) values ('trip-photos', :'trip' || '/99999999-0000-0000-0000-0000000000b2.jpg', :'stayer');
select tests.authenticate_as(:'stayer');
select public.register_trip_photo(:'trip', '99999999-0000-0000-0000-0000000000b2', 100, 100, 1000) as p2 \gset
select public.delete_trip(:'trip') as d \gset
select tests.reset_role();
select is((select count(*)::int from private.storage_cleanup_queue where bucket_id = 'trip-photos'
           and object_path like '%0000000000b2%'), 2, 'trip deletion queues photo files');
select is((select count(*)::int from public.trip_photos where trip_id = :'trip'), 0, 'trip photo rows are gone');

select * from finish();
rollback;
