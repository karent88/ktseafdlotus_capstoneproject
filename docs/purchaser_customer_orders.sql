-- Run once in the Supabase SQL editor after confirming the target project.
-- The verified application columns are customer_order.id, customer_order.file_id,
-- customer_order.cust_quotation, customer_order.cust_coy_name, customer_order.cust_id,
-- customer_order.created_at and tracker.id, file_name_uid, quotation_status,
-- file_name, file_created, file_status, updated_date. The live schema has no
-- PostgREST foreign-key relationship; the verified join is file_id = tracker.id.

create or replace function public.purchaser_customer_order_page(
    p_search text default '', p_limit integer default 50, p_offset integer default 0
) returns jsonb
language sql stable security definer set search_path = public, pg_temp
as $$
    with matched as (
        select co.id as order_id, qt.id as quotation_id,
               to_jsonb(co) as order_record, to_jsonb(qt) as quotation_record
        from public.customer_order co
        join public.customer_quotation_file_tracker qt on qt.id = co.file_id
        where nullif(btrim(p_search), '') is null
           or coalesce(qt.file_name_uid::text, '') ilike '%' || btrim(p_search) || '%'
           or coalesce(qt.quotation_status::text, '') ilike '%' || btrim(p_search) || '%'
           or coalesce(co.cust_quotation::text, '') ilike '%' || btrim(p_search) || '%'
           or coalesce(co.cust_coy_name::text, '') ilike '%' || btrim(p_search) || '%'
           or coalesce(co.cust_id::text, '') ilike '%' || btrim(p_search) || '%'
           or coalesce(co.file_id::text, '') ilike '%' || btrim(p_search) || '%'
    ), page_rows as (
        select * from matched
        order by quotation_id asc, order_id asc
        limit greatest(1, least(coalesce(p_limit, 50), 100))
        offset greatest(coalesce(p_offset, 0), 0)
    )
    select jsonb_build_object(
        'rows', coalesce((select jsonb_agg(jsonb_build_object(
            'order', order_record, 'quotation', quotation_record
        ) order by quotation_id asc, order_id asc) from page_rows), '[]'::jsonb),
        'total', (select count(*) from matched)
    );
$$;

create or replace function public.purchaser_approve_customer_quotations(p_ids bigint[])
returns integer
language plpgsql security definer set search_path = public, pg_temp
as $$
declare changed_count integer;
begin
    if p_ids is null or cardinality(p_ids) < 1 or cardinality(p_ids) > 200
       or exists (select 1 from unnest(p_ids) as x(id) where id is null or id < 1) then
        raise exception 'Invalid quotation ID list';
    end if;
    update public.customer_quotation_file_tracker
       set quotation_status = 'Approved'
     where id = any(p_ids) and quotation_status = 'Pending';
    get diagnostics changed_count = row_count;
    return changed_count;
end;
$$;

create or replace function public.purchaser_delete_customer_order_records(
    p_order_ids bigint[], p_quotation_ids bigint[]
) returns integer
language plpgsql security definer set search_path = public, pg_temp
as $$
declare order_count integer; quote_count integer;
begin
    if p_order_ids is null or p_quotation_ids is null
       or cardinality(p_order_ids) < 1 or cardinality(p_order_ids) > 200
       or cardinality(p_order_ids) <> cardinality(p_quotation_ids)
       or exists (select 1 from unnest(p_order_ids) as x(id) where id is null or id < 1)
       or exists (select 1 from unnest(p_quotation_ids) as x(id) where id is null or id < 1) then
        raise exception 'Invalid order and quotation ID lists';
    end if;
    if exists (
        select 1 from unnest(p_order_ids, p_quotation_ids) as selected(order_id, quotation_id)
        where not exists (
            select 1 from public.customer_order co
            join public.customer_quotation_file_tracker qt on qt.id = co.file_id
            where co.id = selected.order_id and qt.id = selected.quotation_id
        )
    ) then
        raise exception 'One or more selected order and quotation pairs no longer match';
    end if;
    if exists (
        select 1 from public.customer_order co
        where co.file_id = any(p_quotation_ids) and not (co.id = any(p_order_ids))
    ) then
        raise exception 'A selected quotation is also linked to an unselected order';
    end if;

    -- Remove referencing orders first, then their quotation trackers. The function
    -- runs in one transaction; any other FK or constraint failure rolls both back.
    delete from public.customer_order where id = any(p_order_ids);
    get diagnostics order_count = row_count;
    delete from public.customer_quotation_file_tracker where id = any(p_quotation_ids);
    get diagnostics quote_count = row_count;
    if order_count <> (select count(distinct id) from unnest(p_order_ids) as x(id))
       or quote_count <> (select count(distinct id) from unnest(p_quotation_ids) as x(id)) then
        raise exception 'Selected records changed before deletion';
    end if;
    return order_count;
end;
$$;

revoke all on function public.purchaser_customer_order_page(text, integer, integer) from public, anon, authenticated;
revoke all on function public.purchaser_approve_customer_quotations(bigint[]) from public, anon, authenticated;
revoke all on function public.purchaser_delete_customer_order_records(bigint[], bigint[]) from public, anon, authenticated;
grant execute on function public.purchaser_customer_order_page(text, integer, integer) to service_role;
grant execute on function public.purchaser_approve_customer_quotations(bigint[]) to service_role;
grant execute on function public.purchaser_delete_customer_order_records(bigint[], bigint[]) to service_role;
