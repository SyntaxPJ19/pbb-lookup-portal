param(
  [Parameter(Mandatory = $true)]
  [string]$InputPath,
  [string]$SheetName = "Sheet1",
  [string]$OutputPath = "",
  [string]$Delimiter = "",
  [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if ([string]::IsNullOrWhiteSpace($OutputPath)) {
  $OutputPath = Join-Path $PSScriptRoot "..\worker\src\data.js"
}

if (-not (Test-Path -LiteralPath $InputPath)) {
  throw "Input file not found: $InputPath"
}

$root = Split-Path -Parent $PSScriptRoot
$backupDir = Join-Path $root "backups"
$historyLog = Join-Path $backupDir "update-history.log"

function Clean-Field([object]$val, [string]$fallback = "Not Available") {
  if ($null -eq $val) { return $fallback }
  $s = ([string]$val).Trim()
  if ([string]::IsNullOrWhiteSpace($s)) { return $fallback }
  return $s
}

function Format-PesoNumber([string]$raw) {
  $trimmed = Clean-Field $raw ""
  if ([string]::IsNullOrWhiteSpace($trimmed)) { return "Not Available" }
  if ($trimmed -match '^\d{1,3}(,\d{3})*\.\d{2}$') { return $trimmed }
  $numeric = $trimmed -replace '[₱,\s]', ''
  $parsed = 0.0
  if ([double]::TryParse($numeric, [System.Globalization.NumberStyles]::Any, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$parsed)) {
    return $parsed.ToString("#,##0.00", [System.Globalization.CultureInfo]::InvariantCulture)
  }
  return $trimmed
}

function ColRef-ToIndex([string]$cellRef) {
  $letters = ($cellRef -replace '\d+', '').ToUpperInvariant()
  $idx = 0
  foreach ($ch in $letters.ToCharArray()) {
    $idx = $idx * 26 + ([int]$ch - [int][char]'A' + 1)
  }
  return $idx - 1
}

function Read-XlsxSheet([string]$xlsxPath, [string]$targetSheet) {
  Add-Type -AssemblyName System.IO.Compression.FileSystem
  $zip = [System.IO.Compression.ZipFile]::OpenRead((Resolve-Path -LiteralPath $xlsxPath).Path)
  try {
    $getXml = {
      param([string]$entryName)
      $entry = $zip.Entries | Where-Object { $_.FullName.Replace('\', '/') -eq $entryName } | Select-Object -First 1
      if ($null -eq $entry) { return $null }
      $sr = New-Object System.IO.StreamReader($entry.Open(), [System.Text.Encoding]::UTF8)
      try { return [xml]$sr.ReadToEnd() } finally { $sr.Dispose() }
    }

    $sharedStrings = @()
    $ssXml = & $getXml "xl/sharedStrings.xml"
    if ($null -ne $ssXml) {
      foreach ($si in $ssXml.SelectNodes("//*[local-name()='si']")) {
        $sharedStrings += $si.InnerText
      }
    }

    $wbXml = & $getXml "xl/workbook.xml"
    $relsXml = & $getXml "xl/_rels/workbook.xml.rels"
    $sheetNodes = $wbXml.SelectNodes("//*[local-name()='sheet']")
    $sheetNode = $sheetNodes | Where-Object { $_.GetAttribute("name") -eq $targetSheet } | Select-Object -First 1
    if ($null -eq $sheetNode) {
      $available = ($sheetNodes | ForEach-Object { $_.GetAttribute("name") }) -join ", "
      throw "Worksheet '$targetSheet' not found. Available worksheets: $available"
    }

    $rid = $sheetNode.GetAttribute("id", "http://schemas.openxmlformats.org/officeDocument/2006/relationships")
    if ([string]::IsNullOrWhiteSpace($rid)) { $rid = $sheetNode.GetAttribute("r:id") }
    $relNode = $relsXml.SelectNodes("//*[local-name()='Relationship']") | Where-Object { $_.GetAttribute("Id") -eq $rid } | Select-Object -First 1
    $targetPath = $relNode.GetAttribute("Target").TrimStart("/")
    if (-not $targetPath.StartsWith("xl/")) { $targetPath = "xl/$targetPath" }

    $sheetXml = & $getXml $targetPath
    $rowsOut = New-Object System.Collections.Generic.List[object]
    $headers = $null

    foreach ($row in $sheetXml.SelectNodes("//*[local-name()='row']")) {
      $cells = @{}
      $maxCol = 0
      foreach ($c in $row.SelectNodes("./*[local-name()='c']")) {
        $colIdx = ColRef-ToIndex $c.GetAttribute("r")
        if ($colIdx -gt $maxCol) { $maxCol = $colIdx }
        $val = ""
        $type = $c.GetAttribute("t")
        $vNode = $c.SelectSingleNode("./*[local-name()='v']")
        $isNode = $c.SelectSingleNode("./*[local-name()='is']")
        if ($type -eq "s" -and $null -ne $vNode) {
          $val = $sharedStrings[[int]$vNode.InnerText]
        } elseif ($type -eq "inlineStr" -and $null -ne $isNode) {
          $val = $isNode.InnerText
        } elseif ($null -ne $vNode) {
          $val = [string]$vNode.InnerText
        }
        $cells[$colIdx] = $val
      }

      $rowArray = for ($i = 0; $i -le $maxCol; $i++) {
        if ($cells.ContainsKey($i)) { $cells[$i] } else { "" }
      }

      if ($null -eq $headers) {
        $headers = $rowArray | ForEach-Object { ([string]$_).Trim() }
        continue
      }

      if (($rowArray -join "").Trim() -eq "") { continue }
      $obj = [ordered]@{}
      for ($i = 0; $i -lt $headers.Count; $i++) {
        $h = $headers[$i]
        if ([string]::IsNullOrWhiteSpace($h)) { continue }
        $obj[$h] = if ($i -lt $rowArray.Count) { $rowArray[$i] } else { "" }
      }
      $rowsOut.Add([PSCustomObject]$obj)
    }
    return $rowsOut
  } finally {
    $zip.Dispose()
  }
}

$ext = [System.IO.Path]::GetExtension($InputPath).ToLowerInvariant()
if ($ext -eq ".xlsx") {
  Write-Output "Reading Excel workbook '$InputPath' (worksheet: $SheetName)..."
  $rows = @(Read-XlsxSheet $InputPath $SheetName)
} else {
  $sep = if ($Delimiter) { $Delimiter } elseif ($ext -eq ".csv") { "," } else { "`t" }
  Write-Output "Reading delimited file '$InputPath'..."
  $rows = @(Import-Csv -LiteralPath $InputPath -Delimiter $sep -Encoding UTF8)
}

if ($null -eq $rows -or $rows.Count -eq 0) {
  throw "No employee records found in $InputPath"
}

$requiredColumns = @(
  "NO.",
  "NAME",
  "SCHOOL / STATION",
  "SALARY GRADE AS OF DECEMBER 31, 2024",
  "STEP INCREMENT AS OF DECEMBER 31, 2024",
  "MONTHLY SALARY AS OF DECEMBER 31, 2024",
  "PBB GROSS AMOUNT SUBJECT TO TAX DEDUCTIONS"
)
$actualCols = $rows[0].PSObject.Properties.Name
foreach ($col in $requiredColumns) {
  if ($actualCols -notcontains $col) {
    throw "Missing required column '$col'. Found columns: $($actualCols -join ', ')"
  }
}

$records = New-Object System.Collections.Generic.List[object]
$seenIds = @{}
$seenNames = @{}
$duplicateNameWarnings = New-Object System.Collections.Generic.List[string]
$missingFieldWarnings = New-Object System.Collections.Generic.List[string]

foreach ($r in $rows) {
  $rawId = Clean-Field $r.'NO.' ""
  if ([string]::IsNullOrWhiteSpace($rawId)) {
    throw "Found a row missing the 'NO.' identifier."
  }
  if ($seenIds.ContainsKey($rawId)) {
    throw "Duplicate 'NO.' identifier found: $rawId. Each employee row must have a unique NO."
  }
  $seenIds[$rawId] = $true

  $name = Clean-Field $r.'NAME' ""
  if ([string]::IsNullOrWhiteSpace($name)) {
    throw "Record NO. $rawId is missing NAME."
  }
  $normName = ($name -replace '\s+', ' ').ToUpperInvariant()
  if ($seenNames.ContainsKey($normName)) {
    $duplicateNameWarnings.Add("NO. $rawId ($name) matches existing NO. $($seenNames[$normName])")
  } else {
    $seenNames[$normName] = $rawId
  }

  $school = Clean-Field $r.'SCHOOL / STATION'
  $sg = Clean-Field $r.'SALARY GRADE AS OF DECEMBER 31, 2024'
  $step = Clean-Field $r.'STEP INCREMENT AS OF DECEMBER 31, 2024'
  $sal = Format-PesoNumber $r.'MONTHLY SALARY AS OF DECEMBER 31, 2024'
  $pbb = Format-PesoNumber $r.'PBB GROSS AMOUNT SUBJECT TO TAX DEDUCTIONS'

  if ($school -eq "Not Available" -or $sg -eq "Not Available" -or $step -eq "Not Available" -or $sal -eq "Not Available" -or $pbb -eq "Not Available") {
    $missingFieldWarnings.Add("NO. $rawId ($name) has one or more empty fields (will display 'Not Available')")
  }

  $records.Add([ordered]@{
    id = $rawId
    name = $name
    school = $school
    salaryGrade = $sg
    stepIncrement = $step
    monthlySalary = $sal
    pbbGross = $pbb
  })
}

# Compare against existing dataset for preview
$added = New-Object System.Collections.Generic.List[string]
$modified = New-Object System.Collections.Generic.List[string]
$removed = New-Object System.Collections.Generic.List[string]
$existingById = @{}

if (Test-Path -LiteralPath $OutputPath) {
  $existingRaw = [System.IO.File]::ReadAllText($OutputPath, [System.Text.Encoding]::UTF8)
  $jStart = $existingRaw.IndexOf("[")
  $jEnd = $existingRaw.LastIndexOf("]")
  if ($jStart -ge 0 -and $jEnd -gt $jStart) {
    $existingList = $existingRaw.Substring($jStart, $jEnd - $jStart + 1) | ConvertFrom-Json
    foreach ($e in $existingList) { $existingById[[string]$e.id] = $e }
  }
}

$newById = @{}
foreach ($rec in $records) {
  $id = [string]$rec.id
  $newById[$id] = $rec
  if (-not $existingById.ContainsKey($id)) {
    $added.Add("NO. $id — $($rec.name)")
  } else {
    $old = $existingById[$id]
    $diffs = @()
    if ($old.name -ne $rec.name) { $diffs += "Name" }
    if ($old.school -ne $rec.school) { $diffs += "School" }
    if ($old.salaryGrade -ne $rec.salaryGrade) { $diffs += "SG" }
    if ($old.stepIncrement -ne $rec.stepIncrement) { $diffs += "Step" }
    if ($old.monthlySalary -ne $rec.monthlySalary) { $diffs += "Salary" }
    if ($old.pbbGross -ne $rec.pbbGross) { $diffs += "PBB" }
    if ($diffs.Count -gt 0) {
      $modified.Add("NO. $id — $($rec.name) [$($diffs -join ', ')]")
    }
  }
}

foreach ($oldId in $existingById.Keys) {
  if (-not $newById.ContainsKey($oldId)) {
    $removed.Add("NO. $oldId — $($existingById[$oldId].name)")
  }
}

Write-Output ""
Write-Output "=== IMPORT VALIDATION & PREVIEW ==="
Write-Output "Total records in new file : $($records.Count)"
Write-Output "Added records             : $($added.Count)"
Write-Output "Modified records          : $($modified.Count)"
Write-Output "Removed records           : $($removed.Count)"

if ($duplicateNameWarnings.Count -gt 0) {
  Write-Warning "Duplicate names detected ($($duplicateNameWarnings.Count)): $($duplicateNameWarnings | Select-Object -First 5 | Out-String)"
}
if ($missingFieldWarnings.Count -gt 0) {
  Write-Warning "Incomplete records ($($missingFieldWarnings.Count)): $($missingFieldWarnings | Select-Object -First 5 | Out-String)"
}
if ($added.Count -gt 0) {
  Write-Output "Sample added   : $($added | Select-Object -First 5 | ForEach-Object { $_ } | Out-String)"
}
if ($modified.Count -gt 0) {
  Write-Output "Sample modified: $($modified | Select-Object -First 5 | ForEach-Object { $_ } | Out-String)"
}
if ($removed.Count -gt 0) {
  Write-Output "Sample removed : $($removed | Select-Object -First 5 | ForEach-Object { $_ } | Out-String)"
}

if (-not $Force) {
  $answer = Read-Host "Proceed with backing up current data and applying this update? (Y/N)"
  if ($answer -notin @("Y", "y", "YES", "yes")) {
    Write-Output "Import canceled. No files were modified."
    exit 0
  }
}

if (-not (Test-Path -LiteralPath $backupDir)) {
  New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
}

$timestamp = Get-Date -Format "yyyyMMdd-HHmmss"
if (Test-Path -LiteralPath $OutputPath) {
  $backupFile = Join-Path $backupDir "data-$timestamp.js"
  Copy-Item -LiteralPath $OutputPath -Destination $backupFile -Force
  Write-Output "Backup created: $backupFile"
}

$outDir = Split-Path -Parent $OutputPath
if (-not (Test-Path -LiteralPath $outDir)) {
  New-Item -ItemType Directory -Path $outDir -Force | Out-Null
}

$json = if ($records.Count -eq 1) {
  "[`n" + ($records[0] | ConvertTo-Json -Depth 4) + "`n]"
} else {
  $records | ConvertTo-Json -Depth 4
}
$header = @"
// Auto-generated by scripts/import-pbb-data.ps1 on $(Get-Date -Format "yyyy-MM-dd HH:mm:ss zzz")
// Source: $([System.IO.Path]::GetFileName($InputPath)) ($SheetName) - $($records.Count) records
// Do NOT expose this file to the public frontend.

export const EMPLOYEES = Object.freeze($json);
"@

[System.IO.File]::WriteAllText($OutputPath, $header, [System.Text.UTF8Encoding]::new($false))

$logEntry = "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] Source='$([System.IO.Path]::GetFileName($InputPath))' Total=$($records.Count) Added=$($added.Count) Modified=$($modified.Count) Removed=$($removed.Count)"
Add-Content -LiteralPath $historyLog -Value $logEntry -Encoding UTF8

Write-Output "SUCCESS: Updated $OutputPath with $($records.Count) records."
Write-Output "Next step: Run 'npx wrangler deploy' inside worker\ to publish changes live."
