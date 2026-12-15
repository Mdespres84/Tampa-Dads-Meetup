-- Site alerts + member dashboard. NOT applied yet: it waits for Mike's yes.
-- Apply after db/mentor-dads.sql if Mentor Dads is live (it hooks into those tables when they exist;
-- run it again later if Mentor Dads goes live after it, every part is safe to re-run).
--
-- What it does:
--  1. Emails Mike when a new dad joins (once his email is confirmed) and when a dad asks for a mentor,
--     applies to be one, or reports a match. Subjects start "[Tampa Dads Meetup]" so one Gmail filter
--     files them all into a "Tampa Dads Meetup" folder.
--  2. The emails carry no names, emails or answers: only what happened, the member count, and a link.
--     So nothing about a member leaves Supabase for the email service.
--  3. Every 5 minutes pg_cron runs td_alert_tick(). It notices new members and, only when something
--     is waiting, wakes the td-alert Edge Function, which sends through Resend's free tier.
--  4. td_dashboard() feeds the admin-only /admin/ page. td_member_summary() is counts only, for the
--     daily membership summary.
--
-- Replaces db/mentor-dads-alerts.sql (on the mentor-dads-real branch). Don't apply both.

-- ---------- settings ----------
create table if not exists public.td_settings (
  key text primary key,
  value text not null
);
alter table public.td_settings enable row level security;
revoke all on public.td_settings from public, anon, authenticated;

-- only dads who join after this moment trigger a "new member" email
insert into public.td_settings (key, value) values ('member_alerts_since', now()::text)
on conflict (key) do nothing;
-- where alerts go. With Resend's free sandbox this must be the Resend account's own email.
-- If this row is missing, alerts go to every site admin's sign-in email.
-- insert into public.td_settings (key, value) values ('alert_to', 'you@example.com')
--   on conflict (key) do update set value = excluded.value;

-- ---------- outbox ----------
create table if not exists public.td_alerts (
  id bigserial primary key,
  kind text not null check (kind in ('member', 'mentor_request', 'mentor_application', 'mentor_report')),
  ref uuid,
  subject text not null,
  body text not null,
  created_at timestamptz not null default now(),
  taken_at timestamptz,
  sent_at timestamptz,
  tries smallint not null default 0
);
alter table public.td_alerts enable row level security;
revoke all on public.td_alerts from public, anon, authenticated;

-- members already announced (so each new dad is emailed about once)
create table if not exists public.td_member_seen (
  user_id uuid primary key,
  seen_at timestamptz not null default now()
);
alter table public.td_member_seen enable row level security;
revoke all on public.td_member_seen from public, anon, authenticated;

create or replace function public.td_site() returns text language sql immutable set search_path = '' as
$$ select 'https://tampa-dads-meetup.tampadads.workers.dev' $$;

create or replace function public.td_member_count() returns bigint language sql stable security definer
set search_path = public, auth as
$$ select count(*) from auth.users where email_confirmed_at is not null and deleted_at is null $$;

-- ---------- mentor alerts (hooked up only if Mentor Dads tables exist) ----------
create or replace function public.td_alert_add(p_kind text, p_ref uuid, p_subject text, p_body text) returns void
language plpgsql security definer set search_path = public as $$
begin
  -- one alert per kind per member per hour, so a resubmit doesn't flood the inbox
  if p_ref is not null and exists (select 1 from public.td_alerts where kind = p_kind and ref = p_ref
                                   and created_at > now() - interval '1 hour') then return; end if;
  insert into public.td_alerts (kind, ref, subject, body)
  values (p_kind, p_ref, '[Tampa Dads Meetup] ' || p_subject, p_body);
end $$;

create or replace function public.td_alert_on_mentor() returns trigger
language plpgsql security definer set search_path = public as $$
declare team text := E'\n\nOpen the Team view: ' || public.td_site() || '/mentors/#admin'
                  || E'\nSee all members: ' || public.td_site() || '/admin/';
begin
  if tg_table_name = 'md_requests' then
    perform public.td_alert_add('mentor_request', new.user_id, 'New mentor request',
      'A dad asked for a mentor. Pick a mentor for him in the Team view.' || team);
  elsif tg_table_name = 'md_applications' then
    if new.status = 'review' and (tg_op = 'INSERT' or old.status is distinct from 'review') then
      perform public.td_alert_add('mentor_application', new.user_id, 'New Mentor Dad application',
        'A dad applied to be a Mentor Dad. His 6-item checklist is waiting in the Team view.' || team);
    end if;
  elsif tg_table_name = 'md_reports' then
    perform public.td_alert_add('mentor_report', new.reporter, 'A mentor match was reported',
      'A dad reported a mentor match. The mentor is paused until you look at it in the Team view.' || team);
  end if;
  return new;
