<#
.SYNOPSIS
  Install the LiveKit server (pinned native Windows release) as the boot service local-llm-livekit.

.DESCRIPTION
  Runs ON the box (admin), from any directory. Steps:
    1. downloads livekit_<version>_windows_amd64.zip (pinned, SHA-256 checked) into
       downloads\livekit\ and copies livekit-server.exe to bin\livekit\;
    2. creates config\secrets\ readable only by SYSTEM, Administrators (full) and LocalService (read),
       inheritance removed; if config\secrets\livekit.env does not exist, generates the key pair
       there (key name -KeyName, 32-byte random secret) as LIVEKIT_API_KEY / LIVEKIT_API_SECRET /
       LIVEKIT_KEYS lines. An existing file is kept. The secret is never printed;
    3. writes livekit\livekit.yaml (no secret: scripts\service\run.ps1 passes LIVEKIT_KEYS from the
       env file to the server);
    4. runs scripts\network\lan-rule.ps1 (firewall) and scripts\service\install.ps1 -Service
       livekit (WinSW service, logs in livekit\logs\), which waits for GET http://127.0.0.1:7880/.
  The other local-llm services are not touched.
  Rollback: scripts\service\uninstall.ps1 -Service livekit; scripts\network\lan-rule.ps1 -Remove (both rules: see README).
  Ends with OK / FAILED and exit code (0 ok, 1 prerequisite missing, 2 failed).

