begin;
\ir helpers/test_helpers.psql
select plan(4);

select '99999999-0000-0000-0000-0000000000cc'::uuid as trip \gset
select '99999999-0000-0000-0000-0000000000c1'::uuid as photo \gset

select is(private.photo_path_trip(:'trip' || '/' || :'photo' || '-full.jpg'), :'trip'::uuid, 'full-quality path maps to trip');
select is(private.photo_path_trip(:'trip' || '/' || :'photo' || '.jpg'), :'trip'::uuid, 'display path still maps to trip');
select is(private.photo_path_trip(:'trip' || '/' || :'photo' || '-big.jpg'), null, 'other suffixes are rejected');
select is(private.photo_path_trip(:'trip' || '/' || :'photo' || '-full.png'), null, 'non-jpg full copies are rejected');

select * from finish();
rollback;
