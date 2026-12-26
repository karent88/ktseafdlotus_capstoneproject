-- =====================================================================
-- LUX LOTUS SEAFOOD WHOLESALE
-- Telegram Delivery Order OCR Validation — Supabase setup
-- Run once in the Supabase SQL editor (idempotent: safe to re-run).
--
-- Contents
--   1. delivery_order: required status columns (non-destructive)
--   2. warehouse_telegram_users  (authorised senders)
--   3. delivery_order_ocr_audit_log  (operational audit, one row per submission)
--   4. delivery_order_ocr_extraction (OCR text + LLM output, restricted)
--   5. RPC functions used by n8n (all SECURITY DEFINER, service_role only)
--   6. KPI views for Tableau / Power BI
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. delivery_order — ensure the four independent status fields exist.
--    Existing values are NEVER overwritten; only NULLs get defaults.
-- ---------------------------------------------------------------------
alter table public.delivery_order
  add column if not exists confirm_delivery_order_close_by_warehouse boolean,
  add column if not exists process_delivery_status_by_erp boolean not null default false,
  add column if not exists ocr_match_threshold numeric(5,2) not null default 95.00,
  add column if not exists confirm_delivery_order_close_by_erp boolean not null default false;

-- If ocr_match_threshold already existed as text/varchar, convert it safely to numeric(5,2)
do $$
begin
  if exists (
    select 1
      from information_schema.columns
     where table_schema = 'public'
       and table_name   = 'delivery_order'
       and column_name  = 'ocr_match_threshold'
       and data_type   <> 'numeric'
  ) then
    alter table public.delivery_order
      alter column ocr_match_threshold drop default;

    alter table public.delivery_order
      alter column ocr_match_threshold type numeric(5,2)
      using nullif(regexp_replace(trim(ocr_match_threshold::text), '%$', ''), '')::numeric(5,2);
  end if;
end $$;

-- Backfill only NULL thresholds (never touch ERP-written values)
update public.delivery_order set ocr_match_threshold = 95.00 where ocr_match_threshold is null;

alter table public.delivery_order
  alter column ocr_match_threshold set default 95.00,
  alter column ocr_match_threshold set not null;

alter table public.delivery_order
  drop constraint if exists delivery_order_ocr_match_threshold_range;
alter table public.delivery_order
  add constraint delivery_order_ocr_match_threshold_range
  check (ocr_match_threshold >= 0 and ocr_match_threshold <= 100);

-- Normalised DO-number lookup (trim + remove whitespace + upper-case only;
-- hyphens, slashes, letters and digits are preserved).
create or replace function public.do_ocr_normalise_do_no(p text)
returns text language sql immutable as $$
  select nullif(upper(regexp_replace(coalesce(p, ''), '\s+', '', 'g')), '')
$$;

create index if not exists idx_delivery_order_do_no_norm
  on public.delivery_order (public.do_ocr_normalise_do_no(delivery_order_no));

-- ---------------------------------------------------------------------
-- 2. Authorised Telegram senders
-- ---------------------------------------------------------------------
create table if not exists public.warehouse_telegram_users (
  telegram_user_id   bigint primary key,
  telegram_username  text,
  full_name          text,
  role               text not null default 'WAREHOUSE'
                     check (role in ('WAREHOUSE','SUPERVISOR','ADMIN')),
  is_active          boolean not null default true,
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now()
);
-- Example:
-- insert into public.warehouse_telegram_users (telegram_user_id, telegram_username, full_name, role)
-- values (123456789, 'warehouse_ali', 'Ali Warehouse', 'WAREHOUSE');

