<#
.SYNOPSIS
  Install the pinned uv into C:\local-llm\bin\uv (the one place the uv version/URL/SHA-256 live).

.DESCRIPTION
  Runs ON the box, from any directory. Idempotent: when bin\uv\uv.exe already reports the pinned
  version nothing is done; otherwise the release zip is downloaded into downloads\uv, its SHA-256 is
  checked and uv.exe is extracted to bin\uv. The stt, tts and voice-service installers call this
  script instead of carrying their own copy of the pin.
  Ends with OK / FAILED and exit code (0 ok, 1 prerequisite missing, 2 failed).

.PARAMETER DryRun
  Download nothing, change nothing; report what would happen.
#>
[CmdletBinding()]
param(
  [switch]$DryRun,
  [string]$Root = 'C:\local-llm'
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ScriptName = 'host-install-uv'
$UvVersion = '0.13.13'
$UvUrl = "https://github.com/astral-sh/uv/releases/download/$UvVersion/uv-x86_64-pc-windows-msvc.zip"
$UvSha256 = 'b656d0fee47bfac6d2656743c74131b248aaadcfa7359fa0b0c05b07d8ed576a'

function Invoke-Main {
  Write-Log "Install uv $UvVersion into $Root\bin\uv ($(if ($DryRun) { 'dry run' } else { 'execute' }))"
  if (-not (Test-Path -LiteralPath $Root)) { Complete-Run 1 "$Root missing (run scripts\host\prepare.ps1 first)" }
  $uv = Join-Path $Root 'bin\uv\uv.exe'
  if (Test-Path -LiteralPath $uv) {
    $version = "$(& $uv --version)"
    if ($version -like "*$UvVersion*") { Write-Log "uv present: $uv ($version)"; return }
    Write-Log "uv present but '$version' (want $UvVersion): replacing"
  }
  $dir = Join-Path $Root 'downloads\uv'
  $zip = Join-Path $dir "uv-$UvVersion.zip"
  if ($DryRun) { Write-Log "DRY RUN: would download $UvUrl -> $zip, check SHA-256 $UvSha256 and extract to $(Split-Path -Parent $uv)"; return }
  foreach ($t in 'curl.exe', 'tar.exe') { if (-not (Get-Command $t -ErrorAction SilentlyContinue)) { Complete-Run 1 "$t not found" } }
  New-Item -ItemType Directory -Force -Path $dir, (Split-Path -Parent $uv) | Out-Null
  if ((Invoke-Native 'curl.exe' @('-L', '-sS', '--fail', '--retry', '5', '-o', $zip, $UvUrl)) -ne 0) { throw 'uv download failed' }
  if ((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant() -ne $UvSha256) { throw "SHA-256 mismatch: $zip (delete it and rerun)" }
  if ((Invoke-Native 'tar.exe' @('-xf', $zip, '-C', (Split-Path -Parent $uv))) -ne 0) { throw "extract failed: $zip" }
  $version = "$(& $uv --version)"
  if ($version -notlike "*$UvVersion*") { throw "unexpected uv version '$version' (want $UvVersion)" }
  Write-Log "uv ready: $uv ($version)"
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
