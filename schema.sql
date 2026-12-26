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
  using (collection in ('expedition','resources','groups','hexes','ledger','projects','reports','clocks','techs','jobs','explorators','npcs','npcnotes') or (select public.is_dm()));
create policy "dm adds" on public.records for insert to authenticated with check ((select public.is_dm()));
create policy "dm edits" on public.records for update to authenticated using ((select public.is_dm())) with check ((select public.is_dm()));
create policy "dm deletes" on public.records for delete to authenticated using ((select public.is_dm()));

alter publication supabase_realtime add table public.records;

-- Lets players file a report with their group's code. Codes live in records under 'codes',
-- which the read policy above keeps to the DM.
create or replace function public.submit_report(p_code text, p_title text, p_body text, p_author text default '', p_lead boolean default false)
returns void language plpgsql security definer set search_path = '' as $$
declare v_group text; v_day numeric; v_code text := regexp_replace(upper(coalesce(p_code, '')), '[^A-Z0-9]', '', 'g');
begin
  if length(v_code) < 8 then raise exception 'bad_code'; end if;
  select c.id into v_group from public.records c
    join public.records g on g.collection = 'groups' and g.id = c.id
    where c.collection = 'codes' and regexp_replace(upper(c.data->>'code'), '[^A-Z0-9]', '', 'g') = v_code limit 1;
  if v_group is null then raise exception 'bad_code'; end if;
  if length(trim(coalesce(p_title, ''))) = 0 or length(trim(coalesce(p_body, ''))) = 0 then raise exception 'empty'; end if;
  if length(p_title) > 300 or length(p_body) > 20000 or length(coalesce(p_author, '')) > 300 then raise exception 'too_long'; end if;
  perform pg_advisory_xact_lock(hashtext('report:' || v_group));
  if (select count(*) from public.records where collection = 'reports' and data->>'via' = 'code' and data->>'by' = v_group
      and (data->>'at')::numeric > extract(epoch from now()) * 1000 - 600000) >= 10 then raise exception 'too_many'; end if;
  select 1 + coalesce(sum((data->>'days')::numeric), 0) into v_day from public.records where collection = 'ledger';
  insert into public.records (collection, id, data) values ('reports', gen_random_uuid()::text, jsonb_build_object(
    'at', floor(extract(epoch from now()) * 1000), 'day', v_day, 'by', v_group, 'via', 'code',
    'title', trim(p_title), 'body', trim(p_body), 'author', trim(coalesce(p_author, '')), 'lead', coalesce(p_lead, false)));
end $$;
revoke all on function public.submit_report(text, text, text, text, boolean) from public;
grant execute on function public.submit_report(text, text, text, text, boolean) to anon, authenticated;

-- Lets players add an NPC, or add what they know about one, with their group's code.
create or replace function public.submit_npc(p_code text, p_text text, p_npc text default '', p_name text default '', p_who text default '', p_place text default '', p_mood text default '', p_author text default '')
returns void language plpgsql security definer set search_path = '' as $$
declare v_group text; v_day numeric; v_npc text := coalesce(p_npc, ''); v_at numeric := floor(extract(epoch from clock_timestamp()) * 1000);
  v_code text := regexp_replace(upper(coalesce(p_code, '')), '[^A-Z0-9]', '', 'g');