-- ---------------------------------------------------------------------
-- 3. Audit log — one row per Telegram submission (processing_id)
-- ---------------------------------------------------------------------
create table if not exists public.delivery_order_ocr_audit_log (
  id                         bigint generated always as identity primary key,
  processing_id              text not null unique,
  -- Telegram submission
  telegram_user_id           bigint,
  telegram_username          text,
  telegram_chat_id           bigint,
  telegram_message_id        bigint,
  telegram_file_id           text,
  telegram_file_unique_id    text,
  original_filename          text,
  file_size_bytes            bigint,
  uploaded_at                timestamptz,
  submission_context         jsonb,           -- minimal context needed for safe reprocessing
  -- Google Drive
  google_drive_file_id       text,
  google_drive_folder_id     text,
  google_drive_filename      text,
  google_drive_uploaded_at   timestamptz,
  -- Extraction & matching (metrics only, no document body)
  delivery_order_id          text,
  extracted_delivery_order_no text,
  extracted_customer_name    text,
  ocr_confidence             numeric(5,2),    -- 0-100, from OCR engine
  extraction_confidence      numeric(5,2),    -- 0-100, independently calculated grounding score
  match_score                numeric(5,2),    -- 0-100, deterministic DB matching score
  minimum_match_threshold    numeric(5,2),    -- threshold actually applied
  score_breakdown            jsonb,
  signature_status           text,
  page_count                 int,
  -- Outcome
  processing_status          text not null default 'RECEIVED',
    -- RECEIVED | PROCESSING | COMPLETED | ERROR_PENDING_RECOVERY | RECOVERY_IN_PROGRESS
    -- | EXCEPTION_PERMANENT | REJECTED_INTAKE | DUPLICATE
  validation_status          text not null default 'PENDING',
    -- PENDING | APPROVED | REJECTED | MANUAL_REVIEW | PROCESSING_ERROR
  validation_reasons         jsonb not null default '[]'::jsonb,
  validation_warnings        jsonb not null default '[]'::jsonb,
  confirmation_status        text not null default 'NOT_CONFIRMED',
    -- NOT_CONFIRMED | CONFIRMED | ALREADY_CONFIRMED | ERP_STATE_CONFLICT | NOT_UNIQUE | DO_MISMATCH | NOT_FOUND
  erp_processing_status      text,            -- snapshot of ERP fields at decision time (read-only)
  manual_review_status       text,            -- OPEN | RESOLVED (for supervisor backlog)
  -- Notification
  notification_status        text not null default 'PENDING',  -- PENDING | SENT | FAILED
  notification_chat_id       bigint,
  notification_text          text,
  notification_attempts      int not null default 0,
  notification_last_error    text,
  -- Errors & recovery
  error_stage                text,
  error_code                 text,
  error_message              text,
  error_is_transient         boolean,
  retry_count                int not null default 0,
  next_retry_at              timestamptz,
  -- Timing
  processing_started_at      timestamptz,
  processing_completed_at    timestamptz,
  processing_duration_ms     bigint,
  ocr_duration_ms            bigint,
  created_at                 timestamptz not null default now(),
  updated_at                 timestamptz not null default now()
);

create unique index if not exists uq_ocr_audit_tg_message
  on public.delivery_order_ocr_audit_log (telegram_chat_id, telegram_message_id);
create index if not exists idx_ocr_audit_file_unique on public.delivery_order_ocr_audit_log (telegram_file_unique_id);
create index if not exists idx_ocr_audit_status      on public.delivery_order_ocr_audit_log (processing_status, next_retry_at);
create index if not exists idx_ocr_audit_validation  on public.delivery_order_ocr_audit_log (validation_status, created_at);
create index if not exists idx_ocr_audit_do          on public.delivery_order_ocr_audit_log (delivery_order_id);
create index if not exists idx_ocr_audit_notif       on public.delivery_order_ocr_audit_log (notification_status);

-- ---------------------------------------------------------------------
-- 4. Extraction store (document content) — kept apart from the
--    operational log so access can be restricted separately.
-- ---------------------------------------------------------------------
create table if not exists public.delivery_order_ocr_extraction (
  processing_id     text primary key references public.delivery_order_ocr_audit_log(processing_id) on delete cascade,
  ocr_engine        text,
  ocr_full_text     text,
  ocr_pages         jsonb,      -- page-level text + confidence
  llm_output        jsonb,      -- validated LLM JSON
  field_confidence  jsonb,      -- per-field OCR confidence (calculated)
  lookup_snapshot   jsonb,      -- Supabase record(s) used for matching
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now()
);

alter table public.warehouse_telegram_users      enable row level security;
alter table public.delivery_order_ocr_audit_log  enable row level security;
alter table public.delivery_order_ocr_extraction enable row level security;
-- No policies = no anon/authenticated access. n8n uses the service_role key.

-- ---------------------------------------------------------------------
-- 5. RPC functions
-- ---------------------------------------------------------------------

