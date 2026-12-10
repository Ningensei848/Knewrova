#Requires -Version 5.1
[CmdletBinding()]
param(
    [string]$RepoRoot = (Get-Location).Path,
    [string]$GitExe,
    [string]$BashExe,
    [string]$ObsidianCli,
    [string]$VaultId,
    [switch]$ManualOnly
)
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
$source = Join-Path $PSScriptRoot 'hooks/launcher.cs'
Add-Type -TypeDefinition ([IO.File]::ReadAllText($source)) -Language CSharp -OutputAssembly $exe -OutputType ConsoleApplication
$adapter = Join-Path $PSScriptRoot 'knewrova'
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
& $GitExe -C $root config --local core.hooksPath '.knewrova/hooks'
if ($LASTEXITCODE -ne 0) { throw 'Hook configuration failed.' }
& $GitExe -C $root config --local knewrova.pipeline true
if ($LASTEXITCODE -ne 0) { throw 'Pipeline configuration failed.' }
if ($launcherAvailable) { Write-Host "Knewrova Git adapter: $exe" } else { Write-Warning "Automatic Git disabled; use approved manual sync." }
