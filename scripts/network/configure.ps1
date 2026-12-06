<#
.SYNOPSIS
  Allow the LLM port in from the home LAN only (Windows Firewall), and list overlapping rules.

.DESCRIPTION
  Runs ON the box, from any directory. Ensures one inbound allow rule per port, named
  "local-llm TCP <port>": protocol TCP, local address 192.0.2.10, remote 192.0.2.0/24, all
  profiles. A rule with that name but other settings is corrected. No other rule is touched (SSH
  stays as it is); enabled inbound rules that also cover the port or llama-server.exe (for example
  ones Windows creates from its first-bind prompt) are listed for review.
  Ends with OK / FAILED and exit code (0 ok, 2 failed).

.PARAMETER Port
  TCP ports to allow (LLM 8080; STT 8081 and TTS 8082 join in later slices).
.PARAMETER DryRun
  Change nothing; report the rule that would be created or corrected.
#>
[CmdletBinding()]
param(
  [int[]]$Port = @(8080),
  [string]$LocalAddress = '192.0.2.10',
  [string]$RemoteSubnet = '192.0.2.0/24',
  [switch]$DryRun,
  [string]$Root = 'C:\local-llm'
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ScriptName = 'network-configure'

function Test-RuleMatches($Rule, [int]$P) {
  $pf = $Rule | Get-NetFirewallPortFilter
  $af = $Rule | Get-NetFirewallAddressFilter
  return ("$($Rule.Enabled)" -eq 'True' -and "$($Rule.Direction)" -eq 'Inbound' -and "$($Rule.Action)" -eq 'Allow' -and
    "$($pf.Protocol)" -eq 'TCP' -and "$($pf.LocalPort)" -eq "$P" -and "$($af.LocalAddress)" -eq $LocalAddress -and
    ("$($af.RemoteAddress)" -eq $RemoteSubnet -or "$($af.RemoteAddress)" -eq '192.0.2.0/255.255.255.0'))
}

function Invoke-Main {
  Write-Log "Firewall: TCP $($Port -join ',') from $RemoteSubnet to $LocalAddress ($(if ($DryRun) { 'dry run' } else { 'execute' }))"
  Get-NetConnectionProfile | ForEach-Object { Write-Log "network profile: $($_.InterfaceAlias) $($_.NetworkCategory)" }
  foreach ($p in $Port) {
    $name = "local-llm TCP $p"
    $rule = Get-NetFirewallRule -DisplayName $name -ErrorAction SilentlyContinue
    if ($rule -and (Test-RuleMatches $rule $p)) { Write-Log "rule ok: $name" }
    elseif ($DryRun) { Write-Log "DRY RUN: would $(if ($rule) { 'replace' } else { 'create' }) rule '$name'" }
    else {
      if ($rule) { $rule | Remove-NetFirewallRule; Write-Log "removed mismatched rule '$name'" }
      New-NetFirewallRule -DisplayName $name -Group 'local-llm' -Direction Inbound -Action Allow -Protocol TCP -LocalPort $p `
        -LocalAddress $LocalAddress -RemoteAddress $RemoteSubnet -Profile Any | Out-Null
      if (-not (Test-RuleMatches (Get-NetFirewallRule -DisplayName $name) $p)) { throw "rule '$name' did not apply as expected" }
      Write-Log "created rule '$name'"
    }
  }
  # Review only: other enabled inbound rules that also reach these ports or the server binary.
  foreach ($r in (Get-NetFirewallRule -Direction Inbound -Enabled True | Where-Object { $_.DisplayName -notlike 'local-llm TCP *' })) {
    $app = ($r | Get-NetFirewallApplicationFilter).Program
    $lp = "$(($r | Get-NetFirewallPortFilter).LocalPort)"
    if ($app -like '*llama-server*' -or ($Port | Where-Object { $lp -eq "$_" })) {
      Write-Log "overlap (not changed): '$($r.DisplayName)' action=$($r.Action) profile=$($r.Profile) program=$app port=$lp"
    }
  }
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
