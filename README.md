# Lux Lotus Seafood Wholesale

A private, server-rendered business portal foundation built with FastAPI, Jinja2 and Supabase. Authentication uses the existing `users_list` custom credential workflow, while navigation and module authorization come from `users_menu_list` on every request.

## Features

- Responsive login and workspace UI with locally stored SVG branding.
- HttpOnly, signed, eight-hour session cookie; `SameSite=Lax`; `Secure` enabled in production.
- CSRF tokens for login and logout, session replacement at login, and in-process login throttling.
- Password verification for Argon2 and bcrypt hashes. Unknown/malformed formats fail closed.
- Role and menu permissions are reloaded from Supabase on each protected request.
- Implemented module placeholders remain inaccessible until their path appears in the authenticated role's menu rows.
- Mock-backed tests run without production Supabase credentials.
- Purchaser quotation uploads are size-limited and stored under the local `uploads/customer_quotes/` folder; file names are randomized. The selected approval status is returned in the confirmation but is not written to Supabase because no upload-record schema was provided.

## Requirements and setup (Windows PowerShell)

Python 3.10 or later (3.12 recommended) is suitable. From this project directory:

```powershell
py -3 -m venv .venv
.\.venv\Scripts\Activate.ps1
python -m pip install --upgrade pip
pip install -r requirements.txt
Copy-Item .env.example .env
```

The project workspace is configured to select `.venv\Scripts\python.exe` and activate it in new VS Code terminals. If VS Code already has another interpreter selected, open **Python: Select Interpreter** from the Command Palette and choose the interpreter under this project's `.venv` folder. In PowerShell, confirm the active interpreter with `python -c "import sys; print(sys.executable)"`; its path should end in `.venv\Scripts\python.exe`.

Edit `.env` locally. Supply `SUPABASE_URL`, a server-side `SUPABASE_SERVICE_ROLE_KEY`, a long random `SESSION_SECRET_KEY`, and `ENVIRONMENT=development`. Generate a session secret with:

```powershell
python -c "import secrets; print(secrets.token_urlsafe(48))"
```

Never put the service-role key in browser code, commit `.env`, or use the service-role key for a client-side Supabase connection. Rotate any key that has been exposed in a source file or chat. This application does not use the older standalone scripts' embedded Supabase values.

### Quotation to ERPNext Sales Order scheduler

The scheduler forwards pending quotation records to n8n, stores successful quotation metadata in `customer_order`, then creates and submits an ERPNext `Sales Order` using ERPNext's normal submit method. It also submits a matching draft left by an earlier run, and treats an already-submitted matching order as complete. After submission, it emails purchaser accounts from `users_list`, downloads the ERPNext Sales Order PDF, and emails it to the matching `customer_master` row (`cust_id`, with an email in `email_address`, `email`, `email_id`, or `email_addr`). The tracker is marked processed after both emails succeed. Configure `N8N_CUST_ORDER_WEBHOOK_UAT_URL`, `ERPNEXT_BASE_URL`, `ERPNEXT_API_KEY`, `ERPNEXT_API_SECRET`, and the SMTP settings shown in `.env.example`. The ERPNext API user needs permission to read, create, print, and submit Sales Orders, and the ERPNext server must use HTTPS. The background scheduler cannot access a purchaser's browser login session, so purchaser notifications go to email addresses in `users_list`. Each item needs `item_code`, `qty`, `rate`, and `delivery_date`; the answer also needs `customer`, `transaction_date`, and `po_no`, plus `parent_file_id`, `customer_id`, `customer_coy_name`, and `quotation_no` for `customer_order`. The scheduler checks for an existing Sales Order with the same customer and PO number before creating one. ERPNext must already contain the referenced customer and item codes.

## Database assumptions

The application expects these exact table and column names (case-sensitive PostgREST identifiers where applicable):

`users_list`: `Id`, `email`, `user_id`, `password_hash`, `user_role`.

