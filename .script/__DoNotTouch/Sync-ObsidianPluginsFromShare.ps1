#Requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Position=0)][string]$RepoRoot = (Get-Location).Path,
    [string]$ManifestSha256,
    [switch]$DryRun,
    [switch]$Y
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../../.knewrova/common.ps1')

function Get-Digest([string]$Path) {
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}

$settings = Read-KnewrovaEnv (Join-Path $RepoRoot '.env')
if (-not $ManifestSha256) { $ManifestSha256 = $settings['PLUGINS_MANIFEST_SHA256'] }
if ($ManifestSha256 -notmatch '^[0-9a-f]{64}$') { throw 'Set the approved manifest SHA-256 locally.' }
$share = $settings['PLUGINS_SOURCE_DIR']
if (-not $share) { throw 'PLUGINS_SOURCE_DIR is required.' }
if ($share.Contains('{USER_ID}')) {
    if (-not $env:USERPROFILE) { throw 'Cannot resolve USER_ID.' }
    $share = $share.Replace('{USER_ID}', (Split-Path -Leaf $env:USERPROFILE))
}
$local = Join-Path $RepoRoot '.obsidian/plugins'
Assert-KnewrovaPlainItem $local
$manifest = Join-Path $share 'plugins.sha256.json'
Assert-KnewrovaPlainItem $manifest
$manifestBytes = [IO.File]::ReadAllBytes($manifest)
$sha = [Security.Cryptography.SHA256]::Create()
try {
    $actual = [BitConverter]::ToString($sha.ComputeHash($manifestBytes)).Replace('-', '')
} finally { $sha.Dispose() }
if ($actual -ne $ManifestSha256) { throw 'Plugin distribution manifest SHA-256 mismatch.' }
$release = [Text.Encoding]::UTF8.GetString($manifestBytes).TrimStart([char]0xfeff) | ConvertFrom-Json
if ($release.schema -ne 1 -or -not $release.files) { throw 'Invalid plugin distribution manifest.' }

$payload = @{}
foreach ($entry in $release.files) {
    $parts = ([string]$entry.path).Split('/')
    if ($parts.Count -lt 2 -or $parts[0] -notmatch '^[a-z0-9][a-z0-9_-]*$' -or
        ($parts | Where-Object { $_ -notmatch '^[a-z0-9_-][a-z0-9_.-]*$' -or $_.EndsWith('.') }) -or
        $parts[-1] -in @('data.json', 'data.default.json') -or $entry.sha256 -notmatch '^[a-f0-9]{64}$') {
        throw "Invalid approved file: $($entry.path)"
    }
    if ($payload.ContainsKey($parts[0]) -and $payload[$parts[0]].ContainsKey($entry.path)) {
        throw "Duplicate approved file: $($entry.path)"
    }
    if (-not $payload.ContainsKey($parts[0])) { $payload[$parts[0]] = @{} }
    $payload[$parts[0]][$entry.path] = $entry.sha256
}

$plan = @()
foreach ($plugin in Get-ChildItem -LiteralPath $local -Directory) {
    if (-not $payload.ContainsKey($plugin.Name)) { continue }
    Assert-KnewrovaPlainItem $plugin.FullName
    $files = $payload[$plugin.Name]
    if (-not $files.ContainsKey("$($plugin.Name)/main.js") -or
        -not $files.ContainsKey("$($plugin.Name)/manifest.json")) { throw "Missing plugin files: $($plugin.Name)" }
    foreach ($name in $files.Keys) {
        $file = Join-Path $share $name
        Assert-KnewrovaPlainItem $file
        if ((Get-Digest $file) -ne $files[$name]) { throw "Plugin file SHA-256 mismatch: $name" }
    }
    $plan += $plugin
}
if (-not $plan.Count) { Write-Host 'No installed plugins matched the approved manifest.'; return }
$plan | ForEach-Object { Write-Host "Approved: $($_.Name)" }
if ($DryRun) { return }
if (Get-Process -Name Obsidian -ErrorAction SilentlyContinue) { throw 'Close Obsidian before deploying plugins.' }
if (-not $Y -and (Read-Host 'Replace the listed plugin packages? [y/N]') -ne 'y') { return }

$obsidian = Split-Path -Parent $local
$lock = Open-KnewrovaLock (Join-Path $obsidian 'knewrova-plugins.lock')
$batch = [Guid]::NewGuid().ToString('N')
$staging = Join-Path $obsidian "knewrova-stage-$batch"
$backup = Join-Path $obsidian "knewrova-backup-$batch"
$moved = @()
try {
    New-Item -ItemType Directory -Path $staging,$backup | Out-Null
    foreach ($plugin in $plan) {
        $files = $payload[$plugin.Name]
        foreach ($name in $files.Keys) {
            $from = Join-Path $share $name
            $to = Join-Path $staging $name
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $to) | Out-Null
            Copy-Item -LiteralPath $from -Destination $to
            if ((Get-Digest $to) -ne $files[$name]) { throw "Plugin file changed during copy: $name" }
        }
        $incoming = Join-Path $staging $plugin.Name
        $metadata = Get-Content -LiteralPath (Join-Path $incoming 'manifest.json') -Encoding UTF8 -Raw | ConvertFrom-Json
        if ($metadata.id -cne $plugin.Name) { throw "Plugin manifest ID mismatch: $($plugin.Name)" }
        foreach ($name in @('data.json', 'data.default.json')) {
            $saved = Join-Path $plugin.FullName $name
            if (Test-Path -LiteralPath $saved) {
                Assert-KnewrovaPlainItem $saved
                if (-not (Test-Path -LiteralPath $saved -PathType Leaf)) { throw "Invalid local plugin settings: $saved" }
                Copy-Item -LiteralPath $saved -Destination (Join-Path $incoming $name)
            }
        }
    }
    if (Get-Process -Name Obsidian -ErrorAction SilentlyContinue) { throw 'Obsidian opened during plugin staging.' }
    foreach ($plugin in $plan) {
        $saved = Join-Path $backup $plugin.Name
        [IO.Directory]::Move($plugin.FullName, $saved)
        $moved += $plugin
        [IO.Directory]::Move((Join-Path $staging $plugin.Name), $plugin.FullName)
    }
    Write-Host "Plugin backup: $backup"
} catch {
    foreach ($plugin in $moved) {
        try {
            if (Test-Path -LiteralPath $plugin.FullName) {
                [IO.Directory]::Move($plugin.FullName, (Join-Path $staging $plugin.Name))
            }
            [IO.Directory]::Move((Join-Path $backup $plugin.Name), $plugin.FullName)
        } catch { Write-Warning "Manual recovery required from $backup for $($plugin.Name)." }
    }
    throw
} finally {
    try {
        if (Test-Path -LiteralPath $staging) { Remove-Item -LiteralPath $staging -Recurse -Force }
    } finally { $lock.Dispose() }
}
