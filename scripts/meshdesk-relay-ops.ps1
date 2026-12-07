<#
.SYNOPSIS
  MeshDesk AI Cloud Relay token issuer & status helper (zero hardcoded secrets/IPs).
.EXAMPLE
  .\scripts\meshdesk-relay-ops.ps1 -Action status
  .\scripts\meshdesk-relay-ops.ps1 -Action issue -Uid friend01 -Days 7 -MaxNodes 2 -Plan trial -CopyInvite
  .\scripts\meshdesk-relay-ops.ps1 -Action list
#>
param(
    [ValidateSet("issue", "list", "status", "revoke", "unrevoke", "revoked")]
    [string]$Action = "status",
    [string]$Uid = "",
    [int]$Days = 7,
    [int]$MaxNodes = 2,
    [ValidateSet("trial", "pro", "team")]
    [string]$Plan = "trial",
    [int]$Limit = 20,
    [string]$SshHost = $(if ($env:MESHDESK_RELAY_SSH) { $env:MESHDESK_RELAY_SSH } else { "meshdesk-relay" }),
    [string]$RelayUrl = "https://relay.meshdeskai.com",
    [switch]$CopyInvite
)

$ErrorActionPreference = "Stop"

function Invoke-RelaySsh([string]$RemoteCmd) {
    $out = & ssh -o ConnectTimeout=8 $SshHost $RemoteCmd 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "SSH failed ($SshHost): $($out -join "`n")"
    }
    return $out
}

switch ($Action) {
    "status" {
        $raw = (Invoke-RelaySsh "sudo meshdesk-token status") -join ""
        $obj = $raw | ConvertFrom-Json
        Write-Host "MeshDesk Cloud Relay Status ($RelayUrl)" -ForegroundColor Cyan
        $obj | Format-List
    }
    "list" {
        $lines = Invoke-RelaySsh "sudo meshdesk-token list $Limit"
        $lines | ForEach-Object { Write-Host $_ }
    }
    "revoked" {
        $lines = Invoke-RelaySsh "sudo meshdesk-token revoked"
        $lines | ForEach-Object { Write-Host $_ }
    }
    "revoke" {
        if (-not $Uid -or $Uid -notmatch '^[a-zA-Z0-9._-]{2,48}$') { throw "Please provide -Uid to revoke." }
        (Invoke-RelaySsh "sudo meshdesk-token revoke $Uid") | ForEach-Object { Write-Host $_ -ForegroundColor Yellow }
    }
    "unrevoke" {
        if (-not $Uid -or $Uid -notmatch '^[a-zA-Z0-9._-]{2,48}$') { throw "Please provide -Uid to unrevoke." }
        (Invoke-RelaySsh "sudo meshdesk-token unrevoke $Uid") | ForEach-Object { Write-Host $_ -ForegroundColor Green }
    }
    "issue" {
        if (-not $Uid -or $Uid -notmatch '^[a-zA-Z0-9._-]{2,48}$') {
            throw "Please provide -Uid (2-48 chars: letters, digits, ., _, -). Example: -Uid friend01"
        }
        $lines = Invoke-RelaySsh "sudo meshdesk-token issue $Uid $Days $MaxNodes $Plan"
        $kv = @{}
        foreach ($l in $lines) {
            if ($l -match '^([A-Z_]+)=(.*)$') { $kv[$Matches[1]] = $Matches[2] }
        }
        $tok = $kv["TOKEN"]
        $exp = $kv["EXP"]
        if (-not $tok) { throw "No token returned:`n$($lines -join "`n")" }

        $invite = @"
【MeshDesk AI 远程开发体验邀请】
1. 官网下载电脑端 + 安卓端：https://meshdeskai.com
2. 电脑打开 MeshDesk.exe -> 点击「中继设置」：
   - 中继地址：$RelayUrl
   - 体验凭证：$tok
   - 有效期至：$exp（支持 $MaxNodes 台电脑同时在线，端到端加密，服务器零明文）
3. 保存后打开手机 App 扫码即可 5G 远程控制本机 AI 编程助手（Antigravity / Codex / Claude Code / DeepSeek / OpenCode / WorkBuddy）。
使用文档：https://meshdeskai.com/docs
"@
        Write-Host "`nIssued token for [$Uid] ($Plan, ${Days}d, max ${MaxNodes} hosts, exp $exp):" -ForegroundColor Green
        Write-Host $tok -ForegroundColor Yellow
        Write-Host "`n--- Copy & send to tester ---" -ForegroundColor Cyan
        Write-Host $invite
        if ($CopyInvite) {
            Set-Clipboard -Value $invite
            Write-Host "`n[Copied invite message to clipboard]" -ForegroundColor Green
        }
    }
}
