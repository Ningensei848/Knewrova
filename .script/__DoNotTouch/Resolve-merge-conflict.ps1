#Requires -Version 5.1
param([string]$RepoRoot = (Get-Location).Path)
$ErrorActionPreference = 'Stop'
$runner = Join-Path $PSScriptRoot '../../.knewrova/knewrova'
& bash $runner doctor $RepoRoot
exit $LASTEXITCODE
