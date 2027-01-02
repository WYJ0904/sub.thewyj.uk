<#
.SYNOPSIS
  Reproducibly builds Meridian's vendored Go Mihomo Android native library
  (`libclash.so`) for `arm64-v8a`, `x86_64`, or both, and deterministically
  patches `classes.jar` (`gojni` -> `clash` in `go/Seq.class`) into
  `android\app\libs\clash-core.jar`.

.NOTES
  - Builds directly from vendored `$PSScriptRoot\..\core` (no external FlClash path).
  - Supports `-Abi arm64-v8a|x86_64|all` (default: `all`).
  - Supports `-PatchOnly` to re-run just the deterministic AAR -> jniLibs/JAR step.
  - Emits SHA-256 verification summary for all generated artifacts.
#>
[CmdletBinding()]
param(
  [ValidateSet('arm64-v8a', 'x86_64', 'all')]
  [string]$Abi = 'all',
  [string]$WorkDir = '',
  [string]$ProjectDir = '',
  [string]$NdkDir = '',
  [switch]$PatchOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($ProjectDir)) {
  $ProjectDir = Split-Path -Parent $PSScriptRoot
}
$CoreDir = Join-Path $ProjectDir 'core'
if (-not (Test-Path (Join-Path $CoreDir 'mobile'))) {
  throw "Vendored Go core mobile package not found at: $(Join-Path $CoreDir 'mobile')"
}

if ([string]::IsNullOrWhiteSpace($WorkDir)) {
  $WorkDir = Join-Path $ProjectDir 'build\android-core'
}

$targetSpecs = switch ($Abi) {
  'arm64-v8a' { @(@{ Abi = 'arm64-v8a'; GoTarget = 'android/arm64' }) }
  'x86_64'    { @(@{ Abi = 'x86_64';    GoTarget = 'android/amd64' }) }
  'all'       {
    @(
      @{ Abi = 'arm64-v8a'; GoTarget = 'android/arm64' },
      @{ Abi = 'x86_64';    GoTarget = 'android/amd64' }
    )
  }
}

$goTargets = ($targetSpecs | ForEach-Object { $_.GoTarget }) -join ','
$aarName = "core-$Abi.aar"
$aarPath = Join-Path $WorkDir $aarName
$dstJar = Join-Path $ProjectDir 'android\app\libs\clash-core.jar'

if (-not $PatchOnly) {
  New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null

  $gomobileExe = $null
  $localGomobile = Join-Path $WorkDir 'bin\gomobile.exe'
  if (Test-Path $localGomobile) {
    $gomobileExe = $localGomobile
  } else {
    $cmd = Get-Command gomobile -ErrorAction SilentlyContinue
    if ($cmd) {
      $gomobileExe = $cmd.Source
    } elseif ($env:GOPATH -and (Test-Path (Join-Path $env:GOPATH 'bin\gomobile.exe'))) {
      $gomobileExe = Join-Path $env:GOPATH 'bin\gomobile.exe'
    } else {
      throw "gomobile.exe not found on PATH, GOPATH/bin, or $localGomobile."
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
    throw "Android NDK not found. Pass -NdkDir explicitly or set ANDROID_HOME/ANDROID_SDK_ROOT."
  }

  $env:ANDROID_NDK_HOME = $NdkDir
  $env:PATH = "$(Split-Path -Parent $gomobileExe);$env:PATH"
  Write-Host "[BUILD] Building from vendored core: $CoreDir"
  Write-Host "[BUILD] Running gomobile bind (-target=$goTargets, -androidapi=24, -tags=with_gvisor)..."

  Push-Location $CoreDir
  try {
    & $gomobileExe bind `
      "-target=$goTargets" `
      '-javapkg=com.follow.clash.core' `
      '-androidapi=24' `
      '-tags=with_gvisor' `
      '-ldflags=-s -w' `
      '-trimpath' `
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

New-Item -ItemType Directory -Force -Path (Split-Path -Parent $dstJar) | Out-Null
$tempJar = "$dstJar.tmp"
$patchedCount = 0
$extractedSos = @()

$aarZip = [System.IO.Compression.ZipFile]::OpenRead($aarPath)
try {
  # 1. Extract libclash.so for every requested ABI
  foreach ($spec in $targetSpecs) {
    $abiName = $spec.Abi
    $soEntry = $aarZip.Entries |
      Where-Object { $_.FullName -in @("jni/$abiName/libgojni.so", "jni/$abiName/libclash.so") } |
      Select-Object -First 1
    if (-not $soEntry) {
      throw "jni/$abiName/libgojni.so (or libclash.so) missing inside $aarPath"
    }
    $dstSo = Join-Path $ProjectDir "android\app\src\main\jniLibs\$abiName\libclash.so"
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $dstSo) | Out-Null
    $tempSo = "$dstSo.tmp"
    $outSoStream = [System.IO.File]::Create($tempSo)
    try {
      $inSoStream = $soEntry.Open()
      try { $inSoStream.CopyTo($outSoStream) } finally { $inSoStream.Dispose() }
    } finally {
      $outSoStream.Dispose()
    }
    Move-Item -Force $tempSo $dstSo
    $extractedSos += @{ Abi = $abiName; Path = $dstSo }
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
          # JVM CONSTANT_Utf8_info(len=5, "gojni"): 0x01 0x00 0x05 'g' 'o' 'j' 'n' 'i'
          $needle = [byte[]]@(0x01, 0x00, 0x05, 0x67, 0x6F, 0x6A, 0x6E, 0x69)
          $replacement = [byte[]]@(0x63, 0x6C, 0x61, 0x73, 0x68) # "clash"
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

Move-Item -Force $tempJar $dstJar

Write-Host "[OK] Patched go/Seq.class ('gojni' -> 'clash', count=$patchedCount)"
foreach ($so in $extractedSos) {
  $soHash = (Get-FileHash -Algorithm SHA256 $so.Path).Hash
  $soLen = (Get-Item $so.Path).Length
  Write-Host "[OUT] libclash.so ($($so.Abi)) : $soLen bytes | SHA-256 = $soHash"
}
$jarHash = (Get-FileHash -Algorithm SHA256 $dstJar).Hash
$jarLen = (Get-Item $dstJar).Length
Write-Host "[OUT] clash-core.jar       : $jarLen bytes | SHA-256 = $jarHash"
