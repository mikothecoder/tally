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

-- Lets the login form accept a username instead of email. Supabase's
-- password login only accepts email, so "username -> email" has to be
-- resolved before the person is authenticated. profiles' RLS above
-- only allows reading your own row, which is correct and should stay
-- that way - this function is a narrow, deliberate exception:
-- SECURITY DEFINER makes it run with the function owner's privileges
-- (bypassing RLS), but it only ever returns a single email string for
-- an exact username match - nothing else about the account is exposed.
create or replace function get_email_for_username(uname text)
returns text
language sql
stable
security definer
set search_path = public
as $$
  select email from profiles where lower(display_name) = lower(uname) limit 1;
$$;

-- Callable before login (anon) and after (authenticated).
grant execute on function get_email_for_username(text) to anon, authenticated;

-- Enforces one account per username (case-insensitive, so "Miko" and
-- "miko" can't coexist). Without this, get_email_for_username's
-- `limit 1` would silently resolve to whichever of two same-named
-- accounts happens to match first, permanently locking the other
-- person out of username login. NULLs (shouldn't happen - the
-- frontend requires a username at signup - but just in case) don't
-- count as duplicates of each other under a unique index, so this
-- won't block signups if display_name is ever missing.
create unique index if not exists profiles_display_name_unique_idx
  on profiles (lower(display_name));

-- Lets a signed-in user delete their own account from the Settings
-- page. Supabase's client SDK has no user-facing "delete my account"
-- call - deleting from auth.users normally requires the admin API
-- (service_role key), which must never be exposed in frontend code.
-- SECURITY DEFINER is what makes this safe to expose to `authenticated`
-- instead: the function runs with the privileges of whoever created
-- it (here, that's you, via the SQL editor - which does have rights
-- on the auth schema), while the `where id = auth.uid()` clause hard-
-- limits every caller to deleting only their own row, never anyone
-- else's. profiles (references auth.users on delete cascade) and
-- transactions (same, from schema.sql) both clean up automatically.
--
-- This is irreversible. Test it on a throwaway account before trusting
-- it with a real one.
create or replace function delete_own_account()
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  delete from auth.users where id = auth.uid();
end;
$$;

grant execute on function delete_own_account() to authenticated;