.PARAMETER NodeIp
  Address LiveKit advertises in ICE candidates (default the box's LAN address).
.PARAMETER DryRun
  Download nothing, change nothing; print the plan and the generated livekit.yaml.
#>
[CmdletBinding()]
param(
  [string]$NodeIp = '192.0.2.10',
  [string]$KeyName = 'gpubox',
  [switch]$DryRun,
  [string]$Root = 'C:\local-llm'
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ScriptName = 'livekit-install'
$Version = '1.13.11'
$ZipName = "livekit_${Version}_windows_amd64.zip"
$ZipUrl = "https://github.com/livekit/livekit/releases/download/v$Version/$ZipName"
$ZipSha256 = '5d071ea43339f0140d24a66f0b2ff8a7bf6c4d0dceb19b30abca835670213667'

function Install-Binary {
  $dir = Join-Path $Root 'downloads\livekit'
  $zip = Join-Path $dir $ZipName
  $exe = Join-Path $Root 'bin\livekit\livekit-server.exe'
  if ($DryRun) { Write-Log "DRY RUN: would download $ZipUrl to $zip, check SHA-256 $ZipSha256 and copy livekit-server.exe to $exe"; return }
  New-Item -ItemType Directory -Force -Path $dir, (Split-Path -Parent $exe) | Out-Null
  if (-not (Test-Path -LiteralPath $zip)) {
    if ((Invoke-Native 'curl.exe' @('-sSfL', '--retry', '3', '-o', "$zip.part", $ZipUrl)) -ne 0) { throw "download failed: $ZipUrl" }
    Move-Item -LiteralPath "$zip.part" -Destination $zip -Force
  }
  $hash = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
  if ($hash -ne $ZipSha256) { throw "$ZipName SHA-256 mismatch: $hash (expected $ZipSha256); delete $zip and rerun" }
  Write-Log "LiveKit $Version verified: $zip"
  $extract = Join-Path $dir "extract-$Version"
  if (Test-Path -LiteralPath $extract) { Remove-Item -LiteralPath $extract -Recurse -Force }
  Expand-Archive -LiteralPath $zip -DestinationPath $extract
  $new = Join-Path $extract 'livekit-server.exe'
  if ((Test-Path -LiteralPath $exe) -and (Get-FileHash $exe).Hash -eq (Get-FileHash $new).Hash) { Write-Log "binary current: $exe"; return }
  $svc = Get-Service -Name 'local-llm-livekit' -ErrorAction SilentlyContinue
  if ($svc -and $svc.Status -ne 'Stopped') { Stop-Service -Name 'local-llm-livekit' -Force; Write-Log 'stopped local-llm-livekit to replace the binary' }
  Copy-Item -LiteralPath $new -Destination $exe -Force
  Write-Log "installed $exe"
}

function Install-Secrets {
  $dir = Join-Path $Root 'config\secrets'
  $file = Join-Path $dir 'livekit.env'
  if ($DryRun) { Write-Log "DRY RUN: would restrict $dir to SYSTEM/Administrators (full) + LocalService (read) and $(if (Test-Path -LiteralPath $file) { 'keep' } else { 'generate' }) $file"; return }
  New-Item -ItemType Directory -Force -Path $dir | Out-Null
  # SIDs: S-1-5-18 SYSTEM, S-1-5-32-544 Administrators, S-1-5-19 LocalService.
  if ((Invoke-Native 'icacls.exe' @($dir, '/inheritance:r', '/grant:r', '*S-1-5-18:(OI)(CI)F', '*S-1-5-32-544:(OI)(CI)F', '*S-1-5-19:(OI)(CI)RX')) -ne 0) { throw "icacls $dir failed" }
  if (-not (Test-Path -LiteralPath $file)) {
    $bytes = New-Object byte[] 32
    [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    $secret = ($bytes | ForEach-Object { $_.ToString('x2') }) -join ''
    Set-Content -LiteralPath $file -Encoding ASCII -Value @(
      "LIVEKIT_API_KEY=$KeyName", "LIVEKIT_API_SECRET=$secret", "LIVEKIT_KEYS=${KeyName}: $secret")
    Write-Log "generated key pair '$KeyName' in $file (secret not shown)"
  } else { Write-Log "kept existing $file" }
  if ((Invoke-Native 'icacls.exe' @($file, '/reset')) -ne 0) { throw "icacls $file /reset failed" }
  $names = @(Get-Content -LiteralPath $file | ForEach-Object { ($_ -split '=', 2)[0] })
  foreach ($n in 'LIVEKIT_API_KEY', 'LIVEKIT_API_SECRET', 'LIVEKIT_KEYS') { if ($names -notcontains $n) { throw "$file lacks $n" } }
}

function Get-Yaml {
  @"
# LiveKit server for local voice (written by scripts\voice\livekit\install.ps1; no secret here:
# scripts\service\run.ps1 sets LIVEKIT_KEYS from $Root\config\secrets\livekit.env).
port: 7880
rtc:
  tcp_port: 7881
  port_range_start: 50000
  port_range_end: 50100
  # Private LAN: advertise the LAN address, not a STUN-discovered public IP.
  use_external_ip: false
  node_ip: $NodeIp
room:
  auto_create: true
  empty_timeout: 60
logging:
  level: info
"@
}

function Invoke-Main {
  Write-Log "Install LiveKit $Version ($(if ($DryRun) { 'dry run' } else { 'execute' }))"
  foreach ($f in 'scripts\service\install.ps1', 'scripts\service\run.ps1', 'scripts\network\lan-rule.ps1') {
    if (-not (Test-Path -LiteralPath (Join-Path $Root $f))) { Complete-Run 1 "missing $Root\$f (copy scripts\ from the repo first)" }
  }
  Install-Binary
  Install-Secrets
  $yamlPath = Join-Path $Root 'livekit\livekit.yaml'
  if ($DryRun) { Write-Log "DRY RUN: would write ${yamlPath}:`n$(Get-Yaml)" }
  else {
    New-Item -ItemType Directory -Force -Path (Join-Path $Root 'livekit\logs') | Out-Null
    Set-Content -LiteralPath $yamlPath -Value (Get-Yaml) -Encoding ASCII
    Write-Log "wrote $yamlPath"
  }
  $common = @{ Root = $Root }
  if ($DryRun) { $common.DryRun = $true }
  $rule = Join-Path $Root 'scripts\network\lan-rule.ps1'
  & $rule -Name 'local-llm livekit TCP' -Port 7880, 7881 -Tailnet -Program '*livekit*' @common
  if ($LASTEXITCODE -ne 0) { throw "lan-rule.ps1 (livekit TCP) failed with $LASTEXITCODE" }
  & $rule -Name 'local-llm livekit UDP' -Protocol UDP -Port '50000-50100' -Tailnet -Program '*livekit*' @common
  if ($LASTEXITCODE -ne 0) { throw "lan-rule.ps1 (livekit UDP) failed with $LASTEXITCODE" }
  & (Join-Path $Root 'scripts\service\install.ps1') -Service livekit @common
  if ($LASTEXITCODE -ne 0) { throw "service install.ps1 -Service livekit failed with $LASTEXITCODE" }
}

# ---- run block (inline by design: every scripts/<area>/<verb>.ps1 carries the same ~20 lines) ----
function Write-Log([string]$Message) {
  $line = '{0} {1}' -f (Get-Date -Format 'HH:mm:ss'), $Message
  Write-Host $line
  if ($script:LogFile) { Add-Content -LiteralPath $script:LogFile -Value $line -Encoding UTF8 }
}
function Start-LogFile {
  $dir = Join-Path $Root 'logs'
  if (Test-Path -LiteralPath $dir) { $script:LogFile = Join-Path $dir ('{0}-{1}.log' -f $ScriptName, (Get-Date -Format 'yyyyMMdd-HHmmss')) }
}
function Complete-Run([int]$Code, [string]$Reason) {
  if ($Reason) { Write-Log "STOPPED: $Reason" }
  $final = if ($Code -eq 0) { 'OK' } else { "FAILED (exit $Code)" }
  Write-Log ($final + $(if ($script:LogFile) { " log: $script:LogFile" } else { '' }))
  exit $Code
}
function Invoke-Native([string]$Exe, [string[]]$ArgList) {
  Write-Log "> $Exe $($ArgList -join ' ')"
  $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  try { & $Exe @ArgList 2>&1 | ForEach-Object { Write-Log "  $_" }; return [int]$LASTEXITCODE } finally { $ErrorActionPreference = $prev }
}
$script:LogFile = $null
Start-LogFile
try { Invoke-Main } catch { Complete-Run 2 $_.Exception.Message }
Complete-Run 0