-- 5.1 Register a submission: authorisation, file validation result,
--     duplicate prevention, audit row creation. Atomic.
create or replace function public.do_ocr_register_submission(p jsonb)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_user        public.warehouse_telegram_users%rowtype;
  v_existing    public.delivery_order_ocr_audit_log%rowtype;
  v_pid         text := p->>'processing_id';
  v_chat        bigint := (p->>'chat_id')::bigint;
  v_msg         bigint := (p->>'message_id')::bigint;
  v_fuid        text := nullif(p->>'telegram_file_unique_id','');
  v_intake      text := coalesce(p->>'intake_status','OK');
begin
  -- Serialise concurrent submissions of the same file / message
  perform pg_advisory_xact_lock(hashtext(coalesce(v_fuid, v_chat::text || ':' || v_msg::text)));

  -- Same Telegram message already registered (webhook re-delivery)
  select * into v_existing from public.delivery_order_ocr_audit_log
   where telegram_chat_id = v_chat and telegram_message_id = v_msg;
  if found then
    return jsonb_build_object('result','DUPLICATE','duplicate_of',v_existing.processing_id,
                              'existing_status',v_existing.validation_status);
  end if;

  select * into v_user from public.warehouse_telegram_users
   where telegram_user_id = (p->>'telegram_user_id')::bigint and is_active;

  if not found then
    insert into public.delivery_order_ocr_audit_log
      (processing_id, telegram_user_id, telegram_username, telegram_chat_id, telegram_message_id,
       telegram_file_id, telegram_file_unique_id, original_filename, file_size_bytes, uploaded_at,
       processing_status, validation_status, validation_reasons, error_code, processing_started_at,
       processing_completed_at)
    values
      (v_pid, (p->>'telegram_user_id')::bigint, p->>'telegram_username', v_chat, v_msg,
       p->>'telegram_file_id', v_fuid, p->>'original_filename', (p->>'file_size_bytes')::bigint,
       (p->>'uploaded_at')::timestamptz, 'REJECTED_INTAKE', 'REJECTED',
       '["UNAUTHORISED_TELEGRAM_USER"]'::jsonb, 'UNAUTHORISED', now(), now());
    return jsonb_build_object('result','UNAUTHORISED');
  end if;

  if v_intake <> 'OK' then
    insert into public.delivery_order_ocr_audit_log
      (processing_id, telegram_user_id, telegram_username, telegram_chat_id, telegram_message_id,
       telegram_file_id, telegram_file_unique_id, original_filename, file_size_bytes, uploaded_at,
       processing_status, validation_status, validation_reasons, error_code, processing_started_at,
       processing_completed_at)
    values
      (v_pid, (p->>'telegram_user_id')::bigint, p->>'telegram_username', v_chat, v_msg,
       p->>'telegram_file_id', v_fuid, p->>'original_filename', (p->>'file_size_bytes')::bigint,
       (p->>'uploaded_at')::timestamptz, 'REJECTED_INTAKE', 'REJECTED',
       jsonb_build_array(v_intake), v_intake, now(), now());
    return jsonb_build_object('result','INVALID_FILE','reason',v_intake);
  end if;

  -- Same file already submitted and not in a terminal failure state
  if v_fuid is not null then
    select * into v_existing from public.delivery_order_ocr_audit_log
     where telegram_file_unique_id = v_fuid
       and processing_status not in ('REJECTED_INTAKE','EXCEPTION_PERMANENT','DUPLICATE')
     order by created_at desc limit 1;
    if found then
      insert into public.delivery_order_ocr_audit_log
        (processing_id, telegram_user_id, telegram_username, telegram_chat_id, telegram_message_id,
         telegram_file_id, telegram_file_unique_id, original_filename, file_size_bytes, uploaded_at,
         processing_status, validation_status, validation_reasons, error_code,
         processing_started_at, processing_completed_at)
      values
        (v_pid, (p->>'telegram_user_id')::bigint, p->>'telegram_username', v_chat, v_msg,
         p->>'telegram_file_id', v_fuid, p->>'original_filename', (p->>'file_size_bytes')::bigint,
         (p->>'uploaded_at')::timestamptz, 'DUPLICATE', v_existing.validation_status,
         jsonb_build_array('DUPLICATE_OF:' || v_existing.processing_id), 'DUPLICATE_SUBMISSION', now(), now());
      return jsonb_build_object('result','DUPLICATE','duplicate_of',v_existing.processing_id,
                                'existing_status',v_existing.validation_status);
    end if;
  end if;

  insert into public.delivery_order_ocr_audit_log
    (processing_id, telegram_user_id, telegram_username, telegram_chat_id, telegram_message_id,
     telegram_file_id, telegram_file_unique_id, original_filename, file_size_bytes, uploaded_at,
     submission_context, processing_status, processing_started_at, notification_chat_id)
  values
    (v_pid, (p->>'telegram_user_id')::bigint, p->>'telegram_username', v_chat, v_msg,
     p->>'telegram_file_id', v_fuid, p->>'original_filename', (p->>'file_size_bytes')::bigint,
     (p->>'uploaded_at')::timestamptz, p, 'PROCESSING', now(), v_chat);

  return jsonb_build_object('result','ACCEPTED','processing_id',v_pid,'user_role',v_user.role);
