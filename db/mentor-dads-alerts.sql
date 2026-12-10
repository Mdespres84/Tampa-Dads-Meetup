-- Mentor Dads email alerts. Apply AFTER db/mentor-dads.sql, and only once the md-alert Edge Function
-- is deployed and its RESEND_API_KEY secret is set. Nothing here is applied yet.
--
-- What it does: when a dad asks for a mentor, applies to be one, or reports a match, a short alert is
-- queued. Every 5 minutes, if something is waiting, the database wakes the md-alert function, which
-- emails each site admin with a subject that starts "[Tampa Dads Meetup]" (that prefix is what the
-- Gmail filter files into the Tampa Dads Meetup folder). The email holds no phone, no email address and
-- no answers: only what kind of alert it is, a first name, and a link to the Team view.

create table public.md_alerts (
  id bigserial primary key,
  kind text not null check (kind in ('request', 'application', 'report')),
  user_id uuid references public.profiles(id) on delete set null,
  subject text not null,
  body text not null,
  created_at timestamptz not null default now(),
  taken_at timestamptz,
  sent_at timestamptz,
  tries smallint not null default 0
);
alter table public.md_alerts enable row level security;
revoke all on public.md_alerts from public, anon, authenticated;

create function public.md_alert_add(p_kind text, p_user uuid, p_line text) returns void
language plpgsql security definer set search_path = public as $$
declare who text := coalesce(split_part(public.md_name(p_user), ' ', 1), 'A member');
        subj text;
begin
  -- one alert per kind per member per hour, so a dad who edits and resubmits doesn't flood the inbox
  if exists (select 1 from public.md_alerts where kind = p_kind and user_id is not distinct from p_user
             and created_at > now() - interval '1 hour') then return; end if;
  subj := '[Tampa Dads Meetup] ' || case p_kind
    when 'request' then 'New mentor request'
    when 'application' then 'New mentor application'
    else 'A mentor match was reported' end;
  insert into public.md_alerts (kind, user_id, subject, body)
  values (p_kind, p_user, subj, who || ' ' || p_line || E'\n\nOpen the Team view: https://tampa-dads-meetup.tampadads.workers.dev/mentors/#admin');
end $$;

create function public.md_alert_on_request() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform public.md_alert_add('request', new.user_id, 'asked for a mentor. Pick a mentor for him in the Team view.');
  return new;
end $$;
create trigger md_requests_alert after insert on public.md_requests
  for each row execute function public.md_alert_on_request();

create function public.md_alert_on_apply() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.status = 'review' and (tg_op = 'INSERT' or old.status is distinct from 'review') then
    perform public.md_alert_add('application', new.user_id, 'applied to be a Mentor Dad. His 6-item checklist is waiting in the Team view.');
  end if;
  return new;
end $$;
create trigger md_applications_alert after insert or update of status on public.md_applications
  for each row execute function public.md_alert_on_apply();

create function public.md_alert_on_report() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform public.md_alert_add('report', new.reporter, 'reported a mentor match. The mentor is paused until you look at it in the Team view.');
  return new;
end $$;
create trigger md_reports_alert after insert on public.md_reports
  for each row execute function public.md_alert_on_report();

-- ---------- for the md-alert function only (service role) ----------
create function public.md_alert_config() returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('secret', (select decrypted_secret from vault.decrypted_secrets where name = 'md_alert_secret'))
$$;

-- hands out up to p_n waiting alerts with the admin addresses to send them to
create function public.md_alert_take(p_n int) returns jsonb language plpgsql security definer set search_path = public, auth as $$
declare ids bigint[]; out jsonb;
begin
  select array_agg(id) into ids from (
    select id from public.md_alerts where sent_at is null and tries < 3
      and (taken_at is null or taken_at < now() - interval '5 minutes')
    order by id limit greatest(1, least(p_n, 20)) for update skip locked) s;
  if ids is null then return jsonb_build_object('alerts', '[]'::jsonb, 'to', '[]'::jsonb); end if;
  update public.md_alerts set taken_at = now(), tries = tries + 1 where id = any(ids);
  select jsonb_agg(jsonb_build_object('id', id, 'subject', subject, 'body', body) order by id) into out
    from public.md_alerts where id = any(ids);
  return jsonb_build_object('alerts', out,
    'to', coalesce((select jsonb_agg(distinct u.email) from public.profiles p join auth.users u on u.id = p.id
                    where p.is_admin and u.email is not null), '[]'::jsonb));
end $$;

create function public.md_alert_done(p_ids jsonb) returns void language sql security definer set search_path = public as $$
  update public.md_alerts set sent_at = now()
  where id in (select (x)::bigint from jsonb_array_elements_text(coalesce(p_ids, '[]')) x)
$$;

-- runs every 5 minutes; wakes md-alert only when something is waiting
create function public.md_alert_tick() returns void language plpgsql security definer set search_path = public as $$
declare sec text;
begin
  delete from public.md_alerts where created_at < now() - interval '30 days';
  if exists (select 1 from public.md_alerts where sent_at is null and tries < 3
             and (taken_at is null or taken_at < now() - interval '5 minutes')) then
    select decrypted_secret into sec from vault.decrypted_secrets where name = 'md_alert_secret';
    if sec is not null then
      perform net.http_post(url := 'https://kurlodkqnhvldqtnrjmw.supabase.co/functions/v1/md-alert',
        headers := jsonb_build_object('Content-Type', 'application/json', 'x-md-secret', sec),
        body := '{}'::jsonb, timeout_milliseconds := 20000);
    end if;
  end if;
end $$;

do $$
declare f record;
begin
  for f in select p.oid::regprocedure sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname like 'md\_alert%' loop
    execute format('revoke all on function %s from public, anon, authenticated, service_role', f.sig);
  end loop;
end $$;
grant execute on function public.md_alert_config(), public.md_alert_take(int), public.md_alert_done(jsonb) to service_role;

-- shared secret between the database and md-alert; lives only in Supabase Vault
select vault.create_secret(encode(extensions.gen_random_bytes(32), 'hex'), 'md_alert_secret', 'Mentor Dads: tick to md-alert shared secret')
where not exists (select 1 from vault.secrets where name = 'md_alert_secret');

select cron.schedule('md-alert', '*/5 * * * *', 'select public.md_alert_tick()');
