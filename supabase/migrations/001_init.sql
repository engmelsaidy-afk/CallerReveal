-- CallerReveal: first database setup
-- Run once in Supabase: SQL Editor > New query > paste all > Run.
-- Also keep this file in GitHub at: supabase/migrations/001_init.sql

-- ---------- Users ----------
create table public.profiles (
  user_id          uuid primary key references auth.users on delete cascade,
  display_name     text not null,
  name_changed_at  timestamptz not null default now(),  -- for the 30-day change limit
  country          text not null default 'EG',
  trust_score      smallint not null default 50 check (trust_score between 0 and 100),
  bonus_searches   integer not null default 0,           -- rewards
  is_admin         boolean not null default false,
  created_at       timestamptz not null default now()
);

-- ---------- Businesses ----------
create table public.businesses (
  id               bigint generated always as identity primary key,
  name             text not null,
  category         text,
  verified_status  text not null default 'pending'
                   check (verified_status in ('pending','verified','rejected')),
  owner_user_id    uuid references auth.users on delete set null,
  documents_path   text,                                 -- private storage bucket
  created_at       timestamptz not null default now()
);

-- ---------- Phone numbers (lookup key = HMAC of the E.164 number) ----------
create table public.phone_numbers (
  id             bigint generated always as identity primary key,
  number_hash    text unique not null,
  country_code   text not null default 'EG',
  owner_type     text not null default 'unknown'
                 check (owner_type in ('person','business','unknown')),
  owner_user_id  uuid references auth.users on delete set null,
  business_id    bigint references public.businesses on delete set null,
  best_name      text,
  confidence     text not null default 'unconfirmed'
                 check (confidence in ('verified','owner_confirmed','owner','likely','unconfirmed')),
  spam_score     smallint not null default 0 check (spam_score between 0 and 100),
  spam_reason    text,
  removed        boolean not null default false,          -- owner asked to be removed
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now()
);

-- ---------- Names suggested for a number ----------
create table public.names (
  id            bigint generated always as identity primary key,
  number_id     bigint not null references public.phone_numbers on delete cascade,
  name          text not null,
  name_norm     text not null,                            -- normalised Arabic/English
  source        text not null
                check (source in ('owner','business','user_label','admin')),
  submitted_by  uuid references auth.users on delete set null,
  status        text not null default 'pending'
                check (status in ('pending','approved','hidden')),
  created_at    timestamptz not null default now(),
  unique (number_id, submitted_by)
);

-- ---------- Spam reports (one per user per number) ----------
create table public.spam_reports (
  id           bigint generated always as identity primary key,
  number_id    bigint not null references public.phone_numbers on delete cascade,
  reporter_id  uuid not null references auth.users on delete cascade,
  reason       text not null
               check (reason in ('sales','fraud','harassment','robocall','other','safe')),
  note         text,
  confirmed    boolean not null default false,            -- rewards only after confirmation
  created_at   timestamptz not null default now(),
  unique (number_id, reporter_id)
);

-- ---------- Daily call counts (no call history kept) ----------
create table public.daily_stats (
  number_id       bigint not null references public.phone_numbers on delete cascade,
  day             date not null,
  lookups         integer not null default 0,
  distinct_users  integer not null default 0,
  primary key (number_id, day)
);

-- ---------- Corrections and removal requests ----------
create table public.disputes (
  id            bigint generated always as identity primary key,
  number_id     bigint not null references public.phone_numbers on delete cascade,
  requested_by  uuid references auth.users on delete set null,
  type          text not null check (type in ('wrong_name','wrong_spam','remove_me')),
  details       text,
  status        text not null default 'open'
                check (status in ('open','accepted','rejected')),
  created_at    timestamptz not null default now()
);

-- ---------- Admin actions ----------
create table public.admin_log (
  id          bigint generated always as identity primary key,
  admin_id    uuid not null references auth.users,
  action      text not null,
  target      text not null,
  created_at  timestamptz not null default now()
);

-- ---------- Manual search counter (daily limit) ----------
create table public.search_usage (
  user_id   uuid not null references auth.users on delete cascade,
  day       date not null default current_date,
  searches  integer not null default 0,
  primary key (user_id, day)
);

-- ---------- Blocked words for names (banks, government, insults) ----------
create table public.blocked_names (
  term  text primary key   -- stored normalised, lower case
);

-- ---------- Indexes ----------
create index on public.names (number_id, status);
create index on public.spam_reports (number_id, created_at);
create index on public.disputes (status, created_at);

-- ---------- Keep updated_at current ----------
create or replace function public.touch_updated_at()
returns trigger language plpgsql
set search_path = ''
as $$
begin
  new.updated_at = now();
  return new;
end $$;

create trigger phone_numbers_touch
before update on public.phone_numbers
for each row execute function public.touch_updated_at();

-- ---------- Lock everything ----------
-- RLS on, and no policies: the app (anon / authenticated) cannot read or write tables.
alter table public.profiles       enable row level security;
alter table public.businesses     enable row level security;
alter table public.phone_numbers  enable row level security;
alter table public.names          enable row level security;
alter table public.spam_reports   enable row level security;
alter table public.daily_stats    enable row level security;
alter table public.disputes       enable row level security;
alter table public.admin_log      enable row level security;
alter table public.search_usage   enable row level security;
alter table public.blocked_names  enable row level security;

revoke all on all tables in schema public from anon, authenticated;

-- Only server functions (service_role) get access.
grant usage on schema public to service_role;
grant all on all tables in schema public to service_role;
grant usage, select on all sequences in schema public to service_role;

-- ---------- Starter blocked words (add more later) ----------
insert into public.blocked_names (term) values
  ('bank'), ('بنك'), ('police'), ('شرطة'), ('vodafone'), ('فودافون'),
  ('orange'), ('اورانج'), ('etisalat'), ('اتصالات'), ('وزارة'), ('ministry');
