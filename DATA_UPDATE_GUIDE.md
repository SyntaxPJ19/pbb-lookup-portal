# Data Update & Maintenance Guide
**PBB FOR FY 2024 – Eligible Employee Lookup Portal**  
**Schools Division of Escalante City**

---

## 1. How the Application Stores & Reads Data

- **Does the live website read your OneDrive Excel file directly?**  
  **No.** For security, privacy, and speed, the live website does **not** connect to OneDrive or expose your Excel file on the internet.
- **Where is the runtime data stored?**  
  All 818 employee records are compiled into a private server-side dataset file:  
  `worker/src/data.js`  
  This file is bundled inside your Cloudflare Worker backend (`worker/src/index.js`) when deployed.
- **What is your Single Source of Truth?**  
  Your **Excel workbook (`.xlsx`)** is your master source of truth for editing. Whenever you revise the Excel file, you run a single import command that validates the workbook, backs up the previous dataset, updates `worker/src/data.js`, and then you re-deploy the Worker (`npx wrangler deploy`) without touching any UI or application code.

---

## 2. Which Excel Worksheet & Columns to Edit

- **Worksheet name:** `Sheet1` (keep the exact name `Sheet1`).
- **Required Header Row (Row 1 — do NOT rename these column headers):**

| Column | Exact Header Name | Format Rules |
|---|---|---|
| `A` | `NO.` | Unique number/ID for every employee row (never leave blank or duplicate) |
| `B` | `NAME` | Full name (e.g., `SURNAME, FIRSTNAME MIDDLENAME`) |
| `C` | `SCHOOL / STATION` | Assigned school or station name |
| `D` | `SALARY GRADE AS OF DECEMBER 31, 2024` | Number (e.g., `11`, `13`, `24`) |
| `E` | `STEP INCREMENT AS OF DECEMBER 31, 2024` | Number (e.g., `1`, `2`, `4`) |
| `F` | `MONTHLY SALARY AS OF DECEMBER 31, 2024` | Numeric amount (e.g., `28512` or `28,512.00`) |
| `G` | `PBB GROSS AMOUNT SUBJECT TO TAX DEDUCTIONS` | Numeric amount (e.g., `13899.60` or `13,899.60`) |

*(If any non-ID field in Columns C–G is intentionally blank, the portal displays `Not Available` automatically.)*

---

## 3. How to Make Specific Changes in Excel

1. **Correct an employee's name, school, salary grade, or step increment:**  
   Edit the cell in `Sheet1` for that employee's row. Keep their `NO.` in Column A unchanged.
2. **Change an employee's PBB amount:**  
   Edit Column G (`PBB GROSS AMOUNT SUBJECT TO TAX DEDUCTIONS`) for that employee's row.
3. **Add newly eligible employees:**  
   Add a new row at the bottom of `Sheet1` with a **new unique `NO.`** in Column A (e.g., `819`) and fill in Columns B–G.
4. **Remove employees who are no longer eligible:**  
   Delete that employee's row from `Sheet1` (do not reuse their `NO.` for someone else if you want clean diff tracking).
5. **Replace the entire dataset with a new Excel file:**  
   Save the new `.xlsx` file (with `Sheet1` and the exact 7 headers in Row 1) and run the import command below pointing to the new `.xlsx` file.

---

## 4. Step-by-Step Update & Publish Procedure

Open **PowerShell** and run:

### Step 1: Preview & Import the Updated Excel File
```powershell
cd C:\Users\PJP\.gemini\antigravity\scratch\pbb-lookup-portal
powershell -ExecutionPolicy Bypass -File .\scripts\import-pbb-data.ps1 -InputPath "C:\path\to\your\updated-PBB-file.xlsx"
```
What this script does automatically:
- Reads `Sheet1` directly from your `.xlsx` file (also supports `.csv` or `.tsv`).
- Validates all 7 required headers, checks for duplicate `NO.` IDs, duplicate names, and missing fields.
- Prints a **Preview of Changes**:
  - `Total records in new file`
  - `Added records`
  - `Modified records` (showing which fields changed: Name, School, SG, Step, Salary, PBB)
  - `Removed records`
- Asks **`Proceed with backing up current data and applying this update? (Y/N)`**.  
  - Press `N` to cancel with zero changes, or `Y` to confirm.
- Automatically saves a timestamped backup in `backups\data-YYYYMMDD-HHmmss.js` and logs the change in `backups\update-history.log`.

### Step 2: Run Automated Data & Security Verification
```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\test-portal.ps1
```
*(Optional: If you updated from a new `.xlsx` rather than `data\pbb_source.tsv`, Step 1 already validated every record; `test-portal.ps1` checks `worker\src\data.js` vs `data\pbb_source.tsv` if you also keep the TSV synced.)*

### Step 3: Publish the Updated Data Live
```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
cd C:\Users\PJP\.gemini\antigravity\scratch\pbb-lookup-portal\worker
npx wrangler deploy
```
No UI, CSS, HTML, or backend code changes are needed.

### Step 4: Verify on the Live Website
1. Open your live portal URL in your browser.
2. Enter your 6-digit PIN.
3. Search for one of the **added**, **modified**, and **removed** employees to confirm the live website reflects your Excel changes immediately.

---

## 5. Backup & Rollback (Undo an Import)

Every confirmed import automatically creates a backup in `backups\`. To restore a previous dataset:

1. Run the restore script:
   ```powershell
   cd C:\Users\PJP\.gemini\antigravity\scratch\pbb-lookup-portal
   powershell -ExecutionPolicy Bypass -File .\scripts\restore-pbb-data.ps1
   ```
2. Choose the backup index `[0]` (newest) or any earlier backup and confirm `Y`.
3. Re-publish to Cloudflare:
   ```powershell
   cd C:\Users\PJP\.gemini\antigravity\scratch\pbb-lookup-portal\worker
   npx wrangler deploy
   ```
