<#
.SYNOPSIS
  Deprecated wrapper forwarding to `build_android_core.ps1 -Abi x86_64`.

.NOTES
  Use `tool/build_android_core.ps1 -Abi arm64-v8a|x86_64|all` going forward.
#>
[CmdletBinding()]
param(
  [string]$WorkDir = '',
  [string]$ProjectDir = '',
  [string]$NdkDir = '',
  [switch]$PatchOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Write-Warning 'build_android_core_x86_64.ps1 is deprecated; forwarding to build_android_core.ps1 -Abi x86_64'
$unified = Join-Path $PSScriptRoot 'build_android_core.ps1'
& $unified -Abi 'x86_64' -WorkDir $WorkDir -ProjectDir $ProjectDir -NdkDir $NdkDir -PatchOnly:$PatchOnly
