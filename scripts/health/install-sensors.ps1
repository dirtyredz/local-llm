<#
.SYNOPSIS
  Install CPU sensor reading on the box: the signed PawnIO driver, LibreHardwareMonitorLib DLLs and
  the `local-llm-cpu-log` startup task (cpu-log.ps1 -Loop as SYSTEM). -Uninstall removes all three.

.DESCRIPTION
  Runs ON the box (admin), from any directory. Idempotent.
    1. PawnIO 2.2.0 (namazso, signed kernel driver used by LibreHardwareMonitorLib >= 0.9.5 instead of
       WinRing0): PawnIO_setup.exe is downloaded to downloads\sensors, its SHA-256 and Authenticode
       signer (namazso.eu) are checked, then `PawnIO_setup.exe -install -silent`. Skipped when the
       PawnIO uninstall key already exists. It adds C:\Program Files\PawnIO\, the kernel service
       `PawnIO` and HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\PawnIO.
    2. LibreHardwareMonitorLib 0.9.6 + its .NET Framework dependencies: each NuGet package is
       downloaded, SHA-256 checked, and the one DLL taken from it is copied to bin\lhm (no GUI app).
    3. Scheduled task `local-llm-cpu-log`: at startup, SYSTEM, no time limit, restarts on failure;
       runs scripts\health\cpu-log.ps1 -Loop (one CSV row per minute under logs\cpu). Started now.
  -Uninstall stops and removes the task, deletes bin\lhm and runs the PawnIO uninstaller from its
  uninstall key (`-uninstall -silent`). Logs under logs\cpu and downloads\sensors are left.
  Never touches WinRing0, NZXT CAM or its CamDriverMb driver.
  Ends with OK / FAILED and exit code (0 ok, 1 prerequisite missing, 2 failed).

.PARAMETER Uninstall
  Remove the task, the DLLs and the PawnIO driver.
.PARAMETER DryRun
  Download nothing, change nothing; report what would happen.
#>
[CmdletBinding()]
param(
  [switch]$Uninstall,
  [switch]$DryRun,
  [string]$Root = 'C:\local-llm'
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ScriptName = 'health-install-sensors'
$TaskName = 'local-llm-cpu-log'
$PawnIoUrl = 'https://github.com/namazso/PawnIO.Setup/releases/download/2.2.0/PawnIO_setup.exe'
$PawnIoSha256 = '1f519a22e47187f70a1379a48ca604981c4fcf694f4e65b734aaa74a9fba3032'
$PawnIoSigner = 'CN=namazso.eu'
$PawnIoKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\PawnIO'
# id, version, nupkg SHA-256, DLL path inside the package
$Packages = @(
  @('librehardwaremonitorlib', '0.9.6', '60db5e0d9135f4658b385cae139d3b9eaeac0a8e867d322d20b5dbe4c4039197', 'runtimes/win-x64/lib/net472/LibreHardwareMonitorLib.dll'),
  @('hidsharp', '2.6.4', 'cf55d4b4d7b42dc1d8496b7b592ba00d1ecd48a70bc07bd8dabd3e9976d108e7', 'lib/netstandard2.0/HidSharp.dll'),
  @('diskinfotoolkit', '1.1.2', 'a997f0b3701e20b2ab9296e07ee4f74f877e75015277fb6bd314ade1e2c4db13', 'lib/net472/DiskInfoToolkit.dll'),
  @('ramspdtoolkit-ndd', '1.4.2', '57c893824a68c71538055f242586616d4205a671c300897c21b2a6f88270ce64', 'lib/net472/RAMSPDToolkit-NDD.dll'),
  @('blacksharp.core', '1.0.7', '4f713fe18ee7c85a7c49f28309adaa815714333326aa81fd4d4a81619ecaa0ab', 'lib/net472/BlackSharp.Core.dll'),
  @('system.memory', '4.6.3', '26078aeb758c9ae985e8bf851f973026061da6a5eb4837204d0c2d2204c72955', 'lib/net462/System.Memory.dll'),
  @('system.buffers', '4.6.1', 'b00451e91d016fbec091ad1e361f3a7015e1d91d4047f7e48a74455b2a673d79', 'lib/net462/System.Buffers.dll'),
  @('system.numerics.vectors', '4.6.1', '2bc500a86dcb02f2032d6d877f9e2d6e9e4a79080e57239b4198679d4031f2c7', 'lib/net462/System.Numerics.Vectors.dll'),
  @('system.runtime.compilerservices.unsafe', '6.1.2', '5f6a7f53af3465f92beb6da873ebe0e496206c313313b98badee4355a6b25937', 'lib/net462/System.Runtime.CompilerServices.Unsafe.dll'),
  @('system.threading.accesscontrol', '10.0.3', '9f4f28238e13c6cc47b789a4a1d5647997747594dfcfd45c1526f9b671cde073', 'lib/net462/System.Threading.AccessControl.dll')
)

function Get-Pinned([string]$Url, [string]$File, [string]$Sha) {
  if (-not (Test-Path -LiteralPath $File)) {
    if ((Invoke-Native 'curl.exe' @('-L', '-sS', '--fail', '--retry', '5', '-o', $File, $Url)) -ne 0) { throw "download failed: $Url" }
  }
  if ((Get-FileHash -LiteralPath $File -Algorithm SHA256).Hash.ToLowerInvariant() -ne $Sha) { throw "SHA-256 mismatch: $File (delete it and rerun)" }
}

function Install-PawnIo([string]$Dir) {
  if (Test-Path -LiteralPath $PawnIoKey) { Write-Log "PawnIO already installed ($((Get-ItemProperty $PawnIoKey).DisplayVersion))"; return }
  $exe = Join-Path $Dir 'PawnIO_setup-2.2.0.exe'
  if ($DryRun) { Write-Log "DRY RUN: would download $PawnIoUrl, check SHA-256 $PawnIoSha256 + signer $PawnIoSigner, run -install -silent"; return }
  Get-Pinned $PawnIoUrl $exe $PawnIoSha256
  $sig = Get-AuthenticodeSignature -LiteralPath $exe
  if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notlike "*$PawnIoSigner*") { throw "PawnIO signature not valid/expected: $($sig.Status) $($sig.SignerCertificate.Subject)" }
  if ((Invoke-Native $exe @('-install', '-silent')) -ne 0) { throw 'PawnIO_setup -install failed' }
  if (-not (Test-Path -LiteralPath $PawnIoKey)) { throw 'PawnIO uninstall key missing after install' }
  Write-Log "PawnIO installed; service: $((Get-Service PawnIO -ErrorAction SilentlyContinue).Status)"
}

