-- ---------------------------------------------------------------------------
-- Preflight.
--
-- Every "create table if not exists" below is silent about the case that has
-- actually bitten twice: a table of that name already exists, with a different
-- shape, so creation is skipped and the script fails later against columns that
-- were never there. Check the names we intend to claim before doing any work,
-- and say plainly what is wrong.
-- ---------------------------------------------------------------------------
do $$
declare
  problems text[] := '{}';
  rec record;
begin
  for rec in
    select * from (values
      ('cards','user_id'),
      ('collector_profiles','user_id'),
      ('collection_snapshots','user_id'),
      ('scan_events','user_id'),
      ('error_events','user_id'),
      ('card_batches','user_id'),
      ('seller_settings','user_id'),
      ('comps_snapshots','user_id'),
      ('listing_exports','user_id'),
      ('listing_drafts','user_id'),
      ('show_lookups','user_id')
    ) as t(relname, keycol)
  loop
    if to_regclass('public.' || rec.relname) is not null
       and not exists (
         select 1 from information_schema.columns
         where table_schema = 'public' and table_name = rec.relname and column_name = rec.keycol
       )
    then
      problems := problems || format('public.%s already exists but has no %s column', rec.relname, rec.keycol);
    end if;
  end loop;

  if array_length(problems, 1) is not null then
    raise exception E'Cannot apply setup.sql:\n  %\n\nSomething unrelated already owns that name. Rename or drop it, then run this again. Nothing has been changed.',
      array_to_string(problems, E'\n  ');
  end if;
end $$;

create extension if not exists pgcrypto;

create table if not exists public.cards (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  player text not null,
  year integer,
  sport text,
  card_set text,
  card_number text,
  team text,
  parallel text,
  grade text,
  quantity integer not null default 1 check (quantity > 0),
  purchase_price numeric(12,2),
  purchase_date date,
  current_value numeric(12,2),
  storage_location text,
  storage_container text,
  storage_section text,
  storage_slot text,
  collection_status text default 'Personal collection',
  notes text,
  front_image_path text,
  front_thumb_path text,
  back_thumb_path text,
  back_image_path text,
  visibility text not null default 'private',
  listing_status text not null default 'not_listed',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table public.cards add column if not exists storage_container text;
alter table public.cards add column if not exists storage_section text;
alter table public.cards add column if not exists storage_slot text;
-- Grid tiles are drawn about 300px wide and were downloading the full 900px
-- photo to do it. A thumbnail alongside the original cuts what a collection
-- costs to look at by roughly five times. Cards saved before this have no
-- thumbnail and fall back to the full image, which still works.
alter table public.cards add column if not exists front_thumb_path text;
alter table public.cards add column if not exists back_thumb_path text;

-- Split whatever collectors already typed into the three fields, treating both
-- "/" and "," as separators: "Binder 2, page 4" and "Box A / Row 3 / Slot 9"
-- both do the right thing. storage_location is kept rather than dropped, so a
-- wrong split can always be traced back to what was originally entered.
update public.cards set
  storage_container = nullif(btrim(split_part(replace(storage_location, ',', '/'), '/', 1)), ''),
  storage_section   = nullif(btrim(split_part(replace(storage_location, ',', '/'), '/', 2)), ''),
  storage_slot      = nullif(btrim((regexp_match(replace(storage_location, ',', '/'), '^[^/]*/[^/]*/(.*)$'))[1]), '')
where storage_location is not null
  and btrim(storage_location) <> ''
  and storage_container is null;

create index if not exists cards_user_created_idx on public.cards (user_id, created_at desc);
create index if not exists cards_user_container_idx on public.cards (user_id, storage_container);

create or replace function public.touch_updated_at()
returns trigger language plpgsql as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

drop trigger if exists cards_touch_updated_at on public.cards;
create trigger cards_touch_updated_at
before update on public.cards
for each row execute function public.touch_updated_at();

alter table public.cards enable row level security;

-- auth.uid() is wrapped in a scalar sub-select throughout. Called bare, Postgres
-- treats it as volatile and re-runs it for every row the policy examines; as an
-- uncorrelated sub-query it is evaluated once and the result reused. Same value,
-- same rule, materially less work on a collection of any size. This is what
-- Supabase's "Auth RLS Initialization Plan" warning asks for.
drop policy if exists "Collectors can read their cards" on public.cards;
create policy "Collectors can read their cards"
on public.cards for select
using ((select auth.uid()) = user_id);

drop policy if exists "Collectors can add their cards" on public.cards;
create policy "Collectors can add their cards"
on public.cards for insert
with check ((select auth.uid()) = user_id);

drop policy if exists "Collectors can update their cards" on public.cards;
create policy "Collectors can update their cards"
on public.cards for update
using ((select auth.uid()) = user_id)
with check ((select auth.uid()) = user_id);

drop policy if exists "Collectors can delete their cards" on public.cards;
create policy "Collectors can delete their cards"
on public.cards for delete
using ((select auth.uid()) = user_id);

-- Deliberately not called "profiles": Supabase's own user-management quickstart
-- creates a public.profiles table keyed on id, and "create table if not exists"
-- would silently skip creation and then fail on the first policy referencing a
-- column that table does not have.
--
-- Collector profiles. A profile exists only when someone chooses to share, and
-- is_public is the master switch: nothing is visible publicly without it, no
-- matter what individual cards say.
create table if not exists public.collector_profiles (
  user_id uuid primary key references auth.users(id) on delete cascade,
  handle text unique,
  display_name text,
  is_public boolean not null default false,
  is_listed boolean not null default false,
  show_values boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint collector_profiles_handle_format
    check (handle is null or handle ~ '^[a-z0-9][a-z0-9_-]{2,29}$')
);

alter table public.collector_profiles add column if not exists handle text;
alter table public.collector_profiles add column if not exists display_name text;
alter table public.collector_profiles add column if not exists is_public boolean not null default false;
alter table public.collector_profiles add column if not exists show_values boolean not null default false;

-- The profile page's own words: a short bio, a few favorite teams, and up to
-- three cards pinned to the top. show_for_sale is a fourth opt-in, like
-- show_values: marking a card "For sale" in your own collection says nothing
-- publicly until you also tick the box that says visitors may see it.
alter table public.collector_profiles add column if not exists bio text;
alter table public.collector_profiles add column if not exists favorite_teams text[] not null default '{}';
alter table public.collector_profiles add column if not exists pinned_card_ids uuid[] not null default '{}';
alter table public.collector_profiles add column if not exists show_for_sale boolean not null default false;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'collector_profiles_bio_length') then
    alter table public.collector_profiles add constraint collector_profiles_bio_length
      check (bio is null or char_length(bio) <= 280);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'collector_profiles_teams_limit') then
    alter table public.collector_profiles add constraint collector_profiles_teams_limit
      check (cardinality(favorite_teams) <= 5);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'collector_profiles_pins_limit') then
    alter table public.collector_profiles add constraint collector_profiles_pins_limit
      check (cardinality(pinned_card_ids) <= 3);
  end if;
