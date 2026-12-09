param(
  [switch]$Online,
  [string]$AdminDir = "e:\apps\github.com\meshdesk-site\admin"
)

$ErrorActionPreference = "Continue"
$repoRoot = Split-Path -Parent $PSScriptRoot
$script:failures = 0
$script:results = @()

function Record-Step {
  param([string]$Name, [bool]$Passed)
  if ($Passed) {
    Write-Host "[PASS] $Name" -ForegroundColor Green
    $script:results += "[PASS] $Name"
  } else {
    Write-Host "[FAIL] $Name" -ForegroundColor Red
    $script:results += "[FAIL] $Name"
    $script:failures++
  }
}

function Invoke-CmdStep {
  param([string]$Name, [string]$WorkDir, [scriptblock]$Command)
  Write-Host "`n==> $Name" -ForegroundColor Cyan
  $ok = $false
  Push-Location $WorkDir
  try {
    & $Command
    if ($LASTEXITCODE -eq 0) { $ok = $true }
  } finally {
    Pop-Location
  }
  Record-Step $Name $ok
}

function Test-HttpEndpoint {
  param([string]$Name, [string]$Url, [int]$ExpectStatus, [string]$HeaderRegex = "", [string[]]$BodyRegexes = @())
  Write-Host "`n==> $Name" -ForegroundColor Cyan
  $hdrFile = [System.IO.Path]::GetTempFileName()
  $bodyFile = [System.IO.Path]::GetTempFileName()
  $ok = $true
  try {
    $code = & curl.exe -sS -m 15 -D $hdrFile -o $bodyFile -w "%{http_code}" $Url
    if ($LASTEXITCODE -ne 0 -or [int]$code -ne $ExpectStatus) {
      Write-Host "  Expected HTTP $ExpectStatus, got '$code' (curl rc=$LASTEXITCODE)" -ForegroundColor Red
      $ok = $false
    } else {
      $hdr = Get-Content -Path $hdrFile -Raw -ErrorAction SilentlyContinue
      $body = Get-Content -Path $bodyFile -Raw -ErrorAction SilentlyContinue
      if ($HeaderRegex -and ($hdr -notmatch $HeaderRegex)) {
        Write-Host "  Missing header pattern: $HeaderRegex" -ForegroundColor Red
        $ok = $false
      }
      foreach ($re in $BodyRegexes) {
        if ($body -notmatch $re) {
          Write-Host "  Missing body pattern: $re" -ForegroundColor Red
          $ok = $false
        }
      }
      if ($ok) { Write-Host "  HTTP $code OK ($Url)" }
    }
  } finally {
    Remove-Item $hdrFile, $bodyFile -Force -ErrorAction SilentlyContinue
  }
  Record-Step $Name $ok
}

Invoke-CmdStep "Relay Go Unit Tests" "$repoRoot\services\relay" { go test -v ./... }
Invoke-CmdStep "Bridge Go Unit Tests (+Web E2EE Interop)" "$repoRoot\services\bridge" { go test ./... }

if (Test-Path $AdminDir) {
  Invoke-CmdStep "Admin Go Unit Tests" $AdminDir { go test -v ./... }
} else {
  Write-Host "`n[SKIP] AdminDir not found: $AdminDir" -ForegroundColor Yellow
  $script:results += "[SKIP] Admin Go Unit Tests"
}

if ($Online) {
  Test-HttpEndpoint "Prod Smoke: meshdeskai.com (200)" "https://meshdeskai.com/" 200
  Test-HttpEndpoint "Prod Smoke: app.meshdeskai.com (200 + CSP)" "https://app.meshdeskai.com/" 200 "(?im)^Content-Security-Policy:"
  Test-HttpEndpoint "Prod Smoke: relay.meshdeskai.com/_relay/health (200)" "https://relay.meshdeskai.com/_relay/health" 200 "" @('"status"\s*:\s*"ok"', '"version"')
  Test-HttpEndpoint "Prod Smoke: admin.meshdeskai.com/api/overview (401 + CSP)" "https://admin.meshdeskai.com/api/overview" 401 "(?im)^Content-Security-Policy:"
}

Write-Host "`n=== QA Smoke Summary ===" -ForegroundColor Cyan
$script:results | ForEach-Object { Write-Host "  $_" }
if ($script:failures -gt 0) { exit 1 } else { exit 0 }
