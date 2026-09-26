-- Run this in Supabase SQL Editor, after schema.sql and profiles.sql.
--
-- v2: patched so every view can be filtered to a period (all time / a
-- year / a single month) the same way on the client, and monthly_totals
-- also carries "bad spending" so the frontend never has to touch raw
-- transaction rows to build the dashboard's stat cards, charts, or the
-- "bad spending" panel.
--
-- Each view uses `security_invoker = on`, which is the important detail:
-- without it, a view runs with the *view creator's* permissions, which
-- can silently bypass row-level security. With it on, the view runs as
-- whoever is actually asking — same person-can-only-see-their-own-rows
-- protection you already have on `transactions` carries through here
-- automatically. Nothing extra to configure for that.

-- ---------- Transaction entry ordering ----------
-- A transaction date is the accounting day chosen by the user. created_at
-- resolves the order of multiple transactions entered for that same day.
-- Existing rows cannot recover their historic entry time, so they are
-- backfilled to the start of their transaction date; future inserts receive
-- their real Supabase/Postgres insertion time automatically.
alter table transactions add column if not exists created_at timestamptz;
update transactions
set created_at = date::timestamp at time zone 'Asia/Jakarta'
where created_at is null;
alter table transactions alter column created_at set default now();
alter table transactions alter column created_at set not null;

drop view if exists monthly_totals;
drop view if exists daily_spending;
drop view if exists daily_totals;
drop view if exists category_spending;
drop view if exists income_category_spending;
drop view if exists expense_category_totals;
drop view if exists income_category_totals;
drop view if exists bad_spending_reasons;
drop view if exists running_balance;
drop view if exists overall_totals;

-- ---------- 1. Monthly totals (in / out / net / bad per month) ----------
create view monthly_totals
with (security_invoker = on) as
select
  user_id,
  date_trunc('month', date)::date as month,
  sum(amount) filter (where amount > 0) as inflow,
  coalesce(-sum(amount) filter (where amount < 0), 0) as outflow,
  sum(amount) as net,
  coalesce(-sum(amount) filter (where amount < 0 and lower(coalesce(spending_type, '')) = 'bad'), 0) as bad
from transactions
group by user_id, date_trunc('month', date);

-- ---------- 2. Daily totals: inflow, and outflow split Normal vs Bad ----------
-- (matches the dashboard's hero bar chart and the In/Out/Net stat-card sparklines)
create view daily_totals
with (security_invoker = on) as
select
  user_id,
  date,
  coalesce(sum(amount) filter (where amount > 0), 0) as inflow,
  coalesce(-sum(amount) filter (where amount < 0 and lower(coalesce(spending_type, '')) = 'bad'), 0) as bad,
  coalesce(-sum(amount) filter (where amount < 0 and lower(coalesce(spending_type, '')) <> 'bad'), 0) as normal
from transactions
group by user_id, date;

-- ---------- 3. Expense category breakdown per month, split Normal vs Bad ----------
-- (matches the "where it went" chart; grouped by month so the client
-- can filter it to whatever period is selected, same as monthly_totals)
create view expense_category_totals
with (security_invoker = on) as
select
  user_id,
  date_trunc('month', date)::date as month,
  coalesce(nullif(expense_category, ''), 'Uncategorised') as category,
  coalesce(-sum(amount) filter (where lower(coalesce(spending_type, '')) = 'bad'), 0) as bad,
  coalesce(-sum(amount) filter (where lower(coalesce(spending_type, '')) <> 'bad'), 0) as normal
from transactions
where amount < 0
group by user_id, date_trunc('month', date), coalesce(nullif(expense_category, ''), 'Uncategorised');

-- ---------- 4. Income category breakdown per month ----------
-- Income categories are kept separate from expense categories and only
-- include positive transactions.
create view income_category_totals
with (security_invoker = on) as
select
  user_id,
  date_trunc('month', date)::date as month,
  coalesce(nullif(income_category, ''), 'Uncategorised') as income_category,
  coalesce(sum(amount), 0) as total
from transactions
where amount > 0
group by user_id, date_trunc('month', date), coalesce(nullif(income_category, ''), 'Uncategorised');

-- ---------- 5. Bad-spending reasons per month (grouped by remarks) ----------
-- (matches the "bad spending" reckoning list; grouped by month for the
-- same period-filtering reason as expense_category_totals above)
create view bad_spending_reasons
with (security_invoker = on) as
select
  user_id,
  date_trunc('month', date)::date as month,
  coalesce(nullif(remarks, ''), 'No excuse given') as reason,
  count(*) as times,
  -sum(amount) as total
from transactions
where amount < 0 and lower(coalesce(spending_type, '')) = 'bad'
group by user_id, date_trunc('month', date), coalesce(nullif(remarks, ''), 'No excuse given');

-- ---------- 6. Running balance (cumulative, ordered within each date by entry time) ----------
create view running_balance
with (security_invoker = on) as
select
  id,
  user_id,
  date,
  sum(amount) over (partition by user_id order by date, created_at, id) as balance
from transactions;

-- ---------- 7. Overall totals (all-time, one row per user) ----------
-- This is the one deliberately NOT period-filtered — it backs the
-- "true current balance" used for the runway/burn-rate estimate, which
-- always needs to reflect real life regardless of which period you're
-- looking at on the dashboard.
create view overall_totals
with (security_invoker = on) as
select
  user_id,
  sum(amount) filter (where amount > 0) as inflow,
  coalesce(-sum(amount) filter (where amount < 0), 0) as outflow,
  sum(amount) as balance,
  coalesce(-sum(amount) filter (where amount < 0 and lower(coalesce(spending_type, '')) = 'bad'), 0) as bad
from transactions
group by user_id;
