param(
  [string]$Relay = '',
  [string]$Secret = '',
  [string]$AllowDir = '',
  [string]$Node = '',
  [int]$Port = 7890
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$bin = Join-Path $root 'dist\agy-bridge.exe'
$cfgDir = Join-Path $env:USERPROFILE '.antigravity-bridge'
$cfgPath = Join-Path $cfgDir 'launch.json'

if (-not (Test-Path $bin)) {
  Write-Host '==> 未找到 dist\agy-bridge.exe，正在自动编译...' -ForegroundColor Cyan
  New-Item -ItemType Directory -Force -Path (Join-Path $root 'dist') | Out-Null
  Push-Location (Join-Path $root 'services\bridge')
  go build -ldflags="-s -w" -o $bin .
  Pop-Location
}

$saved = @{}
if (Test-Path $cfgPath) {
  try {
    $obj = Get-Content $cfgPath -Raw | ConvertFrom-Json
    foreach ($p in $obj.PSObject.Properties) { $saved[$p.Name] = [string]$p.Value }
  } catch {}
}

if (-not $Relay -and $saved['relay']) { $Relay = $saved['relay'] }
if (-not $Secret -and $saved['secret']) { $Secret = $saved['secret'] }
if (-not $AllowDir -and $saved['allowDir']) { $AllowDir = $saved['allowDir'] }
if (-not $Node -and $saved['node']) { $Node = $saved['node'] }

if (-not $AllowDir) { $AllowDir = $root }
if (-not $Node) { $Node = $env:COMPUTERNAME.ToLower() }

New-Item -ItemType Directory -Force -Path $cfgDir | Out-Null
@{
  relay    = $Relay
  secret   = $Secret
  allowDir = $AllowDir
  node     = $Node
} | ConvertTo-Json | Set-Content -Path $cfgPath -Encoding UTF8

$argsList = @('--port', "$Port", '--allow-dir', $AllowDir, '--node', $Node)
if ($Relay) {
  $argsList += @('--relay', $Relay)
  if ($Secret) { $argsList += @('--relay-secret', $Secret) }
}

Write-Host "==> 启动 Antigravity E2EE Bridge (允许目录: $AllowDir)" -ForegroundColor Green
& $bin @argsList
