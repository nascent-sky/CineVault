begin;

-- Private even when the owner shares viewing shelves. No Community projection.
create table public.personal_library (
  user_id uuid not null references auth.users(id) on delete cascade,
  record_key text not null check (record_key ~ '^(diary|list|member|favorite|season|episode):.+'),
  details jsonb not null check (jsonb_typeof(details) = 'object'),
  revision bigint not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  primary key (user_id, record_key)
);
create index personal_library_changes on public.personal_library (user_id, revision);
create trigger stamp_personal before insert or update on public.personal_library
for each row execute function public.cinevault_stamp();

alter table public.personal_library enable row level security;
revoke all on public.personal_library from public, anon, authenticated;
grant select, insert (user_id, record_key, details), update (details, deleted_at)
  on public.personal_library to authenticated;
create policy personal_owner on public.personal_library for all to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

-- One round trip and one Hive acknowledgement for a batch of episode marks
-- or list members. A stale revision rolls back the batch before rebasing.
create function public.sync_personal(owner_id uuid, changes jsonb)
returns setof public.personal_library language plpgsql security invoker
set search_path = '' as $$
declare
  item jsonb;
  saved public.personal_library;
begin
  if owner_id is distinct from auth.uid() or owner_id is null then
    raise insufficient_privilege;
  end if;
  if jsonb_array_length(changes) not between 1 and 50 then
    raise exception 'Invalid batch size';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(owner_id::text, 0));
  for item in select * from jsonb_array_elements(changes) loop
    if item->>'revision' is null then
      insert into public.personal_library (user_id, record_key, details)
        values (owner_id, item->>'record_key', item->'details')
        returning * into saved;
    else
      update public.personal_library
        set details = coalesce(nullif(item->'details', 'null'::jsonb), '{}'::jsonb),
            deleted_at = case when item->>'details' is null then now() end
        where user_id = owner_id and record_key = item->>'record_key'
          and revision = (item->>'revision')::bigint
        returning * into saved;
      if not found then
        raise sqlstate 'PT409' using message = 'Personal record changed';
      end if;
    end if;
    return next saved;
  end loop;
end;
$$;
revoke all on function public.sync_personal(uuid, jsonb) from public, anon, authenticated;
grant execute on function public.sync_personal(uuid, jsonb) to authenticated;
commit;
