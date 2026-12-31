<#
.SYNOPSIS
  Reproducibly builds locked Mihomo v1.19.34 Android x86_64 native library (`libclash.so`)
  and patches `classes.jar` (`gojni` -> `clash` in `go/Seq.class`) into `clash-core.jar`.

.NOTES
  - Reads `C:\dev\FlClash` strictly READ-ONLY (never modifies upstream baseline).
  - Targets Android `x86_64` (`android/amd64`, API 24+) only per Task 10/11 policy.
  - Emits SHA-256 verification summary and supports `-PatchOnly` to re-run just the
    deterministic AAR -> jniLibs/JAR patch step.
#>
[CmdletBinding()]
param(
  [string]$FlClashDir = 'C:\dev\FlClash',
  [string]$WorkDir = 'C:\dev\thewyj-t10-android-core',
  [string]$ProjectDir = '',
  [string]$ExpectedFlClashCommit = 'c2a366b3e15532f6939c1e3d7c8c8f10c385861b',
  [string]$ExpectedMihomoCommit = 'fea29264f541cba170bb8b7dda84697aa1dbcc3b',
  [string]$NdkDir = '',
  [switch]$PatchOnly,
  [switch]$SkipCommitCheck
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($ProjectDir)) {
  $ProjectDir = Split-Path -Parent $PSScriptRoot
}

$aarPath = Join-Path $WorkDir 'core-x86_64.aar'
$dstSo = Join-Path $ProjectDir 'android\app\src\main\jniLibs\x86_64\libclash.so'
$dstJar = Join-Path $ProjectDir 'android\app\libs\clash-core.jar'

if (-not (Test-Path $FlClashDir)) {
  throw "FlClash baseline directory not found: $FlClashDir"
}

if (-not $SkipCommitCheck) {
  Push-Location $FlClashDir
  try {
    $flCommit = (git rev-parse HEAD).Trim()
    $mhCommit = (git -C 'core/Clash.Meta' rev-parse HEAD).Trim()
  } finally {
    Pop-Location
  }
  if ($flCommit -ne $ExpectedFlClashCommit) {
    throw "FlClash commit mismatch: got $flCommit, expected $ExpectedFlClashCommit"
  }
  if ($mhCommit -ne $ExpectedMihomoCommit) {
    throw "Mihomo commit mismatch: got $mhCommit, expected $ExpectedMihomoCommit"
  }
  Write-Host "[OK] Verified locked commits: FlClash=$flCommit, Mihomo=$mhCommit"
}