end $$;
-- Sharing a collection and being listed in the directory used to be the same
-- switch. They are not the same decision: somebody who turns sharing on to send
-- a friend a link has not agreed to appear on a public page beside their
-- collection's value. Defaults to off, including for profiles that were already
-- public -- under-sharing is the safe way to get this wrong.
alter table public.collector_profiles add column if not exists is_listed boolean not null default false;

drop trigger if exists collector_profiles_touch_updated_at on public.collector_profiles;
create trigger collector_profiles_touch_updated_at
before update on public.collector_profiles
for each row execute function public.touch_updated_at();

alter table public.collector_profiles enable row level security;

drop policy if exists "Collectors can read their own profile" on public.collector_profiles;
create policy "Collectors can read their own profile"
on public.collector_profiles for select
using ((select auth.uid()) = user_id);

-- Only the listed ones, and only ever for reading. is_listed rather than
-- is_public on purpose: this table is what the collector directory reads, so a
-- profile that is shared but not listed must be invisible here no matter how
-- the query is written. Its showcase still works, because that page reads
-- public_cards, which runs as the view's owner and checks is_public instead.
drop policy if exists "Anyone can read shared profiles" on public.collector_profiles;
create policy "Anyone can read shared profiles"
on public.collector_profiles for select
using (is_public and is_listed);

drop policy if exists "Collectors can create their profile" on public.collector_profiles;
create policy "Collectors can create their profile"
on public.collector_profiles for insert
with check ((select auth.uid()) = user_id);

drop policy if exists "Collectors can update their profile" on public.collector_profiles;
create policy "Collectors can update their profile"
on public.collector_profiles for update
using ((select auth.uid()) = user_id)
with check ((select auth.uid()) = user_id);

drop policy if exists "Collectors can delete their profile" on public.collector_profiles;
create policy "Collectors can delete their profile"
on public.collector_profiles for delete
using ((select auth.uid()) = user_id);

-- The public read surface. This view is the security boundary, not the cards
-- table: it runs as its owner, so the WHERE clause here is what decides who can
-- see what. Two rules are enforced by the column list rather than by policy,
-- because row-level security cannot hide a column:
--
--   * storage_container / section / slot are NEVER exposed. Together with a
--     value they would describe what is worth stealing and where it is kept.
--   * purchase_price, purchase_date and notes are private business.
--
-- current_value appears only when the collector has opted in separately.
-- Dropped ahead of the view they select from, and recreated further down. A
-- cascade would do it in one line and would also drop, without saying so,
-- anything else somebody had built on top of public_cards.
drop view if exists public.card_like_counts;
drop view if exists public.card_comment_feed;
drop view if exists public.public_cards;
create view public.public_cards
with (security_invoker = false) as
select
  c.id,
  p.handle,
  p.display_name,
  c.player, c.year, c.sport, c.card_set, c.card_number,
  c.team, c.parallel, c.grade, c.quantity,
  c.front_image_path, c.back_image_path,
  c.front_thumb_path, c.back_thumb_path,
  case when p.show_values then c.current_value else null end as current_value,
  c.created_at,
  -- Only a yes or no, never collection_status itself, and only when the
  -- collector has said visitors may see it.
  (p.show_for_sale and c.collection_status = 'For sale') as for_sale
from public.cards c
join public.collector_profiles p on p.user_id = c.user_id
where c.visibility = 'public'
  and p.is_public;

-- What a profile page shows about the collector. A view for the same reason as
-- public_cards: the table's read policy only lets the directory see LISTED
-- profiles, but a shared-and-unlisted collector's own page still needs its
-- header. No user id, no email, no switches beyond what the page needs.
-- Pins are filtered to cards that are actually shared, so a pin on a card that
-- was later made private never reveals that the card exists.
drop view if exists public.public_profiles;
create view public.public_profiles
with (security_invoker = false) as
select
  p.handle,
  p.display_name,
  p.bio,
  p.favorite_teams,
  array(
    select pin from unnest(p.pinned_card_ids) with ordinality as t(pin, pos)
    where exists (select 1 from public.cards c
                  where c.id = t.pin and c.user_id = p.user_id and c.visibility = 'public')
    order by t.pos
  ) as pinned_card_ids,
  p.show_values
from public.collector_profiles p
where p.is_public and p.handle is not null;

-- Guarded so a missing role cannot abort the script and leave the schema
-- half-applied. Supabase always has both.
do $$
begin
  if exists (select 1 from pg_roles where rolname = 'anon') then
    execute 'grant select on public.public_cards to anon';
    execute 'grant select on public.public_profiles to anon';
  end if;
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    execute 'grant select on public.public_cards to authenticated';
    execute 'grant select on public.public_profiles to authenticated';
  end if;
end $$;

create index if not exists cards_public_idx on public.cards (user_id) where visibility = 'public';

-- Discovery search runs ilike '%term%' across a few columns, which no ordinary
-- index can serve. Trigram indexes can. Guarded because the extension may not
-- be available everywhere, and search is merely slower without them.
do $$
begin
  create extension if not exists pg_trgm;
  execute 'create index if not exists cards_player_trgm_idx on public.cards using gin (player gin_trgm_ops)';
  execute 'create index if not exists cards_set_trgm_idx on public.cards using gin (card_set gin_trgm_ops)';
  execute 'create index if not exists cards_team_trgm_idx on public.cards using gin (team gin_trgm_ops)';
exception when others then
  raise notice 'pg_trgm unavailable; discovery search will work but scan more rows.';
end $$;
create index if not exists cards_front_path_idx on public.cards (front_image_path);
create index if not exists cards_back_path_idx on public.cards (back_image_path);

-- Scan usage log. Backs the per-user daily cap enforced by /api/scan-card so a
-- single account cannot run up the OpenAI bill.
create table if not exists public.scan_events (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);

create index if not exists scan_events_user_created_idx on public.scan_events (user_id, created_at desc);

alter table public.scan_events enable row level security;

