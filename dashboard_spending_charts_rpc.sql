-- Run this in the Supabase SQL Editor after schema.sql and calculations.sql.
--
-- Returns pre-grouped spending buckets plus category totals for one selected
-- range. The generated calendar keeps zero-spending buckets visible.

create or replace function public.get_dashboard_spending_charts(
  p_start_date date,
  p_end_date date,
  p_granularity text default 'day'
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
      least(p_end_date, current_date) as end_date,
      case when p_granularity in ('day', 'week', 'month', 'year') then p_granularity else 'day' end as granularity
  ),
  calendar as (
    select day::date as day
    from settings s,
      generate_series(s.start_date, s.end_date, interval '1 day') as day
    where s.start_date is not null and s.end_date is not null and s.end_date >= s.start_date
  ),
  daily as (
    select
      c.day,
      coalesce(-sum(t.amount) filter (
        where t.amount < 0 and lower(coalesce(t.spending_type, '')) <> 'bad'
      ), 0) as normal,
      coalesce(-sum(t.amount) filter (
        where t.amount < 0 and lower(coalesce(t.spending_type, '')) = 'bad'
      ), 0) as bad
    from calendar c
    left join public.transactions t
      on t.user_id = auth.uid()
      and t.date = c.day
    group by c.day
  ),
  spending_buckets as (
    select
      case s.granularity
        when 'week' then (date_trunc('month', d.day)::date + ((extract(day from d.day)::integer - 1) / 7) * 7)
        when 'month' then date_trunc('month', d.day)::date
        when 'year' then date_trunc('year', d.day)::date
        else d.day
      end as bucket_start,
      min(d.day) as range_start,
      max(d.day) as range_end,
      sum(d.normal) as normal,
      sum(d.bad) as bad
    from daily d
    cross join settings s
    group by 1
  ),
  categories as (
    select
      coalesce(nullif(t.expense_category, ''), 'Uncategorised') as category,
      coalesce(-sum(t.amount) filter (
        where lower(coalesce(t.spending_type, '')) <> 'bad'
      ), 0) as normal,
      coalesce(-sum(t.amount) filter (
        where lower(coalesce(t.spending_type, '')) = 'bad'
      ), 0) as bad
    from public.transactions t
    cross join settings s
    where t.user_id = auth.uid()
      and t.amount < 0
      and t.date >= s.start_date
      and t.date <= s.end_date
    group by coalesce(nullif(t.expense_category, ''), 'Uncategorised')
  )
  select jsonb_build_object(
    'spending', coalesce((
      select jsonb_agg(jsonb_build_object(
        'start_date', b.range_start,
        'end_date', b.range_end,
        'normal', b.normal,
        'bad', b.bad
      ) order by b.bucket_start)
      from spending_buckets b
    ), '[]'::jsonb),
    'categories', coalesce((
      select jsonb_agg(jsonb_build_object(
        'category', c.category,
        'normal', c.normal,
        'bad', c.bad
      ) order by c.normal + c.bad desc, c.category)
      from categories c
    ), '[]'::jsonb)
  );
$$;

grant execute on function public.get_dashboard_spending_charts(date, date, text) to authenticated;
