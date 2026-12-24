# Inno Setup 6.3+ (x64compatible). Use the same bytes as the portable download.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$PortablePath,
    [Parameter(Mandatory)][string]$OutputDir
)
$ErrorActionPreference = 'Stop'
$exe = (Get-Item -LiteralPath $PortablePath -ErrorAction Stop).FullName
$version = (Get-Content -Raw -LiteralPath "$PSScriptRoot\..\..\versions.json" | ConvertFrom-Json).bridge
if ($version -notmatch '^\d+\.\d+\.\d+$') { throw "Invalid Bridge version: $version" }

$compiler = Get-Command ISCC.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
$iscc = if ($compiler) { $compiler.Source } else { Join-Path ${env:ProgramFiles(x86)} 'Inno Setup 6\ISCC.exe' }
if (!(Test-Path -LiteralPath $iscc -PathType Leaf)) { throw 'Install Inno Setup 6.3+ or add ISCC.exe to PATH.' }

$out = [IO.Directory]::CreateDirectory($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDir)).FullName
& $iscc /Qp "/DBridgeVersion=$version" "/DPortableExe=$exe" "/O$out" "$PSScriptRoot\meshdesk.iss"
if ($LASTEXITCODE -ne 0 -or !(Test-Path -LiteralPath "$out\MeshDesk-Setup-x64.exe" -PathType Leaf)) {
    throw "Windows installer build failed ($LASTEXITCODE)"
}
