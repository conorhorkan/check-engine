-- Check Engine backend. Lives in a shared Supabase project, so every object is
-- prefixed ce_ and every table has RLS on with NO policies: only the edge
-- functions (service role) can read or write. The iPhone app never talks to
-- these tables directly.

-- One row per installed app. There is no sign-in: the app gets a random device
-- secret when it registers and sends it with every call. Only its hash is kept.
create table if not exists public.ce_devices (
  id               uuid primary key default gen_random_uuid(),
  secret_hash      text not null unique,
  username         text not null,                 -- Chess.com username, lower case
  username_missing boolean not null default false,-- Chess.com says the account is gone
  apns_token       text,                          -- null until notifications are allowed
  apns_env         text not null default 'production' check (apns_env in ('production','sandbox')),
  prefs            jsonb not null default '{}'::jsonb,
  bests            jsonb not null default '{}'::jsonb,   -- best rating seen per time class
  last_game_end    bigint,                        -- unix seconds of the newest game already handled
  archive_etag     text,
  archive_month    text,                          -- 'YYYY/MM' the etag belongs to
  last_checked_at  timestamptz,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now()
);
create index if not exists ce_devices_due on public.ce_devices (last_checked_at nulls first);

-- What the poller did for each device: sent, skipped and why. Kept 30 days.
create table if not exists public.ce_events (
  id         bigint generated always as identity primary key,
  device_id  uuid references public.ce_devices(id) on delete cascade,
  kind       text not null,          -- report | best | skip | error
  title      text,
  body       text,
  status     text not null,          -- sent | no_apns_key | no_token | muted | failed
  detail     jsonb,
  created_at timestamptz not null default now()
);
create index if not exists ce_events_device on public.ce_events (device_id, created_at desc);

-- Shared cache of Lichess masters + cloud-eval answers, keyed by position
-- (first four FEN fields). Every player's opening book reads from it, so a
-- position is fetched from Lichess once for everyone.
create table if not exists public.ce_book_cache (
  epd        text primary key,
  masters    jsonb,
  cloud_eval jsonb,
  fetched_at timestamptz not null default now()
);

-- Content pushed as data (benchmark table, opening notes, later whole courses),
-- so new content never needs a new app build.
create table if not exists public.ce_content (
  key        text primary key,
  version    int not null default 1,
  body       jsonb not null,
  updated_at timestamptz not null default now()
);

alter table public.ce_devices    enable row level security;
alter table public.ce_events     enable row level security;
alter table public.ce_book_cache enable row level security;
alter table public.ce_content    enable row level security;
revoke all on public.ce_devices, public.ce_events, public.ce_book_cache, public.ce_content from anon, authenticated;

-- The poller's shared secret lives in Vault; the function checks it through this.
create or replace function public.ce_secret_ok(p_secret text)
returns boolean language sql security definer set search_path = '' as $$
  select exists (select 1 from vault.decrypted_secrets
                 where name = 'ce_cron_secret' and decrypted_secret = p_secret and p_secret <> '');
$$;
revoke all on function public.ce_secret_ok(text) from public, anon, authenticated;
grant execute on function public.ce_secret_ok(text) to service_role;

-- Hand the poller the devices that are most overdue, and stamp them so two
-- overlapping runs never check the same player twice.
create or replace function public.ce_claim(p_limit int)
returns setof public.ce_devices language sql security definer set search_path = '' as $$
  update public.ce_devices d set last_checked_at = now()
  where d.id in (
    select id from public.ce_devices
    where not username_missing
      and (last_checked_at is null or last_checked_at < now() - interval '4 minutes')
    order by last_checked_at nulls first
    limit p_limit
    for update skip locked)
  returning d.*;
$$;
revoke all on function public.ce_claim(int) from public, anon, authenticated;
grant execute on function public.ce_claim(int) to service_role;
