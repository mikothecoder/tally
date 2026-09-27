-- Run this in the Supabase SQL Editor after schema.sql and calculations.sql.
--
-- Returns the summary values for the selected period and its previous period.
-- It deliberately calculates balance through the supplied end date, rather
-- than only within the selected range: a balance is cumulative by definition.

create or replace function public.get_dashboard_summary(
  p_current_start date default null,
  p_current_end date default null,
  p_previous_start date default null,
  p_previous_end date default null
)
returns jsonb
language sql
stable
security invoker
set search_path = public
as $$
  with current_period as (
    select
      coalesce(sum(t.amount) filter (where t.amount > 0), 0) as inflow,
      coalesce(-sum(t.amount) filter (where t.amount < 0), 0) as outflow,
      coalesce(sum(t.amount), 0) as net,
      coalesce(-sum(t.amount) filter (
        where t.amount < 0 and lower(coalesce(t.spending_type, '')) = 'bad'
      ), 0) as bad
    from public.transactions t
    where t.user_id = auth.uid()
      and (p_current_start is null or t.date >= p_current_start)
      and (p_current_end is null or t.date <= p_current_end)
  ),
  previous_period as (
    select
      coalesce(sum(t.amount) filter (where t.amount > 0), 0) as inflow,
      coalesce(-sum(t.amount) filter (where t.amount < 0), 0) as outflow,
      coalesce(sum(t.amount), 0) as net,
      coalesce(-sum(t.amount) filter (
        where t.amount < 0 and lower(coalesce(t.spending_type, '')) = 'bad'
      ), 0) as bad
    from public.transactions t
    where p_previous_start is not null
      and p_previous_end is not null
      and t.user_id = auth.uid()
      and t.date >= p_previous_start
      and t.date <= p_previous_end
  ),
  balances as (
    select
      coalesce(sum(t.amount) filter (
        where p_current_end is null or t.date <= p_current_end
      ), 0) as current_balance,
      coalesce(sum(t.amount) filter (
        where p_previous_end is not null and t.date <= p_previous_end
      ), 0) as previous_balance
    from public.transactions t
    where t.user_id = auth.uid()
  )
  select jsonb_build_object(
    'current', jsonb_build_object(
      'inflow', current_period.inflow,
      'outflow', current_period.outflow,
      'net', current_period.net,
      'bad', current_period.bad,
      'balance', balances.current_balance
    ),
    'previous', case when p_previous_start is null or p_previous_end is null then null else jsonb_build_object(
      'inflow', previous_period.inflow,
      'outflow', previous_period.outflow,
      'net', previous_period.net,
      'bad', previous_period.bad,
      'balance', balances.previous_balance
    ) end
  )
  from current_period, previous_period, balances;
$$;

grant execute on function public.get_dashboard_summary(date, date, date, date) to authenticated;
