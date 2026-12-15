-- Mentor Dads playbook (vetting SOPs) for the admin-only Team view. Applied Dec 15, 2026
-- (migration mentor_dads_playbook). The playbook text is kept in the database, not in the
-- page source, so the vetting steps, call script and red flags are only ever sent to admins.
-- One row. RLS on, no policies, no grants: reached only through the two functions below.
create table if not exists public.md_playbook (
  id smallint primary key default 1 check (id = 1),
  doc jsonb not null,
  choices jsonb not null default '{}'::jsonb,
  choices_by text,
  choices_at timestamptz,
  updated_at timestamptz not null default now()
);
alter table public.md_playbook enable row level security;
revoke all on public.md_playbook from anon, authenticated;

create or replace function public.md_admin_playbook()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare r public.md_playbook;
begin
  if not public.is_admin() then raise exception 'admins only' using errcode = '42501'; end if;
  select * into r from public.md_playbook where id = 1;
  if not found then return null; end if;
  return r.doc || jsonb_build_object('choices', r.choices, 'choices_by', r.choices_by, 'choices_at', r.choices_at);
end $$;

create or replace function public.md_admin_set_choice(p_key text, p_value text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare d jsonb; ok boolean;
begin
  if not public.is_admin() then raise exception 'admins only' using errcode = '42501'; end if;
  select doc into d from public.md_playbook where id = 1;
  if d is null then raise exception 'playbook missing'; end if;
  select exists (select 1 from jsonb_array_elements(d->'choices_def') c, jsonb_array_elements(c->'options') o
                 where c->>'key' = p_key and o->>0 = p_value) into ok;
  if not ok then raise exception 'bad choice'; end if;
  update public.md_playbook
     set choices = choices || jsonb_build_object(p_key, p_value),
         choices_by = (select coalesce(nullif(display_name,''),'Admin') from public.profiles where id = auth.uid()),
         choices_at = now()
   where id = 1;
  return public.md_admin_playbook();
end $$;

revoke all on function public.md_admin_playbook() from public, anon;
revoke all on function public.md_admin_set_choice(text, text) from public, anon;
grant execute on function public.md_admin_playbook() to authenticated;
grant execute on function public.md_admin_set_choice(text, text) to authenticated;

-- The playbook text itself is NOT in this repo, because the repo is public and the text holds the
-- vetting steps, call script and red flags. It is seeded straight into the database from the
-- private SOP doc ("Mentor Dads: vetting SOPs and protocols") with:
--   insert into public.md_playbook (id, doc, choices) values (1, <doc json>, <default choices>)
--   on conflict (id) do update set doc = excluded.doc, updated_at = now();
-- doc shape: {version, sections:[{id,title,html}], templates:{key:text}, choices_def:[{key,title,options:[[value,label,detail]]}]}
-- Re-seeding keeps the choices an admin already saved.