-- Collectors may read and append their own scan log. There is deliberately no
-- update or delete policy: without one, nobody can reset their own counter.
drop policy if exists "Collectors can read their scan history" on public.scan_events;
create policy "Collectors can read their scan history"
on public.scan_events for select
using ((select auth.uid()) = user_id);

drop policy if exists "Collectors can record their scans" on public.scan_events;
create policy "Collectors can record their scans"
on public.scan_events for insert
with check ((select auth.uid()) = user_id);

-- Collection value over time. Kept server-side so the growth chart follows a
-- collector between devices instead of restarting on each one.
create table if not exists public.collection_snapshots (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  total numeric(14,2) not null default 0,
  created_at timestamptz not null default now()
);

create index if not exists collection_snapshots_user_created_idx
  on public.collection_snapshots (user_id, created_at desc);

alter table public.collection_snapshots enable row level security;

drop policy if exists "Collectors can read their value history" on public.collection_snapshots;
create policy "Collectors can read their value history"
on public.collection_snapshots for select
using ((select auth.uid()) = user_id);

drop policy if exists "Collectors can record their value history" on public.collection_snapshots;
create policy "Collectors can record their value history"
on public.collection_snapshots for insert
with check ((select auth.uid()) = user_id);

-- Unlike scan_events, deleting is allowed here: this is the collector's own
-- history with no metering role, so pruning it is theirs to do.
drop policy if exists "Collectors can clear their value history" on public.collection_snapshots;
create policy "Collectors can clear their value history"
on public.collection_snapshots for delete
using ((select auth.uid()) = user_id);

-- Client error log. Surfaces what is actually failing in real use instead of
-- waiting for someone to mention it. Deliberately holds no card data: only the
-- error, where it happened, the browser, and the build it came from.
create table if not exists public.error_events (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  context text,
  message text,
  detail text,
  user_agent text,
  app_version text,
  created_at timestamptz not null default now()
);

create index if not exists error_events_created_idx on public.error_events (created_at desc);

alter table public.error_events enable row level security;

-- Collectors may record their own errors and read their own back. Reading
-- everyone's errors is done from the Supabase SQL editor, which bypasses RLS.
drop policy if exists "Collectors can record their errors" on public.error_events;
create policy "Collectors can record their errors"
on public.error_events for insert
with check ((select auth.uid()) = user_id);

drop policy if exists "Collectors can read their errors" on public.error_events;
create policy "Collectors can read their errors"
on public.error_events for select
using ((select auth.uid()) = user_id);

-- ---------------------------------------------------------------------------
-- Wantlists and watchlists.
--
-- What somebody is hunting is more sensitive than what they own. It says where
-- the gaps are and what they are willing to pay to fill them, which is exactly
-- what a seller -- or somebody less pleasant -- would want to know first.
--
-- So this table is never published. There is no policy granting anyone but the
-- owner a read, not even an aggregate one, and no grant to anon at all.
-- Matching happens in the collector's own browser: their client reads their own
-- list and queries public_cards with it. The list itself never leaves their
-- session, so there is no path by which it could be seen.
--
-- One table with a kind rather than two nearly identical ones, because two sets
-- of policies is two chances to get a policy wrong.
-- ---------------------------------------------------------------------------
create table if not exists public.collector_interests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  kind text not null default 'wanted' check (kind in ('wanted', 'watching')),
  player text,
  card_set text,
  year integer,
  parallel text,
  team text,
  created_at timestamptz not null default now(),
  -- An entry with nothing in it would match the entire database.
  constraint collector_interests_has_terms check (
    coalesce(btrim(player), '') <> '' or coalesce(btrim(card_set), '') <> ''
      or coalesce(btrim(team), '') <> ''
  )
);

create index if not exists collector_interests_user_idx
  on public.collector_interests (user_id, created_at desc);

alter table public.collector_interests enable row level security;

drop policy if exists "Collectors can read their interests" on public.collector_interests;
create policy "Collectors can read their interests"
on public.collector_interests for select
using ((select auth.uid()) = user_id);

drop policy if exists "Collectors can add their interests" on public.collector_interests;
create policy "Collectors can add their interests"
on public.collector_interests for insert
with check ((select auth.uid()) = user_id);

drop policy if exists "Collectors can remove their interests" on public.collector_interests;
create policy "Collectors can remove their interests"
on public.collector_interests for delete
using ((select auth.uid()) = user_id);

-- Deliberately no policy granting anybody else a read, and no grant to anon.

do $$ begin
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    execute 'grant select, insert, delete on public.collector_interests to authenticated';
  end if;
end $$;

-- A team is a thing to watch as much as a player is ("anything Yankees"), and
-- the table predates the feed that needed it.
alter table public.collector_interests add column if not exists team text;

-- Widened rather than replaced: the rule is still that an entry must say
-- something, but "anything Yankees" is now something it can say. Tables created
-- before the team column carry the narrower check and have to be re-stated.
alter table public.collector_interests drop constraint if exists collector_interests_has_terms;
alter table public.collector_interests add constraint collector_interests_has_terms check (
  coalesce(btrim(player), '') <> '' or coalesce(btrim(card_set), '') <> ''
    or coalesce(btrim(team), '') <> ''
);

-- ---------------------------------------------------------------------------
-- Follows.
--
-- Who follows whom is not public. The rule the collector asked for is that the
-- only person allowed to see somebody's followers is that person, so the read
-- policy matches on either side of the row and nothing else:
--
--   * follower_id = (select auth.uid())  -- the list of people I follow, which I wrote
--   * followed_id = (select auth.uid())  -- the list of people following me, which is
--                                  mine to see and nobody else's
--
-- That means follower counts are not public either. A count is a weaker leak
-- than a list, but it is still somebody else's information, and the rule as
-- stated does not carve out an exception for it.
--
-- Following somebody does not grant any read. The feed is built entirely from
-- public_cards, which already requires the card to be shared and the profile to
-- be public, so a follow can never widen what its owner can see.
-- ---------------------------------------------------------------------------
create table if not exists public.collector_follows (
  follower_id uuid not null references auth.users(id) on delete cascade,
  followed_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (follower_id, followed_id),
  -- Following yourself would put your own cards in your own feed.
  constraint collector_follows_not_self check (follower_id <> followed_id)
);

create index if not exists collector_follows_follower_idx
  on public.collector_follows (follower_id, created_at desc);
create index if not exists collector_follows_followed_idx
  on public.collector_follows (followed_id);

alter table public.collector_follows enable row level security;

drop policy if exists "Collectors can read their own follows" on public.collector_follows;
create policy "Collectors can read their own follows"
on public.collector_follows for select
using ((select auth.uid()) = follower_id or (select auth.uid()) = followed_id);

