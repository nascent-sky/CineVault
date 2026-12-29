begin;

-- Keep the moderation queue and authorization outside the exposed API schema.
create schema cinevault_private;
revoke all on schema cinevault_private from public, anon, authenticated;
create table cinevault_private.moderators (
  user_id uuid primary key references auth.users(id) on delete cascade
);
create table cinevault_private.blocks (
  blocker uuid references auth.users(id) on delete cascade,
  target uuid references auth.users(id) on delete cascade,
  handle text not null,
  primary key(blocker,target), check (blocker <> target)
);
create index blocks_target on cinevault_private.blocks(target,blocker);
create table cinevault_private.restrictions (
  user_id uuid primary key references auth.users(id) on delete cascade
);
create table cinevault_private.reports (
  id bigint generated always as identity primary key,
  reporter uuid not null references auth.users(id) on delete cascade,
  target uuid not null references auth.users(id) on delete cascade,
  handle text not null, evidence text not null,
  reason text not null check (length(trim(reason)) between 1 and 500),
  created_at timestamptz not null default now(),
  decision text check (decision in ('dismiss','restrict','restore')),
  reviewed_at timestamptz,
  reviewer uuid references auth.users(id) on delete set null,
  check(reporter <> target)
);
create index reports_pending on cinevault_private.reports(id) where decision is null;
create index reports_target on cinevault_private.reports(target);
create index reports_reporter on cinevault_private.reports(reporter);
revoke all on all tables in schema cinevault_private from public,anon,authenticated;

-- Tokens can outlive a deleted user. Only check the caller's identity.
create function public.cinevault_account_active() returns boolean
language sql stable security definer set search_path = '' as $$
  select exists(select from auth.users where id=auth.uid())
$$;

-- Require the current password session, not an email recovery or refresh alone.
-- The supplied ID is a guard against a session switch, never a deletion target.
create function public.delete_my_account(expected_owner uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  claims jsonb := current_setting('request.jwt.claims',true)::jsonb;
begin
  if me is null or me is distinct from expected_owner
    or not exists(select from auth.sessions s where s.user_id=me
      and s.id=(claims->>'session_id')::uuid)
    or not exists(select from jsonb_array_elements(claims->'amr') a
      where a->>'method'='password'
        and (a->>'timestamp')::bigint >= extract(epoch from now())-300)
  then raise insufficient_privilege; end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(me::text,0));
  delete from auth.users where id=me;
  if not found then raise insufficient_privilege; end if;
end;
$$;

