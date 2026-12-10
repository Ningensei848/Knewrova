#Requires -Version 5.1
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Import-Module (Join-Path $root '.knewrova/lib/Knewrova.Core.psm1') -Force
$temp = Join-Path ([IO.Path]::GetTempPath()) "knewrova-test-$([guid]::NewGuid().ToString('N'))"
$share = Join-Path $temp 'share'
$vault = Join-Path $temp 'test vault'
$source = Join-Path $share 'test-plugin'
$local = Join-Path $vault '.obsidian/plugins/test-plugin'
$pluginSync = Join-Path $root '.knewrova/knewrova.ps1'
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
    New-Item -ItemType Directory -Path (Join-Path $vault '.knewrova') | Out-Null
    Set-Content -LiteralPath (Join-Path $vault '.knewrova/.env') -Value "PLUGINS_SOURCE_DIR=$share"
    $declined = $false
    try { & $pluginSync obsidian -RepoRoot $vault -ManifestSha256 ('0' * 64) -Y } catch { $declined = $true }
    if (-not $declined) { throw 'Invalid manifest hash passed.' }
    & $pluginSync obsidian -RepoRoot $vault -ManifestSha256 $digest -DryRun
    if ((Get-Content -LiteralPath (Join-Path $local 'main.js')) -ne '// old fixture') { throw 'Dry run wrote files.' }
    & $pluginSync obsidian -RepoRoot $vault -ManifestSha256 $digest -Y
    if ((Get-Content -LiteralPath (Join-Path $local 'main.js')) -ne '// approved fixture') { throw 'Installation did not apply.' }
    if ((Get-Content -LiteralPath (Join-Path $local 'data.json')) -ne '{"personal":true}') { throw 'Local settings were lost.' }
    $backup = @(Get-ChildItem -LiteralPath (Join-Path $vault '.obsidian') -Filter 'knewrova-backup-*')
    if ($backup.Count -ne 1 -or (Get-Content -LiteralPath (Join-Path $backup[0].FullName 'test-plugin/main.js')) -ne '// old fixture') {
        throw 'Backup missing.'
    }
    & $pluginSync obsidian -RepoRoot $vault -ManifestSha256 $digest -Y
    if (@(Get-ChildItem -LiteralPath (Join-Path $vault '.obsidian') -Filter 'knewrova-backup-*').Count -ne 1) {
        throw 'Unchanged plugin deployment created another backup.'
    }
    Set-Content -LiteralPath (Join-Path $source 'main.js') -Value '// unexpected fixture'
    $declined = $false
    try { & $pluginSync obsidian -RepoRoot $vault -ManifestSha256 $digest -Y } catch { $declined = $true }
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

    # Admin provisioning, clone + desired topology, repeated init, and migration.
    $cli = Join-Path $root '.knewrova/knewrova.ps1'
    $parentBare=Join-Path $temp 'topology-parent.git'
    $childBare=Join-Path $temp 'topology-child.git'
    $clone=Join-Path $temp 'topology vault'
    $envFile=Join-Path $temp 'topology.env'
    [IO.File]::WriteAllText($envFile, "GIT_USER_NAME=Tester`nGIT_USER_EMAIL=test@example.invalid`n")
    $map=Join-Path $temp 'topology.json'
    @{
        bareRepositories=@(@{path=$parentBare},@{path=$childBare})
        submodules=@(@{path='Shared/Child';url=$childBare;branch='main';managed=$true})
        sparsePaths=@('Shared/Child')
    } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $map -Encoding UTF8
    & $cli admin-init-bare -RepoRoot $root -TopologyFile $map -EnvFile $envFile -DryRun
    if (Test-Path -LiteralPath $parentBare) { throw 'Admin dry run created repository.' }
    & $cli admin-init-bare -RepoRoot $root -TopologyFile $map -EnvFile $envFile
    $initialParent=Invoke-KnewrovaGit -C $parentBare rev-parse HEAD
    & $cli admin-init-bare -RepoRoot $root -TopologyFile $map -EnvFile $envFile
    if ((Invoke-KnewrovaGit -C $parentBare rev-parse HEAD) -ne $initialParent) { throw 'Bare provisioning rewrote history.' }
    & $cli init -RepoRoot $clone -CloneFrom $parentBare -TopologyFile $map -EnvFile $envFile
    $child=Join-Path $clone 'Shared/Child'
    $gitlink=Invoke-KnewrovaGit -C $clone write-tree
    $childHead=Invoke-KnewrovaGit -C $child rev-parse HEAD
    if ((Invoke-KnewrovaGit -C $child config --local user.name) -ne 'Tester' -or
        (Invoke-KnewrovaGit -C $child config --local user.email) -ne 'test@example.invalid') { throw 'Managed child identity was not initialized.' }

    & $cli init -RepoRoot $clone -CloneFrom $parentBare -TopologyFile $map -EnvFile $envFile
    if ((Invoke-KnewrovaGit -C $clone write-tree) -ne $gitlink -or
        (Invoke-KnewrovaGit -C $child rev-parse HEAD) -ne $childHead -or
        (Invoke-KnewrovaGit -C $child symbolic-ref --short HEAD) -ne 'main') { throw 'Repeated init did not converge.' }
    Invoke-KnewrovaGit -C $clone config core.hooksPath '.script/__DoNotTouch/hooks'
    Invoke-KnewrovaGit -C $child config core.hooksPath '.script/knewrova-hooks/bin'
    $sidecarDir=Join-Path $clone '.obsidian/knewrova'
    New-Item -ItemType Directory -Force -Path $sidecarDir | Out-Null
    $sidecar=Join-Path $sidecarDir 'legacy.exe.paths'
    [IO.File]::WriteAllLines($sidecar, @('git.exe','bash.exe',(Join-Path $clone '.script/knewrova-hooks/knewrova-sync.sh')))
    & $cli doctor -RepoRoot $clone -TopologyFile $map -EnvFile $envFile
    if ((Invoke-KnewrovaGit -C $clone config core.hooksPath) -ne '.script/__DoNotTouch/hooks') { throw 'Read-only doctor changed configuration.' }
    & $cli doctor -Fix -RepoRoot $clone -TopologyFile $map -EnvFile $envFile
    foreach ($work in @($clone,$child)) {
        if ((Invoke-KnewrovaGit -C $work config core.hooksPath) -notmatch '\.knewrova/hooks$') { throw 'Doctor did not migrate hooks.' }
    }
    if ([IO.Path]::GetFullPath([IO.File]::ReadAllLines($sidecar)[2]) -ne [IO.Path]::GetFullPath((Join-Path $root '.knewrova/knewrova'))) { throw 'Doctor did not migrate launcher sidecar.' }
    if ((Invoke-KnewrovaGit -C $clone write-tree) -ne $gitlink) { throw 'Doctor modified index.' }
    Set-Content -LiteralPath (Join-Path $child 'uncommitted.md') -Value 'preserve'
    $declined=$false
    try { & $cli init -RepoRoot $clone -CloneFrom $parentBare -TopologyFile $map -EnvFile $envFile } catch { $declined=$true }
    if (-not $declined -or (Get-Content -LiteralPath (Join-Path $child 'uncommitted.md')) -ne 'preserve') { throw 'Dirty child was not protected.' }
    Write-Host 'Topology, repeat initialization, migration and dirty-child checks passed.'
} finally {
    Remove-Item -LiteralPath $temp -Recurse -Force
}