if (-not $PatchOnly) {
  New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null
  $gomobileExe = Join-Path $WorkDir 'bin\gomobile.exe'
  if (-not (Test-Path $gomobileExe)) {
    $cmd = Get-Command gomobile -ErrorAction SilentlyContinue
    if ($cmd) {
      $gomobileExe = $cmd.Source
    } else {
      throw "gomobile.exe not found at $gomobileExe or on PATH."
    }
  }

  if ([string]::IsNullOrWhiteSpace($NdkDir)) {
    $sdkRoot = $env:ANDROID_HOME
    if ([string]::IsNullOrWhiteSpace($sdkRoot)) { $sdkRoot = $env:ANDROID_SDK_ROOT }
    if ([string]::IsNullOrWhiteSpace($sdkRoot)) { $sdkRoot = Join-Path $env:LOCALAPPDATA 'Android\Sdk' }
    $ndkBase = Join-Path $sdkRoot 'ndk'
    if (Test-Path $ndkBase) {
      $latest = Get-ChildItem $ndkBase -Directory | Sort-Object Name -Descending | Select-Object -First 1
      if ($latest) { $NdkDir = $latest.FullName }
    }
  }
  if ([string]::IsNullOrWhiteSpace($NdkDir) -or -not (Test-Path $NdkDir)) {
    throw "Android NDK not found. Pass -NdkDir explicitly."
  }

  $env:ANDROID_NDK_HOME = $NdkDir
  $env:PATH = "$(Join-Path $WorkDir 'bin');$env:PATH"
  Write-Host "[BUILD] Running gomobile bind (android/amd64, API 24, with_gvisor)..."

  Push-Location (Join-Path $FlClashDir 'core')
  try {
    & $gomobileExe bind `
      -target=android/amd64 `
      -androidapi=24 `
      -tags=with_gvisor `
      '-ldflags=-s -w' `
      -trimpath `
      -o $aarPath `
      ./mobile
    if ($LASTEXITCODE -ne 0) {
      throw "gomobile bind failed with exit code $LASTEXITCODE"
    }
  } finally {
    Pop-Location
  }
}

if (-not (Test-Path $aarPath)) {
  throw "AAR artifact not found: $aarPath"
}

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

New-Item -ItemType Directory -Force -Path (Split-Path -Parent $dstSo) | Out-Null
New-Item -ItemType Directory -Force -Path (Split-Path -Parent $dstJar) | Out-Null

$tempSo = "$dstSo.tmp"
$tempJar = "$dstJar.tmp"

$aarZip = [System.IO.Compression.ZipFile]::OpenRead($aarPath)
try {
  # 1. Extract x86_64 native library (`libgojni.so` renamed to `libclash.so`)
  $soEntry = $aarZip.Entries | Where-Object { $_.FullName -in @('jni/x86_64/libgojni.so', 'jni/x86_64/libclash.so') } | Select-Object -First 1
  if (-not $soEntry) {
    throw "jni/x86_64/libgojni.so (or libclash.so) missing inside $aarPath"
  }
  $outSoStream = [System.IO.File]::Create($tempSo)
  try {
    $inSoStream = $soEntry.Open()
    try { $inSoStream.CopyTo($outSoStream) } finally { $inSoStream.Dispose() }
  } finally {
    $outSoStream.Dispose()
  }

  # 2. Extract classes.jar and deterministically patch go/Seq.class ("gojni" -> "clash")
  $jarEntry = $aarZip.Entries | Where-Object { $_.FullName -eq 'classes.jar' } | Select-Object -First 1
  if (-not $jarEntry) {
    throw "classes.jar missing inside $aarPath"
  }
  $rawJarMs = New-Object System.IO.MemoryStream
  $inJarStream = $jarEntry.Open()
  try { $inJarStream.CopyTo($rawJarMs) } finally { $inJarStream.Dispose() }
  $rawJarMs.Position = 0

  $srcJar = New-Object System.IO.Compression.ZipArchive($rawJarMs, [System.IO.Compression.ZipArchiveMode]::Read)
  $patchedCount = 0
  $fixedTimestamp = [DateTimeOffset]::new(2026, 1, 1, 0, 0, 0, [TimeSpan]::Zero)

  if (Test-Path $tempJar) { Remove-Item -Force $tempJar }
  $outJarFs = [System.IO.File]::Create($tempJar)
  try {
    $dstArchive = New-Object System.IO.Compression.ZipArchive($outJarFs, [System.IO.Compression.ZipArchiveMode]::Create)
    try {
      $sortedEntries = $srcJar.Entries | Sort-Object FullName
      foreach ($entry in $sortedEntries) {
        $entryMs = New-Object System.IO.MemoryStream
        $s = $entry.Open()
        try { $s.CopyTo($entryMs) } finally { $s.Dispose() }
        $bytes = $entryMs.ToArray()
        $entryMs.Dispose()

        if ($entry.FullName -eq 'go/Seq.class') {
          # Locate JVM CONSTANT_Utf8_info(len=5, "gojni"): 0x01 0x00 0x05 'g' 'o' 'j' 'n' 'i'
          $needle = [byte[]]@(0x01, 0x00, 0x05, 0x67, 0x6F, 0x6A, 0x6E, 0x69)
          $replacement = [byte[]]@(0x63, 0x6C, 0x61, 0x73, 0x68) # "clash" (exact same 5-byte length)
          for ($i = 0; $i -le ($bytes.Length - $needle.Length); $i++) {
            $match = $true
            for ($j = 0; $j -lt $needle.Length; $j++) {
              if ($bytes[$i + $j] -ne $needle[$j]) { $match = $false; break }
            }
            if ($match) {
              for ($k = 0; $k -lt $replacement.Length; $k++) {
                $bytes[$i + 3 + $k] = $replacement[$k]
              }
              $patchedCount++
            }
          }
          if ($patchedCount -ne 1) {
            throw "Expected exactly 1 CONSTANT_Utf8 'gojni' entry in go/Seq.class, found $patchedCount"
          }
          $ascii = [System.Text.Encoding]::ASCII.GetString($bytes)
          if ($ascii.Contains('gojni')) {
            throw "Verification failed: residual 'gojni' found in patched go/Seq.class"
          }
        }

        $newEntry = $dstArchive.CreateEntry($entry.FullName, [System.IO.Compression.CompressionLevel]::Optimal)
        $newEntry.LastWriteTime = $fixedTimestamp
        $outStream = $newEntry.Open()
        try { $outStream.Write($bytes, 0, $bytes.Length) } finally { $outStream.Dispose() }
      }
    } finally {
      $dstArchive.Dispose()
    }
  } finally {
    $outJarFs.Dispose()
    $srcJar.Dispose()
    $rawJarMs.Dispose()
  }
} finally {
  $aarZip.Dispose()
}

Move-Item -Force $tempSo $dstSo
Move-Item -Force $tempJar $dstJar

$soHash = (Get-FileHash -Algorithm SHA256 $dstSo).Hash
$jarHash = (Get-FileHash -Algorithm SHA256 $dstJar).Hash
$soLen = (Get-Item $dstSo).Length
$jarLen = (Get-Item $dstJar).Length

Write-Host "[OK] Patched go/Seq.class ('gojni' -> 'clash', count=$patchedCount)"
Write-Host "[OUT] libclash.so    : $soLen bytes | SHA-256 = $soHash"
Write-Host "[OUT] clash-core.jar : $jarLen bytes | SHA-256 = $jarHash"