-- Apply the same visibility predicate to guests, follows, directory, profiles,
-- shelves, comparisons and both social queries via the profile RLS policies.
create function cinevault_private.visible(subject uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select subject=auth.uid() or (
    (auth.uid() is null or public.cinevault_account_active())
    and not exists(select from cinevault_private.restrictions where user_id=subject)
    and not exists(select from cinevault_private.blocks
      where (blocker,target) in ((auth.uid(),subject),(subject,auth.uid())))
  )
$$;
revoke all on function cinevault_private.visible(uuid) from public;
grant execute on function cinevault_private.visible(uuid) to authenticated,anon;
create policy community_access on public.profiles as restrictive for select
  to anon,authenticated using (cinevault_private.visible(user_id));

alter table public.profiles add column activity_visible boolean not null default false;
grant insert(activity_visible),update(activity_visible) on public.profiles to authenticated;

-- New activity sharing requires an explicit opt-in. Never publish reactions
-- made while opted out, including after the setting is re-enabled.
-- Preserve the audience of profiles already sharing their shelves and feed.
update public.profiles set activity_visible=true where library_visible;
create function cinevault_private.privacy() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if not new.library_visible or not new.members_visible then new.activity_visible:=false; end if;
  if tg_op='UPDATE' and not new.activity_visible and old.activity_visible then
    delete from public.community_activity where user_id=new.user_id;
  end if;
  return new;
end;
$$;
-- The existing stamp trigger takes the per-account lock first.
create trigger update_privacy before insert or update on public.profiles
  for each row execute function cinevault_private.privacy();
create policy activity_consent on public.community_activity as restrictive
  for select to authenticated using (user_id in (
    select user_id from public.profiles where activity_visible and library_visible
  ));

create or replace function public.record_community_activity() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if tg_op='UPDATE' and new.status=old.status
      and new.deleted_at is not distinct from old.deleted_at then
    return null;
  end if;
  if new.deleted_at is null and new.status in ('watched','likedIt','lovedIt')
      and new.details->>'guestImport' is distinct from 'true'
      and exists(select from public.profiles where user_id=new.user_id and library_visible and activity_visible) then
    insert into public.community_activity values(new.user_id,new.media_type,new.tmdb_id,new.updated_at)
      on conflict (user_id,media_type,tmdb_id) do update set reacted_at=excluded.reacted_at;
  else
    delete from public.community_activity
      where user_id=new.user_id and media_type=new.media_type and tmdb_id=new.tmdb_id;
  end if;
  return null;
end;
$$;

create or replace function public.community_picks(start_at integer, batch integer, kind text default null)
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
    join public.profiles pref on pref.user_id=f.target and pref.activity_visible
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


create function public.community_block(subject uuid, blocked boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare me uuid := auth.uid();
begin
  if me is null or subject=me or blocked is null then raise insufficient_privilege; end if;
  if blocked then
    insert into cinevault_private.blocks(blocker,target,handle)
      select me,p.user_id,p.username from public.profiles p
      where p.user_id=subject and p.members_visible and cinevault_private.visible(subject)
      on conflict do nothing;
    if not found then raise insufficient_privilege; end if;
    delete from public.community_follows
      where (follower,target) in ((me,subject),(subject,me));
  else
    delete from cinevault_private.blocks where blocker=me and target=subject;
  end if;
end;
$$;
create function public.community_blocked() returns table(target uuid,handle text)
language sql stable security definer set search_path = '' as $$
  select b.target,b.handle from cinevault_private.blocks b
    where b.blocker=auth.uid() order by b.handle
$$;

-- Capture only the profile or specific shared shelf entry the reporter saw.
create function public.community_report(subject uuid, reason text,
  kind text default null, title_id integer default null) returns void
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  person public.profiles;
  snippet text;
begin
  select * into person from public.profiles where user_id=subject
    and members_visible and cinevault_private.visible(subject);
  if not found or me is null or me=subject then raise insufficient_privilege; end if;
  if kind is null and title_id is null then
    snippet:=concat_ws(' · ', 'Profile',person.display_name,person.biography);
  elsif person.library_visible then
    select concat_ws(' · ',t.media_type,t.title,t.status) into snippet
      from public.community_titles t where t.user_id=subject
      and t.media_type=kind and t.tmdb_id=title_id;
  end if;
  if snippet is null then raise insufficient_privilege; end if;
  insert into cinevault_private.reports(reporter,target,handle,evidence,reason)
    values(me,subject,person.username,snippet,trim(reason));
end;
$$;

create function public.community_moderator() returns boolean
language sql stable security definer set search_path = '' as $$
  select exists(select from cinevault_private.moderators where user_id=auth.uid())
$$;
create function public.community_reports() returns table(
  id bigint,handle text,evidence text,reason text,created_at timestamptz,restricted boolean)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.community_moderator() then raise insufficient_privilege; end if;
  return query select r.id,r.handle,r.evidence,r.reason,r.created_at,r.decision is not null
    from cinevault_private.reports r left join cinevault_private.restrictions s on s.user_id=r.target
    where r.target<>auth.uid() and r.reporter<>auth.uid() and
      (r.decision is null or (r.decision='restrict' and s.user_id is not null))
    order by r.decision nulls first,r.id limit 50;
end;
$$;
create function public.community_review(report_id bigint, action text) returns void
language plpgsql security definer set search_path = '' as $$
declare subject uuid;
begin
  if not public.community_moderator() then raise insufficient_privilege; end if;
  select target into subject from cinevault_private.reports
    where id=report_id and target<>auth.uid() and reporter<>auth.uid()
      and ((decision is null and action in ('dismiss','restrict'))
        or (decision='restrict' and action='restore')) for update;
  if not found then raise insufficient_privilege; end if;
  if action='restrict' then
    if exists(select from cinevault_private.restrictions where user_id=subject) then
      raise exception 'Already restricted';
    end if;
    insert into cinevault_private.restrictions values(subject);
    delete from public.community_follows where follower=subject or target=subject;
    delete from public.community_activity where user_id=subject;
  elsif action='restore' then
    delete from cinevault_private.restrictions where user_id=subject;
  end if;
  update cinevault_private.reports set decision=action,reviewed_at=now(),reviewer=auth.uid()
    where id=report_id;
end;
$$;

revoke all on function public.cinevault_account_active(),public.delete_my_account(uuid),
  public.community_block(uuid,boolean),public.community_blocked(),
  public.community_report(uuid,text,text,integer),public.community_moderator(),
  public.community_reports(),public.community_review(bigint,text) from public,anon,authenticated;
grant execute on function public.cinevault_account_active(),public.delete_my_account(uuid),
  public.community_block(uuid,boolean),public.community_blocked(),
  public.community_report(uuid,text,text,integer),public.community_moderator(),
  public.community_reports(),public.community_review(bigint,text) to authenticated;
commit;
