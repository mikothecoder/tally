-- Run this in the Supabase SQL Editor after schema.sql and calculations.sql.
--
-- Returns one cumulative total-balance series and optional per-account series
-- for the exact visible chart range. The caller supplies only account names it
-- wants to draw; an empty array returns just the total-balance line.

create or replace function public.get_dashboard_balance_chart(
  p_start_date date,
  p_end_date date,
  p_granularity text default 'day',
  p_accounts text[] default null
)
returns jsonb
language sql
stable
security invoker
set search_path = public
as $$
  with settings as (
    select
      p_start_date as start_date,
      p_end_date as end_date,
      case when p_granularity in ('day', 'week', 'month', 'year') then p_granularity else 'day' end as granularity
  ),
  calendar as (
    select day::date as day
    from settings s,
      generate_series(s.start_date, s.end_date, interval '1 day') as day
    where s.start_date is not null and s.end_date is not null and s.end_date >= s.start_date
  ),
  total_opening as (
    select coalesce(sum(t.amount), 0) as amount
    from public.transactions t
    cross join settings s
    where t.user_id = auth.uid() and t.date < s.start_date
  ),
  total_daily as (
    select c.day, coalesce(sum(t.amount), 0) as net
    from calendar c
    left join public.transactions t on t.user_id = auth.uid() and t.date = c.day
    group by c.day
  ),
  total_running as (
    select d.day, o.amount + sum(d.net) over (order by d.day) as balance
    from total_daily d cross join total_opening o
  ),
  total_buckets as (
    select
      case s.granularity
        when 'week' then date_trunc('month', r.day)::date + ((extract(day from r.day)::integer - 1) / 7) * 7
        when 'month' then date_trunc('month', r.day)::date
        when 'year' then date_trunc('year', r.day)::date
        else r.day
      end as bucket_start,
      min(r.day) as start_date,
      max(r.day) as end_date,
      (array_agg(r.balance order by r.day desc))[1] as balance
    from total_running r cross join settings s
    group by 1
  ),
  requested_accounts as (
    select distinct account
    from unnest(coalesce(p_accounts, '{}'::text[])) as account
    where account is not null and account <> ''
  ),
  account_opening as (
    select a.account, coalesce(sum(t.amount), 0) as amount
    from requested_accounts a
    cross join settings s
    left join public.transactions t
      on t.user_id = auth.uid()
      and coalesce(nullif(t.account, ''), 'Unspecified') = a.account
      and t.date < s.start_date
    group by a.account
  ),
  account_daily as (
    select a.account, c.day, coalesce(sum(t.amount), 0) as net
    from requested_accounts a
    cross join calendar c
    left join public.transactions t
      on t.user_id = auth.uid()
      and coalesce(nullif(t.account, ''), 'Unspecified') = a.account
      and t.date = c.day
    group by a.account, c.day
  ),
  account_running as (
    select d.account, d.day, o.amount + sum(d.net) over (partition by d.account order by d.day) as balance
    from account_daily d join account_opening o on o.account = d.account
  ),
  account_buckets as (
    select
      r.account,
      case s.granularity
        when 'week' then date_trunc('month', r.day)::date + ((extract(day from r.day)::integer - 1) / 7) * 7
        when 'month' then date_trunc('month', r.day)::date
        when 'year' then date_trunc('year', r.day)::date
        else r.day
      end as bucket_start,
      min(r.day) as start_date,
      max(r.day) as end_date,
      (array_agg(r.balance order by r.day desc))[1] as balance
    from account_running r cross join settings s
    group by r.account, 2
  ),
  account_series as (
    select
      b.account,
      jsonb_agg(jsonb_build_object(
        'start_date', b.start_date,
        'end_date', b.end_date,
        'balance', b.balance
      ) order by b.bucket_start) as points
    from account_buckets b
    group by b.account
  )
  select jsonb_build_object(
    'total', coalesce((
      select jsonb_agg(jsonb_build_object(
        'start_date', b.start_date,
        'end_date', b.end_date,
        'balance', b.balance
      ) order by b.bucket_start)
      from total_buckets b
    ), '[]'::jsonb),
    'accounts', coalesce((
      select jsonb_agg(jsonb_build_object('account', s.account, 'points', s.points) order by s.account)
      from account_series s
    ), '[]'::jsonb)
  );
$$;

grant execute on function public.get_dashboard_balance_chart(date, date, text, text[]) to authenticated;
