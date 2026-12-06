<#
.SYNOPSIS
  Allow the voice-service in from the home LAN and the tailnet (Windows Firewall): TCP 4390.

.DESCRIPTION
  Runs ON the box (admin), from any directory. Ensures one inbound allow rule in group local-llm:
    "local-llm voice"  TCP 4390 (Command Deck voice-service)
  remote 192.0.2.0/24 and 100.64.0.0/10 (tailnet), any local address, all profiles. A rule with
  that name but other settings is replaced. No other rule is touched; other enabled inbound rules
  that also cover port 4390 are listed for review.
  Ends with OK / FAILED and exit code (0 ok, 2 failed).

.PARAMETER Remove
  Delete the rule instead (rollback).
.PARAMETER DryRun
  Change nothing; report the rule that would be created, replaced or removed.
#>
[CmdletBinding()]
param(
  [string[]]$RemoteSubnet = @('192.0.2.0/24', '100.64.0.0/10'),
  [int]$Port = 4390,
  [switch]$Remove,
  [switch]$DryRun,
  [string]$Root = 'C:\local-llm'
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ScriptName = 'network-voice-rule'
$RuleName = 'local-llm voice'

function ConvertTo-Cidr([string]$Address) {
  if ($Address -notmatch '^([\d.]+)/([\d.]+)$') { return $Address }
  if ($Matches[2] -notlike '*.*') { return $Address }
  $bits = (([Net.IPAddress]::Parse($Matches[2])).GetAddressBytes() | ForEach-Object { [Convert]::ToString($_, 2) }) -join ''
  return '{0}/{1}' -f $Matches[1], ($bits.ToCharArray() | Where-Object { $_ -eq '1' }).Count
}

function Test-RuleMatches($Rule) {
  $pf = $Rule | Get-NetFirewallPortFilter
  $af = $Rule | Get-NetFirewallAddressFilter
  $remote = (@($af.RemoteAddress | ForEach-Object { ConvertTo-Cidr $_ }) | Sort-Object) -join ','
  return ("$($Rule.Enabled)" -eq 'True' -and "$($Rule.Direction)" -eq 'Inbound' -and "$($Rule.Action)" -eq 'Allow' -and
    "$($pf.Protocol)" -eq 'TCP' -and "$($pf.LocalPort)" -eq "$Port" -and
    "$($af.LocalAddress)" -eq 'Any' -and $remote -eq ((@($RemoteSubnet) | Sort-Object) -join ','))
}

function Invoke-Main {
  Write-Log "Firewall: voice-service TCP $Port from $($RemoteSubnet -join ', ') ($(if ($Remove) { 'remove' } else { 'ensure' }), $(if ($DryRun) { 'dry run' } else { 'execute' }))"
  $rule = Get-NetFirewallRule -DisplayName $RuleName -ErrorAction SilentlyContinue
  if ($Remove) {
    if (-not $rule) { Write-Log "absent: $RuleName" }
    elseif ($DryRun) { Write-Log "DRY RUN: would remove rule '$RuleName'" }
    else { $rule | Remove-NetFirewallRule; Write-Log "removed rule '$RuleName'" }
    return
  }
  if ($rule -and (Test-RuleMatches $rule)) { Write-Log "rule ok: $RuleName" }
  elseif ($DryRun) { Write-Log "DRY RUN: would $(if ($rule) { 'replace' } else { 'create' }) rule '$RuleName' (TCP $Port)" }
  else {
    if ($rule) { $rule | Remove-NetFirewallRule; Write-Log "removed mismatched rule '$RuleName'" }
    New-NetFirewallRule -DisplayName $RuleName -Group 'local-llm' -Direction Inbound -Action Allow -Protocol TCP `
      -LocalPort $Port -RemoteAddress $RemoteSubnet -Profile Any | Out-Null
    if (-not (Test-RuleMatches (Get-NetFirewallRule -DisplayName $RuleName))) { throw "rule '$RuleName' did not apply as expected" }
    Write-Log "created rule '$RuleName' (TCP $Port)"
  }
  foreach ($r in (Get-NetFirewallRule -Direction Inbound -Enabled True | Where-Object { $_.DisplayName -ne $RuleName })) {
    $lp = @(($r | Get-NetFirewallPortFilter).LocalPort)
    $hit = $lp | Where-Object { $_ -eq "$Port" -or ($_ -match '^(\d+)-(\d+)$' -and [int]$Matches[1] -le $Port -and [int]$Matches[2] -ge $Port) }
    if ($hit) { Write-Log "overlap (not changed): '$($r.DisplayName)' action=$($r.Action) profile=$($r.Profile) port=$($lp -join ',')" }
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
