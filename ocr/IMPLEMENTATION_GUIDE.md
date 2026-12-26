# Lux Lotus Seafood Wholesale — Telegram DO OCR Validation
Implementation guide · n8n + Supabase + Google Vision + Gemini + Google Drive

## 1. What was built (live in n8n)

| Workflow | ID | Role |
|---|---|---|
| **Lux Lotus – DO OCR Validation (Telegram → Supabase)** | `PJNgglx0bDt8vsel` | Main pipeline (63 nodes). Two entry points: Telegram Trigger and *Recovery Entry* (sub-workflow trigger used for reprocessing). |
| **Lux Lotus – DO OCR Recovery Scheduler** | `2MvXS1IhZuBKKtxE` | Every 10 min: re-runs due/stuck submissions (exponential backoff) and re-sends failed Telegram messages only. |
| **Lux Lotus – DO OCR Exception Handler** | `Fz4WXlazb82kURQF` | Error Trigger for unexpected failures + receiver for permanent errors. Alerts the admin on Telegram. Set as the error workflow of the other two. |

All three are **inactive** until you finish §2.

```
Telegram ─► Config ─► Normalise & validate attachment ─► RPC register (auth + dedupe, atomic)
                                                           ├─ DUPLICATE / UNAUTHORISED / INVALID_FILE ─► reply & stop
                                                           └─ ACCEPTED ─► ack ─► Begin Processing ◄── Recovery Entry
Begin ─► Telegram Get File ─► Verify PDF bytes ─► Google Vision OCR ─► Parse OCR (word confidences)
      ─► Gemini (PDF + OCR text → JSON) ─► Schema validation ─► RPC lookup (exact normalised DO no.)
      ─► Deterministic scoring & decision ─► Drive upload (all outcomes) ─► RPC record Drive file id
      ─► Switch: APPROVED → RPC conditional confirm → verify response
                 REJECTED / MANUAL_REVIEW → no delivery_order write
      ─► Build outcome ─► RPC finalise audit ─► Telegram user (+ supervisor for review)
Every external step ─error output─► tag ─► classify (transient/permanent, backoff) ─► RPC record error
      ─► notify user (first failure / permanent) ─► permanent → Exception Handler
```

## 2. Setup checklist

1. **Supabase** – run `01_supabase_setup.sql` in the SQL editor (idempotent; tested twice on Postgres 16). Then add your warehouse users:
   `insert into warehouse_telegram_users (telegram_user_id, telegram_username, full_name, role) values (…);`
2. **Supabase credential** – the existing *Supabase account* credential is attached to every RPC node. It must use the **service_role** key (RPCs are granted to `service_role` only).
3. **Workflow Config** node (main workflow) – set `config.supabase_url`, `config.supervisor_chat_id`, `config.admin_chat_id`. Same `supabase_url` in *Recovery Config*; `admin_chat_id` in *Exception Config*.
4. **Google Cloud Vision** – enable the Vision API, create an API key, then in node *OCR – Google Vision* create the credential **Google Cloud Vision API Key** (templated custom auth, header `x-goog-api-key: <key>`).
5. **Gemini** – uses your *Google Gemini(PaLM) Api account*; model `models/gemini-2.5-flash` (change in the node if you prefer another).
6. **Google Drive** – uses *Google Drive account*; target folder `1JZsGDq8M9oouGWfYNdly96b2wkIU_QT6` (that account needs write access).
7. Activate **Exception Handler** → **Main** → **Recovery Scheduler**. Telegram allows one webhook per bot, so don't run another Telegram Trigger on the same bot.

## 3. Supabase design (`01_supabase_setup.sql`)

- `delivery_order`: adds (if missing) `confirm_delivery_order_close_by_warehouse`, `process_delivery_status_by_erp` (default false), `ocr_match_threshold numeric(5,2)` default **95.00** (0–100 check), `confirm_delivery_order_close_by_erp` (default false). Existing values are never overwritten. Expression index on the normalised DO number.
- `warehouse_telegram_users`: authorised senders (role WAREHOUSE / SUPERVISOR / ADMIN).
- `delivery_order_ocr_audit_log`: one row per submission, with all suggested fields plus Telegram metadata, Drive ids, score breakdown, reasons/warnings, notification state, retry/backoff fields and timings.
- `delivery_order_ocr_extraction`: OCR text, page results, LLM JSON, field confidences, lookup snapshot. Kept **separate** from the operational log so document content can be restricted.
- RLS enabled on all new tables, no anon/authenticated policies.