drop policy if exists "Collectors can follow" on public.collector_follows;
create policy "Collectors can follow"
on public.collector_follows for insert
with check ((select auth.uid()) = follower_id);

-- Only the follower can undo a follow. There is deliberately no update policy:
-- a follow has nothing to change, and an editable one could be repointed at
-- somebody who never agreed to it.
drop policy if exists "Collectors can unfollow" on public.collector_follows;
create policy "Collectors can unfollow"
on public.collector_follows for delete
using ((select auth.uid()) = follower_id);

do $$ begin
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    execute 'grant select, insert, delete on public.collector_follows to authenticated';
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- Likes and comments.
--
-- These are the first features that tell another collector you exist. Following
-- does not: nobody is told they have been followed. A like tells the card's
-- owner, and a comment tells everybody. Both were asked for deliberately, and
-- the difference between them is deliberate too:
--
--   * A like's COUNT is public; the LIST of who liked is for the card's owner
--     alone. That keeps the existing rule -- only the person being followed
--     sees who follows them -- intact for the closest equivalent.
--   * A comment is public speech. Its author's handle is visible to anybody who
--     can see the card, because that is what a comment is.
--
-- Neither can attach to a card that is not shared. The check is a function
-- rather than a policy expression so it runs as its owner: a collector who
-- cannot read the cards table still needs the answer.
-- ---------------------------------------------------------------------------
create or replace function public.is_public_card(card uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.cards c
    join public.collector_profiles p on p.user_id = c.user_id
    where c.id = card and c.visibility = 'public' and p.is_public
  );
$$;

