-- Expedition site: one table of records, readable by everyone except DM-only collections.
create table if not exists public.records (
  collection text not null,
  id text not null,
  data jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now(),
  primary key (collection, id)
);
-- Accounts allowed to act as DM. Rows are added by hand, never from the site.
create table if not exists public.dms (user_id uuid primary key references auth.users(id) on delete cascade);

create or replace function public.is_dm() returns boolean
language sql stable security definer set search_path = '' as
$$ select exists (select 1 from public.dms where user_id = (select auth.uid())) $$;
revoke all on function public.is_dm() from public;
grant execute on function public.is_dm() to anon, authenticated;

alter table public.records enable row level security;
alter table public.dms enable row level security;   -- no policies: nobody reads it through the site
revoke all on public.dms, public.records from anon, authenticated;
grant select on public.records to anon, authenticated;
grant insert, update, delete on public.records to authenticated;

create policy "players read public records" on public.records for select to anon, authenticated
  using (collection in ('expedition','resources','groups','hexes','ledger','projects','reports','clocks','techs') or (select public.is_dm()));
create policy "dm adds" on public.records for insert to authenticated with check ((select public.is_dm()));
create policy "dm edits" on public.records for update to authenticated using ((select public.is_dm())) with check ((select public.is_dm()));
create policy "dm deletes" on public.records for delete to authenticated using ((select public.is_dm()));

alter publication supabase_realtime add table public.records;
