<#
.SYNOPSIS
  Allow the TTS port (8082) in from the home LAN only (Windows Firewall).

.DESCRIPTION
  Runs ON the box, from any directory. Ensures one inbound allow rule named "local-llm TTS TCP 8082":
  protocol TCP, local address 192.0.2.10, remote 192.0.2.0/24, all profiles. A rule with that
  name but other settings is replaced. No other rule is touched (the tailnet is covered by the
  existing rule "local-llm tailnet"); other enabled inbound rules that also cover the port or
  python.exe (for example from a Windows first-bind prompt) are listed for review.
  Ends with OK / FAILED and exit code (0 ok, 2 failed).

.PARAMETER DryRun
  Change nothing; report the rule that would be created or replaced.
#>
[CmdletBinding()]
param(
  [int]$Port = 8082,
  [string]$LocalAddress = '192.0.2.10',
  [string]$RemoteSubnet = '192.0.2.0/24',
  [switch]$DryRun,
  [string]$Root = 'C:\local-llm'
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ScriptName = 'network-tts-rule'
$RuleName = "local-llm TTS TCP $Port"

function Test-RuleMatches($Rule) {
  $pf = $Rule | Get-NetFirewallPortFilter
  $af = $Rule | Get-NetFirewallAddressFilter
  return ("$($Rule.Enabled)" -eq 'True' -and "$($Rule.Direction)" -eq 'Inbound' -and "$($Rule.Action)" -eq 'Allow' -and
    "$($pf.Protocol)" -eq 'TCP' -and "$($pf.LocalPort)" -eq "$Port" -and "$($af.LocalAddress)" -eq $LocalAddress -and
    ("$($af.RemoteAddress)" -eq $RemoteSubnet -or "$($af.RemoteAddress)" -eq '192.0.2.0/255.255.255.0'))
}

function Invoke-Main {
  Write-Log "Firewall: TCP $Port from $RemoteSubnet to $LocalAddress ($(if ($DryRun) { 'dry run' } else { 'execute' }))"
  $rule = Get-NetFirewallRule -DisplayName $RuleName -ErrorAction SilentlyContinue
  if ($rule -and (Test-RuleMatches $rule)) { Write-Log "rule ok: $RuleName" }
  elseif ($DryRun) { Write-Log "DRY RUN: would $(if ($rule) { 'replace' } else { 'create' }) rule '$RuleName'" }
  else {
    if ($rule) { $rule | Remove-NetFirewallRule; Write-Log "removed mismatched rule '$RuleName'" }
    New-NetFirewallRule -DisplayName $RuleName -Group 'local-llm' -Direction Inbound -Action Allow -Protocol TCP -LocalPort $Port `
      -LocalAddress $LocalAddress -RemoteAddress $RemoteSubnet -Profile Any | Out-Null
    if (-not (Test-RuleMatches (Get-NetFirewallRule -DisplayName $RuleName))) { throw "rule '$RuleName' did not apply as expected" }
    Write-Log "created rule '$RuleName'"
  }
  foreach ($r in (Get-NetFirewallRule -Direction Inbound -Enabled True | Where-Object { $_.DisplayName -ne $RuleName })) {
    $app = ($r | Get-NetFirewallApplicationFilter).Program
    $lp = "$(($r | Get-NetFirewallPortFilter).LocalPort)"
    if ($app -like '*python*' -or $lp -eq "$Port") {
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
