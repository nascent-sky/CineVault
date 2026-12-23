begin;

-- One feed position per person and typed title. Do not publish historical
-- libraries on upgrade or use a private diary date as a social timestamp.
create table public.community_activity (
  user_id uuid not null,
  media_type text not null,
  tmdb_id integer not null,
  reacted_at timestamptz not null,
  primary key (user_id,media_type,tmdb_id),
  foreign key (user_id,media_type,tmdb_id)
    references public.viewing_library(user_id,media_type,tmdb_id) on delete cascade
);
create index community_recent on public.community_activity(user_id,reacted_at desc);
create index community_reactions on public.community_titles(user_id,media_type,tmdb_id)
  where status in ('likedIt','lovedIt');

alter table public.community_activity enable row level security;
revoke all on public.community_activity from public, anon, authenticated;
grant select on public.community_activity to authenticated;
create policy activity_of_followed on public.community_activity for select to authenticated
  using (user_id in (
    select f.target from public.community_follows f
    join public.profiles p on p.user_id=f.target
    where f.follower=(select auth.uid()) and p.library_visible
  ));

create function public.record_community_activity() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if tg_op='UPDATE' and new.status=old.status
      and new.deleted_at is not distinct from old.deleted_at then
    return null;
  end if;
  if new.deleted_at is null and new.status in ('watched','likedIt','lovedIt')
      and new.details->>'guestImport' is distinct from 'true'
      and exists(select from public.profiles where user_id=new.user_id and library_visible) then
    insert into public.community_activity values(new.user_id,new.media_type,new.tmdb_id,new.updated_at)
      on conflict (user_id,media_type,tmdb_id) do update set reacted_at=excluded.reacted_at;
  else
    delete from public.community_activity
      where user_id=new.user_id and media_type=new.media_type and tmdb_id=new.tmdb_id;
  end if;
  return null;
end;
$$;
revoke execute on function public.record_community_activity() from public, anon, authenticated;
create trigger record_activity after insert or update on public.viewing_library
  for each row execute function public.record_community_activity();

-- The caller cannot substitute another person's following graph or use the
-- exclusions to learn what another user has watched.
create function public.community_feed(start_at integer, batch integer, kind text default null)
returns table (username text, display_name text, reacted_at timestamptz, media_type text,
  tmdb_id integer, title text, poster text, release_year integer, status text)
language sql stable security invoker set search_path = '' as $$
  select p.username,p.display_name,a.reacted_at,t.media_type,t.tmdb_id,t.title,
    t.poster,t.release_year,t.status
  from public.community_activity a
  join public.community_titles t using(user_id,media_type,tmdb_id)
  join public.profiles p on p.user_id=a.user_id
  where a.reacted_at >= now()-interval '90 days' and (kind is null or t.media_type=kind)
  order by a.reacted_at desc,a.user_id,t.media_type,t.tmdb_id
  offset greatest(start_at,0) limit least(greatest(batch,1),51)
$$;

create function public.community_picks(start_at integer, batch integer, kind text default null)
returns table (username text, display_name text, media_type text, tmdb_id integer,
  title text, poster text, release_year integer, likes bigint, loves bigint)
language sql stable security invoker set search_path = '' as $$
  with votes as (
    select t.media_type,t.tmdb_id,
      (array_agg(f.target order by (t.status='lovedIt') desc,f.target))[1] as supporter,
      count(*) filter(where t.status='likedIt') as likes,
      count(*) filter(where t.status='lovedIt') as loves
    from public.community_follows f
    join public.community_titles t on f.target=t.user_id
    where f.follower=(select auth.uid()) and t.status in ('likedIt','lovedIt')
      and (kind is null or t.media_type=kind)
      and not exists (select from public.community_titles mine
        where mine.user_id=(select auth.uid()) and mine.status in ('watched','likedIt','lovedIt')
          and mine.media_type=t.media_type and mine.tmdb_id=t.tmdb_id)
    group by t.media_type,t.tmdb_id
    order by count(*) desc,count(*) filter(where t.status='lovedIt') desc,t.media_type,t.tmdb_id
    offset greatest(start_at,0) limit least(greatest(batch,1),51)
  )
  select p.username,p.display_name,v.media_type,v.tmdb_id,t.title,t.poster,t.release_year,v.likes,v.loves
  from votes v join public.profiles p on p.user_id=v.supporter
  join public.community_titles t on t.user_id=v.supporter
    and (t.media_type,t.tmdb_id)=(v.media_type,v.tmdb_id)
  order by v.likes+v.loves desc,v.loves desc,v.media_type,v.tmdb_id
$$;

-- The viewer can compare their own library (even when private) to a
-- visible profile. Never return a one-sided result for an inaccessible user.
create function public.community_compare(handle text, shelf text, start_at integer,
  batch integer, kind text default null)
returns jsonb language sql stable security invoker set search_path = '' as $$
  with other as (
    select user_id from public.profiles
    where username=handle and library_visible and user_id<>(select auth.uid())
  ), pairs as (
    select t.media_type,t.tmdb_id,min(t.title) title,min(t.poster) poster,min(t.release_year) release_year,
      max(t.status) filter(where t.user_id=(select auth.uid())) as mine,
      max(t.status) filter(where t.user_id=o.user_id) as theirs
    from other o join public.community_titles t on t.user_id in ((select auth.uid()),o.user_id)
    where t.status in ('watched','likedIt','lovedIt') and (kind is null or t.media_type=kind)
    group by t.media_type,t.tmdb_id
  ), totals as (
    select count(*) as watched,
      count(*) filter(where mine is not null and theirs is not null) as shared,
      count(*) filter(where mine<>'watched' and theirs<>'watched') as favorites,
      count(*) filter(where mine<>'watched' or theirs<>'watched') as favorites_union,
      count(*) filter(where mine is null) as theirs_only,
      count(*) filter(where theirs is null) as mine_only
    from pairs
  ), page as (
    select * from pairs where case shelf
      when 'shared' then mine is not null and theirs is not null
      when 'favorites' then mine<>'watched' and theirs<>'watched'
      when 'mine' then theirs is null
      when 'theirs' then mine is null
      else false end
    order by title,media_type,tmdb_id
    offset greatest(start_at,0) limit least(greatest(batch,1),51)
  )
  select jsonb_build_object('summary',to_jsonb(totals),'titles',
    coalesce((select jsonb_agg(page order by title,media_type,tmdb_id) from page),'[]'::jsonb))
  from totals where exists(select from other)
$$;

revoke execute on function public.community_feed(integer,integer,text),
  public.community_picks(integer,integer,text),
  public.community_compare(text,text,integer,integer,text) from public,anon;
grant execute on function public.community_feed(integer,integer,text),
  public.community_picks(integer,integer,text),
  public.community_compare(text,text,integer,integer,text) to authenticated;
commit;
