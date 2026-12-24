# Only run in a disposable Windows VM. This exercises shortcuts, HKCU and uninstall.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$PortablePath,
    [Parameter(Mandatory)][string]$SetupPath
)
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:MESHDESK_TEST_RUNNER -ne 'github-hosted' -or $env:RUNNER_OS -ne 'Windows') {
    throw 'This test requires a fresh GitHub-hosted Windows runner.'
}
function Invoke-CheckedProgram([string]$File, [string[]]$Arguments) {
    $process = Start-Process -FilePath $File -ArgumentList $Arguments -PassThru -Wait -WindowStyle Hidden
    if ($process.ExitCode -ne 0) { throw "$File exited with $($process.ExitCode)" }
}

$portable = (Get-Item -LiteralPath $PortablePath).FullName
$originalHash = (Get-FileHash -LiteralPath $portable).Hash
$setup = (Get-Item -LiteralPath $SetupPath).FullName
$version = (Get-Content -Raw -LiteralPath "$PSScriptRoot\..\..\versions.json" | ConvertFrom-Json).bridge
$install = Join-Path $env:LOCALAPPDATA 'Programs\MeshDesk Studio'
$exe = Join-Path $install 'MeshDesk Studio.exe'
$registration = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\MeshDeskStudio_is1'
$startup = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$menu = Join-Path ([Environment]::GetFolderPath('Programs')) 'MeshDesk Studio.lnk'
$desktop = Join-Path ([Environment]::GetFolderPath('DesktopDirectory')) 'MeshDesk Studio.lnk'
$config = Join-Path $HOME '.meshdesk'
foreach ($path in @($install, $registration, $menu, $desktop, $config)) {
    if (Test-Path -LiteralPath $path) { throw "Unexpected existing installation: $path" }
}
if (Get-ItemProperty -LiteralPath $startup -Name MeshDesk -ErrorAction SilentlyContinue) {
    throw 'Unexpected startup entry'
}
New-Item -ItemType Directory -Path $config | Out-Null
Set-Content -LiteralPath "$config\fixture.txt" -Value 'keep'
if (!(Test-Path -LiteralPath $startup)) { New-Item -Path $startup | Out-Null }

$shell = New-Object -ComObject WScript.Shell
$silent = @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/SP-')
foreach ($withDesktop in @($true, $false)) {
    $options = if ($withDesktop) { $silent } else { $silent + '/MERGETASKS=!desktopicon' }
    # Install with defaults, then install again over the existing copy. Exercise opt-out on a fresh install.
    $installs = if ($withDesktop) { 2 } else { 1 }
    for ($i = 1; $i -le $installs; $i++) {
        Write-Host "Install #$i (desktop shortcut: $withDesktop)"
        Invoke-CheckedProgram $setup $options
        if ((Get-FileHash -LiteralPath $exe).Hash -ne $originalHash) { throw 'Installed payload differs from portable EXE' }
        $app = Get-ItemProperty -LiteralPath $registration
        if ($app.DisplayName -notlike 'MeshDesk Studio*' -or $app.DisplayVersion -ne $version) {
            throw 'Incorrect entry in Installed apps'
        }
        if ((Test-Path -LiteralPath $desktop) -ne $withDesktop) { throw 'Desktop shortcut preference ignored' }
        $links = @($menu)
        if ($withDesktop) { $links += $desktop }
        foreach ($link in $links) {
            if (!(Test-Path -LiteralPath $link)) { throw "Missing shortcut: $link" }
            $shortcut = $shell.CreateShortcut($link)
            if ($shortcut.TargetPath -ne $exe -or $shortcut.WorkingDirectory -ne $install) { throw "Invalid shortcut: $link" }
        }
        # Go handles -h before opening the GUI, listening for connections or accessing user data.
        Invoke-CheckedProgram ($shell.CreateShortcut($menu).TargetPath) @('-h')
    }

    $auto = if ($withDesktop) { $exe } else { $portable }
    Set-ItemProperty -LiteralPath $startup -Name MeshDesk -Value ('"' + $auto + '"')
    $uninstaller = $app.UninstallString.Trim('"')
    if ($uninstaller -ne "$install\unins000.exe") { throw 'Unexpected uninstall command' }
    Invoke-CheckedProgram $uninstaller $silent
    foreach ($path in @($exe, $registration, $menu, $desktop)) {
        if (Test-Path -LiteralPath $path) { throw "Uninstall left $path" }
    }
    $remaining = (Get-ItemProperty -LiteralPath $startup).MeshDesk
    if ($withDesktop -and $remaining) { throw 'Orphan startup entry' }
    if (!$withDesktop -and $remaining -ne ('"' + $portable + '"')) { throw 'Portable startup entry changed' }
    if ((Get-FileHash -LiteralPath $portable).Hash -ne $originalHash -or
        (Get-Content -LiteralPath "$config\fixture.txt") -ne 'keep') { throw 'Uninstall changed shared files' }
    Write-Host 'Uninstall and data preservation checks passed'
}