end $$;

-- 5.2 Look up the delivery order by normalised DO number (exact match only)
create or replace function public.do_ocr_lookup_delivery_order(p_delivery_order_no text)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_norm text := public.do_ocr_normalise_do_no(p_delivery_order_no);
  v_rows jsonb;
  v_cnt  int;
begin
  if v_norm is null then
    return jsonb_build_object('normalised_do_no', null, 'match_count', 0, 'records', '[]'::jsonb, 'lookup_skipped', true);
  end if;
  select count(*), coalesce(jsonb_agg(to_jsonb(d)) filter (where true), '[]'::jsonb)
    into v_cnt, v_rows
    from (select * from public.delivery_order
           where public.do_ocr_normalise_do_no(delivery_order_no) = v_norm
           limit 5) d;
  return jsonb_build_object('normalised_do_no', v_norm, 'match_count', v_cnt,
                            'records', v_rows, 'lookup_skipped', false);
end $$;

-- 5.3 Record progress (whitelisted columns only) — used right after the
--     Drive upload so recovery never uploads the same PDF twice.
create or replace function public.do_ocr_log_progress(p_processing_id text, p_patch jsonb)
returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  update public.delivery_order_ocr_audit_log set
    google_drive_file_id     = coalesce(p_patch->>'google_drive_file_id', google_drive_file_id),
    google_drive_folder_id   = coalesce(p_patch->>'google_drive_folder_id', google_drive_folder_id),
    google_drive_filename    = coalesce(p_patch->>'google_drive_filename', google_drive_filename),
    google_drive_uploaded_at = coalesce((p_patch->>'google_drive_uploaded_at')::timestamptz, google_drive_uploaded_at),
    submission_context       = case when p_patch ? 'google_drive_file_id'
                                    then coalesce(submission_context,'{}'::jsonb)
                                         || jsonb_build_object('google_drive_file_id', p_patch->>'google_drive_file_id',
                                                               'google_drive_filename', p_patch->>'google_drive_filename')
                                    else submission_context end,
    updated_at               = now()
  where processing_id = p_processing_id;
  return jsonb_build_object('ok', found);
end $$;

-- 5.4 Conditional warehouse confirmation. The ONLY function that sets
--     confirm_delivery_order_close_by_warehouse = true.
--     ERP fields are read, never written.
create or replace function public.do_ocr_confirm_warehouse(
  p_processing_id text, p_delivery_order_id text, p_delivery_order_no text)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_row   public.delivery_order%rowtype;
  v_cnt   int;
  v_audit public.delivery_order_ocr_audit_log%rowtype;
  v_res   text;