begin
  if length(v_code) < 8 then raise exception 'bad_code'; end if;
  select c.id into v_group from public.records c
    join public.records g on g.collection = 'groups' and g.id = c.id
    where c.collection = 'codes' and regexp_replace(upper(c.data->>'code'), '[^A-Z0-9]', '', 'g') = v_code limit 1;
  if v_group is null then raise exception 'bad_code'; end if;
  if length(trim(coalesce(p_text, ''))) = 0 or (v_npc = '' and length(trim(coalesce(p_name, ''))) = 0) then raise exception 'empty'; end if;
  if length(p_text) > 20000 or greatest(length(p_name), length(p_who), length(p_place), length(p_author)) > 300 then raise exception 'too_long'; end if;
  if coalesce(p_mood, '') not in ('', 'unknown', 'friendly', 'wary', 'hostile', 'missing', 'dead') then raise exception 'bad_mood'; end if;
  perform pg_advisory_xact_lock(hashtext('npcs'));
  if (select count(*) from public.records where collection = 'npcnotes' and data->>'via' = 'code' and data->>'by' = v_group
      and (data->>'at')::numeric > v_at - 600000) >= 20 then raise exception 'too_many'; end if;
  select 1 + coalesce(sum((data->>'days')::numeric), 0) into v_day from public.records where collection = 'ledger';
  if v_npc = '' then
    if exists (select 1 from public.records where collection = 'npcs' and lower(trim(data->>'name')) = lower(trim(p_name))) then raise exception 'exists'; end if;
    v_npc := gen_random_uuid()::text;
    insert into public.records (collection, id, data) values ('npcs', v_npc, jsonb_build_object('at', v_at, 'day', v_day, 'by', v_group, 'via', 'code',
      'name', trim(p_name), 'who', trim(coalesce(p_who, '')), 'place', trim(coalesce(p_place, ''))));
  elsif not exists (select 1 from public.records where collection = 'npcs' and id = v_npc) then raise exception 'gone'; end if;
  insert into public.records (collection, id, data) values ('npcnotes', gen_random_uuid()::text, jsonb_build_object('at', v_at, 'day', v_day, 'by', v_group, 'via', 'code',
    'npc', v_npc, 'text', trim(p_text), 'mood', coalesce(p_mood, ''), 'author', trim(coalesce(p_author, ''))));
end $$;
revoke all on function public.submit_npc(text, text, text, text, text, text, text, text) from public;
grant execute on function public.submit_npc(text, text, text, text, text, text, text, text) to anon, authenticated;

-- Lets anyone plan the week's crews, one job at a time, until the DM locks the plan.
create or replace function public.set_crew(p_job text, p_n integer, p_s text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v jsonb;
begin
  if p_n is null or p_n < 0 or p_n > 200 or coalesce(p_s, '') not in ('careful', 'steady', 'push') then raise exception 'bad'; end if;
  if not exists (select 1 from public.records where collection = 'jobs' and id = p_job) then raise exception 'gone'; end if;
  insert into public.records (collection, id, data) values ('expedition', 'week', '{"jobs":{},"events":[]}') on conflict (collection, id) do nothing;
  select data into v from public.records where collection = 'expedition' and id = 'week' for update;
  if v->>'locked' = 'true' then raise exception 'locked'; end if;
  v := v || jsonb_build_object('jobs', coalesce(v->'jobs', '{}'::jsonb) || jsonb_build_object(p_job, jsonb_build_object('n', p_n, 's', p_s)));
  update public.records set data = v, updated_at = now() where collection = 'expedition' and id = 'week';
  return v;
end $$;
revoke all on function public.set_crew(text, integer, text) from public;
grant execute on function public.set_crew(text, integer, text) to anon, authenticated;

-- Anyone may choose which project the camp builds first, until the DM locks the plan
create or replace function public.set_focus(p_project text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v jsonb;
begin
  if p_project is null or not exists (select 1 from public.records where collection = 'projects' and id = p_project) then raise exception 'gone'; end if;
  insert into public.records (collection, id, data) values ('expedition', 'week', '{"jobs":{},"events":[]}') on conflict (collection, id) do nothing;
  select data into v from public.records where collection = 'expedition' and id = 'week' for update;
  if v->>'locked' = 'true' then raise exception 'locked'; end if;
  v := v || jsonb_build_object('focus', p_project);
  update public.records set data = v, updated_at = now() where collection = 'expedition' and id = 'week';
  return v;
end $$;
revoke all on function public.set_focus(text) from public;
grant execute on function public.set_focus(text) to anon, authenticated;