create or replace function public.owns_card(card uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (select 1 from public.cards where id = card and user_id = auth.uid());
$$;

create table if not exists public.card_likes (
  card_id uuid not null references public.cards(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (card_id, user_id)
);

create index if not exists card_likes_card_idx on public.card_likes (card_id);
create index if not exists card_likes_user_idx on public.card_likes (user_id, created_at desc);

alter table public.card_likes enable row level security;

-- Your own likes, and the likes on your own cards. Nobody else's, which is what
-- makes the public number a count rather than a list.
drop policy if exists "Collectors can read likes they are part of" on public.card_likes;
create policy "Collectors can read likes they are part of"
on public.card_likes for select
using ((select auth.uid()) = user_id or public.owns_card(card_id));

drop policy if exists "Collectors can like shared cards" on public.card_likes;
create policy "Collectors can like shared cards"
on public.card_likes for insert
with check ((select auth.uid()) = user_id and public.is_public_card(card_id));

drop policy if exists "Collectors can unlike" on public.card_likes;
create policy "Collectors can unlike"
on public.card_likes for delete
using ((select auth.uid()) = user_id);

-- The public half: a number, with no way to turn it back into names, and only
-- for cards that are actually shared.
drop view if exists public.card_like_counts;
create view public.card_like_counts
with (security_invoker = false) as
select l.card_id, count(*)::int as likes
from public.card_likes l
join public.public_cards c on c.id = l.card_id
group by l.card_id;

create table if not exists public.card_comments (
  id uuid primary key default gen_random_uuid(),
  card_id uuid not null references public.cards(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  body text not null,
  created_at timestamptz not null default now(),
  constraint card_comments_body_length
    check (length(btrim(body)) between 1 and 600)
);

create index if not exists card_comments_card_idx on public.card_comments (card_id, created_at);
create index if not exists card_comments_user_idx on public.card_comments (user_id, created_at desc);

alter table public.card_comments enable row level security;

-- Public speech on a public card. Unshare the card and the comments go with it.
drop policy if exists "Anyone can read comments on shared cards" on public.card_comments;
create policy "Anyone can read comments on shared cards"
on public.card_comments for select
using (public.is_public_card(card_id) or (select auth.uid()) = user_id or public.owns_card(card_id));

drop policy if exists "Collectors can comment on shared cards" on public.card_comments;
create policy "Collectors can comment on shared cards"
on public.card_comments for insert
with check ((select auth.uid()) = user_id and public.is_public_card(card_id));

-- Either end can remove a comment: the person who wrote it, and the collector
-- whose card it is sitting on. Somebody who gets a nasty comment should not
-- have to wait for anybody to do something about it.
drop policy if exists "Comments can be removed by either end" on public.card_comments;
create policy "Comments can be removed by either end"
on public.card_comments for delete
using ((select auth.uid()) = user_id or public.owns_card(card_id));

-- Deliberately no update policy. A comment that can be rewritten after somebody
-- has replied to it is a comment nobody can rely on.

-- Comments carry their author's handle, because an anonymous comment on
-- somebody's collection is worth less than no comment. user_id stays out, the
-- same way it stays out of public_cards.
drop view if exists public.card_comment_feed;
create view public.card_comment_feed
with (security_invoker = false) as
select cm.id, cm.card_id, cm.body, cm.created_at,
       p.handle, p.display_name
from public.card_comments cm
join public.public_cards c on c.id = cm.card_id
left join public.collector_profiles p on p.user_id = cm.user_id;

do $$ begin
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    execute 'grant select, insert, delete on public.card_likes to authenticated';
    execute 'grant select, insert, delete on public.card_comments to authenticated';
    execute 'grant select on public.card_like_counts, public.card_comment_feed to authenticated';
  end if;
  if exists (select 1 from pg_roles where rolname = 'anon') then
    -- Signed-out visitors read a collection; they can see that a card is liked
    -- and what was said about it, and can do neither themselves.
    execute 'grant select on public.card_like_counts, public.card_comment_feed to anon';
  end if;
end $$;

-- Notifications are not stored. They are the likes, comments and follows that
-- already exist, read back by the person they concern, so there is no second
-- copy to keep in step and nothing to clean up when a like is undone. All that
-- is kept is how far the collector has read.
alter table public.collector_profiles
  add column if not exists notifications_seen_at timestamptz;

-- ---------------------------------------------------------------------------
-- Reports.
--
-- The directory lists every collector who opts in, and handles are checked for
-- shape but not for meaning, so nothing stops one being a slur. Somebody has to
-- be able to say so, and until now there was no way to and nowhere to look.
--
-- Insert-only by design. Anyone can file one, signed in or not, because a
-- visitor who is not a collector is exactly who will see a problem first. Nobody
-- can read them back: reports name people, and a table of accusations that
-- collectors could read would be worse than the thing it reports. Read them from
-- the SQL editor, which bypasses row-level security:
--
--   select created_at, reported_handle, reason, detail
--   from public.reports order by created_at desc limit 50;
--
-- To act on one:
--
--   update public.collector_profiles set is_public = false, is_listed = false
--   where handle = 'whoever';
-- ---------------------------------------------------------------------------
create table if not exists public.reports (
  id uuid primary key default gen_random_uuid(),
  reported_handle text not null,
  reason text not null,
  detail text,
  reporter_user_id uuid references auth.users(id) on delete set null,
  app_version text,
  created_at timestamptz not null default now(),
  -- Bounded so a report cannot be used to write a novel into the table.
  constraint reports_handle_length check (char_length(reported_handle) between 1 and 64),
  constraint reports_reason_length check (char_length(reason) between 1 and 64),
  constraint reports_detail_length check (detail is null or char_length(detail) <= 600)
);

create index if not exists reports_created_idx on public.reports (created_at desc);

alter table public.reports enable row level security;

drop policy if exists "Anyone can file a report" on public.reports;
create policy "Anyone can file a report"
on public.reports for insert
with check (
  -- A signed-in reporter may only file as themselves; an anonymous one files
  -- as nobody. Neither can put somebody else's name to a report.
  reporter_user_id is null or reporter_user_id = (select auth.uid())
);

-- Deliberately no select, update or delete policy. Without one, nobody reads
-- these back through the API, whatever role they hold.

do $$ begin
  if exists (select 1 from pg_roles where rolname = 'anon') then
    execute 'grant insert on public.reports to anon';
  end if;
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    execute 'grant insert on public.reports to authenticated';
  end if;
end $$;

-- Housekeeping: these grow forever. Run occasionally, or schedule with pg_cron.
--   delete from public.error_events where created_at < now() - interval '90 days';
--   delete from public.scan_events  where created_at < now() - interval '90 days';

-- ---------------------------------------------------------------------------
-- Leaving.
--
-- Every table above hangs off auth.users with "on delete cascade", so removing
-- that one row removes the collection, the profile, the value history, the scan
-- counter and the error reports together. Nothing else has to be kept in step,
-- which is the point of doing it this way.
--
-- Deleting a user is normally an admin-API call needing the service-role key,
-- and that key must never go near this app -- it bypasses every rule in this
-- file. A security-definer function avoids it entirely. This one takes no
-- arguments and reads (select auth.uid()) itself, so a caller cannot name somebody else
-- to delete: the only account reachable through it is the caller's own.
-- ---------------------------------------------------------------------------
create or replace function public.delete_own_account()
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  me uuid := auth.uid();
begin
  if me is null then
    raise exception 'delete_own_account requires a signed-in user';
  end if;

  -- Storage rows do not hang off auth.users, so they are removed explicitly.
  -- The client deletes the files first; this catches whatever it could not.
  delete from storage.objects
   where bucket_id = 'card-photos'
     and (storage.foldername(name))[1] = me::text;

  delete from auth.users where id = me;
end;
$$;

-- Signed in only, and never inherited by anonymous callers.
revoke all on function public.delete_own_account() from public;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'anon') then
    execute 'revoke all on function public.delete_own_account() from anon';
  end if;
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    execute 'grant execute on function public.delete_own_account() to authenticated';
  end if;
end $$;

insert into storage.buckets (id, name, public)
values ('card-photos', 'card-photos', false)
on conflict (id) do update set public = false;

-- A photo becomes readable by anyone exactly when the card it belongs to is
-- shared and its owner's profile is shared.
--
-- This has to go through a security-definer function. A subquery written
-- directly into the policy runs with the caller's own privileges, so an
-- anonymous visitor cannot see the cards row that would prove the photo is
-- shareable, and every public photo is denied. The function answers one
-- boolean about a path the caller already holds and reveals nothing else.
create or replace function public.is_shared_card_photo(object_name text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.cards c
    join public.collector_profiles p on p.user_id = c.user_id
    where p.is_public
      and c.visibility = 'public'
      and object_name in (c.front_image_path, c.back_image_path,
                          c.front_thumb_path, c.back_thumb_path)
  );
$$;

revoke all on function public.is_shared_card_photo(text) from public;
do $$
begin
  if exists (select 1 from pg_roles where rolname = 'anon') then
    execute 'grant execute on function public.is_shared_card_photo(text) to anon';
  end if;
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    execute 'grant execute on function public.is_shared_card_photo(text) to authenticated';
  end if;
end $$;

drop policy if exists "Anyone can read photos of shared cards" on storage.objects;
create policy "Anyone can read photos of shared cards"
on storage.objects for select
using (bucket_id = 'card-photos' and public.is_shared_card_photo(name));

drop policy if exists "Collectors can read their card photos" on storage.objects;
create policy "Collectors can read their card photos"
on storage.objects for select
using (
  bucket_id = 'card-photos'
  and (storage.foldername(name))[1] = (select auth.uid())::text
);

drop policy if exists "Collectors can upload their card photos" on storage.objects;
create policy "Collectors can upload their card photos"
on storage.objects for insert
with check (
  bucket_id = 'card-photos'
  and (storage.foldername(name))[1] = (select auth.uid())::text
);

drop policy if exists "Collectors can update their card photos" on storage.objects;
create policy "Collectors can update their card photos"
on storage.objects for update
using (
  bucket_id = 'card-photos'
  and (storage.foldername(name))[1] = (select auth.uid())::text
)
with check (
  bucket_id = 'card-photos'
  and (storage.foldername(name))[1] = (select auth.uid())::text
);

drop policy if exists "Collectors can delete their card photos" on storage.objects;
create policy "Collectors can delete their card photos"
on storage.objects for delete
using (
  bucket_id = 'card-photos'
  and (storage.foldername(name))[1] = (select auth.uid())::text
);

-- ---------------------------------------------------------------------------
-- Selling: batches, seller settings, comps, listing drafts and show lookups.
--
-- Inventory lives in public.cards like everything else, marked with
-- collection_status = 'Inventory' and moved along listing_status
-- (not_listed -> draft -> exported -> listed -> sold). The tables below hang
-- off it.
--
-- Every one of them is private to its owner, with no public read of any kind:
-- what somebody paid, what they will pay at a show and what they plan to list
-- at is a seller's whole margin.
--
-- Links between these tables go through (id, user_id) pairs rather than id
-- alone. A plain foreign key is checked without row-level security, so a
-- collector who learned another collector's card id could otherwise hang a
-- draft or a comps record off it. Matching on the owner too makes that
-- impossible rather than merely unlikely.
-- ---------------------------------------------------------------------------
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'cards_id_user_key') then
    alter table public.cards add constraint cards_id_user_key unique (id, user_id);
  end if;
end $$;

-- A buying trip: "Saturday show, 150 cards, $300". Its total cost is spread
-- over its cards so each one carries a real cost basis.
create table if not exists public.card_batches (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  name text not null check (char_length(btrim(name)) between 1 and 80),
  purchased_on date,
  total_cost numeric(12,2) check (total_cost is null or total_cost >= 0),
  notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint card_batches_id_user_key unique (id, user_id)
);

create index if not exists card_batches_user_idx on public.card_batches (user_id, created_at desc);

-- Fields an eBay listing asks for that the collection never needed. The
-- scanner already returns a serial number; until now it was written into notes.
alter table public.cards add column if not exists batch_id uuid;
alter table public.cards add column if not exists serial_number text;
alter table public.cards add column if not exists is_rookie boolean not null default false;
alter table public.cards add column if not exists is_auto boolean not null default false;
alter table public.cards add column if not exists manufacturer text;
alter table public.cards add column if not exists cert_number text;

-- Deleting a batch keeps its cards and only forgets which batch they came
-- from. "set null (batch_id)" names the column, so user_id is left alone.
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'cards_batch_fk') then
    alter table public.cards add constraint cards_batch_fk
      foreign key (batch_id, user_id) references public.card_batches (id, user_id)
      on delete set null (batch_id);
  end if;
