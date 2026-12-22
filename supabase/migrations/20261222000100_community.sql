begin;

-- An existing members-only profile never becomes public on upgrade.
alter table public.profiles
  add column public_visible boolean not null default false,
  add column library_visible boolean not null default false,
  add constraint profile_audience check (members_visible or not (public_visible or library_visible));
grant insert(public_visible, library_visible), update(public_visible, library_visible)
  on public.profiles to authenticated;
grant select(user_id, username, display_name, biography, avatar, public_visible,
  members_visible, library_visible) on public.profiles to anon;
create policy profile_public on public.profiles for select to anon using (public_visible);

-- Hosted projects may already have pg_trgm in the extensions schema.
set local search_path = public, extensions;
create extension if not exists pg_trgm;
create index community_username_search on public.profiles using gin(username gin_trgm_ops);
create index community_name_search on public.profiles using gin(display_name gin_trgm_ops);

create table public.community_follows (
  follower uuid not null default auth.uid() references public.profiles(user_id) on delete cascade,
  target uuid not null references public.profiles(user_id) on delete cascade,
  primary key (follower, target),
  check (follower <> target)
);
create index community_fans on public.community_follows(target, follower);
alter table public.community_follows enable row level security;
revoke all on public.community_follows from public, anon, authenticated;
grant select on public.community_follows to anon, authenticated;
grant insert(target), delete on public.community_follows to authenticated;
-- A visible edge requires two profiles visible to this reader.
create policy follow_read on public.community_follows for select to anon, authenticated
  using (exists (select from public.profiles p where p.user_id = follower)
     and exists (select from public.profiles p where p.user_id = target));
create policy follow_add on public.community_follows for insert to authenticated
  with check (follower = (select auth.uid())
    and exists (select from public.profiles p where p.user_id = target));
create policy follow_remove on public.community_follows for delete to authenticated
  using (follower = (select auth.uid()));

-- Never grant social readers any access to viewing_library or its JSON column.
create table public.community_titles (
  user_id uuid not null,
  media_type text not null,
  tmdb_id integer not null,
  status text not null,
  title text not null,
  poster text,
  release_year integer,
  primary key (user_id,media_type,tmdb_id),
  foreign key (user_id,media_type,tmdb_id)
    references public.viewing_library(user_id,media_type,tmdb_id) on delete cascade
);
create index community_shelf on public.community_titles(user_id,status,media_type);
create index community_title_order on public.community_titles(user_id,title,media_type,tmdb_id);
create index community_title_year on public.community_titles(user_id,release_year);
create index community_title_search on public.community_titles using gin(title gin_trgm_ops);
alter table public.community_titles enable row level security;
revoke all on public.community_titles from public,anon,authenticated;
grant select on public.community_titles to anon, authenticated;
create policy visible_titles on public.community_titles for select to anon,authenticated
  using (user_id = (select auth.uid()) or user_id in
    (select p.user_id from public.profiles p where p.library_visible));

-- The migration and ongoing trigger use the very same positive field list.
create function public.project_community_title(t public.viewing_library)
returns public.community_titles language sql immutable set search_path = '' as $$
  select t.user_id, t.media_type, t.tmdb_id, t.status,
    case when jsonb_typeof(t.details->'title') = 'string'
      then coalesce(nullif(left(t.details->>'title',512),''),'Untitled') else 'Untitled' end,
    case when t.details->>'poster' ~ '^/[A-Za-z0-9_-]+\.(jpg|png|webp)$'
      then t.details->>'poster' end,
    case when t.details->>'releaseYear' ~ '^[1-9][0-9]{3}$'
      then (t.details->>'releaseYear')::integer end
$$;
revoke execute on function public.project_community_title(public.viewing_library) from public,anon,authenticated;

create function public.refresh_community_title() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.deleted_at is not null or new.status = 'unmarked' then
    delete from public.community_titles
      where user_id = new.user_id and media_type = new.media_type and tmdb_id = new.tmdb_id;
  else
    insert into public.community_titles select * from public.project_community_title(new)
      on conflict (user_id,media_type,tmdb_id) do update
        set status=excluded.status, title=excluded.title,
            poster=excluded.poster, release_year=excluded.release_year;
  end if;
  return null;
end;
$$;
revoke execute on function public.refresh_community_title() from public,anon,authenticated;
create trigger sync_community_title after insert or update on public.viewing_library
  for each row execute function public.refresh_community_title();

insert into public.community_titles select projected.*
  from public.viewing_library t cross join lateral public.project_community_title(t) projected
  where t.deleted_at is null and t.status <> 'unmarked';

-- Invoker functions: all counts, connections and poster previews obey RLS.
create function public.community_people(
  term text default '', subject uuid default null, direction text default 'discover',
  start_at integer default 0, batch integer default 25)
returns table(user_id uuid, username text, display_name text, avatar text, posters text[])
language sql stable security invoker set search_path = '' as $$
  with query as (
    select '%' || replace(replace(replace(left(term,100),'\','\\'),'%','\%'),'_','\_') || '%' as pattern
  ), page as (
    select p.user_id,p.username,p.display_name,p.avatar
    from public.profiles p cross join query q
    where (term = '' or p.username ilike q.pattern or p.display_name ilike q.pattern)
      and case direction
        when 'discover' then p.members_visible
        when 'following' then exists(select from public.community_follows f
          where f.follower=subject and f.target=p.user_id)
        when 'followers' then exists(select from public.community_follows f
          where f.target=subject and f.follower=p.user_id)
        else false end
    order by p.username offset greatest(start_at,0) limit least(greatest(batch,1),51)
  )
  select p.*,array(select t.poster from public.community_titles t
    where t.user_id=p.user_id and t.poster is not null
    order by t.title,t.media_type,t.tmdb_id limit 3)
  from page p order by p.username
$$;

create function public.community_member(handle text)
returns jsonb language sql stable security invoker set search_path = '' as $$
  select jsonb_build_object(
    'user_id',p.user_id,'username',p.username,'display_name',p.display_name,
    'avatar',p.avatar,'biography',p.biography,'public_visible',p.public_visible,
    'members_visible',p.members_visible,'library_visible',p.library_visible,
    'followers',(select count(*) from public.community_follows where target=p.user_id),
    'following',(select count(*) from public.community_follows where follower=p.user_id),
    'followed',exists(select from public.community_follows where follower=auth.uid() and target=p.user_id),
    'movies',s.movies,'shows',s.shows,
    'posters',array(select t.poster from public.community_titles t
      where t.user_id=p.user_id and t.poster is not null
      order by t.title,t.media_type,t.tmdb_id limit 3))
  from public.profiles p
  cross join lateral (
    select count(*) filter (where media_type='movie') movies,
           count(*) filter (where media_type='tv') shows
    from public.community_titles t where t.user_id=p.user_id
      and t.status in ('watched','likedIt','lovedIt')
  ) s
  where p.username=lower(handle)
$$;
revoke execute on function public.community_people(text,uuid,text,integer,integer),
  public.community_member(text) from public;
grant execute on function public.community_people(text,uuid,text,integer,integer),
  public.community_member(text) to anon, authenticated;
commit;
