<#
.SYNOPSIS
  Download and verify the pinned llama.cpp CUDA build and the Qwen4-35B-A3B GGUF into C:\local-llm.

.DESCRIPTION
  Runs ON the box, from any directory. Every artifact is pinned by URL (release tag / Hugging Face
  commit), byte size and SHA-256. Downloads go to downloads\ (zips) or models\ (GGUF) through
  curl.exe with resume; a file is accepted only when size and SHA-256 match, and a marker in
  state\verified\ records that so later runs skip re-hashing. The llama.cpp zip and its CUDA runtime
  zip are extracted into bin\llama-<tag>\.
  The MTP head is built into every Qwen4 quant (Unsloth guide), so no separate MTP file is fetched.
  Ends with OK / FAILED and exit code (0 ok, 1 prerequisite missing, 2 failed).

.PARAMETER Quant
  Model quant to fetch: UD-IQ4_NL (default, ~33.1 GB) or UD-IQ3_XXS (~28.7 GB fallback).
.PARAMETER DryRun
  Download and extract nothing; report what is present, verified or would be fetched.
#>
[CmdletBinding()]
param(
  [ValidateSet('UD-IQ4_NL', 'UD-IQ3_XXS')][string]$Quant = 'UD-IQ4_NL',
  [switch]$DryRun,
  [string]$Root = 'C:\local-llm'
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ScriptName = 'serving-install'
$LlamaTag = 'b13024'
$LlamaBase = "https://github.com/ggml-org/llama.cpp/releases/download/$LlamaTag"
$Llama = @(
  @{ Name = "llama-$LlamaTag-bin-win-cuda-12.4-x64.zip"; Size = 375835910; Sha = '47555ce07319915e0507e4773ca40620c09b728c11d9d283e83362502a97b59f' },
  @{ Name = 'cudart-llama-bin-win-cuda-12.4-x64.zip'; Size = 391443627; Sha = '8c79a9b226de4b3cacfd1f83d24f962d0773be79f1e7b75c6af4ded7e32ae1d6' }
)
$HfBase = 'https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF/resolve/85a51187d937d87d799be9a10fa30732ee31432c'
$Engram = @{ Part = '00002'; Size = 11520258240; Sha = '419b93856e79a6f2338160d98d3b6b75042c57786af92c3010405b7b808dc4b4' }
$Models = @{
  'UD-IQ4_NL'  = @(@{ Part = '00001'; Size = 21581766752; Sha = '0a424f33976fab7bd827b2234482eb53e1b330bda3fc8a9c2d0fdb0c8c67c71b' }, $Engram)
  'UD-IQ3_XXS' = @(@{ Part = '00001'; Size = 17214963808; Sha = '5dd9d1b30830d9573649aa1d2d2e5a6533e2f6c8eba27bd6e042c6a2adb50ecb' }, $Engram)
}

function Get-Verified([string]$Path, [hashtable]$Item) {
  $marker = Join-Path $Root ("state\verified\{0}.sha256" -f (Split-Path -Leaf $Path))
  if (-not (Test-Path -LiteralPath $Path) -or (Get-Item -LiteralPath $Path).Length -ne $Item.Size) { return $false }
  if ((Test-Path -LiteralPath $marker) -and (Get-Content -LiteralPath $marker -Raw).Trim() -eq $Item.Sha) { return $true }
  if ($DryRun) { Write-Log "present, not yet hashed: $Path"; return $false }
  Write-Log "hashing $Path"
  if ((Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLower() -ne $Item.Sha) { throw "SHA-256 mismatch: $Path" }
  New-Item -ItemType Directory -Force -Path (Split-Path -Parent $marker) | Out-Null
  Set-Content -LiteralPath $marker -Value $Item.Sha -Encoding ASCII
  return $true
}

function Get-Artifact([string]$Url, [string]$Path, [hashtable]$Item) {
  if (Get-Verified $Path $Item) { Write-Log "verified: $Path"; return }
  if ($DryRun) { Write-Log ('DRY RUN: would download {0:N2} GB {1} -> {2}' -f ($Item.Size / 1GB), $Url, $Path); return }
  New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Path) | Out-Null
  $part = "$Path.part"
  $code = Invoke-Native 'curl.exe' @('-L', '-sS', '--fail', '--retry', '10', '--retry-all-errors', '--speed-limit', '1000000', '--speed-time', '60', '-C', '-', '-o', $part, $Url)
  if ($code -ne 0) { throw "curl failed (exit $code) for $Url; rerun to resume" }
  Move-Item -LiteralPath $part -Destination $Path -Force
  if (-not (Get-Verified $Path $Item)) { throw "size mismatch after download: $Path" }
  Write-Log "downloaded and verified: $Path"
}

function Invoke-Main {
  Write-Log "Install llama.cpp $LlamaTag + Qwen4-35B-A3B $Quant into $Root ($(if ($DryRun) { 'dry run' } else { 'execute' }))"
  if (-not (Test-Path -LiteralPath (Join-Path $Root 'state'))) { Complete-Run 1 "run scripts\host\prepare.ps1 first ($Root\state missing)" }
  if (-not (Get-Command curl.exe -ErrorAction SilentlyContinue)) { Complete-Run 1 'curl.exe not found' }
  $need = ($Llama | ForEach-Object { $_.Size } | Measure-Object -Sum).Sum + ($Models[$Quant] | ForEach-Object { $_.Size } | Measure-Object -Sum).Sum
  Write-Log ('disk C: free {0:N1} GB; artifacts total {1:N1} GB' -f ((Get-PSDrive C).Free / 1GB), ($need / 1GB))

  $binDir = Join-Path $Root "bin\llama-$LlamaTag"
  foreach ($z in $Llama) {
    $zip = Join-Path $Root "downloads\$($z.Name)"
    Get-Artifact "$LlamaBase/$($z.Name)" $zip $z
    if ($DryRun) { Write-Log "DRY RUN: would extract $($z.Name) -> $binDir"; continue }
    New-Item -ItemType Directory -Force -Path $binDir | Out-Null
    if ((Invoke-Native 'tar.exe' @('-xf', $zip, '-C', $binDir)) -ne 0) { throw "extract failed: $zip" }
  }
  foreach ($m in $Models[$Quant]) {
    $file = "Qwen4-35B-A3B-$Quant-$($m.Part)-of-00002.gguf"
    Get-Artifact "$HfBase/$Quant/$file" (Join-Path $Root "models\Qwen4-35B-A3B\$Quant\$file") $m
  }
  if (-not $DryRun) {
    $server = Join-Path $binDir 'llama-server.exe'
    if (-not (Test-Path -LiteralPath $server)) { throw "llama-server.exe missing after extract: $server" }
    if ((Invoke-Native $server @('--version')) -ne 0) { throw 'llama-server --version failed' }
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
function Invoke-Native([string]$Exe, [string[]]$ArgList) {
  Write-Log "> $Exe $($ArgList -join ' ')"
  $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  try { & $Exe @ArgList 2>&1 | ForEach-Object { Write-Log "  $_" }; return [int]$LASTEXITCODE } finally { $ErrorActionPreference = $prev }
}
$script:LogFile = $null
Start-LogFile
try { Invoke-Main } catch { Complete-Run 2 $_.Exception.Message }
Complete-Run 0
