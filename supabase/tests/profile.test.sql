\set ON_ERROR_STOP on
\pset tuples_only on
\pset format unaligned

-- The profile page: public_profiles (the header) and public_cards.for_sale.

reset role;
insert into auth.users (id, email) values
  ('33333333-3333-3333-3333-333333333333', 'carol@example.com'),
  ('44444444-4444-4444-4444-444444444444', 'dave@example.com')
on conflict do nothing;

delete from public.cards where user_id in ('33333333-3333-3333-3333-333333333333', '44444444-4444-4444-4444-444444444444');
delete from public.collector_profiles where user_id in ('33333333-3333-3333-3333-333333333333', '44444444-4444-4444-4444-444444444444');

insert into public.cards (id, user_id, player, visibility, collection_status) values
  ('aaaa0000-0000-0000-0000-000000000001', '33333333-3333-3333-3333-333333333333', 'Shared For Sale', 'public', 'For sale'),
  ('aaaa0000-0000-0000-0000-000000000002', '33333333-3333-3333-3333-333333333333', 'Shared Kept', 'public', 'Personal collection'),
  ('aaaa0000-0000-0000-0000-000000000003', '33333333-3333-3333-3333-333333333333', 'Private Pinned', 'private', 'For sale'),
  ('aaaa0000-0000-0000-0000-000000000004', '44444444-4444-4444-4444-444444444444', 'Dave Card', 'public', 'For sale');

-- Carol: shared but NOT listed, with a bio, teams and three pins, one of them
-- on a private card. She has not opted in to showing what is for sale.
insert into public.collector_profiles (user_id, handle, display_name, is_public, is_listed, bio, favorite_teams, pinned_card_ids, show_for_sale) values
  ('33333333-3333-3333-3333-333333333333', 'carol', 'Carol C', true, false, 'Chasing Royals autos.', '{Royals,Chiefs}',
   '{aaaa0000-0000-0000-0000-000000000003,aaaa0000-0000-0000-0000-000000000002,aaaa0000-0000-0000-0000-000000000001}', false),
-- Dave: private profile.
  ('44444444-4444-4444-4444-444444444444', 'dave', 'Dave D', false, false, 'Should never show.', '{}', '{}', true);

set role anon;

select 'a shared but unlisted profile still has a public header: ' ||
  case when count(*) = 1 then 'PASS' else 'FAIL' end
from public.public_profiles where handle = 'carol';

select 'the header carries the bio and teams: ' ||
  case when bio = 'Chasing Royals autos.' and favorite_teams = '{Royals,Chiefs}' then 'PASS' else 'FAIL' end
from public.public_profiles where handle = 'carol';

select 'a pin on a private card is dropped, the rest keep their order: ' ||
  case when pinned_card_ids = '{aaaa0000-0000-0000-0000-000000000002,aaaa0000-0000-0000-0000-000000000001}'::uuid[]
       then 'PASS' else 'FAIL (' || pinned_card_ids::text || ')' end
from public.public_profiles where handle = 'carol';

select 'a private profile has no public header: ' ||
  case when count(*) = 0 then 'PASS' else 'FAIL' end
from public.public_profiles where handle = 'dave';

select 'the directory still cannot see an unlisted profile: ' ||
  case when count(*) = 0 then 'PASS' else 'FAIL' end
from public.collector_profiles where handle = 'carol';

select 'for sale stays hidden until the collector opts in: ' ||
  case when bool_and(not for_sale) then 'PASS' else 'FAIL' end
from public.public_cards where handle = 'carol';

reset role;
update public.collector_profiles set show_for_sale = true where handle = 'carol';
set role anon;

select 'after opting in, the for-sale card says so: ' ||
  case when for_sale then 'PASS' else 'FAIL' end
from public.public_cards where id = 'aaaa0000-0000-0000-0000-000000000001';

select 'and a kept card does not: ' ||
  case when not for_sale then 'PASS' else 'FAIL' end
from public.public_cards where id = 'aaaa0000-0000-0000-0000-000000000002';

select 'a private card stays out entirely, for sale or not: ' ||
  case when count(*) = 0 then 'PASS' else 'FAIL' end
from public.public_cards where id = 'aaaa0000-0000-0000-0000-000000000003';

reset role;

do $$
begin
  update public.collector_profiles set bio = repeat('x', 281) where handle = 'carol';
  raise notice 'a bio over 280 characters is rejected: FAIL';
exception when check_violation then
  raise notice 'a bio over 280 characters is rejected: PASS';
end $$;

do $$
begin
  update public.collector_profiles
     set pinned_card_ids = array[gen_random_uuid(), gen_random_uuid(), gen_random_uuid(), gen_random_uuid()]
   where handle = 'carol';
  raise notice 'more than three pins is rejected: FAIL';
exception when check_violation then
  raise notice 'more than three pins is rejected: PASS';
end $$;

do $$
begin
  update public.collector_profiles set favorite_teams = '{a,b,c,d,e,f}' where handle = 'carol';
  raise notice 'more than five favorite teams is rejected: FAIL';
exception when check_violation then
  raise notice 'more than five favorite teams is rejected: PASS';
end $$;

reset role;

-- Leave nothing behind: other test files count every public card.
delete from public.cards where user_id in ('33333333-3333-3333-3333-333333333333', '44444444-4444-4444-4444-444444444444');
delete from public.collector_profiles where user_id in ('33333333-3333-3333-3333-333333333333', '44444444-4444-4444-4444-444444444444');