| RPC | Purpose |
|---|---|
| `do_ocr_register_submission(p)` | Authorisation, intake result, duplicate check (chat+message id, then file_unique_id), audit row creation — one transaction under an advisory lock. |
| `do_ocr_lookup_delivery_order(no)` | Exact match on `upper(remove-whitespace(no))` only; returns `match_count` + full rows (≤5). |
| `do_ocr_log_progress(id, patch)` | Stores the Drive file id immediately after upload (prevents re-upload on recovery). |
| `do_ocr_confirm_warehouse(id, do_id, do_no)` | **The only writer** of `confirm_delivery_order_close_by_warehouse = true`. Row lock; refuses if Drive id not stored, DO not unique, DO mismatch, already confirmed, or ERP flags already set. Idempotent for the same processing id. Never writes ERP fields or the threshold. |
| `do_ocr_finalise(id, p)` | Writes final audit + extraction rows. |
| `do_ocr_record_error(id, p)` | ERROR_PENDING_RECOVERY with `next_retry_at`, or EXCEPTION_PERMANENT. Never touches a COMPLETED row. |
| `do_ocr_claim_recoverable(…)` | `FOR UPDATE SKIP LOCKED` claim of due retries; rescues rows stuck in PROCESSING > 30 min. |
| `do_ocr_mark_notification` / `do_ocr_claim_failed_notifications` | Notification-only retry. |

KPI views: `v_do_ocr_kpi_daily` (received, processed, approval/rejection/review rates, failures by stage, duplicates, avg OCR & end-to-end ms, avg score), `v_do_ocr_manual_review_backlog`, `v_do_ocr_erp_consistency`. Point Tableau / Power BI at these.

### Field outcomes

| Outcome | warehouse confirm | process_by_erp | ocr_match_threshold | close_by_erp |
|---|---|---|---|---|
| APPROVED | **true** (via RPC) | unchanged (false) | unchanged (95.00) | unchanged (false) |
| MANUAL_REVIEW / PROCESSING_ERROR | not written | unchanged | unchanged | unchanged |
| REJECTED | not written* | unchanged | unchanged | unchanged |

\*Rejection only happens when a reliably-read DO number does not exist, so there is no target record to set `false` on. The workflow never sets `false`; add that only if the business defines an authorised rule.

## 4. Confidence scores — three separate numbers

| Score | Source | Stored as |
|---|---|---|
| **OCR confidence** | Mean word confidence returned by Google Vision (0–100) | `ocr_confidence` |
| **Extraction confidence** | Independently calculated: % of LLM-extracted fields that are found verbatim in the OCR word stream (grounding). Per-field OCR confidence = mean confidence of the OCR words covering the value. | `extraction_confidence`, `field_confidence` |
| **Database match score** | Deterministic engine (below) | `match_score` |

Any number the LLM tries to supply is discarded; `ocr_confidence` is overwritten from OCR and `extraction_confidence` from the engine.

## 5. Deterministic matching engine (`src/scoring_engine.js`)

Weights: customer 35 · delivery date 25 · delivery address 15 · PO number 15 · completeness 10.

**Optional-field policy (explicit):**
- Field present on the record, missing on the document → **0 points** (counts in the denominator).
- Field absent on the record (or PO absent on both sides) → **NOT_VERIFIABLE**, excluded from the denominator — never counted as a match.
- Customer is always required; if the record has neither ID nor name → manual review.
- Customer: ID equality wins; otherwise token-sorted Levenshtein on names with company suffixes removed (≥0.92 full credit, <0.80 = conflict).
- Date: parsed to ISO (DD/MM/YYYY by default), exact equality.
- Address: Dice token similarity with abbreviation normalisation (≥0.85 full credit, otherwise proportional).
- Score = earned ÷ applicable × 100, rounded to 2 dp; passes when **≥ threshold** (from `delivery_order.ocr_match_threshold`, fallback config 95).

**Hard gates (cannot be compensated by score):** DO number extracted, present in OCR text, DO-field OCR confidence ≥ 85, single DO candidate, exactly one DB record, exact normalised match, document OCR confidence ≥ 80, signature `present`, no customer/date conflicts, no LLM-reported conflicts, not already confirmed, ERP flags not already set, all pages OCR'd.

