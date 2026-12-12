# PBB Employee Lookup Portal

**Schools Division of Escalante City**

A lightweight, temporary, mobile-first web application allowing authorized employees to privately verify their Performance-Based Bonus (PBB) details using a shared 6-digit PIN.

---

## Project Structure

```text
pbb-lookup-portal/
├── public/                  # Static frontend (HTML5, CSS3, Vanilla JS)
│   ├── index.html
│   ├── styles.css
│   ├── app.js
│   └── _headers             # Cloudflare Pages security headers
├── worker/                  # Cloudflare Worker backend
│   ├── wrangler.toml        # Worker + static asset & expiration config
│   └── src/
│       ├── index.js         # Auth, rate limiting, search, and lookup API
│       └── data.js          # Private server-side dataset (auto-generated)
├── data/
│   └── pbb_source.tsv       # Controlled export from Excel Sheet1 (private)
└── scripts/
    ├── import-pbb-data.ps1  # Generates worker/src/data.js from TSV/CSV
    ├── test-portal.ps1      # Validates all 818 records & security rules
    └── local-dev-server.ps1 # Local Windows preview server (PowerShell)
```

---

## Phase 1 – Source Excel Audit Summary

- **Worksheets:** `Sheet1` (active data, rows 1–819), `Sheet2` (empty)
- **Total Employee Records:** `818` (`NO.` 1 through 818)
- **Missing Values:** `0` across all 7 columns
- **Duplicate Names:** `0` exact or whitespace-normalized duplicates
- **Unique Schools / Stations:** `37` (`SDO PROPER` + 36 schools)
- **Observed Data Quirks (handled without altering source values):**
  - 13 employee names contain double spaces (e.g., `PONSICA, NORLET  DE JESUS`).
  - Minor spacing/diacritic variations (e.g., `TABOTABO, J OE-ANN EVA`, `LAŃOHAN` vs `CAÑETE`).
  - Backend search normalizes whitespace, punctuation, case, and `Ñ`/`Ń` -> `N` for matching, while displaying the exact original values from Excel.
- **Exact Field Mapping:**
  1. `SCHOOL / STATION` -> `SCHOOL / STATION`
  2. `SALARY GRADE AS OF DECEMBER 31, 2024` -> `SALARY GRADE AS OF DECEMBER 31, 2024`
  3. `STEP INCREMENT AS OF DECEMBER 31, 2024` -> `STEP INCREMENT AS OF DECEMBER 31, 2024`
  4. `MONTHLY SALARY AS OF DECEMBER 31, 2024` -> `MONTHLY SALARY AS OF DECEMBER 31, 2024`
  5. `PBB GROSS AMOUNT SUBJECT TO TAX DEDUCTIONS` -> `PBB GROSS AMOUNT SUBJECT TO TAX DEDUCTIONS`

---

## Controlled Data Import / Dataset Update

The application never connects directly to OneDrive or modifies the original Excel workbook. To update the dataset:

1. Export `Sheet1` from the Excel workbook to a UTF-8 CSV or TSV file.
2. Run the import script (example for CSV):
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\scripts\import-pbb-data.ps1 -InputPath .\data\updated.csv -Delimiter ","
   ```
3. Run the validation script to verify 100% record parity and security checks:
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\scripts\test-portal.ps1
   ```
4. Re-deploy the Worker (`npx wrangler deploy`).

---

## Deployment (Cloudflare Workers + Static Assets / Cloudflare Pages)

### 1. Configure Secrets (Required)

Never commit or hardcode the PIN or session secret in frontend code or `wrangler.toml`. Set them as encrypted Cloudflare Worker secrets:

```bash
cd worker
npx wrangler secret put ACCESS_PIN
# Enter the 6-digit numeric PIN (e.g., 246810)

npx wrangler secret put SESSION_SECRET
# Enter a strong random string (32+ characters)
```

### 2. Review Expiration & Control Variables (`worker/wrangler.toml`)

```toml
[vars]
EXPIRES_AT = "2026-12-19T23:59:59+08:00"
PORTAL_DISABLED = "false"
SEARCH_DISABLED = "false"
SESSION_TTL_SECONDS = "1800"
```

### 3. Deploy

```bash
cd worker
npx wrangler deploy
```

This deploys the Worker API (`/api/*`) together with the static frontend (`../public`) over HTTPS.

*(If hosting `public/` separately on Cloudflare Pages, route `/api/*` on the same domain to the `pbb-lookup-portal` Worker so `HttpOnly; SameSite=Strict` cookies remain same-origin.)*

---

## Administrative Controls

- **Change the Shared PIN (no frontend change needed):**
  ```bash
  cd worker
  npx wrangler secret put ACCESS_PIN
  ```
- **Temporarily Disable Employee Searches:**
  Set `SEARCH_DISABLED = "true"` in `worker/wrangler.toml` and run `npx wrangler deploy`.
- **Immediate Portal Shutdown:**
  Set `PORTAL_DISABLED = "true"` in `worker/wrangler.toml` and run `npx wrangler deploy`.
  All users will see:
  > *"This PBB Lookup Portal is no longer available. Please contact the Personnel Section for assistance."*
- **Automatic Expiration:**
  Once `Date.now() > EXPIRES_AT`, the backend automatically returns `410 Gone` with the same unavailable message.

---

## Phase 6 – Decommissioning & Secure Deletion (After 1-Week Period)

> **Important:** Do NOT delete the original Excel workbook in OneDrive. Only remove the temporary portal and its temporary dataset.

1. **Disable Access Immediately:**
   Set `PORTAL_DISABLED = "true"` in `worker/wrangler.toml` and run `npx wrangler deploy` (or proceed directly to deleting the Worker).
2. **Delete Secrets & Cloudflare Worker Deployment:**
   ```bash
   cd worker
   npx wrangler secret delete ACCESS_PIN
   npx wrangler secret delete SESSION_SECRET
   npx wrangler delete
   ```
   If a separate Cloudflare Pages project was created, delete it from the Cloudflare Dashboard (**Workers & Pages -> Settings -> Delete project**).
3. **Securely Remove Temporary Local Dataset Files:**
   Delete the temporary extracted dataset files from the deployment workstation:
   ```powershell
   Remove-Item -Force .\data\pbb_source.tsv
   Remove-Item -Force .\worker\src\data.js
   ```
   Empty the Recycle Bin / clear any temporary exports so no personnel salary or PBB records remain on local storage.
