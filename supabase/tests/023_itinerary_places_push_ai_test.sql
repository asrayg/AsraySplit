begin;
\ir helpers/test_helpers.psql
select plan(14);

select tests.create_user('ip-owner@example.com', 'Asray') as owner \gset
select tests.create_user('ip-member@example.com', 'Maya') as member \gset
select tests.create_user('ip-quiet@example.com', 'Sam') as quiet \gset
select '99999999-0000-0000-0000-0000000002bb'::uuid as trip \gset

select tests.authenticate_as(:'owner');
select public.create_trip(:'trip', 'Lisbon', 'EUR') as t \gset
select public.register_device(repeat('a1', 32), 'sandbox', 'com.asray.AsraySplit') as d0 \gset
select public.create_invite(:'trip', 'member', 24, 5) as invite \gset

select tests.authenticate_as(:'member');
select public.accept_invite(:'invite'::jsonb ->> 'token') as j1 \gset
select public.register_device(repeat('b2', 32), 'sandbox', 'com.asray.AsraySplit') as d1 \gset

select tests.authenticate_as(:'quiet');
select public.accept_invite(:'invite'::jsonb ->> 'token') as j2 \gset
select public.register_device(repeat('c3', 32), 'sandbox', 'com.asray.AsraySplit') as d2 \gset
update public.notification_preferences set plan_updates = false where user_id = :'quiet';

-- Coordinates
select tests.authenticate_as(:'owner');
select public.save_trip_itinerary(:'trip', 0, '[{"date":"2026-12-18","items":[
  {"title":"Belém","place":"Torre de Belém","lat":38.6916,"lng":-9.2160},
  {"title":"Bad pair","lat":"38.7","lng":-9.1},
  {"title":"Out of range","lat":120,"lng":10},
  {"title":"Half","lat":38.7}]}]'::jsonb) as saved \gset
select is((:'saved'::jsonb #>> '{days,0,items,0,lat}')::numeric, 38.6916, 'valid latitude kept');
select is((:'saved'::jsonb #>> '{days,0,items,0,lng}')::numeric, -9.2160, 'valid longitude kept');
select ok(not (:'saved'::jsonb #> '{days,0,items,1}' ? 'lat'), 'string coordinates dropped');
select ok(not (:'saved'::jsonb #> '{days,0,items,2}' ? 'lat'), 'out-of-range coordinates dropped');
select ok(not (:'saved'::jsonb #> '{days,0,items,3}' ? 'lat'), 'half a pair dropped');

-- Push: the other members with Plan changes on get one, the saver and opted-out people don't.
select tests.reset_role();
select is((select count(*)::int from public.push_jobs where kind = 'itinerary_updated' and user_id = :'member'), 1, 'member is told about the new plan');
select is((select payload ->> 'body' from public.push_jobs where kind = 'itinerary_updated' and user_id = :'member'), 'Asray added the trip plan', 'push names who did it');
select is((select count(*)::int from public.push_jobs where kind = 'itinerary_updated' and user_id = :'owner'), 0, 'the saver is not notified');
select is((select count(*)::int from public.push_jobs where kind = 'itinerary_updated' and user_id = :'quiet'), 0, 'Plan changes off → no push');

-- A burst of saves is one push per 15 minutes.
select tests.authenticate_as(:'owner');
select public.save_trip_itinerary(:'trip', 1, '[{"date":"2026-12-18","items":[{"title":"Belém"}]}]'::jsonb) as s2 \gset
select public.save_trip_itinerary(:'trip', 2, '[{"date":"2026-12-18","items":[{"title":"Belém"},{"title":"Dinner"}]}]'::jsonb) as s3 \gset
select tests.reset_role();
select is((select count(*)::int from public.push_jobs where kind = 'itinerary_updated' and user_id = :'member'), 1, 'repeated saves collapse into one push');

-- AI quota: only editors, metered per day.
select tests.authenticate_as(:'member');
select throws_ok(format($$ select public.begin_itinerary_parse(%L) $$, :'trip'), '42501', 'admin_required', 'members cannot spend AI on the plan');
select tests.authenticate_as(:'owner');
select ok((public.begin_itinerary_parse(:'trip') ->> 'usage_id')::uuid is not null, 'owner starts a metered parse');
select tests.reset_role();
update private.app_limits set value = 1 where key = 'itinerary_parses_per_day';
select tests.authenticate_as(:'owner');
select throws_ok(format($$ select public.begin_itinerary_parse(%L) $$, :'trip'), 'PT429', 'parse_quota_exceeded', 'daily limit enforced');
select ok(not has_function_privilege('authenticated', 'public.complete_ai_usage(uuid, text, text, integer, integer, integer, text)', 'execute'),
          'only the service role records usage');

select * from finish();
