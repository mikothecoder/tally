-- Run this in Supabase SQL Editor, after schema.sql.
--
-- Why this exists: auth.users is a locked-down system table you can't
-- freely extend or query from client code. profiles is the standard
-- companion table — one row per user, auto-created on signup — where
-- you can safely add anything user- or product-facing later (display
-- name, plan tier, Stripe customer id, etc.) without touching auth
-- internals or migrating existing data.

create table if not exists profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  email text,
  display_name text,
  plan text not null default 'free',   -- room for 'free' / 'pro' etc. later
  created_at timestamptz not null default now()
);

alter table profiles enable row level security;

create policy "select own profile"
  on profiles for select
  using (auth.uid() = id);

create policy "update own profile"
  on profiles for update
  using (auth.uid() = id);

-- Auto-creates a profile row the instant someone signs up, so you never
-- have to remember to do it manually or handle a missing-profile case
-- in the app. The frontend collects a mandatory username at signup via
-- supabase.auth.signUp({ options: { data: { username } } }), which
-- Supabase stores on auth.users.raw_user_meta_data — pulled into
-- display_name below, which is what the dashboard's "Welcome back,
-- {name}" greeting reads.
create or replace function handle_new_user()
returns trigger
language plpgsql
security definer set search_path = public
as $$
begin
  insert into public.profiles (id, email, display_name)
  values (new.id, new.email, new.raw_user_meta_data->>'username');
  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute procedure handle_new_user();
