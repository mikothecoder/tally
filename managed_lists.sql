-- Run once in Supabase SQL Editor. Safe to rerun; existing names are preserved.
begin;
create table if not exists public.managed_items (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  kind text not null check (kind in ('income_category','expense_category','account','people')),
  name text not null check (length(trim(name)) between 1 and 120),
  archived boolean not null default false,
  unique(user_id, kind, name)
);
alter table public.managed_items enable row level security;
drop policy if exists managed_items_owner on public.managed_items;
create policy managed_items_owner on public.managed_items to authenticated
  using (user_id=auth.uid()) with check (user_id=auth.uid());
grant select, insert, update, delete on public.managed_items to authenticated;

alter table public.transactions add column if not exists income_category_id uuid references public.managed_items(id);
alter table public.transactions add column if not exists expense_category_id uuid references public.managed_items(id);
alter table public.transactions add column if not exists account_id uuid references public.managed_items(id);
alter table public.transactions add column if not exists people_id uuid references public.managed_items(id);

-- Compatibility bridge: existing clients still send names. Resolve those names
-- to owned IDs on every write, including names first entered in the form.
create or replace function public.link_transaction_lists()
returns trigger language plpgsql security invoker set search_path=public as $$
declare k text; v text; previous_value text; item_id uuid; is_archived boolean;
begin
  foreach k in array array['income_category','expense_category','account','people'] loop
    v := nullif(to_jsonb(new)->>k,'');
    previous_value := case when tg_op='UPDATE' then to_jsonb(old)->>k else null end;
    item_id := null;
    if v is not null then
      insert into public.managed_items(user_id,kind,name) values(new.user_id,k,v)
        on conflict(user_id,kind,name) do nothing;
      select id,archived into item_id,is_archived from public.managed_items
        where user_id=new.user_id and kind=k and name=v;
      if item_id is null then raise exception 'List item is unavailable'; end if;
      if is_archived and v is distinct from previous_value
        and (tg_op='INSERT' or (to_jsonb(old)->>(k || '_id')) is distinct from item_id::text) then
        raise exception 'This item is archived. Restore it in Manage before using it.';
      end if;
    end if;
    new := jsonb_populate_record(new,jsonb_build_object(k || '_id',item_id));
  end loop;
  return new;
end $$;
drop trigger if exists transaction_list_links on public.transactions;
create trigger transaction_list_links before insert or update on public.transactions
  for each row execute function public.link_transaction_lists();

-- Backfill links without changing transaction amounts, dates, or names.
update public.transactions set account=account
where (nullif(income_category,'') is not null and income_category_id is null)
   or (nullif(expense_category,'') is not null and expense_category_id is null)
   or (nullif(account,'') is not null and account_id is null)
   or (nullif(people,'') is not null and people_id is null);
create index if not exists transactions_income_category_id_idx on public.transactions(income_category_id);
create index if not exists transactions_expense_category_id_idx on public.transactions(expense_category_id);
create index if not exists transactions_account_id_idx on public.transactions(account_id);
create index if not exists transactions_people_id_idx on public.transactions(people_id);

create or replace function public.get_managed_lists()
returns jsonb language sql stable security invoker set search_path=public as $$
  with used as (
    select v.id,count(*) as uses from public.transactions t
    cross join lateral (values(t.income_category_id),(t.expense_category_id),(t.account_id),(t.people_id)) v(id)
    where t.user_id=auth.uid() and v.id is not null group by v.id
  )
  select coalesce(jsonb_agg(jsonb_build_object('id',i.id,'kind',i.kind,'name',i.name,
    'archived',i.archived,'uses',coalesce(u.uses,0)) order by lower(i.name),i.id),'[]'::jsonb)
  from public.managed_items i left join used u on u.id=i.id where i.user_id=auth.uid();
$$;

create or replace function public.manage_list_item(
  p_action text, p_id uuid default null, p_kind text default null,
  p_name text default null, p_target uuid default null
)
returns void language plpgsql security invoker set search_path=public as $$
declare source public.managed_items; target public.managed_items; new_name text;
begin
  if auth.uid() is null then raise exception 'Sign in to manage lists'; end if;
  new_name := trim(p_name);
  if p_action='add' then
    insert into public.managed_items(user_id,kind,name) values(auth.uid(),p_kind,new_name);
    return;
  end if;
  select * into source from public.managed_items where id=p_id and user_id=auth.uid() for update;
  if not found then raise exception 'Item not found'; end if;
  if p_action in ('archive','restore') then
    update public.managed_items set archived=(p_action='archive') where id=source.id;
  elsif p_action='delete' then
    -- Foreign keys reject deletion of anything used by a transaction.
    delete from public.managed_items where id=source.id;
  elsif p_action in ('rename','merge') then
    if p_action='merge' then
      select * into target from public.managed_items where id=p_target and user_id=auth.uid()
        and kind=source.kind and id<>source.id and not archived for update;
      if not found then raise exception 'Choose a different active item of the same type'; end if;
      new_name := target.name;
    else
      update public.managed_items set name=new_name where id=source.id;
    end if;
    -- Only a validated column name from the table CHECK constraint is used.
    execute format('update public.transactions set %I=$1 where user_id=$2 and %I=$3',source.kind,source.kind || '_id')
      using new_name,auth.uid(),source.id;
    if p_action='merge' then delete from public.managed_items where id=source.id; end if;
  else raise exception 'Unknown action';
  end if;
end $$;
revoke all on function public.get_managed_lists() from public;
revoke all on function public.manage_list_item(text,uuid,text,text,uuid) from public;
grant execute on function public.get_managed_lists() to authenticated;
grant execute on function public.manage_list_item(text,uuid,text,text,uuid) to authenticated;
commit;
