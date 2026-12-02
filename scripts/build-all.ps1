param(
  [switch]$SkipApk
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$dist = Join-Path $root 'dist'
New-Item -ItemType Directory -Force -Path $dist | Out-Null

Write-Host '==> [1/3] 编译零知识中继 (Ubuntu Linux amd64)...' -ForegroundColor Cyan
Push-Location (Join-Path $root 'services\relay')
$env:GOOS = 'linux'; $env:GOARCH = 'amd64'; $env:CGO_ENABLED = '0'
go build -ldflags="-s -w" -o (Join-Path $dist 'meshdesk-relay-linux-amd64') .
Pop-Location

Write-Host '==> [2/3] 编译电脑端 E2EE Bridge (Windows amd64)...' -ForegroundColor Cyan
Push-Location (Join-Path $root 'services\bridge')
$env:GOOS = 'windows'; $env:GOARCH = 'amd64'; $env:CGO_ENABLED = '0'
go build -ldflags="-s -w" -o (Join-Path $dist 'meshdesk-bridge.exe') .
Pop-Location

if (-not $SkipApk) {
  Write-Host '==> [3/3] 编译 Android 轻量 Release APK (arm64)...' -ForegroundColor Cyan
  $base = 'D:\sys_install'
  if (Test-Path "$base\flutter\bin") {
    $env:JAVA_HOME = "$base\jdk17"
    $env:ANDROID_HOME = "$base\Android\Sdk"
    $env:ANDROID_SDK_ROOT = "$base\Android\Sdk"
    $env:ANDROID_USER_HOME = "$base\Android\.android"
    $env:PUB_CACHE = "$base\pub_cache"
    $env:GRADLE_USER_HOME = "$base\gradle_home"
    $env:Path = "$base\flutter\bin;$base\jdk17\bin;$base\Android\Sdk\platform-tools;$env:Path"
  }
  Push-Location (Join-Path $root 'apps\mobile')
  flutter build apk --release --target-platform android-arm64
  Copy-Item -Force 'build\app\outputs\flutter-apk\app-release.apk' (Join-Path $dist 'meshdesk-arm64.apk')
  Pop-Location
}

Write-Host '==> 构建完成，产物列表：' -ForegroundColor Green
Get-ChildItem $dist | Select-Object Name, @{N='SizeMB';E={[math]::Round($_.Length/1MB,2)}}
