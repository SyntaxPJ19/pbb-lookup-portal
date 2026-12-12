param(
  [string]$BackupFile = "",
  [switch]$List,
  [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$root = Split-Path -Parent $PSScriptRoot
$backupDir = Join-Path $root "backups"
$targetPath = Join-Path $root "worker\src\data.js"
$historyLog = Join-Path $backupDir "update-history.log"

if (-not (Test-Path -LiteralPath $backupDir)) {
  Write-Output "No backups directory found yet ($backupDir)."
  exit 0
}

$backups = Get-ChildItem -LiteralPath $backupDir -Filter "data-*.js" | Sort-Object Name -Descending
if ($backups.Count -eq 0) {
  Write-Output "No backup files found in $backupDir."
  exit 0
}

if ($List -or [string]::IsNullOrWhiteSpace($BackupFile)) {
  Write-Output "Available backups (newest first):"
  for ($i = 0; $i -lt $backups.Count; $i++) {
    Write-Output ("  [{0}] {1} ({2} bytes)" -f $i, $backups[$i].Name, $backups[$i].Length)
  }
  if ($List) { exit 0 }
  $choice = Read-Host "Enter backup index [0] to restore (or 'Q' to cancel)"
  if ($choice -eq "Q" -or $choice -eq "q") {
    Write-Output "Restore canceled."
    exit 0
  }
  $idx = 0
  if (-not [string]::IsNullOrWhiteSpace($choice)) {
    $idx = [int]$choice
  }
  if ($idx -lt 0 -or $idx -ge $backups.Count) {
    throw "Invalid backup index: $idx"
  }
  $selected = $backups[$idx]
} else {
  $resolved = if (Test-Path -LiteralPath $BackupFile) { $BackupFile } else { Join-Path $backupDir $BackupFile }
  if (-not (Test-Path -LiteralPath $resolved)) {
    throw "Backup file not found: $BackupFile"
  }
  $selected = Get-Item -LiteralPath $resolved
}

if (-not $Force) {
  $confirm = Read-Host "Restore '$($selected.Name)' to worker\src\data.js? (Y/N)"
  if ($confirm -notin @("Y", "y", "YES", "yes")) {
    Write-Output "Restore canceled."
    exit 0
  }
}

$timestamp = Get-Date -Format "yyyyMMdd-HHmmss"
if (Test-Path -LiteralPath $targetPath) {
  $preRestore = Join-Path $backupDir "data-prerestore-$timestamp.js"
  Copy-Item -LiteralPath $targetPath -Destination $preRestore -Force
  Write-Output "Saved current dataset before restore: $preRestore"
}

Copy-Item -LiteralPath $selected.FullName -Destination $targetPath -Force
Add-Content -LiteralPath $historyLog -Value "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] RESTORED from '$($selected.Name)'" -Encoding UTF8
Write-Output "SUCCESS: Restored $($selected.Name) to $targetPath."
Write-Output "Next step: Run 'npx wrangler deploy' inside worker\ to publish the restored dataset."
