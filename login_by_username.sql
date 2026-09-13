-- Run this in Supabase SQL Editor, after profiles.sql.
--
-- Why this exists: logging in with a username (instead of email) means
-- resolving "username -> email" *before* the person is authenticated,
-- so the login form knows which email to actually sign in with.
-- profiles' RLS only allows reading your own row (auth.uid() = id),
-- which is correct and should stay that way - you don't want every
-- profile readable by anyone. This function is a narrow, deliberate
-- exception: SECURITY DEFINER makes it run with the function owner's
-- privileges (bypassing RLS), but it only ever returns a single email
-- string for an exact username match - nothing else about the account
-- is exposed.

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
