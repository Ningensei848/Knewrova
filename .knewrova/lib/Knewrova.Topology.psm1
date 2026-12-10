Import-Module (Join-Path $PSScriptRoot 'Knewrova.Core.psm1')

function Sync-KnewrovaPlugins {
    [CmdletBinding()]
    param([string]$RepoRoot,[hashtable]$settings,[string]$ManifestSha256,[switch]$DryRun,[switch]$Y)
function Get-Digest([string]$Path) {
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}

if (-not $settings) { $settings = Read-KnewrovaEnv (Join-Path $RepoRoot '.env') }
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
    # A verified identical package needs no replacement or extra backup.
    $unchanged = $true
    foreach ($name in $files.Keys) {
        $installed=Join-Path $local $name
        if (-not (Test-Path -LiteralPath $installed -PathType Leaf)) { $unchanged=$false; continue }
        Assert-KnewrovaPlainItem $installed
        if ((Get-Digest $installed) -ne $files[$name]) { $unchanged=$false }
    }
    foreach ($item in Get-ChildItem -LiteralPath $plugin.FullName -Recurse -Force -File) {
        Assert-KnewrovaPlainItem $item.FullName
        $name=$item.FullName.Substring($local.Length+1).Replace('\','/')
        if (-not $files.ContainsKey($name) -and $name -notin @("$($plugin.Name)/data.json","$($plugin.Name)/data.default.json")) { $unchanged=$false }
    }
    if ($unchanged) { Write-Host "Already verified: $($plugin.Name)"; continue }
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

}

function Install-KnewrovaAdapter {
    [CmdletBinding()]
    param([string]$RepoRoot,[string]$GitExe,[string]$BashExe,[string]$ObsidianCli,[string]$VaultId,[switch]$ManualOnly)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path -LiteralPath $RepoRoot).ProviderPath
if (-not $GitExe) {
    $portable = Join-Path $env:USERPROFILE 'Software/PortableGit/cmd/git.exe'
    $GitExe = if (Test-Path -LiteralPath $portable) { $portable } else { (Get-Command git.exe -ErrorAction Stop).Source }
}
$GitExe = (Resolve-Path -LiteralPath $GitExe).ProviderPath
if (-not $BashExe) {
    $BashExe = Join-Path (Split-Path -Parent (Split-Path -Parent $GitExe)) 'bin/bash.exe'
}
$BashExe = (Resolve-Path -LiteralPath $BashExe).ProviderPath
& $GitExe -C $root rev-parse --show-toplevel | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Expected an initialized Git repository.' }
$target = Join-Path $root '.obsidian/knewrova'
New-Item -ItemType Directory -Force -Path $target | Out-Null
$exe = Join-Path $target 'knewrova-git.exe'
if (Test-Path -LiteralPath $exe) {
    # Never replace an executable that may be in use. Install a distinct path.
    $exe = Join-Path $target "knewrova-git-$([Guid]::NewGuid().ToString('N')).exe"
}
# Native launcher is optional when organizational execution policy disallows it.
$launcherAvailable = $false
try {
if ($ManualOnly) { throw 'Native launcher disabled by administrator.' }
$source = Join-Path $PSScriptRoot '../hooks/launcher.cs'
Add-Type -TypeDefinition ([IO.File]::ReadAllText($source)) -Language CSharp -OutputAssembly $exe -OutputType ConsoleApplication
$adapter = Join-Path $PSScriptRoot '../knewrova'
$adapter = (Resolve-Path -LiteralPath $adapter).ProviderPath
[IO.File]::WriteAllLines("$exe.paths", @($GitExe,$BashExe,$adapter), (New-Object Text.UTF8Encoding($false)))
& $exe --version
if ($LASTEXITCODE -ne 0) { throw 'Git adapter self-test failed.' }
$launcherAvailable = $true
} catch {
    Write-Warning "Native launcher unavailable: $_. No execution-policy bypass will be attempted."
    Write-Warning "Approved manual fallback: bash .knewrova/knewrova sync"
}
$settings = @{
    updateSubmodules = $false
    submoduleRecurseCheckout = $false
    syncMethod = 'merge'
    mergeStrategy = 'none'
    autoSaveInterval = 5
    differentIntervalCommitAndPush = $true
    autoPushInterval = 20
    autoPullOnBoot = $false
    autoPullInterval = 0
    pullBeforePush = $false
    disablePush = $false
    showErrorNotices = $true
}
if (-not $launcherAvailable) {
    $settings.autoSaveInterval = 0
    $settings.autoPushInterval = 0
    $settings.disablePush = $true
}
if ($ObsidianCli -and $launcherAvailable) {
    if (-not $VaultId) { throw 'Specify the target Vault ID or name with ObsidianCli.' }
    $payload = @{ root = $root.Replace('\','/').TrimEnd('/'); exe = $exe; settings = $settings } | ConvertTo-Json -Compress
    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($payload))
    $code = "(async()=>{const v=JSON.parse(new TextDecoder().decode(Uint8Array.from(atob('$encoded'),c=>c.charCodeAt(0))));const norm=s=>s.split(String.fromCharCode(92)).join('/').replace(/\/$/,'').toLowerCase();if(norm(app.vault.adapter.basePath)!==norm(v.root))throw Error('Wrong Vault');const p=app.plugins.getPlugin('obsidian-git');if(!p)throw Error('Enable Obsidian Git first');app.saveLocalStorage('obsidian-git:gitPath',v.exe);Object.assign(p.settings,v.settings);await p.saveSettings();return 'KNEWROVA_CONFIGURED';})()"
    $result = & $ObsidianCli "vault=$VaultId" eval "code=$code"
    if ($LASTEXITCODE -ne 0 -or ($result -join "`n") -notmatch 'KNEWROVA_CONFIGURED') { throw 'Obsidian CLI did not confirm the target configuration.' }
    & $ObsidianCli "vault=$VaultId" 'plugin:reload' 'id=obsidian-git'
    if ($LASTEXITCODE -ne 0) { throw 'Reload Obsidian Git before using the adapter.' }
} else {
    if (Get-Process -Name Obsidian -ErrorAction SilentlyContinue) {
        throw 'Close Obsidian before generating its configuration, or use the CLI option.'
    }
    $data = Join-Path $root '.obsidian/plugins/obsidian-git/data.json'
    if (-not (Test-Path -LiteralPath $data)) { throw 'Install the approved Obsidian Git plugin first.' }
    $object = Get-Content -Raw -Encoding UTF8 -LiteralPath $data | ConvertFrom-Json
    foreach ($key in $settings.Keys) { $object | Add-Member -NotePropertyName $key -NotePropertyValue $settings[$key] -Force }
    $backup = "$data.knewrova-backup-$([Guid]::NewGuid().ToString('N'))"
    $tmp = "$data.knewrova-$([Guid]::NewGuid().ToString('N')).tmp"
    [IO.File]::WriteAllText($tmp, ($object | ConvertTo-Json -Depth 50), (New-Object Text.UTF8Encoding($false)))
    [IO.File]::Replace($tmp,$data,$backup)
    if ($launcherAvailable) { Write-Host "Set Obsidian Git > Custom Git binary path once during deployment to: $exe" }
}
Set-KnewrovaHooks -Root $root
& $GitExe -C $root config --local knewrova.pipeline true
if ($LASTEXITCODE -ne 0) { throw 'Pipeline configuration failed.' }
if ($launcherAvailable) { Write-Host "Knewrova Git adapter: $exe" } else { Write-Warning "Automatic Git disabled; use approved manual sync." }

}

# Local, administrator-reviewed desired state. Do not infer ownership from a
# remote nickname or enumerate every share directory.
function Get-KnewrovaTopology([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return [pscustomobject]@{} }
    Assert-KnewrovaPlainItem $Path
    $value = Get-Content -LiteralPath $Path -Encoding UTF8 -Raw | ConvertFrom-Json
    if ($null -eq $value -or $value -is [array]) { throw 'Topology must be a JSON object.' }
    return $value
}
function Assert-KnewrovaRelativePath([string]$Path) {
    if (-not $Path -or $Path -match '(^/|\\|:|[\x00-\x1f]|(^|/)\.{1,2}(/|$)|(^|/)\.git(/|$)|(^|/)MyWork(/|$)|//|/$)') {
        throw "Unsafe shared path: $Path"
    }
}
function Get-KnewrovaSubmodules([string]$Root) {
    if (-not (Test-Path -LiteralPath (Join-Path $Root '.gitmodules'))) { return }
    Assert-KnewrovaPlainItem (Join-Path $Root '.gitmodules')
    $keys = @(Read-KnewrovaGitValue -C $Root config -f .gitmodules --name-only --get-regexp '^submodule\..*\.path$')
    foreach ($key in $keys) {
        $path = Invoke-KnewrovaGit -C $Root config -f .gitmodules --get $key
        Assert-KnewrovaRelativePath $path
        $prefix = $key.Substring(0,$key.Length-5)
        $url = Invoke-KnewrovaGit -C $Root config -f .gitmodules --get "$prefix.url"
        $branch = Read-KnewrovaGitValue -C $Root config -f .gitmodules --get "$prefix.branch"
        if (-not $branch) { $branch='main' }
        [pscustomobject]@{path=$path;url=$url;branch=$branch;key=$prefix}
    }
}
function Get-KnewrovaApprovedChild([string]$Url,[string]$Path,[string]$Root,[hashtable]$Config,$Topology) {
    $target = Resolve-KnewrovaLocalPath $Url
    $approved = $false
    foreach ($entry in @($Topology.submodules)) {
        if ($null -ne $entry -and $entry.path -eq $Path -and (Resolve-KnewrovaLocalPath $entry.url) -eq $target) { $approved=$true }
    }
    if ($Config['SUBMODULE_ROOT']) {
        $base=(Resolve-KnewrovaLocalPath $Config['SUBMODULE_ROOT']).TrimEnd('\','/')
        Assert-KnewrovaPlainItem $base
        if ($target.StartsWith($base+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)) { $approved=$true }
    }
    if (-not $approved) { throw "Unapproved submodule: $Path ($Url); review topology or SUBMODULE_ROOT." }
    return (Assert-KnewrovaBare $target)
}
function Set-KnewrovaExactConfig([string]$Root,[string]$Key,[string]$Value) {
    $old=@(Read-KnewrovaGitValue -C $Root config --local --get-all $Key)
    if ($old.Count -ne 1 -or $old[0] -cne $Value) {
        Invoke-KnewrovaGit -C $Root config --local --replace-all $Key $Value
    }
}
function Set-KnewrovaHooks([string]$Root,[string]$HookPath=(Join-Path $PSScriptRoot '../hooks')) {
    $Root=(Resolve-Path -LiteralPath $Root).ProviderPath
    $HookPath=(Resolve-Path -LiteralPath $HookPath).ProviderPath.Replace('\','/')
    $old=Read-KnewrovaGitValue -C $Root config --local --get core.hooksPath
    if ($old -and $old.Replace('\','/') -notmatch '(^|/)\.knewrova/hooks$|(^|/)\.script/(?:__DoNotTouch/hooks|knewrova-hooks/bin)$') {
        throw "Review existing custom hooksPath before replacing: $old"
    }
    Set-KnewrovaExactConfig $Root core.hooksPath $HookPath
    foreach ($entry in @(Get-KnewrovaSubmodules $Root)) {
        $child=Join-Path $Root $entry.path
        if (Test-Path -LiteralPath (Join-Path $child '.git')) {
            Assert-KnewrovaPlainItem $child
            Set-KnewrovaHooks -Root $child -HookPath $HookPath
        }
    }
}
function Register-KnewrovaSafeDirectories($Topology) {
    $known=@(Read-KnewrovaGitValue config --global --get-all safe.directory)
    if ($known -contains '*') { Write-Warning 'Global safe.directory=* already exists. Review with the administrator.' }
    foreach ($path in @($Topology.trustedDirectories)) {
        if (-not $path) { continue }
        if ($path -match '[*?]') { throw 'Wildcard safe.directory entries are forbidden.' }
        $absolute=Resolve-KnewrovaLocalPath $path
        Assert-KnewrovaPlainItem $absolute
        if (-not (Test-Path -LiteralPath (Join-Path $absolute 'HEAD') -PathType Leaf) -or
            -not (Test-Path -LiteralPath (Join-Path $absolute 'objects') -PathType Container)) {
            throw "Only explicitly reviewed bare repositories may be trusted: $absolute"
        }
        $normalized=$absolute.Replace('\','/')
        if ($known -notcontains $normalized) { Invoke-KnewrovaGit config --global --add safe.directory $normalized; $known+= $normalized }
    }
}
function Sync-KnewrovaSubmodules([string]$Root,[hashtable]$Config,$Topology,[string]$Prefix='') {
    $entries=@(Get-KnewrovaSubmodules $Root)
    if (-not $Prefix) {
        foreach ($desired in @($Topology.submodules)) {
            if ($null -eq $desired) { continue }
            Assert-KnewrovaRelativePath $desired.path
            $target=Get-KnewrovaApprovedChild $desired.url $desired.path $Root $Config $Topology
            $match=@($entries | Where-Object {$_.path -eq $desired.path})
            if ($match.Count -gt 1) { throw "Duplicate submodule definition: $($desired.path)" }
            if ($match.Count) {
                if ((Resolve-KnewrovaLocalPath $match[0].url) -ne $target -or ($desired.branch -and $desired.branch -ne $match[0].branch)) {
                    throw "Existing definition differs: $($desired.path)"
                }
                continue
            }
            $destination=Join-Path $Root $desired.path
            if (Test-Path -LiteralPath $destination) {
                Assert-KnewrovaPlainItem $destination
                if (@(Get-ChildItem -LiteralPath $destination -Force).Count) { throw "Nonempty new child path: $destination" }
            }
            $branch=if ($desired.branch) {$desired.branch} else {'main'}
            Invoke-KnewrovaGit -C $Root check-ref-format --branch $branch | Out-Null
            Invoke-KnewrovaGit -C $Root -c protocol.file.allow=always submodule add -b $branch -- $target.Replace('\','/') $desired.path
        }
        $entries=@(Get-KnewrovaSubmodules $Root)
    }
    foreach ($entry in $entries) {
        $path=$entry.path
        $fullPath=$Prefix+$path
        $target=Get-KnewrovaApprovedChild $entry.url $fullPath $Root $Config $Topology
        $destination=Join-Path $Root $path
        $link=Invoke-KnewrovaGit -C $Root ls-files --stage -- $path
        if (@($link).Count -ne 1 -or $link -notmatch '^160000 ([0-9a-f]+) 0\s') { throw "Unregistered or unmerged gitlink: $fullPath" }
        $expected=$Matches[1]
        # An explicitly omitted sparse child stays omitted, but existing children are checked.
        if (-not (Test-Path -LiteralPath $destination) -and (Read-KnewrovaGitValue -C $Root config --get core.sparseCheckout) -eq 'true') {
            $flag=Invoke-KnewrovaGit -C $Root ls-files -t -- $path
            if ($flag -match '^S ') { continue }
        }
        if (Test-Path -LiteralPath $destination) { Assert-KnewrovaPlainItem $destination }
        if (-not (Test-Path -LiteralPath (Join-Path $destination '.git'))) {
            if ((Test-Path -LiteralPath $destination) -and @(Get-ChildItem -LiteralPath $destination -Force).Count) { throw "Nonempty uninitialized child: $fullPath" }
            Invoke-KnewrovaGit -C $Root submodule sync -- $path
            Invoke-KnewrovaGit -C $Root -c protocol.file.allow=always submodule update --init --checkout -- $path
        }
        $actual=Invoke-KnewrovaGit -C $destination remote get-url origin
        if ((Resolve-KnewrovaLocalPath $actual) -ne $target) { throw "Child remote differs: $fullPath" }
        $head=Invoke-KnewrovaGit -C $destination rev-parse HEAD
        if ($expected -ne $head) { throw "Child differs from recorded gitlink; preserve local work and use doctor: $fullPath" }
        $spec=@($Topology.submodules | Where-Object {$_.path -eq $fullPath})
        $owned=($spec.Count -eq 1 -and $spec[0].managed -eq $true)
        if ($spec.Count -eq 1 -and -not $owned) {
            Set-KnewrovaExactConfig $destination knewrova.autoChild false
        }
        if ($owned) {
            $branch=$entry.branch
            if (-not (Test-KnewrovaClean $destination)) { throw "Owned child is dirty: $fullPath" }
            $current=Read-KnewrovaGitValue -C $destination symbolic-ref --quiet --short HEAD
            if ($current -and $current -ne $branch) { throw "Unexpected child branch: $fullPath" }
            if (-not $current) {
                $existing=Read-KnewrovaGitValue -C $destination for-each-ref --format='%(objectname)' "refs/heads/$branch"
                if ($existing -and $existing -ne $head) { throw "Child branch and detached HEAD differ: $fullPath" }
                if ($existing) { Invoke-KnewrovaGit -C $destination switch $branch }
                else { Invoke-KnewrovaGit -C $destination switch -c $branch }
            }
            Set-KnewrovaExactConfig $destination knewrova.autoChild true
            Set-KnewrovaExactConfig $destination knewrova.childBranch $branch
            Set-KnewrovaExactConfig $destination knewrova.allowedRemote $target.Replace('\','/')
            Set-KnewrovaExactConfig $destination knewrova.allowMain true
            # A submodule has its own local config; parent's identity does not
            # automatically carry over to automatic child commits.
            foreach ($key in @('user.name','user.email')) {
                $identity=Read-KnewrovaGitValue -C $Root config --get $key
                if ($identity) { Set-KnewrovaExactConfig $destination $key $identity }
            }
        }
        Sync-KnewrovaSubmodules -Root $destination -Config $Config -Topology $Topology -Prefix "$fullPath/"
    }
}
function Initialize-KnewrovaWorkspace([string]$Root,[hashtable]$Config,$Topology,[string]$CloneFrom) {
    Register-KnewrovaSafeDirectories $Topology
    if (-not $CloneFrom) { $CloneFrom=$Config['REPO_PATH'] }
    if (-not (Test-Path -LiteralPath (Join-Path $Root '.git'))) {
        if (-not $CloneFrom) { throw 'Specify -CloneFrom with an approved personal/team bare repository.' }
        if ((Test-Path -LiteralPath $Root) -and @(Get-ChildItem -LiteralPath $Root -Force).Count) { throw 'Clone target is not empty.' }
        $source=Assert-KnewrovaBare $CloneFrom
        Invoke-KnewrovaGit clone -- $source $Root
    }
    Assert-KnewrovaPlainItem $Root
    if ((Invoke-KnewrovaGit -C $Root rev-parse --is-inside-work-tree) -ne 'true' -or
        [IO.Path]::GetFullPath((Invoke-KnewrovaGit -C $Root rev-parse --show-toplevel)) -ne $Root) { throw 'Expected shared worktree root.' }
    Invoke-KnewrovaGit --version | Out-Null
    $remotes=@(Invoke-KnewrovaGit -C $Root remote)
    if ($remotes -notcontains 'origin') { throw 'Configure the reviewed origin first.' }
    $origin=Assert-KnewrovaBare (Invoke-KnewrovaGit -C $Root remote get-url origin)
    if ($CloneFrom -and (Assert-KnewrovaBare $CloneFrom) -ne $origin) { throw 'Origin differs from requested clone source.' }
    $push=@(Invoke-KnewrovaGit -C $Root remote get-url --push --all origin)
    if ($push.Count -ne 1 -or (Resolve-KnewrovaLocalPath $push[0]) -ne $origin) { throw 'Origin push URL differs from reviewed fetch URL.' }
    Set-KnewrovaExactConfig $Root knewrova.allowedRemote $origin.Replace('\','/')
    Set-KnewrovaExactConfig $Root knewrova.allowMain true
    if ($Config['TEAM_REPO']) {
        $upstream=Assert-KnewrovaBare $Config['TEAM_REPO']
        if ($upstream -ne $origin) {
            if ($remotes -contains 'upstream') {
                if ((Resolve-KnewrovaLocalPath (Invoke-KnewrovaGit -C $Root remote get-url upstream)) -ne $upstream) { throw 'Existing upstream differs.' }
            } else { Invoke-KnewrovaGit -C $Root remote add upstream $upstream.Replace('\','/') }
            Set-KnewrovaExactConfig $Root remote.upstream.pushurl DISABLED
        }
    }
    if ($Config['GIT_USER_NAME']) { Set-KnewrovaExactConfig $Root user.name $Config['GIT_USER_NAME'] }
    if ($Config['GIT_USER_EMAIL']) { Set-KnewrovaExactConfig $Root user.email $Config['GIT_USER_EMAIL'] }
    if ($Topology.sparsePaths) {
        $paths=@('.knewrova','__Document','__Template','__Attachment')
        foreach ($path in @($Topology.sparsePaths)) { Assert-KnewrovaRelativePath $path; $paths+=$path }
        $paths=@($paths | Sort-Object -Unique)
        $current=@()
        if ((Read-KnewrovaGitValue -C $Root config --get core.sparseCheckout) -eq 'true') {
            $current=@(Invoke-KnewrovaGit -C $Root sparse-checkout list | Sort-Object -Unique)
        }
        if (($current -join [char]0) -cne ($paths -join [char]0)) {
            if (-not (Test-KnewrovaClean $Root)) { throw 'Cannot change sparse checkout with local edits.' }
            Invoke-KnewrovaGit -C $Root sparse-checkout set --cone -- @paths
        }
    }
    Sync-KnewrovaSubmodules -Root $Root -Config $Config -Topology $Topology
    Set-KnewrovaHooks -Root $Root
    Set-KnewrovaExactConfig $Root knewrova.pipeline true
    if ($Config['UPLOAD_ROOT']) {
        $media=Resolve-KnewrovaLocalPath $Config['UPLOAD_ROOT']
        Assert-KnewrovaPlainItem $media
        Set-KnewrovaExactConfig $Root knewrova.mediaRoot $media.Replace('\','/')
    }
    Write-Host 'Workspace initialized. Review staged gitlinks before publishing.'
}
function Sync-KnewrovaObsidianWorkspace([string]$Root,[hashtable]$Config,[string]$ManifestSha256,[switch]$DryRun,[switch]$Y) {
    $obs=Join-Path $Root '.obsidian'
    if (-not (Test-Path -LiteralPath $obs)) {
        if ($Config['PLUGINS_SOURCE_DIR']) { throw 'Install reviewed Obsidian workspace and plugin skeletons first.' }
        return
    }
    Assert-KnewrovaPlainItem $obs
    if (-not $DryRun -and (Get-Process -Name Obsidian -ErrorAction SilentlyContinue)) { throw 'Close Obsidian before applying configuration.' }
    foreach ($file in Get-ChildItem -LiteralPath $obs -Recurse -File -Filter '*.default.json') {
        Assert-KnewrovaPlainItem $file.FullName
        $target=$file.FullName -replace '\.default\.json$','.json'
        if (Test-Path -LiteralPath $target) { continue }
        $content=[IO.File]::ReadAllText($file.FullName).Replace('{USER_ID}',(Get-KnewrovaUserId))
        $null=$content | ConvertFrom-Json
        Write-Host "Create $target"
        if (-not $DryRun) { Write-KnewrovaAtomicText $target $content }
    }
    if ($Config['PLUGINS_SOURCE_DIR'] -or $ManifestSha256) {
        Sync-KnewrovaPlugins -RepoRoot $Root -settings $Config -ManifestSha256 $ManifestSha256 -DryRun:$DryRun -Y:$Y
    }
}
function Show-KnewrovaLockState([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return }
    Assert-KnewrovaPlainItem $Path
    try {
        $handle=[IO.File]::Open($Path,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::None)
        try { Write-Host "Lock file reusable (no active handle): $Path" } finally { $handle.Dispose() }
    } catch [IO.IOException] { Write-Warning "Lock busy or unavailable: $Path" }
}
function Invoke-KnewrovaDoctor([string]$Root,[string]$GitExe,[string]$BashExe,[switch]$Fix) {
    Invoke-KnewrovaBashEntry $GitExe $BashExe (Join-Path $PSScriptRoot '../knewrova') @('doctor',$Root)
    if ($LASTEXITCODE) { throw 'Git diagnostics failed.' }
    $state=Join-Path (Invoke-KnewrovaGit -C $Root rev-parse --absolute-git-dir) 'knewrova-state'
    Show-KnewrovaLockState (Join-Path $state 'pipeline.lock')
    if (@(Invoke-KnewrovaGit -C $Root remote) -contains 'origin') {
        $urls=@(Invoke-KnewrovaGit -C $Root remote get-url --push --all origin)
        if ($urls.Count -eq 1) {
            try { $bare=Resolve-KnewrovaLocalPath $urls[0]; Show-KnewrovaLockState (Join-Path $bare 'knewrova-push.lock') }
            catch { Write-Warning "Origin lock not inspectable: $_" }
        }
    }
    if (Test-Path -LiteralPath (Join-Path $state 'media-pending.json')) { Write-Warning 'Pending media journal. Preserve the workspace; retry the adapter after reviewing recovery.md.' }
    if ($Fix) {
        Set-KnewrovaHooks -Root $Root
        # Preserve installed adapter binaries; only replace their known old script path.
        $dir=Join-Path $Root '.obsidian/knewrova'
        if (Test-Path -LiteralPath $dir) {
            Assert-KnewrovaPlainItem $dir
            foreach ($file in Get-ChildItem -LiteralPath $dir -File -Filter '*.exe.paths') {
                Assert-KnewrovaPlainItem $file.FullName
                $lines=[IO.File]::ReadAllLines($file.FullName)
                if ($lines.Count -eq 3) {
                    $old=[IO.Path]::GetFullPath($lines[2])
                    $expected=Join-Path $Root '.script/knewrova-hooks/knewrova-sync.sh'
                    if ($old -eq [IO.Path]::GetFullPath($expected)) {
                        $lines[2]=(Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '../knewrova')).ProviderPath
                        Write-KnewrovaAtomicText $file.FullName (($lines -join "`n")+"`n")
                    } elseif ($old -ne [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../knewrova'))) {
                        Write-Warning "Unrecognized launcher path; review and reinstall before resuming: $($file.FullName)"
                    }
                }
            }
        }
        Write-Host 'Known hook/launcher paths migrated. No worktree reset performed.'
    }
}
function Initialize-KnewrovaBares($Topology,[string]$Root,[switch]$DryRun) {
    if (-not $Topology.bareRepositories) { throw 'Provide reviewed bareRepositories entries in -TopologyFile.' }
    foreach ($entry in @($Topology.bareRepositories)) {
        $path=Resolve-KnewrovaLocalPath $entry.path
        $branch=if ($entry.branch) {$entry.branch} else {'main'}
        Invoke-KnewrovaGit check-ref-format --branch $branch | Out-Null
        if ($entry.seed) { $seed=Assert-KnewrovaBare $entry.seed }
        Write-Host "Ensure bare repository: $path"
        if ($DryRun) { continue }
        if (-not (Test-Path -LiteralPath $path)) {
            Assert-KnewrovaPlainItem (Split-Path -Parent $path)
            Invoke-KnewrovaGit init --bare --initial-branch=$branch -- $path
        }
        $null=Assert-KnewrovaBare $path
        Set-KnewrovaExactConfig $path receive.denyNonFastForwards true
        Set-KnewrovaExactConfig $path receive.denyDeletes true
        $refs=@(Invoke-KnewrovaGit -C $path for-each-ref --format='%(refname)' refs/heads)
        if (-not $refs.Count) {
            $temp=Join-Path ([IO.Path]::GetTempPath()) "knewrova-seed-$([Guid]::NewGuid().ToString('N'))"
            try {
                if ($entry.seed) { Invoke-KnewrovaGit clone --branch $branch -- $seed $temp }
                else {
                    Invoke-KnewrovaGit init --initial-branch=$branch -- $temp
                    Invoke-KnewrovaGit -C $temp -c user.name=Knewrova -c user.email=knewrova@localhost commit --allow-empty -m 'Initialize repository'
                }
                Invoke-KnewrovaGit -C $temp push -- $path "HEAD:refs/heads/$branch"
            } finally {
                if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Recurse -Force }
            }
        }
    }
}
