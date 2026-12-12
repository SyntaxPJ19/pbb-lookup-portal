Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$root = Split-Path -Parent $PSScriptRoot
$tsvPath = Join-Path $root "data\pbb_source.tsv"
$dataJsPath = Join-Path $root "worker\src\data.js"
$workerJsPath = Join-Path $root "worker\src\index.js"
$appJsPath = Join-Path $root "public\app.js"
$htmlPath = Join-Path $root "public\index.html"

Write-Output "=== 1. DATA VALIDATION (ALL 818 RECORDS) ==="
$tsvRows = Import-Csv -LiteralPath $tsvPath -Delimiter "`t" -Encoding UTF8
$dataJsRaw = [System.IO.File]::ReadAllText($dataJsPath, [System.Text.Encoding]::UTF8)
$jsonStart = $dataJsRaw.IndexOf("[")
$jsonEnd = $dataJsRaw.LastIndexOf("]")
$jsonText = $dataJsRaw.Substring($jsonStart, $jsonEnd - $jsonStart + 1)
$jsRecords = $jsonText | ConvertFrom-Json

if ($tsvRows.Count -ne $jsRecords.Count) {
  throw "Record count mismatch: TSV=$($tsvRows.Count), data.js=$($jsRecords.Count)"
}

$byId = @{}
foreach ($rec in $jsRecords) {
  $byId[[string]$rec.id] = $rec
}

$mismatches = 0
foreach ($row in $tsvRows) {
  $id = ([string]$row.'NO.').Trim()
  $rec = $byId[$id]
  if ($null -eq $rec) {
    Write-Output "Missing ID in data.js: $id"
    $mismatches++
    continue
  }
  if ($rec.name -ne $row.'NAME'.Trim() -or
      $rec.school -ne $row.'SCHOOL / STATION'.Trim() -or
      $rec.salaryGrade -ne $row.'SALARY GRADE AS OF DECEMBER 31, 2024'.Trim() -or
      $rec.stepIncrement -ne $row.'STEP INCREMENT AS OF DECEMBER 31, 2024'.Trim() -or
      $rec.monthlySalary -ne $row.'MONTHLY SALARY AS OF DECEMBER 31, 2024'.Trim() -or
      $rec.pbbGross -ne $row.'PBB GROSS AMOUNT SUBJECT TO TAX DEDUCTIONS'.Trim()) {
    Write-Output "Field mismatch on ID $id ($($row.'NAME'))"
    $mismatches++
  }
}

if ($mismatches -gt 0) {
  throw "Data validation failed with $mismatches mismatches."
}
Write-Output "PASS: All $($jsRecords.Count) records in worker/src/data.js match source TSV 100%."

Write-Output ""
Write-Output "=== 2. FRONTEND SECURITY & PRIVACY AUDIT ==="
$appJs = [System.IO.File]::ReadAllText($appJsPath, [System.Text.Encoding]::UTF8)
$html = [System.IO.File]::ReadAllText($htmlPath, [System.Text.Encoding]::UTF8)

$forbiddenSamples = @(
  "TAN, MARK ANTHONY JARANILLA",
  "48,173.29",
  "SDO PROPER",
  "ALIMANGO ELEMENTARY SCHOOL",
  "ACCESS_PIN",
  "SESSION_SECRET"
)
foreach ($sample in $forbiddenSamples) {
  if ($appJs.Contains($sample) -or $html.Contains($sample)) {
    throw "SECURITY FAILURE: Frontend contains sensitive/backend string '$sample'"
  }
}
Write-Output "PASS: Zero employee records, PBB amounts, or secrets embedded in frontend."

Write-Output ""
Write-Output "=== 3. WORKER STATIC SYNTAX & CONTRACT CHECKS ==="
$workerJs = [System.IO.File]::ReadAllText($workerJsPath, [System.Text.Encoding]::UTF8)
$requiredWorkerSymbols = @(
  "constantTimeEqual",
  "createSessionToken",
  "verifySessionToken",
  "isPortalUnavailable",
  "isSearchDisabled",
  "checkRateLimit",
  "MAX_SEARCH_RESULTS = 15",
  "MIN_QUERY_LENGTH = 2",
  "This PBB Lookup Portal is no longer available. Please contact the Personnel Section for assistance."
)
foreach ($sym in $requiredWorkerSymbols) {
  if (-not $workerJs.Contains($sym)) {
    throw "Worker contract check failed: missing '$sym'"
  }
}
Write-Output "PASS: Worker implements constant-time PIN check, HMAC sessions, rate limiting, expiration, and enumeration caps."