end $$;

do $$
begin
  if to_regclass('public.md_requests') is not null then
    drop trigger if exists td_md_requests_alert on public.md_requests;
    create trigger td_md_requests_alert after insert on public.md_requests
      for each row execute function public.td_alert_on_mentor();
  end if;
  if to_regclass('public.md_applications') is not null then
    drop trigger if exists td_md_applications_alert on public.md_applications;
    create trigger td_md_applications_alert after insert or update of status on public.md_applications
      for each row execute function public.td_alert_on_mentor();
  end if;
  if to_regclass('public.md_reports') is not null then
    drop trigger if exists td_md_reports_alert on public.md_reports;
    create trigger td_md_reports_alert after insert on public.md_reports
      for each row execute function public.td_alert_on_mentor();
  end if;
end $$;

-- ---------- new members ----------
-- Finds dads who confirmed their email since the last look and queues ONE email for the batch.
create or replace function public.td_alert_new_members() returns int
language plpgsql security definer set search_path = public, auth as $$
declare n int; total bigint;
        since timestamptz := coalesce((select value::timestamptz from public.td_settings where key = 'member_alerts_since'), now());
begin
  with fresh as (
    insert into public.td_member_seen (user_id)
    select u.id from auth.users u
    where u.email_confirmed_at is not null and u.deleted_at is null and u.created_at >= since
      and not exists (select 1 from public.td_member_seen s where s.user_id = u.id)
    on conflict do nothing
    returning user_id)
  select count(*) into n from fresh;
  if n > 0 then
    total := public.td_member_count();
    insert into public.td_alerts (kind, subject, body) values ('member',
      '[Tampa Dads Meetup] ' || case when n = 1 then 'New member joined' else n || ' new members joined' end,
      case when n = 1 then 'A new dad just joined Tampa Dads Meetup.' else n || ' new dads just joined Tampa Dads Meetup.' end
      || ' You now have ' || total || ' member' || case when total = 1 then '' else 's' end || '.'
      || E'\n\nSee who joined on your dashboard: ' || public.td_site() || '/admin/');
  end if;
  return n;
end $$;

-- ---------- for the td-alert function only (service role) ----------
create or replace function public.td_alert_config() returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('secret', (select decrypted_secret from vault.decrypted_secrets where name = 'td_alert_secret'))
$$;

-- hands out up to p_n waiting alerts with the address(es) to send them to
create or replace function public.td_alert_take(p_n int) returns jsonb language plpgsql security definer set search_path = public, auth as $$
declare ids bigint[]; out jsonb; dest jsonb;
begin
  select array_agg(id) into ids from (
    select id from public.td_alerts where sent_at is null and tries < 3
      and (taken_at is null or taken_at < now() - interval '5 minutes')
    order by id limit greatest(1, least(p_n, 20)) for update skip locked) s;
  if ids is null then return jsonb_build_object('alerts', '[]'::jsonb, 'to', '[]'::jsonb); end if;
  update public.td_alerts set taken_at = now(), tries = tries + 1 where id = any(ids);
  select jsonb_agg(jsonb_build_object('id', id, 'subject', subject, 'body', body) order by id) into out
    from public.td_alerts where id = any(ids);
  select case when value <> '' then jsonb_build_array(value) end into dest from public.td_settings where key = 'alert_to';
  if dest is null then
    select coalesce(jsonb_agg(distinct u.email), '[]'::jsonb) into dest
      from public.profiles p join auth.users u on u.id = p.id where p.is_admin and u.email is not null;
  end if;
  return jsonb_build_object('alerts', out, 'to', dest);
end $$;

create or replace function public.td_alert_done(p_ids jsonb) returns void language sql security definer set search_path = public as $$
  update public.td_alerts set sent_at = now()
  where id in (select (x)::bigint from jsonb_array_elements_text(coalesce(p_ids, '[]')) x)
$$;

-- runs every 5 minutes; wakes td-alert only when something is waiting
create or replace function public.td_alert_tick() returns void language plpgsql security definer set search_path = public as $$
declare sec text;
begin
  delete from public.td_alerts where created_at < now() - interval '30 days';
  perform public.td_alert_new_members();
  if exists (select 1 from public.td_alerts where sent_at is null and tries < 3
             and (taken_at is null or taken_at < now() - interval '5 minutes')) then
    select decrypted_secret into sec from vault.decrypted_secrets where name = 'td_alert_secret';
    if sec is not null then
      perform net.http_post(url := 'https://kurlodkqnhvldqtnrjmw.supabase.co/functions/v1/td-alert',
        headers := jsonb_build_object('Content-Type', 'application/json', 'x-td-secret', sec),
        body := '{}'::jsonb, timeout_milliseconds := 20000);
    end if;
  end if;