function Install-Lhm([string]$Dir, [string]$Bin) {
  if ($DryRun) { $Packages | ForEach-Object { Write-Log "DRY RUN: would fetch $($_[0]) $($_[1]) (SHA-256 $($_[2])) -> $Bin\$(Split-Path -Leaf $_[3])" }; return }
  Add-Type -AssemblyName System.IO.Compression.FileSystem
  New-Item -ItemType Directory -Force -Path $Bin | Out-Null
  foreach ($p in $Packages) {
    $pkg = Join-Path $Dir "$($p[0]).$($p[1]).nupkg"
    Get-Pinned "https://api.nuget.org/v3-flatcontainer/$($p[0])/$($p[1])/$($p[0]).$($p[1]).nupkg" $pkg $p[2]
    $zip = [IO.Compression.ZipFile]::OpenRead($pkg)
    try {
      $entry = $zip.Entries | Where-Object FullName -eq $p[3]
      if (-not $entry) { throw "$($p[3]) not in $pkg" }
      [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, (Join-Path $Bin $entry.Name), $true)
    } finally { $zip.Dispose() }
  }
  Write-Log "LibreHardwareMonitorLib 0.9.6 + $($Packages.Count - 1) dependencies in $Bin"
}

function Register-LogTask {
  $script = Join-Path $Root 'scripts\health\cpu-log.ps1'
  $arg = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$script`" -Loop"
  if ($DryRun) { Write-Log "DRY RUN: would register startup task $TaskName (SYSTEM): powershell.exe $arg, and start it"; return }
  if (-not (Test-Path -LiteralPath $script)) { Complete-Run 1 "$script missing (copy scripts\health\cpu-log.ps1 to the box first)" }
  $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $arg
  $trigger = New-ScheduledTaskTrigger -AtStartup
  $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
  $settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) -MultipleInstances IgnoreNew -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
  Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
  Start-ScheduledTask -TaskName $TaskName
  Write-Log "registered and started task $TaskName"
}

function Invoke-Uninstall([string]$Bin) {
  $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
  $uninst = if (Test-Path -LiteralPath $PawnIoKey) { (Get-ItemProperty $PawnIoKey).UninstallString } else { $null }
  if ($DryRun) {
    Write-Log "DRY RUN: would stop+remove task $TaskName ($(if ($task) { $task.State } else { 'absent' })), delete $Bin ($(if (Test-Path $Bin) { 'present' } else { 'absent' }))"
    Write-Log "DRY RUN: would run PawnIO uninstaller: $(if ($uninst) { "$uninst -silent" } else { 'none (PawnIO not installed)' })"
    return
  }
  if ($task) { Stop-ScheduledTask -TaskName $TaskName; Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false; Write-Log "removed task $TaskName" }
  Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object CommandLine -like '*cpu-log.ps1*-Loop*' | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
  if (Test-Path -LiteralPath $Bin) { Remove-Item -LiteralPath $Bin -Recurse -Force; Write-Log "deleted $Bin" }
  if ($uninst) {
    $exe = ($uninst -replace '^"([^"]+)".*$', '$1')
    if ((Invoke-Native $exe @('-uninstall', '-silent')) -ne 0) { throw 'PawnIO uninstall failed' }
    Write-Log "PawnIO uninstalled (key present: $(Test-Path $PawnIoKey))"
  }
}

function Invoke-Main {
  $bin = Join-Path $Root 'bin\lhm'
  Write-Log "$(if ($Uninstall) { 'Uninstall' } else { 'Install' }) CPU sensors ($(if ($DryRun) { 'dry run' } else { 'execute' }))"
  if (-not (Test-Path -LiteralPath $Root)) { Complete-Run 1 "$Root missing" }
  if ($Uninstall) { Invoke-Uninstall $bin; return }
  $dir = Join-Path $Root 'downloads\sensors'
  if (-not $DryRun) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
  Install-PawnIo $dir
  Install-Lhm $dir $bin
  Register-LogTask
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
