-- Run this in Supabase SQL Editor after transaction_page_rpc.sql.
-- It adds the remaining server-side transaction helpers and the indexes that
-- make date/account/search queries stay fast as a ledger grows.

-- ---------- Filter option values and counts ----------
drop function if exists public.get_transaction_filter_options(date, date);
create or replace function public.get_transaction_filter_options(
  p_start_date date default null,
  p_end_date date default null,
  p_types text[] default null
)
returns jsonb
language sql
stable
security invoker
set search_path = public
as $$
  with dated as (
    select t.*
    from public.transactions t
    where t.user_id = auth.uid()
      and (p_start_date is null or t.date >= p_start_date)
      and (p_end_date is null or t.date <= p_end_date)
  ),
  scoped as (
    select t.*
    from dated t
    where coalesce(cardinality(p_types), 0) = 0
      or case when t.amount >= 0 then 'Income' else 'Expense' end = any(p_types)
  ),
  types as (
    select case when amount >= 0 then 'Income' else 'Expense' end as value, count(*) as count
    from dated group by 1
  ),
  statuses as (
    select case when lower(coalesce(spending_type, '')) = 'bad' then 'Bad' else 'Normal' end as value, count(*) as count
    from scoped where amount < 0 group by 1
  ),
  income_categories as (
    select coalesce(nullif(income_category, ''), 'Uncategorised') as value, count(*) as count
    from scoped where amount >= 0 group by 1
  ),
  expense_categories as (
    select coalesce(nullif(expense_category, ''), 'Uncategorised') as value, count(*) as count
    from scoped where amount < 0 group by 1
  ),
  categories as (
    select value, sum(count) as count
    from (
      select value, count from income_categories
      union all
      select value, count from expense_categories
    ) values_by_type
    group by value
  ),
  accounts as (
    select coalesce(nullif(account, ''), 'Unspecified') as value, count(*) as count
    from scoped group by 1
  ),
  people as (
    select coalesce(nullif(people, ''), 'Unspecified') as value, count(*) as count
    from scoped group by 1
  )
  select jsonb_build_object(
    'types', coalesce((select jsonb_agg(jsonb_build_object('value', value, 'count', count) order by value) from types), '[]'::jsonb),
    'statuses', coalesce((select jsonb_agg(jsonb_build_object('value', value, 'count', count) order by value) from statuses), '[]'::jsonb),
    'categories', coalesce((select jsonb_agg(jsonb_build_object('value', value, 'count', count) order by value) from categories), '[]'::jsonb),
    'income_categories', coalesce((select jsonb_agg(jsonb_build_object('value', value, 'count', count) order by value) from income_categories), '[]'::jsonb),
    'expense_categories', coalesce((select jsonb_agg(jsonb_build_object('value', value, 'count', count) order by value) from expense_categories), '[]'::jsonb),
    'accounts', coalesce((select jsonb_agg(jsonb_build_object('value', value, 'count', count) order by value) from accounts), '[]'::jsonb),
    'people', coalesce((select jsonb_agg(jsonb_build_object('value', value, 'count', count) order by value) from people), '[]'::jsonb)
  );
$$;

grant execute on function public.get_transaction_filter_options(date, date, text[]) to authenticated;

-- ---------- Bad-spending list ----------
create or replace function public.get_bad_transactions(
  p_start_date date default null,
  p_end_date date default null,
  p_sort text default 'date'
)
returns jsonb
language sql
stable
security invoker
set search_path = public
as $$
  select coalesce(jsonb_agg(to_jsonb(rows)), '[]'::jsonb)
  from (
    select t.*
    from public.transactions t
    where t.user_id = auth.uid()
      and t.amount < 0
      and lower(coalesce(t.spending_type, '')) = 'bad'
      and (p_start_date is null or t.date >= p_start_date)
      and t.date <= least(coalesce(p_end_date, current_date), current_date)
    order by
      case when p_sort = 'amount' then abs(t.amount) end desc nulls last,
      case when p_sort = 'amount-lowest' then abs(t.amount) end asc nulls last,
      case when p_sort = 'date-oldest' then t.date end asc nulls last,
      case when p_sort in ('date', 'newest') or p_sort not in ('amount', 'amount-lowest', 'date-oldest') then t.date end desc nulls last,
      case when p_sort = 'date-oldest' then t.created_at end asc nulls last,
      case when p_sort <> 'date-oldest' then t.created_at end desc nulls last,
      case when p_sort = 'date-oldest' then t.id end asc,
      case when p_sort <> 'date-oldest' then t.id end desc
  ) rows;
$$;

grant execute on function public.get_bad_transactions(date, date, text) to authenticated;

