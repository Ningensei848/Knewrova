#Requires -Version 5.1
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
# Independent fixture helpers; do not load the production executable as a module.
function Invoke-KnewrovaGit {
    & git.exe @args
    if ($LASTEXITCODE) { throw "Fixture git failed: $args" }
}
function Open-KnewrovaLock([string]$Path) {
    [IO.File]::Open($Path,'OpenOrCreate','ReadWrite','None')
}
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
    $templater=Join-Path $vault '.obsidian/plugins/templater-obsidian'
    New-Item -ItemType Directory -Path $templater | Out-Null
    Set-Content (Join-Path $templater 'data.json') '{"templates_folder":"Other","user_scripts_folder":"","personal":true}'
    Set-Content (Join-Path $vault '.obsidian/app.json') '{"attachmentFolderPath":"Other","alwaysUpdateLinks":true}'
    & $pluginSync obsidian -RepoRoot $vault -ManifestSha256 $digest -DryRun
    if ((Get-Content -LiteralPath (Join-Path $local 'main.js')) -ne '// old fixture') { throw 'Dry run wrote files.' }
    & $pluginSync obsidian -RepoRoot $vault -ManifestSha256 $digest -Y
    $app=Get-Content (Join-Path $vault '.obsidian/app.json') -Raw | ConvertFrom-Json
    $tpl=Get-Content (Join-Path $vault '.obsidian/templates.json') -Raw | ConvertFrom-Json
    $tp=Get-Content (Join-Path $templater 'data.json') -Raw | ConvertFrom-Json
    if ($app.attachmentFolderPath -ne '__Attachments' -or -not $app.alwaysUpdateLinks -or $tpl.folder -ne '__Templates' -or $tp.templates_folder -ne '__Templates' -or $tp.user_scripts_folder -ne '__Templates' -or -not $tp.personal) { throw 'Vault layout configuration failed.' }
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
    $adapter = Join-Path $root '.knewrova/sync.sh'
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

    # Admin provisioning, clone + desired topology, repeated init, and doctor.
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
    $sparse=@(Invoke-KnewrovaGit -C $clone sparse-checkout list)
    if ($sparse -notcontains '__Templates' -or $sparse -notcontains '__Attachments') { throw 'Sparse checkout is missing the visible system folders.' }
    $gitlink=Invoke-KnewrovaGit -C $clone write-tree
    $childHead=Invoke-KnewrovaGit -C $child rev-parse HEAD
    if ((Invoke-KnewrovaGit -C $child config --local user.name) -ne 'Tester' -or
        (Invoke-KnewrovaGit -C $child config --local user.email) -ne 'test@example.invalid') { throw 'Managed child identity was not initialized.' }

    & $cli init -RepoRoot $clone -CloneFrom $parentBare -TopologyFile $map -EnvFile $envFile
    if ((Invoke-KnewrovaGit -C $clone write-tree) -ne $gitlink -or
        (Invoke-KnewrovaGit -C $child rev-parse HEAD) -ne $childHead -or
        (Invoke-KnewrovaGit -C $child symbolic-ref --short HEAD) -ne 'main') { throw 'Repeated init did not converge.' }
    Invoke-KnewrovaGit -C $clone config core.hooksPath 'wrong-hooks'
    Invoke-KnewrovaGit -C $child config core.hooksPath 'wrong-hooks'
    & $cli doctor -RepoRoot $clone -TopologyFile $map -EnvFile $envFile
    if ((Invoke-KnewrovaGit -C $clone config core.hooksPath) -ne 'wrong-hooks') { throw 'Read-only doctor changed configuration.' }
    & $cli doctor -Fix -RepoRoot $clone -TopologyFile $map -EnvFile $envFile
    foreach ($work in @($clone,$child)) {
        if ((Invoke-KnewrovaGit -C $work config core.hooksPath) -notmatch '\.knewrova/hooks$') { throw 'Doctor did not restore hooks.' }
        if ((Invoke-KnewrovaGit -C $work config core.autocrlf) -ne 'false') { throw 'Expected LF config.' }
    }
    if ((Invoke-KnewrovaGit -C $clone write-tree) -ne $gitlink) { throw 'Doctor modified index.' }
    Set-Content -LiteralPath (Join-Path $child 'uncommitted.md') -Value 'preserve'
    $declined=$false
    try { & $cli init -RepoRoot $clone -CloneFrom $parentBare -TopologyFile $map -EnvFile $envFile } catch { $declined=$true }
    if (-not $declined -or (Get-Content -LiteralPath (Join-Path $child 'uncommitted.md')) -ne 'preserve') { throw 'Dirty child was not protected.' }
    Write-Host 'Topology, repeat initialization, doctor and dirty-child checks passed.'
} finally {
    Remove-Item -LiteralPath $temp -Recurse -Force
}

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$temp = Join-Path ([IO.Path]::GetTempPath()) "knewrova-launcher-$([guid]::NewGuid().ToString('N'))"
try {
    New-Item -ItemType Directory -Path $temp | Out-Null
    $git = (Get-Command git.exe).Source
    & $git -C $temp init -q -b main
    if ($LASTEXITCODE) { throw 'Git init failed.' }
    $dir = Join-Path $temp '.obsidian/plugins/obsidian-git'
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    Set-Content -Encoding UTF8 -LiteralPath (Join-Path $dir 'data.json') -Value '{"other":true}'
    & (Join-Path $root '.knewrova/knewrova.ps1') install-hooks -EnableAutomaticSync -RepoRoot $temp -GitExe $git
    $exe = Join-Path $temp '.obsidian/knewrova/knewrova-git.exe'
    $paths=[IO.File]::ReadAllLines("$exe.paths")
    if ($paths.Count -ne 3 -or [IO.Path]::GetFullPath($paths[2]) -ne [IO.Path]::GetFullPath((Join-Path $root '.knewrova/sync.sh'))) { throw 'Launcher points to the wrong adapter.' }
    $version = & $exe --version
    if ($LASTEXITCODE -or ($version -join ' ') -notmatch '^git version ') { throw 'Adapter output was not forwarded.' }
    $settings = Get-Content -Raw -LiteralPath (Join-Path $dir 'data.json') | ConvertFrom-Json
    if ($settings.updateSubmodules -or -not $settings.other -or $settings.autoPushInterval -ne 20) { throw 'Settings were not merged.' }
    # The adapter configuration is repository-local. Use a test repo with its
    # actual hook path set to the checked-out source.
    & $git -C $temp config --local core.hooksPath (Join-Path $root '.knewrova/hooks')
    & $exe -C $temp -c user.name=Tester -c user.email=test@example.invalid commit --allow-empty -m 'message with spaces'
    if ($LASTEXITCODE) { throw 'Launcher commit failed.' }
    $message = & $git -C $temp log -1 --format=%s
    if ($message -ne 'message with spaces') { throw 'Arguments were not forwarded.' }
    $head = & $exe -C $temp rev-parse HEAD
    if ($head -ne (& $git -C $temp rev-parse HEAD)) { throw 'Adapter output differs from Git.' }
    $payload = 'data with spaces'
    $actual = $payload | & $exe -C $temp hash-object --stdin
    $expected = $payload | & $git -C $temp hash-object --stdin
    if ($actual -ne $expected) { throw "Adapter input differs: expected $expected, got $actual." }
    & (Join-Path $root '.knewrova/knewrova.ps1') install-hooks -EnableAutomaticSync -RepoRoot $temp -GitExe $git -ManualOnly
    $settings = Get-Content -Raw -LiteralPath (Join-Path $dir 'data.json') | ConvertFrom-Json
    if ($settings.autoSaveInterval -ne 0 -or $settings.autoPushInterval -ne 0 -or -not $settings.disablePush) {
        throw 'Policy-safe manual fallback did not disable automatic sync.'
    }
} finally {
    Remove-Item -LiteralPath $temp -Recurse -Force
}
