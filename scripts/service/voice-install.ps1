<#
.SYNOPSIS
  Prepare the box to host Command Deck's voice-service (S1h): uv, secret, directories, firewall, the local-llm-voice service.

.DESCRIPTION
  Runs ON the box (admin), from any directory. Steps (each idempotent, none touches the other services):
    1. bin\uv\uv.exe: the pinned uv 0.13.13 (same version/SHA-256 as scripts\voice\stt\install.ps1): copied from
       stt\bin\uv-0.13.13\uv.exe when present, otherwise downloaded (SHA-256 checked);
    2. config\secrets\voice.env with VOICE_LOCAL_SERVICE_SECRET=<32 random bytes, hex>: created only when
       missing (never regenerated, never printed), same ACL as livekit.env (SYSTEM + Administrators full,
       LocalService read, no inheritance);
    3. voice-service\{cache,logs} (LocalService modify);
    4. scripts\network\voice-rule.ps1 (firewall 'local-llm voice', TCP 4390, LAN + tailnet);
    5. scripts\service\install.ps1 -Service voice: registers local-llm-voice Stopped / Manual. It is NOT
       started: the Command Deck deploy puts voice-service\ in place and runs Restart-Service local-llm-voice.
       After the first good deploy run scripts\service\install.ps1 -Service voice -Finalize.
  Rollback: scripts\service\uninstall.ps1 -Service voice; scripts\network\voice-rule.ps1 -Remove; delete
  C:\local-llm\voice-service, bin\uv and config\secrets\voice.env if wanted.
  Ends with OK / FAILED and exit code (0 ok, 1 prerequisite missing, 2 failed).

.PARAMETER DryRun
  Download nothing, change nothing; print the plan.
#>
[CmdletBinding()]
param(
  [switch]$DryRun,
  [string]$Root = 'C:\local-llm'
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ScriptName = 'voice-install'
$UvVersion = '0.13.13'
$UvUrl = "https://github.com/astral-sh/uv/releases/download/$UvVersion/uv-x86_64-pc-windows-msvc.zip"
$UvSha256 = 'b656d0fee47bfac6d2656743c74131b248aaadcfa7359fa0b0c05b07d8ed576a'
$Voice = Join-Path $Root 'voice-service'

function Install-Uv {
  $uv = Join-Path $Root 'bin\uv\uv.exe'
  if (Test-Path -LiteralPath $uv) { Write-Log "uv present: $uv ($(& $uv --version))"; return }
  $source = Join-Path $Root "stt\bin\uv-$UvVersion\uv.exe"
  if ($DryRun) { Write-Log "DRY RUN: would copy $source (or download $UvUrl, SHA-256 $UvSha256) to $uv"; return }
  New-Item -ItemType Directory -Force -Path (Split-Path -Parent $uv) | Out-Null
  if (Test-Path -LiteralPath $source) { Copy-Item -LiteralPath $source -Destination $uv; Write-Log "copied $source" }
  else {
    $dir = Join-Path $Root 'downloads\uv'
    $zip = Join-Path $dir "uv-$UvVersion.zip"
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    if ((Invoke-Native 'curl.exe' @('-L', '-sS', '--fail', '--retry', '5', '-o', $zip, $UvUrl)) -ne 0) { throw 'uv download failed' }
    if ((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant() -ne $UvSha256) { throw "SHA-256 mismatch: $zip" }
    if ((Invoke-Native 'tar.exe' @('-xf', $zip, '-C', (Split-Path -Parent $uv))) -ne 0) { throw "extract failed: $zip" }
  }
  $version = "$(& $uv --version)"
  if ($version -notlike "*$UvVersion*") { throw "unexpected uv version '$version' (want $UvVersion)" }
  Write-Log "uv ready: $uv ($version)"
}

function Install-Secret {
  $dir = Join-Path $Root 'config\secrets'
  $file = Join-Path $dir 'voice.env'
  if ($DryRun) { Write-Log "DRY RUN: would restrict $dir to SYSTEM/Administrators (full) + LocalService (read) and $(if (Test-Path -LiteralPath $file) { 'keep' } else { 'generate' }) $file"; return }
  New-Item -ItemType Directory -Force -Path $dir | Out-Null
  # SIDs: S-1-5-18 SYSTEM, S-1-5-32-544 Administrators, S-1-5-19 LocalService.
  if ((Invoke-Native 'icacls.exe' @($dir, '/inheritance:r', '/grant:r', '*S-1-5-18:(OI)(CI)F', '*S-1-5-32-544:(OI)(CI)F', '*S-1-5-19:(OI)(CI)RX')) -ne 0) { throw "icacls $dir failed" }
  if (-not (Test-Path -LiteralPath $file)) {
    $bytes = New-Object byte[] 32
    [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    Set-Content -LiteralPath $file -Encoding ASCII -Value "VOICE_LOCAL_SERVICE_SECRET=$(($bytes | ForEach-Object { $_.ToString('x2') }) -join '')"
    Write-Log "generated VOICE_LOCAL_SERVICE_SECRET in $file (value not shown)"
  } else { Write-Log "kept existing $file" }
  if ((Invoke-Native 'icacls.exe' @($file, '/reset')) -ne 0) { throw "icacls $file /reset failed" }
  if (@(Get-Content -LiteralPath $file | Where-Object { $_ -like 'VOICE_LOCAL_SERVICE_SECRET=?*' }).Count -ne 1) { throw "$file lacks VOICE_LOCAL_SERVICE_SECRET" }
}

function Install-Directories {
  foreach ($d in 'cache', 'logs') {
    $path = Join-Path $Voice $d
    if ($DryRun) { Write-Log "DRY RUN: would create $path with LocalService modify"; continue }
    New-Item -ItemType Directory -Force -Path $path | Out-Null
    if ((Invoke-Native 'icacls.exe' @($path, '/grant', '*S-1-5-19:(OI)(CI)M')) -ne 0) { throw "icacls $path failed" }
  }
}

function Invoke-Main {
  Write-Log "Prepare voice-service host ($(if ($DryRun) { 'dry run' } else { 'execute' }))"
  foreach ($f in 'scripts\service\install.ps1', 'scripts\service\run.ps1', 'scripts\network\voice-rule.ps1') {
    if (-not (Test-Path -LiteralPath (Join-Path $Root $f))) { Complete-Run 1 "missing $Root\$f (copy scripts\ from the repo first)" }
  }
  Install-Uv
  Install-Secret
  Install-Directories
  $common = @{ Root = $Root }
  if ($DryRun) { $common.DryRun = $true }
  & (Join-Path $Root 'scripts\network\voice-rule.ps1') @common
  if ($LASTEXITCODE -ne 0) { throw "voice-rule.ps1 failed with $LASTEXITCODE" }
  & (Join-Path $Root 'scripts\service\install.ps1') -Service voice @common
  if ($LASTEXITCODE -ne 0) { throw "service install.ps1 -Service voice failed with $LASTEXITCODE" }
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
