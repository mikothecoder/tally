-- Run this in Supabase SQL Editor, after profiles.sql.
--
-- Why: the frontend now collects a mandatory username at signup and
-- passes it as supabase.auth.signUp({ options: { data: { username } } }),
-- which Supabase stores on auth.users.raw_user_meta_data. The original
-- handle_new_user() trigger (from profiles.sql) only copied id/email
-- into profiles, ignoring that metadata. This redefines the same
-- trigger function to also pull the username into profiles.display_name,
-- which is what the dashboard's "Welcome back, {name}" greeting reads.
--
-- Safe to re-run: CREATE OR REPLACE keeps the existing trigger wired to
-- this function, no need to drop/recreate the trigger itself.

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