end $$;

create index if not exists cards_user_batch_idx on public.cards (user_id, batch_id) where batch_id is not null;

-- One row per seller. Every number is optional: the app asks for them rather
-- than guessing, because a wrong fee rate silently produces wrong buy prices.
create table if not exists public.seller_settings (
  user_id uuid primary key references auth.users(id) on delete cascade,
  fee_pct numeric(6,4) check (fee_pct is null or fee_pct between 0 and 1),
  fee_fixed numeric(8,2) check (fee_fixed is null or fee_fixed >= 0),
  ship_cost_raw numeric(8,2) check (ship_cost_raw is null or ship_cost_raw >= 0),
  ship_cost_graded numeric(8,2) check (ship_cost_graded is null or ship_cost_graded >= 0),
  supplies_cost numeric(8,2) check (supplies_cost is null or supplies_cost >= 0),
  target_margin numeric(6,4) check (target_margin is null or target_margin between 0 and 5),
  margin_basis text not null default 'sale' check (margin_basis in ('sale', 'cost')),
  asking_discount numeric(6,4) not null default 0.15 check (asking_discount between 0 and 0.9),
  item_location text,
  postal_code text,
  shipping_policy text,
  return_policy text,
  payment_policy text,
  description_template text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- How eBay actually charges: the final value fee and the Promoted Listings fee
-- are both a share of the whole order (card + shipping the buyer paid + sales
-- tax), the fixed fee steps up once an order passes $10, and buyers pay for
-- shipping while the seller buys the label. Without these the buy price is
-- wrong in the seller's favour, which is the expensive direction to be wrong.
alter table public.seller_settings add column if not exists ad_rate numeric(6,4)
  check (ad_rate is null or ad_rate between 0 and 1);
alter table public.seller_settings add column if not exists fee_fixed_high numeric(8,2)
  check (fee_fixed_high is null or fee_fixed_high >= 0);
alter table public.seller_settings add column if not exists tax_rate numeric(6,4)
  check (tax_rate is null or tax_rate between 0 and 0.5);
alter table public.seller_settings add column if not exists ship_charge_raw numeric(8,2)
  check (ship_charge_raw is null or ship_charge_raw >= 0);
alter table public.seller_settings add column if not exists ship_charge_graded numeric(8,2)
  check (ship_charge_graded is null or ship_charge_graded >= 0);
-- What Show mode counts today's spending against. $300 until changed.
alter table public.seller_settings add column if not exists show_budget numeric(10,2) not null default 300
  check (show_budget >= 0);

-- What a comps lookup found, kept so a repeat lookup can skip the network and
-- so price history accumulates. basis says what the numbers are: asking prices
-- run higher than sale prices and are never treated as the same thing.
create table if not exists public.comps_snapshots (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  card_id uuid,
  card_key text not null,
  provider text not null,
  basis text not null check (basis in ('sold', 'asking', 'manual')),
  query text,
  n integer not null default 0 check (n >= 0),
  median numeric(12,2),
  low numeric(12,2),
  high numeric(12,2),
  samples jsonb not null default '[]'::jsonb,
  fetched_at timestamptz not null default now(),
  constraint comps_snapshots_id_user_key unique (id, user_id),
  constraint comps_snapshots_card_fk foreign key (card_id, user_id)
    references public.cards (id, user_id) on delete set null (card_id)
);

create index if not exists comps_snapshots_lookup_idx
  on public.comps_snapshots (user_id, card_key, fetched_at desc);

-- One CSV handed to eBay. Drafts point at the export they went out in, so the
-- same card is never uploaded twice by accident.
create table if not exists public.listing_exports (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  card_count integer not null default 0 check (card_count >= 0),
  created_at timestamptz not null default now(),
  constraint listing_exports_id_user_key unique (id, user_id)
);

-- One editable eBay draft per card. Condition and its descriptors are separate
-- columns because eBay requires them for trading-card singles and validates
-- them apart from the item specifics.
create table if not exists public.listing_drafts (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  card_id uuid not null,
  title text check (title is null or char_length(title) <= 80),
  description text,
  condition text check (condition is null or condition in ('Graded', 'Ungraded')),
  cd_grader text,
  cd_grade text,
  cd_cert_number text,
  cd_card_condition text,
  specifics jsonb not null default '{}'::jsonb,
  price numeric(12,2) check (price is null or price >= 0),
  price_basis text,
  snapshot_id uuid,
  status text not null default 'draft' check (status in ('draft', 'ready', 'exported')),
  export_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint listing_drafts_card_key unique (user_id, card_id),
  constraint listing_drafts_card_fk foreign key (card_id, user_id)
    references public.cards (id, user_id) on delete cascade,
  constraint listing_drafts_snapshot_fk foreign key (snapshot_id, user_id)
    references public.comps_snapshots (id, user_id) on delete set null (snapshot_id),
  constraint listing_drafts_export_fk foreign key (export_id, user_id)
    references public.listing_exports (id, user_id) on delete set null (export_id)
);

create index if not exists listing_drafts_user_status_idx on public.listing_drafts (user_id, status);

-- One snap at a card show. "Bought" links it to the card it became, in that
-- day's batch, which is how a show feeds straight into listing.
create table if not exists public.show_lookups (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  batch_id uuid,
  card jsonb not null default '{}'::jsonb,
  snapshot_id uuid,
  est_sale numeric(12,2),
  max_buy numeric(12,2),
  decision text not null default 'pending' check (decision in ('pending', 'bought', 'passed')),
  price_paid numeric(12,2) check (price_paid is null or price_paid >= 0),
  card_id uuid,
  photo_path text,
  created_at timestamptz not null default now(),
  constraint show_lookups_batch_fk foreign key (batch_id, user_id)
    references public.card_batches (id, user_id) on delete set null (batch_id),
  constraint show_lookups_snapshot_fk foreign key (snapshot_id, user_id)
    references public.comps_snapshots (id, user_id) on delete set null (snapshot_id),
  constraint show_lookups_card_fk foreign key (card_id, user_id)
    references public.cards (id, user_id) on delete set null (card_id)
);

create index if not exists show_lookups_user_idx on public.show_lookups (user_id, created_at desc);

drop trigger if exists card_batches_touch_updated_at on public.card_batches;
create trigger card_batches_touch_updated_at
before update on public.card_batches
for each row execute function public.touch_updated_at();

drop trigger if exists seller_settings_touch_updated_at on public.seller_settings;
create trigger seller_settings_touch_updated_at
before update on public.seller_settings
for each row execute function public.touch_updated_at();

drop trigger if exists listing_drafts_touch_updated_at on public.listing_drafts;
create trigger listing_drafts_touch_updated_at
before update on public.listing_drafts
for each row execute function public.touch_updated_at();

-- One owner-only rule per table, covering every command: read, add, change
-- and remove your own rows, and nothing else. No anon grant anywhere.
do $$
declare
  t text;
  rule text;
begin
  foreach t in array array['card_batches','seller_settings','comps_snapshots',
                           'listing_exports','listing_drafts','show_lookups']
  loop
    rule := 'Sellers manage their own ' || replace(t, '_', ' ');
    execute format('alter table public.%I enable row level security', t);
    execute format('drop policy if exists %I on public.%I', rule, t);
    execute format(
      'create policy %I on public.%I for all using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id)',
      rule, t);
    if exists (select 1 from pg_roles where rolname = 'authenticated') then
      execute format('grant select, insert, update, delete on public.%I to authenticated', t);
    end if;
    if exists (select 1 from pg_roles where rolname = 'anon') then
      execute format('revoke all on public.%I from anon', t);
    end if;
  end loop;
end $$;

-- ---------------------------------------------------------------------------
-- Removing policies this script did not write.
--
-- Row-level security policies are OR'd together, not AND'd. One extra policy
-- reading "using (true)" therefore cancels every rule above it: the table is
-- open to anyone signed in, and nothing here would say so. Generated starter
-- schemas hand out exactly that policy under names like "Enable read access
-- for all users", and dropping the ones this script defines by name never
-- touches it, so it survives every re-run.
--
-- These tables belong to this script, so a policy on them that is not in the
-- list below is not part of the design and is removed. Each removal is named,
-- because silently deleting somebody's policy would be its own kind of trap.
-- Only storage policies that mention the card-photos bucket are considered --
-- other buckets are none of our business.
-- ---------------------------------------------------------------------------
do $$
declare
  rec record;
  removed text[] := '{}';
begin
  for rec in
    select p.schemaname, p.tablename, p.policyname
    from pg_policies p
    where (
        (p.schemaname = 'public'
         and p.tablename in ('cards','collector_profiles','scan_events',
                             'collection_snapshots','error_events','reports',
                             'collector_interests','collector_follows',
                             'card_likes','card_comments',
                             'card_batches','seller_settings','comps_snapshots',
                             'listing_exports','listing_drafts','show_lookups'))
        or (p.schemaname = 'storage' and p.tablename = 'objects'
            and coalesce(p.qual, '') || coalesce(p.with_check, '') like '%card-photos%')
      )
      and p.policyname not in (
        'Collectors can read their cards',
        'Collectors can add their cards',
        'Collectors can update their cards',
        'Collectors can delete their cards',
        'Collectors can read their own profile',
        'Anyone can read shared profiles',
        'Collectors can create their profile',
        'Collectors can update their profile',
        'Collectors can delete their profile',
        'Collectors can read their scan history',
        'Collectors can record their scans',
        'Collectors can read their value history',
        'Collectors can record their value history',
        'Collectors can clear their value history',
        'Collectors can record their errors',
        'Collectors can read their errors',
        'Anyone can file a report',
        'Collectors can read their interests',
        'Collectors can add their interests',
        'Collectors can remove their interests',
        'Collectors can read their own follows',
        'Collectors can follow',
        'Collectors can unfollow',
        'Collectors can read likes they are part of',
        'Collectors can like shared cards',
        'Collectors can unlike',
        'Anyone can read comments on shared cards',
        'Collectors can comment on shared cards',
        'Comments can be removed by either end',
        'Anyone can read photos of shared cards',
        'Collectors can read their card photos',
        'Collectors can upload their card photos',
        'Collectors can update their card photos',
        'Collectors can delete their card photos',
        'Sellers manage their own card batches',
        'Sellers manage their own seller settings',
        'Sellers manage their own comps snapshots',
        'Sellers manage their own listing exports',
        'Sellers manage their own listing drafts',
        'Sellers manage their own show lookups'
      )
  loop
    execute format('drop policy %I on %I.%I', rec.policyname, rec.schemaname, rec.tablename);
    removed := removed || format('%s.%s: "%s"', rec.schemaname, rec.tablename, rec.policyname);
  end loop;

  if array_length(removed, 1) is not null then
    raise notice E'setup.sql removed % access rule(s) it did not define:\n  %\nThese sat alongside the rules above and could widen who sees a collection.',
      array_length(removed, 1), array_to_string(removed, E'\n  ');
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- Verification.
--
-- Everything above uses "create ... if not exists", which is idempotent but
-- silent: if an object of the same name already exists with a different shape,
-- creation is skipped and the failure surfaces much later as a confusing error
-- about a missing column, or not at all. That has happened twice.
--
-- This block asserts that the schema actually landed, and that the privacy
-- rules hold, every time the script is run against a real project. A failure
-- here names exactly what is wrong.
-- ---------------------------------------------------------------------------
do $$
declare
  problems text[] := '{}';
  rec record;
begin
  for rec in
    select * from (values
      ('cards','user_id'), ('cards','visibility'), ('cards','current_value'),
      ('cards','front_thumb_path'), ('cards','back_thumb_path'),
      ('cards','storage_container'), ('cards','storage_section'), ('cards','storage_slot'),
      ('collector_profiles','user_id'), ('collector_profiles','handle'),
      ('collector_profiles','display_name'), ('collector_profiles','is_public'),
      ('collector_profiles','is_listed'),
      ('collector_profiles','show_values'),
      ('collection_snapshots','user_id'), ('collection_snapshots','total'),
      ('scan_events','user_id'),
      ('error_events','user_id'), ('error_events','app_version'),
      ('reports','reported_handle'), ('reports','reason'),
      ('collector_interests','user_id'), ('collector_interests','kind'),
      ('collector_interests','team'),
      ('collector_follows','follower_id'), ('collector_follows','followed_id'),
      ('collector_profiles','notifications_seen_at'),
      ('card_likes','card_id'), ('card_likes','user_id'),
      ('card_comments','card_id'), ('card_comments','body'),
      ('card_like_counts','likes'), ('card_comment_feed','handle'),
      ('public_cards','handle'), ('public_cards','player'), ('public_cards','current_value'),
      ('public_cards','front_image_path'),
      ('public_cards','for_sale'), ('public_profiles','bio'), ('public_profiles','pinned_card_ids'),
      ('collector_profiles','favorite_teams'), ('collector_profiles','show_for_sale'),
      ('cards','batch_id'), ('cards','serial_number'), ('cards','is_rookie'),
      ('cards','is_auto'), ('cards','manufacturer'), ('cards','cert_number'),
      ('card_batches','total_cost'), ('seller_settings','fee_pct'),
      ('seller_settings','target_margin'), ('seller_settings','ad_rate'),
      ('seller_settings','tax_rate'), ('seller_settings','ship_charge_raw'), ('seller_settings','show_budget'),
      ('comps_snapshots','basis'),
      ('listing_drafts','specifics'), ('listing_drafts','export_id'),
      ('listing_exports','card_count'), ('show_lookups','max_buy')
    ) as t(relname, colname)
  loop
    if not exists (
      select 1 from information_schema.columns
      where table_schema = 'public' and table_name = rec.relname and column_name = rec.colname
    ) then
      problems := problems || format('missing: public.%s.%s', rec.relname, rec.colname);
    end if;
  end loop;

  -- The privacy rules, checked against the real database rather than assumed.
  for rec in
    select unnest(array['storage_container','storage_section','storage_slot','storage_location',
                        'purchase_price','purchase_date','notes','user_id','collection_status',
                        'batch_id','cert_number']) as colname
  loop
    if exists (
      select 1 from information_schema.columns
      where table_schema = 'public' and table_name = 'public_cards' and column_name = rec.colname
    ) then
      problems := problems || format('public_cards must not expose %s', rec.colname);
    end if;
  end loop;

  -- The profile view carries the page header and nothing else.
  for rec in
    select unnest(array['user_id','is_listed','is_public','show_for_sale','created_at','updated_at']) as colname
  loop
    if exists (
      select 1 from information_schema.columns
      where table_schema = 'public' and table_name = 'public_profiles' and column_name = rec.colname
    ) then
      problems := problems || format('public_profiles must not expose %s', rec.colname);
    end if;
  end loop;

  -- A count is public; the names behind it are not. A user_id on the counts
  -- view would turn one into the other.
  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'card_like_counts' and column_name = 'user_id'
  ) then
    problems := problems || 'card_like_counts must not expose user_id';
  end if;

  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'card_comment_feed' and column_name = 'user_id'
  ) then
    problems := problems || 'card_comment_feed must not expose user_id';
  end if;

  if not exists (select 1 from pg_proc where proname = 'is_public_card') then
    problems := problems || 'missing: public.is_public_card()';
  end if;

  if not exists (select 1 from pg_proc where proname = 'is_shared_card_photo') then
    problems := problems || 'missing: public.is_shared_card_photo()';
  end if;

  if not exists (select 1 from pg_proc where proname = 'delete_own_account') then
    problems := problems || 'missing: public.delete_own_account()';
  end if;

  -- It takes no arguments on purpose. One that accepted a user id would be a
  -- way for any signed-in caller to delete anybody.
  if exists (
    select 1 from pg_proc where proname = 'delete_own_account' and pronargs > 0
  ) then
    problems := problems || 'public.delete_own_account() must take no arguments';
  end if;

  if not exists (
    select 1 from pg_policies where schemaname = 'storage' and tablename = 'objects'
      and policyname = 'Anyone can read photos of shared cards'
  ) then
    problems := problems || 'missing storage policy: Anyone can read photos of shared cards';
  end if;

  -- The selling tables have no public side at all. A grant to anon would not
  -- expose rows by itself, but nothing should ever need one, so its presence
  -- means something has been changed by hand.
  if exists (select 1 from pg_roles where rolname = 'anon') then
    for rec in
      select unnest(array['card_batches','seller_settings','comps_snapshots',
                          'listing_exports','listing_drafts','show_lookups']) as relname
    loop
      if has_table_privilege('anon', 'public.' || rec.relname, 'select') then
        problems := problems || format('anon must not be able to read public.%s', rec.relname);
      end if;
    end loop;
  end if;

  -- Policies only apply where row-level security is switched on. With it off
  -- the table is simply open, and every rule above becomes decoration.
  for rec in
    select unnest(array['cards','collector_profiles','scan_events',
                        'collection_snapshots','error_events','reports',
                        'collector_interests','collector_follows',
                        'card_likes','card_comments',
                        'card_batches','seller_settings','comps_snapshots',
                        'listing_exports','listing_drafts','show_lookups']) as relname
  loop
    if not exists (
      select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace
      where n.nspname = 'public' and c.relname = rec.relname and c.relrowsecurity
    ) then
      problems := problems || format('row-level security is off on public.%s', rec.relname);
    end if;
  end loop;

  if not exists (
    select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'storage' and c.relname = 'objects' and c.relrowsecurity
  ) then
    problems := problems || 'row-level security is off on storage.objects, so every card photo is readable';
  end if;

  if array_length(problems, 1) is not null then
    raise exception E'setup.sql did not fully apply:\n  %\n\nThis usually means something of the same name already exists with a different shape. Inspect it, rename or drop it, then run this again.',
      array_to_string(problems, E'\n  ');
  end if;

  raise notice 'setup.sql verified: schema in place and the public view exposes nothing private.';
end $$;
