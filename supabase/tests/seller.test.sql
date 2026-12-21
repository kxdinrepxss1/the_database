\set ON_ERROR_STOP on
\pset tuples_only on
\pset format unaligned

-- Access rules for the selling tables: batches, seller settings, comps,
-- listing drafts and exports, and show lookups. Each is private to its owner,
-- and links between them can only point at the same owner's rows.

reset role;
insert into auth.users (id, email) values
  ('11111111-1111-1111-1111-111111111111', 'alice@example.com'),
  ('22222222-2222-2222-2222-222222222222', 'bob@example.com')
on conflict do nothing;

grant usage on schema public to authenticated;

-- Known starting state, so the file can be run repeatedly.
delete from public.show_lookups    where user_id in ('11111111-1111-1111-1111-111111111111', '22222222-2222-2222-2222-222222222222');
delete from public.listing_drafts  where user_id in ('11111111-1111-1111-1111-111111111111', '22222222-2222-2222-2222-222222222222');
delete from public.listing_exports where user_id in ('11111111-1111-1111-1111-111111111111', '22222222-2222-2222-2222-222222222222');
delete from public.comps_snapshots where user_id in ('11111111-1111-1111-1111-111111111111', '22222222-2222-2222-2222-222222222222');
delete from public.seller_settings where user_id in ('11111111-1111-1111-1111-111111111111', '22222222-2222-2222-2222-222222222222');
delete from public.cards where id in ('cccccccc-0000-0000-0000-000000000001', 'cccccccc-0000-0000-0000-000000000002');
delete from public.card_batches    where user_id in ('11111111-1111-1111-1111-111111111111', '22222222-2222-2222-2222-222222222222');

-- Fixtures, written as the database owner: one batch, card, snapshot, export,
-- draft, lookup and settings row for each collector.
insert into public.card_batches (id, user_id, name, total_cost) values
  ('dddddddd-0000-0000-0000-000000000001', '11111111-1111-1111-1111-111111111111', 'Alice show', 300),
  ('dddddddd-0000-0000-0000-000000000002', '22222222-2222-2222-2222-222222222222', 'Bob show', 100);
insert into public.cards (id, user_id, player, collection_status, batch_id) values
  ('cccccccc-0000-0000-0000-000000000001', '11111111-1111-1111-1111-111111111111', 'Alice Inventory', 'Inventory', 'dddddddd-0000-0000-0000-000000000001'),
  ('cccccccc-0000-0000-0000-000000000002', '22222222-2222-2222-2222-222222222222', 'Bob Inventory', 'Inventory', 'dddddddd-0000-0000-0000-000000000002');
insert into public.comps_snapshots (id, user_id, card_id, card_key, provider, basis, n, median) values
  ('eeeeeeee-0000-0000-0000-000000000001', '11111111-1111-1111-1111-111111111111', 'cccccccc-0000-0000-0000-000000000001', 'alice-key', 'ebay_active', 'asking', 6, 3.00),
  ('eeeeeeee-0000-0000-0000-000000000002', '22222222-2222-2222-2222-222222222222', 'cccccccc-0000-0000-0000-000000000002', 'bob-key', 'ebay_active', 'asking', 6, 5.00);
insert into public.listing_exports (id, user_id, card_count) values
  ('ffffffff-0000-0000-0000-000000000001', '11111111-1111-1111-1111-111111111111', 1),
  ('ffffffff-0000-0000-0000-000000000002', '22222222-2222-2222-2222-222222222222', 1);
insert into public.listing_drafts (user_id, card_id, title, snapshot_id, export_id) values
  ('11111111-1111-1111-1111-111111111111', 'cccccccc-0000-0000-0000-000000000001', 'Alice draft', 'eeeeeeee-0000-0000-0000-000000000001', 'ffffffff-0000-0000-0000-000000000001'),
  ('22222222-2222-2222-2222-222222222222', 'cccccccc-0000-0000-0000-000000000002', 'Bob draft', 'eeeeeeee-0000-0000-0000-000000000002', 'ffffffff-0000-0000-0000-000000000002');
insert into public.show_lookups (user_id, batch_id, snapshot_id, max_buy, card_id) values
  ('11111111-1111-1111-1111-111111111111', 'dddddddd-0000-0000-0000-000000000001', 'eeeeeeee-0000-0000-0000-000000000001', 0.30, 'cccccccc-0000-0000-0000-000000000001'),
  ('22222222-2222-2222-2222-222222222222', 'dddddddd-0000-0000-0000-000000000002', 'eeeeeeee-0000-0000-0000-000000000002', 0.90, 'cccccccc-0000-0000-0000-000000000002');
insert into public.seller_settings (user_id, fee_pct, target_margin) values
  ('11111111-1111-1111-1111-111111111111', 0.1325, 0.40),
  ('22222222-2222-2222-2222-222222222222', 0.1325, 0.50);

-- === Act as Alice ===
set role authenticated;
set request.jwt.claim.sub = '11111111-1111-1111-1111-111111111111';

-- She sees exactly her own row in every selling table.
do $$
declare t text; total int; mine int;
begin
  foreach t in array array['card_batches','seller_settings','comps_snapshots',
                           'listing_exports','listing_drafts','show_lookups']
  loop
    execute format('select count(*), count(*) filter (where user_id = %L) from public.%I',
                   '11111111-1111-1111-1111-111111111111', t) into total, mine;
    raise notice 'alice sees only her own %: %', t,
      case when total = 1 and mine = 1 then 'PASS' else 'FAIL (saw ' || total || ')' end;
  end loop;
end $$;

-- She cannot write a row in Bob's name, in any of them.
do $$
begin
  insert into public.card_batches (user_id, name) values ('22222222-2222-2222-2222-222222222222', 'Forged');
  raise notice 'cross-user batch insert blocked: FAIL';
