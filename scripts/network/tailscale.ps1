<#
.SYNOPSIS
  Install Tailscale, run it unattended, and allow the model ports in from the tailnet.

.DESCRIPTION
  Runs ON the box (admin), from any directory. Idempotent:
   1. Installs Tailscale (signed MSI from pkgs.tailscale.com into <Root>\downloads, silent install; the installer itself
      lands in Program Files, which is unavoidable) unless tailscale.exe is already present.
   2. Sets the Tailscale service to start automatically at boot and starts it.
   3. Runs `tailscale up --unattended --hostname gpubox` in the background with output to
      <Root>\logs\tailscale-up.log (it waits for a browser login when the node is not authenticated;
      the login URL appears in that log). No exit node, no subnet routing.
   4. Creates ONE firewall rule "local-llm tailnet": inbound TCP 8080,8081,8082 from 100.64.0.0/10,
      all profiles. Existing rules are not touched.
  Ends with OK / FAILED and exit code (0 ok, 2 failed).

.PARAMETER DryRun
  Change nothing; report what would happen.
#>
[CmdletBinding()]
param(
  [switch]$DryRun,
  [string]$Root = 'C:\local-llm',
  [string]$Hostname = 'gpubox',
  [int[]]$Port = @(8080, 8081, 8082),
  [string]$TailnetRange = '100.64.0.0/10'
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ScriptName = 'network-tailscale'
$RuleName = 'local-llm tailnet'

function Get-TailscaleExe {
  $p = Join-Path $env:ProgramFiles 'Tailscale\tailscale.exe'
  if (Test-Path -LiteralPath $p) { return $p }
  return $null
}

function Install-Tailscale {
  if (Get-TailscaleExe) { Write-Log "tailscale already installed: $(& (Get-TailscaleExe) version | Select-Object -First 1)"; return }
  $dl = Join-Path $Root 'downloads\tailscale'
  if ($DryRun) { Write-Log "DRY RUN: would download the signed MSI from pkgs.tailscale.com into $dl and install it silently"; return }
  New-Item -ItemType Directory -Force -Path $dl | Out-Null
  $msi = Join-Path $dl 'tailscale-setup-latest-amd64.msi'
  [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
  Invoke-WebRequest -UseBasicParsing -Uri 'https://pkgs.tailscale.com/stable/tailscale-setup-latest-amd64.msi' -OutFile $msi
  $sig = Get-AuthenticodeSignature -LiteralPath $msi
  if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'Tailscale') { throw "installer signature check failed: $($sig.Status) $($sig.SignerCertificate.Subject)" }
  Write-Log "installing $msi (signed: $($sig.SignerCertificate.Subject))"
  $p = Start-Process msiexec.exe -ArgumentList @('/i', "`"$msi`"", '/qn', '/norestart', 'TS_UNATTENDEDMODE=always') -Wait -PassThru
  if ($p.ExitCode -notin 0, 3010) { throw "msiexec exited $($p.ExitCode)" }
  if (-not (Get-TailscaleExe)) { throw 'tailscale.exe not found after install' }
}

function Set-TailscaleService {
  if ($DryRun) { Write-Log 'DRY RUN: would set service Tailscale to Automatic and start it'; return }
  Set-Service -Name Tailscale -StartupType Automatic
  if ((Get-Service Tailscale).Status -ne 'Running') { Start-Service Tailscale }
  $s = Get-Service Tailscale
  Write-Log "service Tailscale: $($s.Status), start type $($s.StartType)"
  if ("$($s.StartType)" -ne 'Automatic') { throw 'Tailscale service is not Automatic' }
}

function Start-TailscaleUp {
  $log = Join-Path $Root 'logs\tailscale-up.log'
  if ($DryRun) { Write-Log "DRY RUN: would run 'tailscale up --unattended --hostname $Hostname' in the background, output to $log"; return }
  $exe = Get-TailscaleExe
  $state = (& $exe status --json | ConvertFrom-Json).BackendState
  Write-Log "backend state: $state"
  if ($state -eq 'Running') { Write-Log 'already logged in; skipping tailscale up'; return }
  $ps = (Get-Command powershell.exe).Source
  $cmd = "& '$exe' up --unattended --hostname $Hostname *>> '$log'"
  Start-Process $ps -ArgumentList @('-NoProfile', '-WindowStyle', 'Hidden', '-Command', $cmd) -WindowStyle Hidden | Out-Null
  $url = $null
  for ($i = 0; $i -lt 20 -and -not $url; $i++) {
    Start-Sleep -Seconds 1
    if (Test-Path -LiteralPath $log) { $url = (Select-String -LiteralPath $log -Pattern 'https://login\.tailscale\.com/\S+' | Select-Object -Last 1).Matches.Value }
  }
  if ($url) { Write-Log "LOGIN URL: $url" } else { Write-Log "no login URL in $log yet (check it)" }
}

function Set-TailnetFirewall {
  $rule = Get-NetFirewallRule -DisplayName $RuleName -ErrorAction SilentlyContinue
  if ($DryRun) { Write-Log "DRY RUN: would $(if ($rule) { 'replace' } else { 'create' }) rule '$RuleName': TCP $($Port -join ',') from $TailnetRange"; return }
  if ($rule) { $rule | Remove-NetFirewallRule }
  New-NetFirewallRule -DisplayName $RuleName -Group 'local-llm' -Direction Inbound -Action Allow -Protocol TCP `
    -LocalPort $Port -RemoteAddress $TailnetRange -Profile Any | Out-Null
  $r = Get-NetFirewallRule -DisplayName $RuleName
  Write-Log "rule '$RuleName': enabled=$($r.Enabled) ports=$(($r | Get-NetFirewallPortFilter).LocalPort -join ',') remote=$(($r | Get-NetFirewallAddressFilter).RemoteAddress)"
}

function Invoke-Main {
  Write-Log "Tailscale setup ($(if ($DryRun) { 'dry run' } else { 'execute' }))"
  Install-Tailscale
  if (-not $DryRun -or (Get-TailscaleExe)) { Set-TailscaleService }
  Start-TailscaleUp
  Set-TailnetFirewall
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
$script:LogFile = $null
Start-LogFile
try { Invoke-Main } catch { Complete-Run 2 $_.Exception.Message }
Complete-Run 0
