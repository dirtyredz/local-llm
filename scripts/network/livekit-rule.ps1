<#
.SYNOPSIS
  Allow LiveKit in from the home LAN and the tailnet (Windows Firewall): TCP 7880,7881 + UDP 50000-50100.

.DESCRIPTION
  Runs ON the box (admin), from any directory. Ensures two inbound allow rules in group local-llm:
    "local-llm livekit TCP"  TCP 7880 (signalling/API) and 7881 (ICE over TCP)
    "local-llm livekit UDP"  UDP 50000-50100 (ICE/media)
  remote 192.0.2.0/24 and 100.64.0.0/10 (tailnet), any local address, all profiles. A rule with
  that name but other settings is replaced. No other rule is touched; other enabled inbound rules
  that also cover these ports or livekit-server.exe are listed for review.
  Ends with OK / FAILED and exit code (0 ok, 2 failed).

.PARAMETER Remove
  Delete the two rules instead (rollback).
.PARAMETER DryRun
  Change nothing; report the rules that would be created, replaced or removed.
#>
[CmdletBinding()]
param(
  [string[]]$RemoteSubnet = @('192.0.2.0/24', '100.64.0.0/10'),
  [switch]$Remove,
  [switch]$DryRun,
  [string]$Root = 'C:\local-llm'
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ScriptName = 'network-livekit-rule'
$Rules = [ordered]@{
  'local-llm livekit TCP' = @{ Protocol = 'TCP'; Ports = @('7880', '7881') }
  'local-llm livekit UDP' = @{ Protocol = 'UDP'; Ports = @('50000-50100') }
}

function ConvertTo-Cidr([string]$Address) {
  if ($Address -notmatch '^([\d.]+)/([\d.]+)$') { return $Address }
  if ($Matches[2] -notlike '*.*') { return $Address }
  $bits = (([Net.IPAddress]::Parse($Matches[2])).GetAddressBytes() | ForEach-Object { [Convert]::ToString($_, 2) }) -join ''
  return '{0}/{1}' -f $Matches[1], ($bits.ToCharArray() | Where-Object { $_ -eq '1' }).Count
}

function Test-RuleMatches($Rule, [hashtable]$Want) {
  $pf = $Rule | Get-NetFirewallPortFilter
  $af = $Rule | Get-NetFirewallAddressFilter
  $remote = (@($af.RemoteAddress | ForEach-Object { ConvertTo-Cidr $_ }) | Sort-Object) -join ','
  return ("$($Rule.Enabled)" -eq 'True' -and "$($Rule.Direction)" -eq 'Inbound' -and "$($Rule.Action)" -eq 'Allow' -and
    "$($pf.Protocol)" -eq $Want.Protocol -and ((@($pf.LocalPort) | Sort-Object) -join ',') -eq (($Want.Ports | Sort-Object) -join ',') -and
    "$($af.LocalAddress)" -eq 'Any' -and $remote -eq ((@($RemoteSubnet) | Sort-Object) -join ','))
}

function Invoke-Main {
  Write-Log "Firewall: LiveKit rules from $($RemoteSubnet -join ', ') ($(if ($Remove) { 'remove' } else { 'ensure' }), $(if ($DryRun) { 'dry run' } else { 'execute' }))"
  foreach ($name in $Rules.Keys) {
    $want = $Rules[$name]
    $rule = Get-NetFirewallRule -DisplayName $name -ErrorAction SilentlyContinue
    if ($Remove) {
      if (-not $rule) { Write-Log "absent: $name" }
      elseif ($DryRun) { Write-Log "DRY RUN: would remove rule '$name'" }
      else { $rule | Remove-NetFirewallRule; Write-Log "removed rule '$name'" }
      continue
    }
    if ($rule -and (Test-RuleMatches $rule $want)) { Write-Log "rule ok: $name"; continue }
    if ($DryRun) { Write-Log "DRY RUN: would $(if ($rule) { 'replace' } else { 'create' }) rule '$name' ($($want.Protocol) $($want.Ports -join ','))"; continue }
    if ($rule) { $rule | Remove-NetFirewallRule; Write-Log "removed mismatched rule '$name'" }
    New-NetFirewallRule -DisplayName $name -Group 'local-llm' -Direction Inbound -Action Allow -Protocol $want.Protocol `
      -LocalPort $want.Ports -RemoteAddress $RemoteSubnet -Profile Any | Out-Null
    if (-not (Test-RuleMatches (Get-NetFirewallRule -DisplayName $name) $want)) { throw "rule '$name' did not apply as expected" }
    Write-Log "created rule '$name' ($($want.Protocol) $($want.Ports -join ','))"
  }
  if ($Remove) { return }
  foreach ($r in (Get-NetFirewallRule -Direction Inbound -Enabled True | Where-Object { -not $Rules.Contains($_.DisplayName) })) {
    $app = ($r | Get-NetFirewallApplicationFilter).Program
    $lp = @(($r | Get-NetFirewallPortFilter).LocalPort)
    $hit = $lp | Where-Object { $_ -in '7880', '7881' -or ($_ -match '^(\d+)(-(\d+))?$' -and [int]$Matches[1] -le 50100 -and [int]$(if ($Matches[3]) { $Matches[3] } else { $Matches[1] }) -ge 50000) }
    if ($app -like '*livekit*' -or $hit) {
      Write-Log "overlap (not changed): '$($r.DisplayName)' action=$($r.Action) profile=$($r.Profile) program=$app port=$($lp -join ',')"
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
