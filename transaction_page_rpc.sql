-- Run this in the Supabase SQL Editor after schema.sql and calculations.sql.
--
-- Returns one filtered/sorted transaction page plus its total count. It runs
-- as the signed-in caller, so transactions RLS still limits every result to
-- that user's own ledger.

create or replace function public.get_transactions_page(
  p_start_date date default null,
  p_end_date date default null,
  p_search text default null,
  p_types text[] default null,
  p_statuses text[] default null,
  p_categories text[] default null,
  p_accounts text[] default null,
  p_people text[] default null,
  p_sort text default 'date',
  p_page integer default 1,
  p_per_page integer default 25
)
returns jsonb
language sql
stable
security invoker
set search_path = public
as $$
  with input as (
    select
      greatest(coalesce(p_page, 1), 1) as page_number,
      case when coalesce(p_per_page, 25) = 0 then null else least(greatest(coalesce(p_per_page, 25), 1), 100) end as page_size,
      case when coalesce(p_per_page, 25) = 0 then 0 else (greatest(coalesce(p_page, 1), 1) - 1) * least(greatest(coalesce(p_per_page, 25), 1), 100) end as page_offset,
      nullif(lower(trim(p_search)), '') as search_text
  ),
  filtered as (
    select t.*
    from public.transactions t
    cross join input i
    where t.user_id = auth.uid()
      and (p_start_date is null or t.date >= p_start_date)
      and (p_end_date is null or t.date <= p_end_date)
      and (
        coalesce(cardinality(p_types), 0) = 0
        or case when t.amount >= 0 then 'Income' else 'Expense' end = any(p_types)
      )
      and (
        coalesce(cardinality(p_statuses), 0) = 0
        or t.amount >= 0
        or case when lower(coalesce(t.spending_type, '')) = 'bad' then 'Bad' else 'Normal' end = any(p_statuses)
      )
      and (
        coalesce(cardinality(p_categories), 0) = 0
        or case
          when t.amount >= 0 then coalesce(nullif(t.income_category, ''), 'Uncategorised')
          else coalesce(nullif(t.expense_category, ''), 'Uncategorised')
        end = any(p_categories)
      )
      and (
        coalesce(cardinality(p_accounts), 0) = 0
        or coalesce(nullif(t.account, ''), 'Unspecified') = any(p_accounts)
      )
      and (
        coalesce(cardinality(p_people), 0) = 0
        or coalesce(nullif(t.people, ''), 'Unspecified') = any(p_people)
      )
      and (
        i.search_text is null
        or lower(
          coalesce(t.name, '') || ' ' || coalesce(t.income_category, '') || ' ' || coalesce(t.expense_category, '') || ' ' ||
          coalesce(t.account, '') || ' ' || coalesce(t.spending_type, '') || ' ' || coalesce(t.people, '') || ' ' || coalesce(t.remarks, '')
        ) like '%' || i.search_text || '%'
      )
  ),
  paged as (
    select f.*
    from filtered f
    cross join input i
    order by
      case when p_sort = 'amount' then abs(f.amount) end desc nulls last,
      case when p_sort = 'amount-lowest' then abs(f.amount) end asc nulls last,
      case when p_sort = 'date-oldest' then f.date end asc nulls last,
      case when p_sort in ('date', 'newest') or p_sort not in ('amount', 'amount-lowest', 'date-oldest') then f.date end desc nulls last,
      case when p_sort = 'date-oldest' then f.created_at end asc nulls last,
      case when p_sort <> 'date-oldest' then f.created_at end desc nulls last,
      case when p_sort = 'date-oldest' then f.id end asc,
      case when p_sort <> 'date-oldest' then f.id end desc
    limit (select page_size from input)
    offset (select page_offset from input)
  )
  select jsonb_build_object(
    'total_count', (select count(*) from filtered),
    'rows', coalesce((select jsonb_agg(to_jsonb(paged)) from paged), '[]'::jsonb)
  );
$$;

grant execute on function public.get_transactions_page(
  date, date, text, text[], text[], text[], text[], text[], text, integer, integer
) to authenticated;
