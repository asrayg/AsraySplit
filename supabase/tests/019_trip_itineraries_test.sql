begin;
\ir helpers/test_helpers.psql
select plan(23);

select tests.create_user('it-owner@example.com', 'Asray') as owner \gset
select tests.create_user('it-member@example.com', 'Anoop') as member \gset
select tests.create_user('it-stranger@example.com', 'Eve') as stranger \gset
select '99999999-0000-0000-0000-0000000001aa'::uuid as trip \gset

-- Grants: authenticated may only read; anon nothing; writes only through the RPC.
select ok(not has_table_privilege('authenticated', 'public.trip_itineraries', 'insert')
       and not has_table_privilege('authenticated', 'public.trip_itineraries', 'update')
       and not has_table_privilege('authenticated', 'public.trip_itineraries', 'delete'), 'authenticated cannot write itineraries directly');
select ok(not has_table_privilege('anon', 'public.trip_itineraries', 'select'), 'anon cannot read itineraries');
select ok(not has_function_privilege('anon', 'public.save_trip_itinerary(uuid, integer, jsonb, text, text, text)', 'execute'), 'anon cannot save');
select ok(not has_function_privilege('anon', 'public.get_trip_itinerary(uuid)', 'execute'), 'anon cannot get');
select ok((select relrowsecurity from pg_class where oid = 'public.trip_itineraries'::regclass), 'RLS enabled');

select tests.authenticate_as(:'owner');
select public.create_trip(:'trip', 'PR', 'USD') as t \gset
select public.create_invite(:'trip', 'member', 24, 5) as invite \gset

select is((public.get_trip_itinerary(:'trip') ->> 'revision')::int, 0, 'no itinerary yet → revision 0');

select is((public.save_trip_itinerary(:'trip', 0,
  '[{"date":"2026-11-27","title":" Old San Juan ","items":[{"time":"9:30 AM","title":" Brunch ","place":"Pinky''s"},{"title":"Beach"}]}]'::jsonb,
  'google_doc', 'https://docs.google.com/document/d/abc/edit', 'Fri Nov 27\n9:30 AM Brunch') ->> 'revision')::int, 1, 'owner saves the first version');
select is(public.get_trip_itinerary(:'trip') #>> '{days,0,items,0,title}', 'Brunch', 'titles are trimmed');
select ok((public.get_trip_itinerary(:'trip') #>> '{days,0,items,1,id}')::uuid is not null, 'missing ids are filled in with uuids');
select ok((public.save_trip_itinerary(:'trip', 1, '[{"id":"not-a-uuid","items":[{"id":"x","title":"A"}]}]'::jsonb) #>> '{days,0,items,0,id}')::uuid is not null,
          'non-uuid ids are replaced');
select public.save_trip_itinerary(:'trip', 2, '[{"date":"2026-11-27","items":[{"title":"Brunch"}]}]'::jsonb) as r3 \gset
select is(public.get_trip_itinerary(:'trip') ->> 'source_text', E'Fri Nov 27\\n9:30 AM Brunch', 'original source kept');

select throws_ok(format($$ select public.save_trip_itinerary(%L, 1, '[]'::jsonb) $$, :'trip'), 'PT409', 'revision_conflict', 'stale revision rejected');
select throws_ok(format($$ select public.save_trip_itinerary(%L, 3, '[{"date":"2026-02-30","items":[]}]'::jsonb) $$, :'trip'), '22023', 'invalid_itinerary', 'impossible date rejected');
select throws_ok(format($$ select public.save_trip_itinerary(%L, 3, '[{"items":[{"title":"   "}]}]'::jsonb) $$, :'trip'), '22023', 'invalid_itinerary', 'blank item title rejected');
select throws_ok(format($$ select public.save_trip_itinerary(%L, 3, (select jsonb_agg('{"items":[]}'::jsonb) from generate_series(1, 91))) $$, :'trip'), '22023', 'itinerary_too_large', 'too many days rejected');
select throws_ok(format($$ select public.save_trip_itinerary(%L, 3, '{}'::jsonb) $$, :'trip'), '22023', 'invalid_itinerary', 'non-array rejected');

-- A manual edit (no source) keeps the original import source.
select is((public.save_trip_itinerary(:'trip', 3, '[{"date":"2026-11-27","items":[{"title":"Brunch"}]}]'::jsonb) ->> 'source_kind'), 'google_doc', 'manual edit keeps the import source');

-- A member reads but cannot write.
select tests.authenticate_as(:'member');
select public.accept_invite(:'invite'::jsonb ->> 'token') as joined \gset
select is((public.get_trip_itinerary(:'trip') ->> 'revision')::int, 4, 'member reads the itinerary');
select is((select count(*)::int from public.trip_itineraries), 1, 'member reads the row via RLS');
select throws_ok(format($$ select public.save_trip_itinerary(%L, 4, '[]'::jsonb) $$, :'trip'), '42501', 'admin_required', 'member cannot save');

-- A stranger sees nothing.
select tests.authenticate_as(:'stranger');
select is((select count(*)::int from public.trip_itineraries), 0, 'non-member reads no itineraries');
select throws_ok(format($$ select public.get_trip_itinerary(%L) $$, :'trip'), '42501', 'not_trip_member', 'non-member cannot get');

-- Export includes it.
select tests.authenticate_as(:'owner');
select is(public.export_my_data() #>> '{trips,0,itinerary,revision}', '4', 'export includes the itinerary');

select * from finish();
rollback;