`users_menu_list`: `id`, `created_at`, `user_role`, `menu_item_name`, `menu_item_order_no`, `menu_item_url`. Menu order uses `menu_item_order_no`, with `id` as a stable tie-breaker. Purchaser menu URLs are stored in Supabase as `Purchaser/purchaser_chat_bot.html` and `Purchaser/upload_cust_quote.html`; the corresponding explicit FastAPI routes enforce the current role/menu authorization before rendering either page.

It does not assume or modify `user_role_menu`, add status/order columns, or insert menu entries. This workspace has no schema export or safe schema inspection result, so verify the actual Supabase schema and RLS before configuring production. The app uses the service role from the backend, which bypasses RLS; restrict that key to this trusted server and apply suitable RLS to all client-facing access. No schema changes are performed automatically.

### Purchaser customer orders

The customer order listing uses the live-checked relationship `customer_order.file_id = customer_quotation_file_tracker.id` (both IDs were returned as integers by Supabase). The REST schema cache exposed no foreign-key relationship between these tables. Before using the listing, run [`docs/purchaser_customer_orders.sql`](docs/purchaser_customer_orders.sql) in the intended Supabase project's SQL editor. It adds server-side search/pagination and purchaser-only backend RPC functions; the delete function validates selected pairs and deletes both records in one transaction. Review database constraints and back up production data before enabling deletion.

### Password hash compatibility

Stored hashes must be standard Argon2 (`$argon2...`) or bcrypt (`$2a$`, `$2b$`, `$2y$`). If your records use Supabase Auth hashes, PBKDF2, plaintext, or another custom format, those cannot be used by this verifier. Confirm your format and migrate users through a controlled password reset/re-hash to Argon2id or bcrypt. Do not weaken verification to accommodate an unknown format. The app does not authenticate with Supabase Auth because the requested `users_list.password_hash` workflow is the explicitly specified source of credentials.

## Run locally

```powershell
.\.venv\Scripts\python.exe -m uvicorn app.main:app --reload --host 127.0.0.1 --port 8000
```

Open `http://127.0.0.1:8000`. Without valid database settings, login reports service unavailability; no fake account is created. HTTPS is required in production, with `ENVIRONMENT=production` behind a trusted TLS-terminating proxy. Use a production ASGI server configuration, secure secret storage, log access controls, and a shared rate-limit store if running multiple workers (the included limiter is process-local).

## Tests

```powershell
pytest
```

Tests mock user and menu repositories, so they do not contact Supabase or require production credentials.

## Role-based access

After password verification, the backend stores only `user_id` in the signed session. It reloads that account's current `user_role` from `users_list` and selects menu rows by that role. Only URLs in the explicit implemented route allowlist can render a module placeholder, and the URL must also occur in that role's current `users_menu_list` rows. Hiding a link is not used as authorization. Add business functionality only behind an explicit server route and permission check. Menu URLs outside the internal path shape or containing traversal are ignored.

## Troubleshooting

- **Sign-in unavailable:** check the four `.env` settings, Supabase availability, and backend connectivity. Details remain in server logs, not the browser.
- **Invalid credentials for a known user:** verify `user_id`, non-empty `user_role`, and that `password_hash` is supported Argon2/bcrypt; check the `users_list` field names.
- **No module links:** add intentional role-to-menu rows in `users_menu_list`; the application does not seed examples.
- **403 on a menu path:** only the listed implemented paths are enabled. Confirm the exact URL and role assignment.
- **PostgREST table/column errors:** compare the deployed schema with the assumptions above; no migration is run by this app.
- **Production sessions rejected:** ensure a stable long `SESSION_SECRET_KEY` is shared across instances and traffic uses HTTPS.

## Project layout

`app/main.py` defines routes and session handling; `app/repositories/` owns data access; `app/security.py` verifies hashes and validates paths; `app/templates/` and `app/static/` contain presentation assets; `tests/` contains isolated mocked tests.