-- ---------- CSV export ----------
-- The database applies the same filters and formats a finished CSV. The
-- browser receives only that export text and starts the download.
create or replace function public.get_transactions_export_csv(
  p_start_date date default null,
  p_end_date date default null,
  p_search text default null,
  p_types text[] default null,
  p_statuses text[] default null,
  p_categories text[] default null,
  p_accounts text[] default null,
  p_people text[] default null,
  p_sort text default 'date'
)
returns text
language sql
stable
security invoker
set search_path = public
as $$
  with input as (
    select nullif(lower(trim(p_search)), '') as search_text
  ),
  filtered as (
    select t.*
    from public.transactions t cross join input i
    where t.user_id = auth.uid()
      and (p_start_date is null or t.date >= p_start_date)
      and (p_end_date is null or t.date <= p_end_date)
      and (coalesce(cardinality(p_types), 0) = 0 or case when t.amount >= 0 then 'Income' else 'Expense' end = any(p_types))
      and (coalesce(cardinality(p_statuses), 0) = 0 or t.amount >= 0 or case when lower(coalesce(t.spending_type, '')) = 'bad' then 'Bad' else 'Normal' end = any(p_statuses))
      and (coalesce(cardinality(p_categories), 0) = 0 or case when t.amount >= 0 then coalesce(nullif(t.income_category, ''), 'Uncategorised') else coalesce(nullif(t.expense_category, ''), 'Uncategorised') end = any(p_categories))
      and (coalesce(cardinality(p_accounts), 0) = 0 or coalesce(nullif(t.account, ''), 'Unspecified') = any(p_accounts))
      and (coalesce(cardinality(p_people), 0) = 0 or coalesce(nullif(t.people, ''), 'Unspecified') = any(p_people))
      and (i.search_text is null or lower(coalesce(t.name, '') || ' ' || coalesce(t.income_category, '') || ' ' || coalesce(t.expense_category, '') || ' ' || coalesce(t.account, '') || ' ' || coalesce(t.spending_type, '') || ' ' || coalesce(t.people, '') || ' ' || coalesce(t.remarks, '')) like '%' || i.search_text || '%')
  ),
  ordered as (
    select f.* from filtered f
    order by
      case when p_sort = 'amount' then abs(f.amount) end desc nulls last,
      case when p_sort = 'amount-lowest' then abs(f.amount) end asc nulls last,
      case when p_sort = 'date-oldest' then f.date end asc nulls last,
      case when p_sort in ('date', 'newest') or p_sort not in ('amount', 'amount-lowest', 'date-oldest') then f.date end desc nulls last,
      case when p_sort = 'date-oldest' then f.created_at end asc nulls last,
      case when p_sort <> 'date-oldest' then f.created_at end desc nulls last,
      case when p_sort = 'date-oldest' then f.id end asc,
      case when p_sort <> 'date-oldest' then f.id end desc
  )
  select 'Date,Transaction,Amount,Type,Status,Category,Account,People,Remark' || E'\r\n' || coalesce(string_agg(
    '"' || replace(coalesce(date::text, ''), '"', '""') || '",' ||
    '"' || replace(coalesce(name, ''), '"', '""') || '",' ||
    '"' || replace(coalesce(amount::text, ''), '"', '""') || '",' ||
    '"' || case when amount >= 0 then 'Income' else 'Expense' end || '",' ||
    '"' || case when amount >= 0 then '' when lower(coalesce(spending_type, '')) = 'bad' then 'Bad' else 'Normal' end || '",' ||
    '"' || replace(case when amount >= 0 then coalesce(nullif(income_category, ''), 'Uncategorised') else coalesce(nullif(expense_category, ''), 'Uncategorised') end, '"', '""') || '",' ||
    '"' || replace(coalesce(account, ''), '"', '""') || '",' ||
    '"' || replace(coalesce(people, ''), '"', '""') || '",' ||
    '"' || replace(coalesce(remarks, ''), '"', '""') || '"',
    E'\r\n'
  ), '')
  from ordered;
$$;

grant execute on function public.get_transactions_export_csv(date, date, text, text[], text[], text[], text[], text[], text) to authenticated;

-- ---------- Performance indexes ----------
create index if not exists transactions_user_date_created_idx
  on public.transactions (user_id, date desc, created_at desc, id desc);

create index if not exists transactions_user_account_date_idx
  on public.transactions (user_id, account, date desc);

create extension if not exists pg_trgm;
create index if not exists transactions_user_search_trgm_idx
  on public.transactions using gin (
    lower(
      coalesce(name, '') || ' ' || coalesce(income_category, '') || ' ' || coalesce(expense_category, '') || ' ' ||
      coalesce(account, '') || ' ' || coalesce(spending_type, '') || ' ' || coalesce(people, '') || ' ' || coalesce(remarks, '')
    ) gin_trgm_ops
  );
