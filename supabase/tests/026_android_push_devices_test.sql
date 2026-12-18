begin;
\ir helpers/test_helpers.psql
select plan(10);

select tests.create_user('a1@example.com', 'Ana') as u1 \gset
select tests.create_user('a2@example.com', 'Ari') as u2 \gset
select 'Ab_' || repeat('cD-9:', 30) as fcm \gset

-- iOS callers keep working without p_platform; tokens are lowercased.
select tests.authenticate_as(:'u1');
select public.register_device(upper(repeat('ab', 32)), 'production', 'com.asray.AsraySplit') as ios \gset
select tests.reset_role();
select is((select platform from public.devices where user_id = :'u1'), 'ios', 'iOS registration defaults to ios');
select is((select apns_token from public.devices where user_id = :'u1'), repeat('ab', 32), 'APNs token is lowercased');

-- Android registers an FCM token, case preserved.
select tests.authenticate_as(:'u2');
select public.register_device(:'fcm', 'production', 'com.asray.asraysplit', '1.0.0', 'en_US', 'UTC', 'android') as a \gset
select tests.reset_role();
select is((select apns_token from public.devices where user_id = :'u2'), :'fcm', 'FCM token stored with its case');
select is((select platform from public.devices where user_id = :'u2'), 'android', 'platform recorded');

-- Format checks per platform.
select tests.authenticate_as(:'u2');
select throws_ok($$ select public.register_device('not a token', 'production', 'com.asray.asraysplit', null, null, null, 'android') $$,
  '23514', null, 'malformed FCM token rejected');
select throws_ok($$ select public.register_device(repeat('zz', 40), 'production', 'com.asray.AsraySplit') $$,
  '23514', null, 'non-hex APNs token rejected');
select throws_ok($$ select public.register_device(repeat('ab', 60), 'production', 'x', null, null, null, 'windows') $$,
  '23514', null, 'unknown platform rejected');

-- Users can't read others' devices, and can only unregister their own token.
select is((select count(*)::int from public.devices), 1, 'users see only their own devices');
select public.unregister_device(repeat('ab', 32));
select tests.reset_role();
select is((select count(*)::int from public.devices where user_id = :'u1'), 1, 'cannot unregister someone else''s token');

-- Anonymous callers can't register at all.
set local role anon;
select throws_ok(format($$ select public.register_device(%L, 'production', 'x', null, null, null, 'android') $$, :'fcm'),
  '42501', null, 'anon cannot register devices');

select * from finish();
rollback;
