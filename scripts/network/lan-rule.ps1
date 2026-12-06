<#
.SYNOPSIS
  Ensure ONE inbound Windows Firewall allow rule for a local-llm port, from the home LAN (and optionally the tailnet).

.DESCRIPTION
  Runs ON the box (admin), from any directory. Ensures one inbound allow rule in group local-llm: the
  given name, protocol, port(s) or range, all profiles, remote 192.0.2.0/24 (plus 100.64.0.0/10 with
  -Tailnet). -LocalAddress pins the box address (default Any). A rule with that name but other settings
  is replaced. No other rule is touched; other enabled inbound rules that also cover the port(s) (or
  match -Program, e.g. a Windows first-bind prompt rule) are listed for review.
  Ends with OK / FAILED and exit code (0 ok, 2 failed).

  Rules in use (callers pass these):
    LLM      -Name 'local-llm TCP 8080'      -Port 8080 -LocalAddress 192.0.2.10 -Program '*llama-server*'
    STT      -Name 'local-llm STT TCP 8081'  -Port 8081 -LocalAddress 192.0.2.10 -Program '*python*'
    TTS      -Name 'local-llm TTS TCP 8082'  -Port 8082 -LocalAddress 192.0.2.10 -Program '*python*'
    voice    -Name 'local-llm voice'         -Port 4390 -Tailnet
    LiveKit  -Name 'local-llm livekit TCP'   -Port 7880,7881 -Tailnet -Program '*livekit*'
             -Name 'local-llm livekit UDP'   -Protocol UDP -Port 50000-50100 -Tailnet -Program '*livekit*'

.PARAMETER Name
  Firewall rule display name.
.PARAMETER Port
  Local port(s) or one range ("50000-50100").
.PARAMETER Protocol
  TCP (default) or UDP.
.PARAMETER LocalAddress
  Box address the rule is bound to; Any (default) = no binding.
.PARAMETER Tailnet
  Also allow the tailnet range 100.64.0.0/10.
.PARAMETER Program
  Wildcard; other enabled inbound rules for a matching program are listed as overlaps too.
.PARAMETER Remove
  Delete the rule instead (rollback).
.PARAMETER DryRun
  Change nothing; report the rule that would be created, replaced or removed.
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory)][string]$Name,
  [Parameter(Mandatory)][string[]]$Port,
  [ValidateSet('TCP', 'UDP')][string]$Protocol = 'TCP',
  [string]$LocalAddress = 'Any',
  [switch]$Tailnet,
  [string]$Program = '',
  [switch]$Remove,
  [switch]$DryRun,
  [string]$Root = 'C:\local-llm'
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ScriptName = 'network-lan-rule'
$RemoteSubnet = @('192.0.2.0/24') + @(if ($Tailnet) { '100.64.0.0/10' })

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
    "$($pf.Protocol)" -eq $Protocol -and ((@($pf.LocalPort) | Sort-Object) -join ',') -eq (($Port | Sort-Object) -join ',') -and
    "$($af.LocalAddress)" -eq $LocalAddress -and $remote -eq ((@($RemoteSubnet) | Sort-Object) -join ','))
}

function Get-PortRange([string]$Text) {
  if ($Text -match '^(\d+)(-(\d+))?$') { return @([int]$Matches[1], [int]$(if ($Matches[3]) { $Matches[3] } else { $Matches[1] })) }
  return $null
}

function Test-PortOverlap([string[]]$Other) {
  foreach ($o in $Other) {
    $or = Get-PortRange $o
    if (-not $or) { continue }
    foreach ($p in $Port) {
      $pr = Get-PortRange $p
      if ($pr -and $or[0] -le $pr[1] -and $or[1] -ge $pr[0]) { return $true }
    }
  }
  return $false
}

function Invoke-Main {
  Write-Log "Firewall: '$Name' $Protocol $($Port -join ',') from $($RemoteSubnet -join ', ') to $LocalAddress ($(if ($Remove) { 'remove' } else { 'ensure' }), $(if ($DryRun) { 'dry run' } else { 'execute' }))"
  $rule = Get-NetFirewallRule -DisplayName $Name -ErrorAction SilentlyContinue
  if ($Remove) {
    if (-not $rule) { Write-Log "absent: $Name" }
    elseif ($DryRun) { Write-Log "DRY RUN: would remove rule '$Name'" }
    else { $rule | Remove-NetFirewallRule; Write-Log "removed rule '$Name'" }
    return
  }
  if ($rule -and (Test-RuleMatches $rule)) { Write-Log "rule ok: $Name" }
  elseif ($DryRun) { Write-Log "DRY RUN: would $(if ($rule) { 'replace' } else { 'create' }) rule '$Name' ($Protocol $($Port -join ','))" }
  else {
    if ($rule) { $rule | Remove-NetFirewallRule; Write-Log "removed mismatched rule '$Name'" }
    $new = @{ DisplayName = $Name; Group = 'local-llm'; Direction = 'Inbound'; Action = 'Allow'; Protocol = $Protocol
              LocalPort = $Port; RemoteAddress = $RemoteSubnet; Profile = 'Any' }
    if ($LocalAddress -ne 'Any') { $new.LocalAddress = $LocalAddress }
    New-NetFirewallRule @new | Out-Null
    if (-not (Test-RuleMatches (Get-NetFirewallRule -DisplayName $Name))) { throw "rule '$Name' did not apply as expected" }
    Write-Log "created rule '$Name' ($Protocol $($Port -join ','))"
  }
  foreach ($r in (Get-NetFirewallRule -Direction Inbound -Enabled True | Where-Object { $_.DisplayName -ne $Name })) {
    $app = ($r | Get-NetFirewallApplicationFilter).Program
    $lp = @(($r | Get-NetFirewallPortFilter).LocalPort)
    if (($Program -and $app -like $Program) -or (Test-PortOverlap $lp)) {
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