**Decision:** REJECTED only when a reliably-read DO number does not exist. APPROVED only when every gate passes and score ≥ threshold. Everything else → MANUAL_REVIEW. Approval still needs the Drive upload and a verified `CONFIRMED` response from the RPC; any other response downgrades to MANUAL_REVIEW.

All thresholds are editable in **Workflow Config**.

## 6. LLM prompt (Gemini, node *LLM – Interpret Delivery Order*)

Full text in `src/llm_prompt.txt`. Key rules: never invent or "correct" values; copy identifiers character-for-character; list every DO number seen and null the field if several; report contradictions; **no confidence numbers**; signature = present / absent / uncertain (presence only, never authenticity); ISO dates only when unambiguous, with raw text in `raw_values`; JSON only. Output is validated by *Validate LLM JSON Schema*; invalid output is a processing error (retried), never a rejection.

Schema (superset of the required one): `delivery_order_no`, `delivery_order_no_candidates[]`, `document_date`, `customer_name`, `customer_id`, `customer_address`, `customer_po_no`, `delivery_date`, `delivery_address`, `delivery_items[] {description, quantity, unit_of_measurement}`, `signature_status`, `signature_page`, `signature_remarks`, `raw_values{}`, `missing_fields[]`, `conflicts[]`, `validation_warnings[]`. The workflow adds `processing_id`, `signature_present` (= status is present), `ocr_confidence`, `extraction_confidence`, `validation_status: PENDING`.

## 7. Google Drive

- Uploaded for every outcome once the PDF passes integrity checks; the original binary from Telegram is uploaded unchanged.
- Filename: `DO_<DO No>_<YYYYMMDD SGT>_<APPROVED|REJECTED|PENDING_REVIEW>_<5-char Processing suffix>.pdf` — the suffix prevents overwrites.
- Drive file properties: `processing_id`, `delivery_order_no`, `validation_status`.
- Drive id, folder, filename and time are written to the audit row right after upload. A recovery run skips the upload if the id exists.
- Confirmation is impossible without a stored Drive id (enforced in SQL too).

## 8. Telegram messages

Acknowledgement, APPROVED, REJECTED, PENDING REVIEW and PROCESSING ERROR texts follow the specification verbatim, with a `Ref: <Processing ID>` line added. Extra replies: duplicate submission, unauthorised user, invalid file/format. The supervisor gets a detailed review card (reasons, score, OCR confidence, signature status, Drive link). The admin gets exception alerts.

## 9. Error handling & recovery

- Node-level retries: 3 tries / 5 s on every external call (Telegram, Vision, Gemini, Drive, Supabase).
- Workflow-level: each failure is tagged by stage → *Classify Processing Error*. 401/403/404/422/permission-type errors are permanent, while timeouts, 5xx and 429 are transient. Backoff is `2 min × 2^(n-1)`, capped at 60 min, for up to 5 retries.
- Transient errors set `ERROR_PENDING_RECOVERY` + `next_retry_at`. The Recovery Scheduler re-runs the main workflow with the **same Processing ID**, re-downloading by Telegram file id.
- Permanent errors go to `EXCEPTION_PERMANENT` and the Exception Handler alerts the admin. Nothing is discarded, and the audit row keeps the file id for manual reprocessing (reset `processing_status='ERROR_PENDING_RECOVERY', retry_count=0`).
- Crash mid-run is handled two ways: the Error Trigger alerts the admin, and stuck rows (>30 min) are picked up automatically.
- Supabase down → processing error, never rejection. Drive down → no confirmation. Telegram send fails after the DB update → notification marked FAILED and re-sent alone.
- Concurrency: advisory lock at intake; a row lock plus an `is distinct from true` guard in confirm. A second concurrent submission gets ALREADY_CONFIRMED and goes to manual review.

## 10. Sample input / output

