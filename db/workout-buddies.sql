-- Workout Buddies: proposed schema. NOT APPLIED. Run only after Mike says yes.
-- Members-only: every table has RLS on; nothing is readable by anon.

create table public.buddy_profiles (
  user_id    uuid primary key references auth.users on delete cascade,
  first_name text not null check (char_length(first_name) between 1 and 30),
  last_initial text check (char_length(last_initial) <= 1),
  zone       smallint not null check (zone between 0 and 7),
  types      text[] not null default '{}',
  slots      text[] not null default '{}',   -- early, morning, lunch, after, night, weekend
  goal       smallint not null default 3 check (goal between 2 and 5),
  mode       text not null default 'either' check (mode in ('pair','crew','either')),
  line       text check (char_length(line) <= 80),
  kids       smallint check (kids between 0 and 12),
  paused_until date,
  pledged_public_at timestamptz not null,
  created_at timestamptz not null default now()
);

create table public.crews (
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(name) <= 40),
  zone smallint not null check (zone between 0 and 7),
  kind text not null default 'crew' check (kind in ('pair','crew')),
  goal smallint not null default 3 check (goal between 2 and 5),
  max_size smallint not null default 5 check (max_size between 2 and 5),
  created_by uuid references auth.users on delete set null,
  created_at timestamptz not null default now()
);

-- A buddy pair is a crew of kind 'pair' with max_size 2, so one code path serves both.
create table public.crew_members (
  crew_id uuid references public.crews on delete cascade,
  user_id uuid references auth.users on delete cascade,
  status  text not null default 'requested' check (status in ('requested','active','left')),
  joined_at timestamptz not null default now(),
  primary key (crew_id, user_id)
);

create table public.workouts (
  id uuid primary key default gen_random_uuid(),
  crew_id uuid not null references public.crews on delete cascade,
  starts_at timestamptz not null,
  what text not null check (char_length(what) <= 60),
  place text not null check (char_length(place) <= 80),   -- public place name, no street numbers (checked in app + trigger)
  note text check (char_length(note) <= 120),
  created_by uuid references auth.users on delete set null,
  created_at timestamptz not null default now()
);

create table public.checkins (
  user_id uuid references auth.users on delete cascade,
  day date not null,
  crew_id uuid references public.crews on delete cascade,
  what text check (char_length(what) <= 60),
  created_at timestamptz not null default now(),
  primary key (user_id, day)                               -- one check-in a day
);

create table public.hi5s (
  from_user uuid references auth.users on delete cascade,
  to_user uuid references auth.users on delete cascade,
  day date not null,
  primary key (from_user, to_user, day)
);

create table public.nudges (
  from_user uuid references auth.users on delete cascade,
  to_user uuid references auth.users on delete cascade,
  day date not null default current_date,
  sent_at timestamptz,
  primary key (from_user, to_user, day)                    -- one nudge a day per buddy
);

create table public.push_subscriptions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users on delete cascade,
  endpoint text not null unique,
  p256dh text not null,
  auth text not null,
  created_at timestamptz not null default now()
);

create table public.reminder_prefs (
  user_id uuid primary key references auth.users on delete cascade,
  push boolean not null default true,
  email boolean not null default false,
  night_before boolean not null default true,
  hour_before boolean not null default true,
  quiet_start time default '21:30',
  quiet_end time default '06:00'
);

create table public.blocks (
  user_id uuid references auth.users on delete cascade,
  blocked uuid references auth.users on delete cascade,
  created_at timestamptz not null default now(),
  primary key (user_id, blocked)
);

create table public.reports (
  id uuid primary key default gen_random_uuid(),
  reporter uuid references auth.users on delete set null,
  reported uuid references auth.users on delete cascade,
  crew_id uuid references public.crews on delete set null,
  reason text not null check (reason in ('no_show','rude','unsafe','spam','other')),
  note text check (char_length(note) <= 500),
  status text not null default 'open' check (status in ('open','reviewed','closed')),
  created_at timestamptz not null default now()
);

-- Helpers
create or replace function public.shares_crew(a uuid, b uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from crew_members m1 join crew_members m2 using (crew_id)
    where m1.user_id = a and m2.user_id = b and m1.status = 'active' and m2.status = 'active');
$$;

create or replace function public.is_blocked(a uuid, b uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from blocks where (user_id = a and blocked = b) or (user_id = b and blocked = a));
$$;

create or replace function public.in_crew(c uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from crew_members where crew_id = c and user_id = auth.uid() and status = 'active');
$$;

-- RLS
alter table public.buddy_profiles enable row level security;
alter table public.crews enable row level security;
alter table public.crew_members enable row level security;
alter table public.workouts enable row level security;
alter table public.checkins enable row level security;
alter table public.hi5s enable row level security;
alter table public.nudges enable row level security;
alter table public.push_subscriptions enable row level security;
alter table public.reminder_prefs enable row level security;
alter table public.blocks enable row level security;
alter table public.reports enable row level security;

-- Profiles: signed-in members see un-paused, un-blocked profiles; you edit only yours.
create policy bp_read on public.buddy_profiles for select to authenticated
  using (user_id = auth.uid() or ((paused_until is null or paused_until < current_date) and not public.is_blocked(auth.uid(), user_id)));
create policy bp_write on public.buddy_profiles for all to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());

create policy crews_read on public.crews for select to authenticated using (true);
create policy crews_insert on public.crews for insert to authenticated with check (created_by = auth.uid());

create policy cm_read on public.crew_members for select to authenticated using (user_id = auth.uid() or public.in_crew(crew_id));
create policy cm_self on public.crew_members for insert to authenticated with check (user_id = auth.uid() and status = 'requested');
create policy cm_leave on public.crew_members for update to authenticated using (user_id = auth.uid()) with check (status = 'left');
-- Accepting a request goes through an RPC (accept_member) that checks the caller is active in that crew and size < max_size.

create policy w_read on public.workouts for select to authenticated using (public.in_crew(crew_id));
create policy w_write on public.workouts for insert to authenticated with check (public.in_crew(crew_id) and created_by = auth.uid());

create policy ci_read on public.checkins for select to authenticated using (user_id = auth.uid() or public.shares_crew(auth.uid(), user_id));
create policy ci_write on public.checkins for insert to authenticated with check (user_id = auth.uid() and day between current_date - 1 and current_date);

create policy h_read on public.hi5s for select to authenticated using (auth.uid() in (from_user, to_user));
create policy h_write on public.hi5s for insert to authenticated with check (from_user = auth.uid() and public.shares_crew(auth.uid(), to_user));

create policy n_read on public.nudges for select to authenticated using (auth.uid() in (from_user, to_user));
create policy n_write on public.nudges for insert to authenticated with check (from_user = auth.uid() and public.shares_crew(auth.uid(), to_user) and day = current_date);

create policy ps_own on public.push_subscriptions for all to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());
create policy rp_own on public.reminder_prefs for all to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());
create policy b_own on public.blocks for all to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());

create policy r_insert on public.reports for insert to authenticated with check (reporter = auth.uid());
create policy r_admin on public.reports for select to authenticated
  using (exists (select 1 from public.profiles p where p.id = auth.uid() and p.is_admin));

-- Still to write before going live: match_dads() scoring RPC, accept_member() RPC,
-- block trigger that ends shared pair links, street-address check trigger on workouts.place,
-- and the scheduled sender (Edge Function + pg_cron) that reads workouts/nudges and sends web push.
