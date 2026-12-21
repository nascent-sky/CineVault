begin;

create table public.profiles (
  user_id uuid primary key default auth.uid() references auth.users(id) on delete cascade,
  username text not null unique check (username ~ '^[a-z0-9_]{3,24}$'),
  display_name text not null check (char_length(btrim(display_name)) between 1 and 60),
  avatar text not null default 'film' check (avatar in ('film','ticket','star','camera','popcorn','moon')),
  biography text not null default '' check (char_length(biography) <= 320),
  members_visible boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  revision bigint not null default 1
);

create table public.viewing_library (
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  media_type text not null check (media_type in ('movie','tv')),
  tmdb_id integer not null check (tmdb_id > 0),
  status text not null check (status in ('unmarked','planToWatch','watched','likedIt','lovedIt')),
  -- Remaining v1 title metadata, including personal rating, notes and review.
  details jsonb not null default '{}' check (jsonb_typeof(details) = 'object'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  revision bigint not null,
  primary key (user_id, media_type, tmdb_id)
);

create index viewing_library_changes on public.viewing_library (user_id, revision);

-- Serialize changes per owner before assigning a cursor so a later commit
-- cannot become visible behind a previously returned cursor.
create sequence public.cinevault_revision;
revoke all on sequence public.cinevault_revision from public, anon, authenticated;
create function public.cinevault_stamp() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(new.user_id::text, 0));
  new.revision := pg_catalog.nextval('public.cinevault_revision');
  new.updated_at := pg_catalog.clock_timestamp();
  if tg_op = 'INSERT' then
    new.created_at := new.updated_at;
  end if;
  return new;
end;
$$;
revoke execute on function public.cinevault_stamp() from public, anon, authenticated;

create trigger stamp_profile before insert or update on public.profiles
for each row execute function public.cinevault_stamp();
create trigger stamp_title before insert or update on public.viewing_library
for each row execute function public.cinevault_stamp();

alter table public.profiles enable row level security;
alter table public.viewing_library enable row level security;
revoke all on public.profiles, public.viewing_library from public, anon, authenticated;
grant select, insert (user_id, username, display_name, avatar, biography, members_visible),
  update (username, display_name, avatar, biography, members_visible)
  on public.profiles to authenticated;
grant select, insert (user_id, media_type, tmdb_id, status, details),
  update (status, details, deleted_at) on public.viewing_library to authenticated;

create policy profile_read on public.profiles for select to authenticated
  using (user_id = (select auth.uid()) or members_visible);
create policy profile_insert on public.profiles for insert to authenticated
  with check (user_id = (select auth.uid()));
create policy profile_update on public.profiles for update to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

create policy library_owner on public.viewing_library for all to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
commit;