begin
  select * into v_audit from public.delivery_order_ocr_audit_log where processing_id = p_processing_id;
  if not found then
    return jsonb_build_object('result','UNKNOWN_PROCESSING_ID');
  end if;
  if v_audit.google_drive_file_id is null then
    return jsonb_build_object('result','DRIVE_NOT_STORED');   -- never confirm before PDF is safely stored
  end if;

  select count(*) into v_cnt from public.delivery_order
   where public.do_ocr_normalise_do_no(delivery_order_no) = public.do_ocr_normalise_do_no(p_delivery_order_no);
  if v_cnt <> 1 then
    v_res := case when v_cnt = 0 then 'NOT_FOUND' else 'NOT_UNIQUE' end;
  else
    select * into v_row from public.delivery_order where id::text = p_delivery_order_id for update;
    if not found then
      v_res := 'NOT_FOUND';
    elsif public.do_ocr_normalise_do_no(v_row.delivery_order_no) <> public.do_ocr_normalise_do_no(p_delivery_order_no) then
      v_res := 'DO_MISMATCH';
    elsif v_row.confirm_delivery_order_close_by_warehouse is true then
      v_res := case when v_audit.confirmation_status = 'CONFIRMED' then 'CONFIRMED' else 'ALREADY_CONFIRMED' end;
    elsif coalesce(v_row.process_delivery_status_by_erp,false) or coalesce(v_row.confirm_delivery_order_close_by_erp,false) then
      v_res := 'ERP_STATE_CONFLICT';
    else
      update public.delivery_order
         set confirm_delivery_order_close_by_warehouse = true
       where id::text = p_delivery_order_id
         and confirm_delivery_order_close_by_warehouse is distinct from true;
      v_res := 'CONFIRMED';
      select * into v_row from public.delivery_order where id::text = p_delivery_order_id;
    end if;
  end if;

  update public.delivery_order_ocr_audit_log
     set confirmation_status = v_res,
         delivery_order_id   = coalesce(p_delivery_order_id, delivery_order_id),
         erp_processing_status = case when v_row.id is not null then
             'process_by_erp=' || coalesce(v_row.process_delivery_status_by_erp::text,'null') ||
             ';close_by_erp=' || coalesce(v_row.confirm_delivery_order_close_by_erp::text,'null')
           else erp_processing_status end,
         updated_at = now()
   where processing_id = p_processing_id;

  return jsonb_build_object(
    'result', v_res,
    'delivery_order_id', v_row.id,
    'delivery_order_no', v_row.delivery_order_no,
    'confirm_delivery_order_close_by_warehouse', v_row.confirm_delivery_order_close_by_warehouse,
    'process_delivery_status_by_erp', v_row.process_delivery_status_by_erp,
    'confirm_delivery_order_close_by_erp', v_row.confirm_delivery_order_close_by_erp,
    'ocr_match_threshold', v_row.ocr_match_threshold);
end $$;

-- 5.5 Finalise a processed submission (audit + extraction store)
create or replace function public.do_ocr_finalise(p_processing_id text, p jsonb)
returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  update public.delivery_order_ocr_audit_log set
    delivery_order_id          = coalesce(p->>'delivery_order_id', delivery_order_id),
    extracted_delivery_order_no= p->>'extracted_delivery_order_no',
    extracted_customer_name    = p->>'extracted_customer_name',
    ocr_confidence             = (p->>'ocr_confidence')::numeric,
    extraction_confidence      = (p->>'extraction_confidence')::numeric,
    match_score                = (p->>'match_score')::numeric,
    minimum_match_threshold    = (p->>'minimum_match_threshold')::numeric,
    score_breakdown            = p->'score_breakdown',
    signature_status           = p->>'signature_status',
    page_count                 = (p->>'page_count')::int,
    validation_status          = p->>'validation_status',
    validation_reasons         = coalesce(p->'validation_reasons','[]'::jsonb),
    validation_warnings        = coalesce(p->'validation_warnings','[]'::jsonb),
    confirmation_status        = coalesce(p->>'confirmation_status', confirmation_status),
    erp_processing_status      = coalesce(p->>'erp_processing_status', erp_processing_status),
    manual_review_status       = case when p->>'validation_status' = 'MANUAL_REVIEW' then 'OPEN' else manual_review_status end,
    notification_text          = p->>'notification_text',
    notification_chat_id       = coalesce((p->>'notification_chat_id')::bigint, notification_chat_id),
    processing_status          = 'COMPLETED',
    error_stage = null, error_code = null, error_message = null, error_is_transient = null, next_retry_at = null,
    ocr_duration_ms            = (p->>'ocr_duration_ms')::bigint,
    processing_completed_at    = now(),
    processing_duration_ms     = (extract(epoch from (now() - processing_started_at)) * 1000)::bigint,
    updated_at                 = now()
  where processing_id = p_processing_id;

  insert into public.delivery_order_ocr_extraction
    (processing_id, ocr_engine, ocr_full_text, ocr_pages, llm_output, field_confidence, lookup_snapshot)
  values
    (p_processing_id, p->>'ocr_engine', p->>'ocr_full_text', p->'ocr_pages', p->'llm_output',
     p->'field_confidence', p->'lookup_snapshot')
  on conflict (processing_id) do update set
    ocr_engine = excluded.ocr_engine, ocr_full_text = excluded.ocr_full_text, ocr_pages = excluded.ocr_pages,
    llm_output = excluded.llm_output, field_confidence = excluded.field_confidence,
    lookup_snapshot = excluded.lookup_snapshot, updated_at = now();

  return jsonb_build_object('ok', true);