end $$;

-- ---------- dashboard data ----------
-- Counts only, no names or emails. For the daily membership summary.
create or replace function public.td_member_summary() returns jsonb
language plpgsql stable security definer set search_path = public, auth as $$
declare et timestamptz := date_trunc('day', now() at time zone 'America/New_York') at time zone 'America/New_York';
        r jsonb; m jsonb := null;
begin
  select jsonb_build_object(
    'as_of', to_char(now() at time zone 'America/New_York', 'Mon DD, YYYY HH12:MI AM') || ' ET',
    'members', count(*) filter (where email_confirmed_at is not null),
    'joined_today', count(*) filter (where email_confirmed_at is not null and created_at >= et),
    'joined_last_24h', count(*) filter (where email_confirmed_at is not null and created_at >= now() - interval '24 hours'),
    'joined_last_7d', count(*) filter (where email_confirmed_at is not null and created_at >= now() - interval '7 days'),
    'joined_last_30d', count(*) filter (where email_confirmed_at is not null and created_at >= now() - interval '30 days'),
    'waiting_to_confirm', count(*) filter (where email_confirmed_at is null))
  into r from auth.users where deleted_at is null;
  r := r || jsonb_build_object(
    'workout_buddies', (select count(*) from public.wb_profiles),
    'upcoming_meetups', (select count(*) from public.events where date >= (now() at time zone 'America/New_York')::date),
    'rsvps_total', (select count(*) from public.rsvps));
  if to_regclass('public.md_requests') is not null then
    execute $q$ select jsonb_build_object(
      'open_requests', (select count(*) from public.md_requests where status = 'open'),
      'requests_total', (select count(*) from public.md_requests),
      'requests_last_7d', (select count(*) from public.md_requests where created_at >= now() - interval '7 days'),
      'applications_waiting', (select count(*) from public.md_applications where status = 'review'),
      'mentors_approved', (select count(*) from public.md_mentors where stage in ('starter','full')),
      'active_matches', (select count(*) from public.md_matches where status = 'active'),
      'open_reports', (select count(*) from public.md_reports where resolved_at is null)) $q$ into m;
  end if;
  return r || jsonb_build_object('mentors', m);
end $$;

-- Everything the /admin/ page shows. Site admins only.
create or replace function public.td_dashboard() returns jsonb
language plpgsql stable security definer set search_path = public, auth as $$
declare days jsonb; newest jsonb;
begin
  if auth.uid() is null or not exists (select 1 from public.profiles where id = auth.uid() and is_admin) then
    raise exception 'admins only' using errcode = '42501';
  end if;
  select jsonb_agg(jsonb_build_object('day', d::date, 'n', coalesce(c.n, 0)) order by d) into days
  from generate_series((now() at time zone 'America/New_York')::date - 29, (now() at time zone 'America/New_York')::date, interval '1 day') d
  left join (select (created_at at time zone 'America/New_York')::date dd, count(*) n from auth.users
             where email_confirmed_at is not null and deleted_at is null group by 1) c on c.dd = d::date;
  select coalesce(jsonb_agg(jsonb_build_object('name', p.display_name, 'joined', u.created_at,
           'buddy', exists (select 1 from public.wb_profiles w where w.user_id = u.id),
           'confirmed', u.email_confirmed_at is not null) order by u.created_at desc), '[]'::jsonb) into newest
  from (select * from auth.users where deleted_at is null order by created_at desc limit 25) u
  left join public.profiles p on p.id = u.id;
  return public.td_member_summary() || jsonb_build_object('by_day', days, 'newest', newest);
end $$;

-- ---------- privileges ----------
do $$
declare f record;
begin
  for f in select p.oid::regprocedure sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname like 'td\_%' loop
    execute format('revoke all on function %s from public, anon, authenticated, service_role', f.sig);
  end loop;
end $$;
grant execute on function public.td_alert_config(), public.td_alert_take(int), public.td_alert_done(jsonb),
  public.td_member_summary() to service_role;
grant execute on function public.td_dashboard() to authenticated;

-- shared secret between the database and td-alert; lives only in Supabase Vault
select vault.create_secret(encode(extensions.gen_random_bytes(32), 'hex'), 'td_alert_secret', 'Site alerts: tick to td-alert shared secret')
where not exists (select 1 from vault.secrets where name = 'td_alert_secret');

select cron.unschedule('td-alert') where exists (select 1 from cron.job where jobname = 'td-alert');
select cron.schedule('td-alert', '*/5 * * * *', 'select public.td_alert_tick()');
