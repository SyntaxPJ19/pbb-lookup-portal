Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$root = Split-Path -Parent $PSScriptRoot
$publicDir = Join-Path $root "public"
$dataJsPath = Join-Path $root "worker\src\data.js"
$workerJsPath = Join-Path $root "worker\src\index.js"
$outDir = Join-Path $root "pages-dist"

if (Test-Path -LiteralPath $outDir) {
  Remove-Item -LiteralPath $outDir -Recurse -Force
}
New-Item -ItemType Directory -Path $outDir -Force | Out-Null

Copy-Item -Path (Join-Path $publicDir "*") -Destination $outDir -Recurse -Force

$dataJs = [System.IO.File]::ReadAllText($dataJsPath, [System.Text.Encoding]::UTF8)
$workerJs = [System.IO.File]::ReadAllText($workerJsPath, [System.Text.Encoding]::UTF8)

$dataWithoutExport = $dataJs -replace 'export\s+const\s+EMPLOYEES\s*=', 'const EMPLOYEES ='
$workerWithoutImport = $workerJs -replace 'import\s+\{\s*EMPLOYEES\s*\}\s+from\s+"\.\/data\.js";\s*', ''

$combined = $dataWithoutExport + "`n" + $workerWithoutImport
$outWorker = Join-Path $outDir "_worker.js"
[System.IO.File]::WriteAllText($outWorker, $combined, [System.Text.Encoding]::UTF8)

Write-Output "Built Cloudflare Pages Direct Upload bundle at: $outDir"
Get-ChildItem -LiteralPath $outDir | Select-Object Name, Length