end $$;

-- 5.6 Record a processing error with exponential backoff scheduling
create or replace function public.do_ocr_record_error(p_processing_id text, p jsonb)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_permanent boolean := coalesce((p->>'is_permanent')::boolean, false);
begin
  update public.delivery_order_ocr_audit_log set
    processing_status  = case when v_permanent then 'EXCEPTION_PERMANENT' else 'ERROR_PENDING_RECOVERY' end,
    validation_status  = 'PROCESSING_ERROR',
    error_stage        = p->>'error_stage',
    error_code         = p->>'error_code',
    error_message      = left(p->>'error_message', 2000),
    error_is_transient = (p->>'is_transient')::boolean,
    retry_count        = coalesce((p->>'retry_count')::int, retry_count),
    next_retry_at      = case when v_permanent then null else (p->>'next_retry_at')::timestamptz end,
    notification_text  = coalesce(p->>'notification_text', notification_text),
    updated_at         = now()
  where processing_id = p_processing_id
    and processing_status not in ('COMPLETED');   -- never downgrade a completed submission
  return jsonb_build_object('ok', found);
end $$;

-- 5.7 Claim submissions due for recovery (SKIP LOCKED = safe for parallel runners).
--     Also rescues rows stuck in PROCESSING / RECOVERY_IN_PROGRESS (crash mid-run).
create or replace function public.do_ocr_claim_recoverable(
  p_limit int default 5, p_max_retries int default 5, p_stuck_minutes int default 30)
returns setof jsonb
language plpgsql security definer set search_path = public as $$
begin
  update public.delivery_order_ocr_audit_log
     set processing_status = 'ERROR_PENDING_RECOVERY',
         error_code = coalesce(error_code, 'STUCK_PARTIAL_COMPLETION'),
         next_retry_at = now(), updated_at = now()
   where processing_status in ('PROCESSING','RECOVERY_IN_PROGRESS')
     and updated_at < now() - make_interval(mins => p_stuck_minutes);

  update public.delivery_order_ocr_audit_log
     set processing_status = 'EXCEPTION_PERMANENT', updated_at = now()
   where processing_status = 'ERROR_PENDING_RECOVERY' and retry_count >= p_max_retries;

  return query
  with due as (
    select id from public.delivery_order_ocr_audit_log
     where processing_status = 'ERROR_PENDING_RECOVERY'
       and coalesce(next_retry_at, now()) <= now()
       and retry_count < p_max_retries
     order by next_retry_at nulls first
     limit p_limit
     for update skip locked)
  update public.delivery_order_ocr_audit_log a
     set processing_status = 'RECOVERY_IN_PROGRESS', updated_at = now()
    from due where a.id = due.id
  returning jsonb_build_object(
     'processing_id', a.processing_id,
     'retry_count', a.retry_count,
     'ctx', a.submission_context || jsonb_build_object('retry_count', a.retry_count, 'is_recovery', true));
end $$;