Telegram trigger (excerpt):
```json
{"message":{"message_id":77,"chat":{"id":5550001},"from":{"id":111,"username":"warehouse_ali"},
 "document":{"file_name":"DO-2026-00123.pdf","mime_type":"application/pdf","file_id":"BQAC…","file_unique_id":"AgAD…","file_size":245000}}}
```
Validated LLM JSON:
```json
{"processing_id":"DOP-20261213-4812-K3F9Q","delivery_order_no":"DO-2026-00123","customer_name":"Ocean Fresh Pte Ltd",
 "customer_id":"C001","delivery_date":"2026-12-12","delivery_address":"12 Jurong Port Road Singapore 619094",
 "customer_po_no":"PO-7788","signature_present":true,"signature_status":"present","signature_page":1,
 "ocr_confidence":96.4,"extraction_confidence":null,"missing_fields":[],"validation_warnings":[],"validation_status":"PENDING"}
```
Engine output (excerpt):
```json
{"decision":"APPROVED","match_score":100,"minimum_match_threshold":95,"threshold_source":"delivery_order.ocr_match_threshold",
 "ocr_confidence":96.4,"extraction_confidence":100,"signature_status":"present","delivery_order_id":"42",
 "score_breakdown":{"customer":{"weight":35,"status":"MATCH","points":35,"basis":"customer_id"},
   "delivery_date":{"weight":25,"status":"MATCH","points":25},"delivery_address":{"weight":15,"status":"MATCH","points":15},
   "customer_po_no":{"weight":15,"status":"MATCH","points":15},"completeness":{"weight":10,"status":"MATCH","points":10}},
 "reasons":[],"warnings":[]}
```
Confirm RPC response:
```json
{"result":"CONFIRMED","delivery_order_id":42,"confirm_delivery_order_close_by_warehouse":true,
 "process_delivery_status_by_erp":false,"confirm_delivery_order_close_by_erp":false,"ocr_match_threshold":95.00}
```

## 11. Test scenarios & expected results

Engine scenarios are automated in `tests/run_scoring_tests.js` (20/20 pass). The Code-node chain is simulated end-to-end in `tests/pipeline_sim.js`, and the SQL RPCs were exercised on Postgres 16.

| # | Scenario | Expected | Verified |
|---|---|---|---|
| 1 | Valid signed DO, ≥99% | APPROVED, warehouse=true, ERP unchanged | engine T01 + SQL |
| 2 | Exactly 95% | APPROVED (≥ threshold) | T02 (95.00) |
| 3 | 94% | MANUAL_REVIEW | T03 (94.00) |
| 4 | Incorrect DO (reliably read, not in DB) | REJECTED, no DB write | T04 |
| 5 | Customer name mismatch | MANUAL_REVIEW (CUSTOMER_NAME_CONFLICT) | T05 |
| 6 | Missing signature | MANUAL_REVIEW (SIGNATURE_ABSENT) | T06 |
| 7 | Unclear handwriting / low OCR | MANUAL_REVIEW | T07, T13 |
| 8 | Unreadable / corrupted / encrypted PDF | REJECTED (invalid file), not uploaded | sim |
| 9 | Duplicate Telegram submission | "already received" reply, no processing | SQL |
| 10 | DO already confirmed | MANUAL_REVIEW (ALREADY_CONFIRMED) | T09 + SQL |
| 11 | Multiple Supabase records | MANUAL_REVIEW | T10 |
| 12 | OCR failure | PROCESSING ERROR, retry with backoff | sim |
| 13 | LLM failure / malformed JSON | PROCESSING ERROR, retried | sim |
| 14 | Supabase unavailable | PROCESSING ERROR (never rejection) | design |
| 15 | Drive upload failure | PROCESSING ERROR, no confirmation | design + SQL `DRIVE_NOT_STORED` |
| 16 | Telegram notification failure | DB not re-updated; notification resent by scheduler | design |
| 17 | Concurrent same DO | one CONFIRMED, other MANUAL_REVIEW | SQL row lock + sim |
| + | LLM-invented DO, ambiguous DO, ERP already set, date conflict, threshold 98 | MANUAL_REVIEW | T11, T16, T15, T14, T20 |

Rows marked "design" still need a live end-to-end run once credentials are set. Run the 17 scenarios with real PDFs before go-live.

## 12. Known limits / decisions to confirm

- Vision's synchronous `files:annotate` reads ≤5 pages. Longer DOs go to manual review (switch to async GCS batch if needed).
- Signature detection is visual presence only (Gemini). It never establishes authenticity.
- If a confirmation race downgrades an approval, the Drive filename still carries `APPROVED`. The audit row is authoritative.
- If the Drive-id write fails right after upload, a recovery run may upload a second copy (same name + properties, so it's easy to spot).
- `delivery_order.id` is compared as text so the RPCs work with bigint or uuid keys.
- The exported JSON in `export/` references these instance's workflow/credential IDs. Remap them if you import elsewhere.