exception when insufficient_privilege then
  raise notice 'cross-user batch insert blocked: PASS';
end $$;

do $$
begin
  insert into public.seller_settings (user_id) values ('22222222-2222-2222-2222-222222222222');
  raise notice 'cross-user settings insert blocked: FAIL';
exception when insufficient_privilege then
  raise notice 'cross-user settings insert blocked: PASS';
end $$;

do $$
begin
  insert into public.show_lookups (user_id, max_buy) values ('22222222-2222-2222-2222-222222222222', 1);
  raise notice 'cross-user show lookup insert blocked: FAIL';
exception when insufficient_privilege then
  raise notice 'cross-user show lookup insert blocked: PASS';
end $$;

-- She cannot change or remove Bob's rows: they are invisible, so nothing matches.
do $$
declare n int;
begin
  update public.seller_settings set fee_pct = 0 where user_id = '22222222-2222-2222-2222-222222222222';
  get diagnostics n = row_count;
  raise notice 'cross-user settings update touches nothing: %', case when n = 0 then 'PASS' else 'FAIL' end;
  delete from public.listing_drafts where user_id = '22222222-2222-2222-2222-222222222222';
  get diagnostics n = row_count;
  raise notice 'cross-user draft delete touches nothing: %', case when n = 0 then 'PASS' else 'FAIL' end;
end $$;

-- Nor hand a row of her own over to him.
do $$
begin
  update public.card_batches set user_id = '22222222-2222-2222-2222-222222222222'
   where id = 'dddddddd-0000-0000-0000-000000000001';
  raise notice 'giving a batch away blocked: FAIL';
exception when insufficient_privilege then
  raise notice 'giving a batch away blocked: PASS';
end $$;

-- The (id, user_id) links: her rows cannot point at Bob's, even with his ids.
do $$
begin
  insert into public.listing_drafts (user_id, card_id, title)
  values ('11111111-1111-1111-1111-111111111111', 'cccccccc-0000-0000-0000-000000000002', 'Hijack');
  raise notice 'draft on another collector''s card blocked: FAIL';
exception when foreign_key_violation then
  raise notice 'draft on another collector''s card blocked: PASS';
end $$;

do $$
begin
  insert into public.comps_snapshots (user_id, card_id, card_key, provider, basis)
  values ('11111111-1111-1111-1111-111111111111', 'cccccccc-0000-0000-0000-000000000002', 'x', 'manual', 'manual');
  raise notice 'comps on another collector''s card blocked: FAIL';
exception when foreign_key_violation then
  raise notice 'comps on another collector''s card blocked: PASS';
end $$;

do $$
begin
  update public.cards set batch_id = 'dddddddd-0000-0000-0000-000000000002'
   where id = 'cccccccc-0000-0000-0000-000000000001';
  raise notice 'card filed into another collector''s batch blocked: FAIL';
exception when foreign_key_violation then
  raise notice 'card filed into another collector''s batch blocked: PASS';
end $$;

do $$
begin
  insert into public.show_lookups (user_id, snapshot_id)
  values ('11111111-1111-1111-1111-111111111111', 'eeeeeeee-0000-0000-0000-000000000002');
  raise notice 'lookup citing another collector''s comps blocked: FAIL';
exception when foreign_key_violation then
  raise notice 'lookup citing another collector''s comps blocked: PASS';
end $$;

-- eBay rejects titles over 80 characters, so the table does too.
do $$
begin
  update public.listing_drafts set title = repeat('x', 81)
   where card_id = 'cccccccc-0000-0000-0000-000000000001';
  raise notice 'title over 80 characters rejected: FAIL';
exception when check_violation then
  raise notice 'title over 80 characters rejected: PASS';
end $$;

-- Deleting a batch keeps its cards and lookups, only forgetting the batch.
delete from public.card_batches where id = 'dddddddd-0000-0000-0000-000000000001';
select 'deleting a batch keeps its card: ' ||
  case when count(*) = 1 and bool_and(batch_id is null and user_id = '11111111-1111-1111-1111-111111111111')
       then 'PASS' else 'FAIL' end
from public.cards where id = 'cccccccc-0000-0000-0000-000000000001';
select 'deleting a batch keeps its show lookups: ' ||
  case when count(*) = 1 and bool_and(batch_id is null) then 'PASS' else 'FAIL' end
from public.show_lookups;

-- Deleting a card removes its draft, and leaves its comps history in place.
delete from public.cards where id = 'cccccccc-0000-0000-0000-000000000001';
select 'deleting a card removes its draft: ' ||
  case when count(*) = 0 then 'PASS' else 'FAIL' end
from public.listing_drafts;
select 'deleting a card keeps its comps history: ' ||
  case when count(*) = 1 and bool_and(card_id is null) then 'PASS' else 'FAIL' end
from public.comps_snapshots;

-- === Signed out ===
reset role;
set role anon;
do $$
begin
  perform 1 from public.seller_settings;
  raise notice 'signed-out visitors cannot read seller settings: FAIL';
exception when insufficient_privilege then
  raise notice 'signed-out visitors cannot read seller settings: PASS';
end $$;

do $$
begin
  perform 1 from public.show_lookups;
  raise notice 'signed-out visitors cannot read show lookups: FAIL';
exception when insufficient_privilege then
  raise notice 'signed-out visitors cannot read show lookups: PASS';
end $$;

-- The public view still shows nothing from the selling side.
reset role;
select 'public_cards does not expose batch or cert number: ' ||
  case when count(*) = 0 then 'PASS' else 'FAIL' end
from information_schema.columns
where table_schema = 'public' and table_name = 'public_cards'
  and column_name in ('batch_id', 'cert_number');

reset role;