-- 5.8 Notification retry (never repeats the DB update — only re-sends text)
create or replace function public.do_ocr_mark_notification(p_processing_id text, p_status text, p_error text default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  update public.delivery_order_ocr_audit_log set
    notification_status     = p_status,
    notification_attempts   = notification_attempts + 1,
    notification_last_error = case when p_status = 'FAILED' then left(p_error, 1000) else null end,
    updated_at              = now()
  where processing_id = p_processing_id;
  return jsonb_build_object('ok', found);
end $$;

create or replace function public.do_ocr_claim_failed_notifications(p_limit int default 10, p_max_attempts int default 6)
returns setof jsonb
language sql security definer set search_path = public as $$
  select jsonb_build_object('processing_id', processing_id,
                            'chat_id', notification_chat_id,
                            'text', notification_text,
                            'attempts', notification_attempts)
    from public.delivery_order_ocr_audit_log
   where notification_status = 'FAILED'
     and notification_text is not null and notification_chat_id is not null
     and notification_attempts < p_max_attempts
   order by updated_at
   limit p_limit
$$;

-- Lock down: only service_role may execute
do $$
declare f text;
begin
  foreach f in array array[
    'do_ocr_register_submission(jsonb)',
    'do_ocr_lookup_delivery_order(text)',
    'do_ocr_log_progress(text,jsonb)',
    'do_ocr_confirm_warehouse(text,text,text)',
    'do_ocr_finalise(text,jsonb)',
    'do_ocr_record_error(text,jsonb)',
    'do_ocr_claim_recoverable(int,int,int)',
    'do_ocr_mark_notification(text,text,text)',
    'do_ocr_claim_failed_notifications(int,int)']
  loop
    execute format('revoke all on function public.%s from public, anon, authenticated', f);
    execute format('grant execute on function public.%s to service_role', f);
  end loop;
end $$;

-- ---------------------------------------------------------------------
-- 6. KPI views (connect Tableau / Power BI to these)
-- ---------------------------------------------------------------------
drop view if exists public.v_do_ocr_kpi_daily;
create view public.v_do_ocr_kpi_daily as
select
  date_trunc('day', created_at at time zone 'Asia/Singapore')::date            as day,
  count(*)                                                                      as total_received,
  count(*) filter (where processing_status = 'COMPLETED')                       as total_processed,
  count(*) filter (where processing_status = 'COMPLETED' and validation_status = 'APPROVED')      as approved,
  count(*) filter (where processing_status = 'COMPLETED' and validation_status = 'REJECTED')      as rejected,
  count(*) filter (where processing_status = 'COMPLETED' and validation_status = 'MANUAL_REVIEW') as manual_review,
  count(*) filter (where processing_status = 'REJECTED_INTAKE')                 as intake_rejections,
  count(*) filter (where processing_status = 'DUPLICATE')                       as duplicates,
  round(100.0 * count(*) filter (where processing_status = 'COMPLETED' and validation_status = 'APPROVED')
        / nullif(count(*) filter (where processing_status = 'COMPLETED'),0), 2) as auto_approval_rate_pct,
  round(100.0 * count(*) filter (where processing_status = 'COMPLETED' and validation_status = 'REJECTED')
        / nullif(count(*) filter (where processing_status = 'COMPLETED'),0), 2) as rejection_rate_pct,
  round(100.0 * count(*) filter (where processing_status = 'COMPLETED' and validation_status = 'MANUAL_REVIEW')
        / nullif(count(*) filter (where processing_status = 'COMPLETED'),0), 2) as manual_review_rate_pct,
  count(*) filter (where error_stage = 'OCR')                                   as ocr_failures,
  count(*) filter (where error_stage like 'LLM%')                               as llm_failures,
  count(*) filter (where error_stage like 'SUPABASE%')                          as supabase_failures,
  count(*) filter (where error_stage = 'GOOGLE_DRIVE')                          as drive_failures,
  count(*) filter (where notification_status = 'FAILED')                        as notification_failures,
  round(avg(ocr_duration_ms))                                                   as avg_ocr_ms,
  round(avg(processing_duration_ms))                                            as avg_end_to_end_ms,
  round(avg(match_score), 2)                                                    as avg_match_score
from public.delivery_order_ocr_audit_log
group by 1;

create or replace view public.v_do_ocr_manual_review_backlog as
select processing_id, extracted_delivery_order_no, extracted_customer_name, match_score,
       minimum_match_threshold, signature_status, validation_reasons, google_drive_file_id,
       telegram_username, created_at
  from public.delivery_order_ocr_audit_log
 where validation_status = 'MANUAL_REVIEW' and coalesce(manual_review_status,'OPEN') = 'OPEN'
 order by created_at;

-- ERP status consistency: warehouse-confirmed DOs with ERP flags in unexpected state,
-- and ERP-closed DOs that were never warehouse-confirmed.
create or replace view public.v_do_ocr_erp_consistency as
select d.id, d.delivery_order_no,
       d.confirm_delivery_order_close_by_warehouse,
       d.process_delivery_status_by_erp,
       d.confirm_delivery_order_close_by_erp,
       case
         when coalesce(d.confirm_delivery_order_close_by_erp,false) and d.confirm_delivery_order_close_by_warehouse is not true
           then 'ERP_CLOSED_WITHOUT_WAREHOUSE_CONFIRMATION'
         when coalesce(d.confirm_delivery_order_close_by_erp,false) and not coalesce(d.process_delivery_status_by_erp,false)
           then 'ERP_CLOSED_WITHOUT_ERP_PROCESSING'
         else 'OK'
       end as consistency_status
  from public.delivery_order d;