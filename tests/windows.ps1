#Requires -Version 5.1
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root '.knewrova/common.ps1')
$temp = Join-Path ([IO.Path]::GetTempPath()) "knewrova-test-$([guid]::NewGuid().ToString('N'))"
$share = Join-Path $temp 'share'
$vault = Join-Path $temp 'test vault'
$source = Join-Path $share 'test-plugin'
$local = Join-Path $vault '.obsidian/plugins/test-plugin'
$pluginSync = Join-Path $root '.script/__DoNotTouch/Sync-ObsidianPluginsFromShare.ps1'
try {
    New-Item -ItemType Directory -Path $source,$local | Out-Null
    Set-Content -LiteralPath (Join-Path $source 'main.js') -Value '// approved fixture'
    Set-Content -LiteralPath (Join-Path $source 'manifest.json') -Value '{"id":"test-plugin","version":"2.0.0"}'
    Set-Content -LiteralPath (Join-Path $local 'main.js') -Value '// old fixture'
    Set-Content -LiteralPath (Join-Path $local 'data.json') -Value '{"personal":true}'
    $manifest = Join-Path $share 'plugins.sha256.json'
    $files = @('main.js','manifest.json') | ForEach-Object {
        @{ path = "test-plugin/$_"; sha256 = (Get-FileHash -LiteralPath (Join-Path $source $_)).Hash }
    }
    @{ schema = 1; files = @($files) } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $manifest -Encoding UTF8
    $digest = (Get-FileHash -LiteralPath $manifest).Hash
    Set-Content -LiteralPath (Join-Path $vault '.env') -Value "PLUGINS_SOURCE_DIR=$share"
    $declined = $false
    try { & $pluginSync -RepoRoot $vault -ManifestSha256 ('0' * 64) -Y } catch { $declined = $true }
    if (-not $declined) { throw 'Invalid manifest hash passed.' }
    & $pluginSync -RepoRoot $vault -ManifestSha256 $digest -DryRun
    if ((Get-Content -LiteralPath (Join-Path $local 'main.js')) -ne '// old fixture') { throw 'Dry run wrote files.' }
    & $pluginSync -RepoRoot $vault -ManifestSha256 $digest -Y
    if ((Get-Content -LiteralPath (Join-Path $local 'main.js')) -ne '// approved fixture') { throw 'Installation did not apply.' }
    if ((Get-Content -LiteralPath (Join-Path $local 'data.json')) -ne '{"personal":true}') { throw 'Local settings were lost.' }
    $backup = @(Get-ChildItem -LiteralPath (Join-Path $vault '.obsidian') -Filter 'knewrova-backup-*')
    if ($backup.Count -ne 1 -or (Get-Content -LiteralPath (Join-Path $backup[0].FullName 'test-plugin/main.js')) -ne '// old fixture') {
        throw 'Backup missing.'
    }
    Set-Content -LiteralPath (Join-Path $source 'main.js') -Value '// unexpected fixture'
    $declined = $false
    try { & $pluginSync -RepoRoot $vault -ManifestSha256 $digest -Y } catch { $declined = $true }
    if (-not $declined -or (Get-Content -LiteralPath (Join-Path $local 'main.js')) -ne '// approved fixture') {
        throw 'Unexpected package was deployed.'
    }

    $path = Join-Path $temp 'test.lock'
    $first = Open-KnewrovaLock $path
    try {
        $declined = $false
        try { $second = Open-KnewrovaLock $path; $second.Dispose() } catch { $declined = $true }
        if (-not $declined) { throw 'Exclusive lock was acquired twice.' }
    } finally { $first.Dispose() }
    $second = Open-KnewrovaLock $path
    $second.Dispose()

    $bare = Join-Path $temp 'remote repository.git'
    $client = Join-Path $temp 'client'
    Invoke-KnewrovaGit init -q -b main --bare $bare
    Invoke-KnewrovaGit init -q -b main $client
    Invoke-KnewrovaGit -C $client -c user.name=Tester -c user.email=test@example.invalid commit --allow-empty -qm example
    Invoke-KnewrovaGit -C $client remote add origin $bare
    Invoke-KnewrovaGit -C $client config core.hooksPath (Join-Path $root '.knewrova/hooks')
    Invoke-KnewrovaGit -C $client config knewrova.pipeline true
    Invoke-KnewrovaGit -C $client config knewrova.allowedRemote $bare
    Invoke-KnewrovaGit -C $client config knewrova.allowMain true
    $bash = Join-Path (Split-Path -Parent (Split-Path -Parent (Get-Command git.exe).Source)) 'bin/bash.exe'
    $adapter = Join-Path $root '.knewrova/knewrova'
    $first = Open-KnewrovaLock (Join-Path $bare 'knewrova-push.lock')
    try {
        $declined = $false
        & $bash $adapter -C $client push origin
        $declined = $LASTEXITCODE -ne 0
        if (-not $declined) { throw 'Push proceeded under a held lock.' }
    } finally { $first.Dispose() }
    & $bash $adapter -C $client push origin
    if ($LASTEXITCODE) { throw 'Managed push failed.' }
    if ((Invoke-KnewrovaGit -C $bare rev-parse HEAD) -ne (Invoke-KnewrovaGit -C $client rev-parse HEAD)) {
        throw 'Push did not update the expected repository.'
    }
} finally {
    Remove-Item -LiteralPath $temp -Recurse -Force
}
