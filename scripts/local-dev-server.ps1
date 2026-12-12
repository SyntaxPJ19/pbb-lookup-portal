param(
  [int]$Port = 8787,
  [string]$AccessPin = "123456",
  [switch]$Disabled,
  [switch]$SearchDisabled,
  [int]$MaxRequests = 0
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$root = Split-Path -Parent $PSScriptRoot
$publicDir = Join-Path $root "public"
$dataJsPath = Join-Path $root "worker\src\data.js"

$dataJsRaw = [System.IO.File]::ReadAllText($dataJsPath, [System.Text.Encoding]::UTF8)
$jsonStart = $dataJsRaw.IndexOf("[")
$jsonEnd = $dataJsRaw.LastIndexOf("]")
$employees = $dataJsRaw.Substring($jsonStart, $jsonEnd - $jsonStart + 1) | ConvertFrom-Json

function Normalize-Search([string]$val) {
  if ([string]::IsNullOrEmpty($val)) { return "" }
  $norm = $val.Normalize([System.Text.NormalizationForm]::FormD)
  $sb = New-Object System.Text.StringBuilder
  foreach ($ch in $norm.ToCharArray()) {
    if ([System.Globalization.CharUnicodeInfo]::GetUnicodeCategory($ch) -ne [System.Globalization.UnicodeCategory]::NonSpacingMark) {
      [void]$sb.Append($ch)
    }
  }
  $s = $sb.ToString().Replace("Ń", "N").Replace("ń", "N").ToUpperInvariant()
  $s = ($s -replace '[.,]', ' ') -replace '\s+', ' '
  return $s.Trim()
}

$empById = @{}
$searchIndex = New-Object System.Collections.Generic.List[object]
foreach ($e in $employees) {
  $id = [string]$e.id
  $empById[$id] = $e
  $searchIndex.Add([PSCustomObject]@{
    id = $id
    name = $e.name
    school = $e.school
    norm = Normalize-Search $e.name
  })
}

$sessions = @{}
$pinFailures = @{}

$listener = New-Object System.Net.HttpListener
$prefix = "http://127.0.0.1:$Port/"
$listener.Prefixes.Add($prefix)
$listener.Start()
Write-Host "Local PBB Lookup Portal test server listening at $prefix (PIN: $AccessPin)"

function Send-Json($res, [int]$status, $obj, [string]$cookie = $null) {
  $res.StatusCode = $status
  $res.ContentType = "application/json; charset=utf-8"
  $res.Headers["Cache-Control"] = "no-store"
  $res.Headers["X-Content-Type-Options"] = "nosniff"
  if ($cookie) {
    $res.Headers["Set-Cookie"] = $cookie
  }
  $bytes = [System.Text.Encoding]::UTF8.GetBytes(($obj | ConvertTo-Json -Depth 6 -Compress))
  $res.ContentLength64 = $bytes.Length
  $res.OutputStream.Write($bytes, 0, $bytes.Length)
  $res.Close()
}

function Get-SessionToken($req) {
  $cookie = $req.Cookies["pbb_session"]
  if ($null -eq $cookie) { return $null }
  return $cookie.Value
}

function Test-Session($req) {
  $tok = Get-SessionToken $req
  if ([string]::IsNullOrEmpty($tok)) { return $false }
  if (-not $sessions.ContainsKey($tok)) { return $false }
  if ($sessions[$tok] -lt [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()) {
    $sessions.Remove($tok)
    return $false
  }
  return $true
}

$handled = 0
try {
  while ($listener.IsListening) {
    $ctx = $listener.GetContext()
    $handled++
    $req = $ctx.Request
    $res = $ctx.Response
    $path = $req.Url.AbsolutePath

    if ($path.StartsWith("/api/")) {
      if ($Disabled) {
        Send-Json $res 410 @{
          ok = $false
          unavailable = $true
          error = "This PBB Lookup Portal is no longer available. Please contact the Personnel Section for assistance."
        }
      } elseif ($path -eq "/api/status" -and $req.HttpMethod -eq "GET") {
        Send-Json $res 200 @{
          ok = $true
          authenticated = (Test-Session $req)
          searchDisabled = [bool]$SearchDisabled
        }
      } elseif ($path -eq "/api/auth/verify" -and $req.HttpMethod -eq "POST") {
        $reader = New-Object System.IO.StreamReader($req.InputStream, [System.Text.Encoding]::UTF8)
        $rawBody = $reader.ReadToEnd()
        $body = $rawBody | ConvertFrom-Json
        $pin = if ($body.pin) { ([string]$body.pin).Trim() } else { "" }
        $ip = [string]$req.RemoteEndPoint.Address
        if (-not $pinFailures.ContainsKey($ip)) { $pinFailures[$ip] = 0 }
        if ($pinFailures[$ip] -ge 5) {
          Send-Json $res 429 @{ ok = $false; error = "Too many incorrect PIN attempts. Please wait 15 minutes before trying again." }
        } elseif ($pin -notmatch '^\d{6}$') {
          Send-Json $res 400 @{ ok = $false; error = "Please enter a valid 6-digit numeric PIN." }
        } elseif ($pin -ne $AccessPin) {
          $pinFailures[$ip] = $pinFailures[$ip] + 1
          if ($pinFailures[$ip] -ge 5) {
            Send-Json $res 429 @{ ok = $false; error = "Too many incorrect PIN attempts. Please wait 15 minutes before trying again." }
          } else {
            Send-Json $res 401 @{ ok = $false; error = "Incorrect PIN. Please verify and try again." }
          }
        } else {
          $pinFailures[$ip] = 0
          $tok = [guid]::NewGuid().ToString("N")
          $sessions[$tok] = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() + 1800
          Send-Json $res 200 @{ ok = $true; authenticated = $true; expiresInSeconds = 1800 } "pbb_session=$tok; Path=/; HttpOnly; SameSite=Strict; Max-Age=1800"
        }
      } elseif ($path -eq "/api/auth/logout" -and $req.HttpMethod -eq "POST") {
        $tok = Get-SessionToken $req
        if ($tok -and $sessions.ContainsKey($tok)) { $sessions.Remove($tok) }
        Send-Json $res 200 @{ ok = $true; authenticated = $false } "pbb_session=; Path=/; HttpOnly; SameSite=Strict; Max-Age=0"
      } elseif ($path -eq "/api/employees/search" -and $req.HttpMethod -eq "GET") {
        if (-not (Test-Session $req)) {
          Send-Json $res 401 @{ ok = $false; authenticated = $false; error = "Session expired or unauthorized." }
        } elseif ($SearchDisabled) {
          Send-Json $res 503 @{ ok = $false; error = "Employee search is temporarily disabled." }
        } else {
          $q = $req.QueryString["q"]
          $nq = Normalize-Search $q
          $compact = ($nq -replace '\s+', '')
          if ($compact.Length -lt 2) {
            Send-Json $res 200 @{ ok = $true; results = @() }
          } else {
            $tokens = $nq.Split(' ', [System.StringSplitOptions]::RemoveEmptyEntries)
            $matches = New-Object System.Collections.Generic.List[object]
            foreach ($item in $searchIndex) {
              $ok = $true
              foreach ($t in $tokens) {
                if (-not $item.norm.Contains($t)) { $ok = $false; break }
              }
              if ($ok) {
                $matches.Add(@{ id = $item.id; name = $item.name; school = $item.school })
                if ($matches.Count -ge 15) { break }
              }
            }
            Send-Json $res 200 @{ ok = $true; results = $matches }
          }
        }
      } elseif ($path.StartsWith("/api/employees/") -and $req.HttpMethod -eq "GET") {
        if (-not (Test-Session $req)) {
          Send-Json $res 401 @{ ok = $false; authenticated = $false; error = "Session expired or unauthorized." }
        } else {
          $id = $path.Substring("/api/employees/".Length)
          if (-not $empById.ContainsKey($id)) {
            Send-Json $res 404 @{ ok = $false; error = "Employee record not found." }
          } else {
            $e = $empById[$id]
            Send-Json $res 200 @{
              ok = $true
              employee = @{
                id = [string]$e.id
                name = $e.name
                school = $e.school
                salaryGrade = $e.salaryGrade
                stepIncrement = $e.stepIncrement
                monthlySalary = $e.monthlySalary
                pbbGross = $e.pbbGross
              }
            }
          }
        }
      } else {
        Send-Json $res 404 @{ ok = $false; error = "Endpoint not found." }
      }
    } else {
      $rel = if ($path -eq "/") { "index.html" } else { $path.TrimStart('/') }
      $filePath = Join-Path $publicDir $rel
      if (Test-Path -LiteralPath $filePath -PathType Leaf) {
        $ext = [System.IO.Path]::GetExtension($filePath).ToLowerInvariant()
        $mime = switch ($ext) {
          ".html" { "text/html; charset=utf-8" }
          ".css" { "text/css; charset=utf-8" }
          ".js" { "application/javascript; charset=utf-8" }
          default { "application/octet-stream" }
        }
        $res.StatusCode = 200
        $res.ContentType = $mime
        $bytes = [System.IO.File]::ReadAllBytes($filePath)
        $res.ContentLength64 = $bytes.Length
        $res.OutputStream.Write($bytes, 0, $bytes.Length)
        $res.Close()
      } else {
        $res.StatusCode = 404
        $res.Close()
      }
    }

    if ($MaxRequests -gt 0 -and $handled -ge $MaxRequests) {
      break
    }
  }
} finally {
  $listener.Stop()
  $listener.Close()
}
