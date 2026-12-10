#Requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Position=0)][ValidateSet('init','sync','doctor','obsidian','install-hooks','admin-init-bare','init-personal','lock-run')][string]$Command='doctor',
    [string]$RepoRoot,
    [string]$EnvFile,
    [string]$TopologyFile,
    [string]$GitExe,
    [string]$BashExe,
    [string]$CloneFrom,
    [string]$PersonalPath,
    [string]$ManifestSha256,
    [string]$ObsidianCli,
    [string]$VaultId,
    [switch]$Fix,
    [switch]$DryRun,
    [switch]$Y,
    [switch]$EnableAutomaticSync,
    [switch]$ManualOnly
)
$ErrorActionPreference = "Stop"

function Read-Config([string]$Path) {
    $result = @{}
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $result }
    foreach ($line in [IO.File]::ReadAllLines($Path)) {
        if ($line -match '^\s*([A-Za-z_][A-Za-z_0-9]*)\s*=(.*)$') {
            $value = $Matches[2].Trim()
            if ($value -match '^"(.*)"$' -or $value -match "^'(.*)'$") { $value = $Matches[1] }
            $result[($line -split '=',2)[0].Trim()] = $value
        }
    }
    return $result
}

$script:KnewrovaGit = $null
function Resolve-Git([string]$GitExe) {
    if (-not $GitExe) {
        $GitExe = (Get-Command git.exe -ErrorAction Stop).Source
    }
    $script:KnewrovaGit = (Resolve-Path -LiteralPath $GitExe).ProviderPath
    return $script:KnewrovaGit
}
function Run-Git {
    & $script:KnewrovaGit @args
    if ($LASTEXITCODE -ne 0) { throw "Git failed with exit code $LASTEXITCODE." }
}

function Open-FileLock([string]$Path) {
    try {
        return [IO.File]::Open($Path, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    } catch [IO.IOException] {
        throw "Cannot acquire lock: $Path. Check for a running operation and retry."
    }
}

function Resolve-LocalPath([string]$Value) {
    if ($Value.StartsWith('file:///', [StringComparison]::OrdinalIgnoreCase)) {
        $uri = [Uri]$Value
        if (-not $uri.IsFile -or $uri.IsUnc -or $uri.Query -or $uri.Fragment) { throw "Invalid file URI." }
        $Value = $uri.LocalPath
    }
    if ($Value -match '^[A-Za-z]:[/\\]' -or ($Value.StartsWith('/') -and -not $Value.StartsWith('//'))) {
        return [IO.Path]::GetFullPath($Value)
    }
    throw "Use an absolute local path or an absolute file URI."
}

function Assert-PlainItem([string]$Path) {
    $item = Get-Item -LiteralPath $Path -Force
    while ($null -ne $item) {
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Reparse point: $($item.FullName)" }
        $item = if ($item.PSIsContainer) { $item.Parent } else { $item.Directory }
    }
}

function Get-GitValue {
    $value = & $script:KnewrovaGit @args
    if ($LASTEXITCODE -gt 1) { throw "Git query failed ($LASTEXITCODE): $args" }
    if ($LASTEXITCODE -eq 0) { $value }
}
function Write-AtomicText([string]$Path,[string]$Content) {
    $tmp = "$Path.knewrova-$([Guid]::NewGuid().ToString('N')).tmp"
    try {
        [IO.File]::WriteAllText($tmp,$Content,(New-Object Text.UTF8Encoding($false)))
        if (Test-Path -LiteralPath $Path) {
            Assert-PlainItem $Path
            [IO.File]::Replace($tmp,$Path,"$Path.knewrova-$([Guid]::NewGuid().ToString('N')).bak")
        } else { [IO.File]::Move($tmp,$Path) }
    } finally { if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force } }
}
function Get-UserId {
    if ($env:USERNAME) { return $env:USERNAME }
    if ($env:USERPROFILE) { return (Split-Path -Leaf $env:USERPROFILE) }
    throw 'Cannot determine user ID.'
}
function Resolve-Bash([string]$GitExe) {
    $path = Join-Path (Split-Path -Parent (Split-Path -Parent $GitExe)) 'bin/bash.exe'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw 'Approved Git for Windows Bash is required.' }
    return $path
}
function Assert-BareRepo([string]$Path) {
    $resolved = Resolve-LocalPath $Path
    Assert-PlainItem $resolved
    if ((Run-Git -C $resolved rev-parse --is-bare-repository) -ne 'true') { throw "Expected a bare repository: $resolved" }
    return $resolved
}
function Test-CleanTree([string]$Root) {
    return -not @(Run-Git -C $Root status --porcelain --untracked-files=normal --ignore-submodules=none).Count
}

function Run-Adapter([string]$GitExe,[string]$BashExe,[string]$ScriptPath,[string[]]$Arguments) {
    $old=$env:KNEWROVA_REAL_GIT
    try {
        $env:KNEWROVA_REAL_GIT=$GitExe
        & $BashExe $ScriptPath @Arguments
        if ($LASTEXITCODE) { throw "Knewrova exited with code $LASTEXITCODE." }
    } finally { $env:KNEWROVA_REAL_GIT=$old }
}

function Invoke-LockedCommand {
function Quote-Argument([string]$value) {
    return '"' + ([regex]::Replace($value, '(\\*)("|$)', {
        param($match)
        if ($match.Groups[2].Value -eq '"') { return ($match.Groups[1].Value * 2) + '\"' }
        return ($match.Groups[1].Value * 2)
    })) + '"'
}
$argv = [Text.Encoding]::UTF8.GetString([IO.File]::ReadAllBytes($env:KNEWROVA_LOCK_ARGV)).Split([char]0)
$command = $argv[0]
$arguments = if ($argv.Length -gt 2) { $argv[1..($argv.Length - 2)] } else { @() }
$path = $env:KNEWROVA_LOCK_FILE
try {
    $handle = Open-FileLock $path
} catch {
    [Console]::Error.WriteLine("[Knewrova] Cannot acquire lock: $path")
    exit 1
}
$marker = "$path.token"
try {
    $env:KNEWROVA_LOCK_TOKEN = [Guid]::NewGuid().ToString('N')
    [IO.File]::WriteAllText($marker, $env:KNEWROVA_LOCK_TOKEN, (New-Object Text.UTF8Encoding($false)))
    $start = New-Object Diagnostics.ProcessStartInfo
    $start.FileName = $command
    $start.Arguments = ($arguments | ForEach-Object { Quote-Argument $_ }) -join ' '
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $process = [Diagnostics.Process]::Start($start)
    $stdout = $process.StandardOutput.BaseStream.CopyToAsync([Console]::OpenStandardOutput())
    $stderr = $process.StandardError.BaseStream.CopyToAsync([Console]::OpenStandardError())
    $process.WaitForExit()
    [Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]@($stdout,$stderr))
    exit $process.ExitCode
} finally {
    try { if (Test-Path -LiteralPath $marker) { Remove-Item -LiteralPath $marker -Force } } finally { $handle.Dispose() }
}

}


function Sync-Plugins {
    [CmdletBinding()]
    param([string]$RepoRoot,[hashtable]$settings,[string]$ManifestSha256,[switch]$DryRun,[switch]$Y)
function Get-Digest([string]$Path) {
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}

if (-not $ManifestSha256) { $ManifestSha256 = $settings['PLUGINS_MANIFEST_SHA256'] }
if ($ManifestSha256 -notmatch '^[0-9a-f]{64}$') { throw 'Set the approved manifest SHA-256 locally.' }
$share = $settings['PLUGINS_SOURCE_DIR']
if (-not $share) { throw 'PLUGINS_SOURCE_DIR is required.' }
$local = Join-Path $RepoRoot '.obsidian/plugins'
Assert-PlainItem $local
$manifest = Join-Path $share 'plugins.sha256.json'
Assert-PlainItem $manifest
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
    Assert-PlainItem $plugin.FullName
    $files = $payload[$plugin.Name]
    if (-not $files.ContainsKey("$($plugin.Name)/main.js") -or
        -not $files.ContainsKey("$($plugin.Name)/manifest.json")) { throw "Missing plugin files: $($plugin.Name)" }
    foreach ($name in $files.Keys) {
        $file = Join-Path $share $name
        Assert-PlainItem $file
        if ((Get-Digest $file) -ne $files[$name]) { throw "Plugin file SHA-256 mismatch: $name" }
    }
    # A verified identical package needs no replacement or extra backup.
    $unchanged = $true
    foreach ($name in $files.Keys) {
        $installed=Join-Path $local $name
        if (-not (Test-Path -LiteralPath $installed -PathType Leaf)) { $unchanged=$false; continue }
        Assert-PlainItem $installed
        if ((Get-Digest $installed) -ne $files[$name]) { $unchanged=$false }
    }
    foreach ($item in Get-ChildItem -LiteralPath $plugin.FullName -Recurse -Force -File) {
        Assert-PlainItem $item.FullName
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
$lock = Open-FileLock (Join-Path $obsidian 'knewrova-plugins.lock')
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
                Assert-PlainItem $saved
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

function Install-Adapter {
    [CmdletBinding()]
    param([string]$RepoRoot,[string]$GitExe,[string]$BashExe,[string]$ObsidianCli,[string]$VaultId,[switch]$ManualOnly)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path -LiteralPath $RepoRoot).ProviderPath
Run-Git -C $root rev-parse --show-toplevel | Out-Null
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
$source = @'
using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading.Tasks;

internal static class Launcher
{
    // Encode arguments according to the Windows command-line parsing rules.
    private static string Quote(string argument)
    {
        return "\"" + Regex.Replace(argument, "(\\\\*)(\"|$)", delegate(Match match) {
            string backslashes = match.Groups[1].Value;
            return match.Groups[2].Value == "\"" ? backslashes + backslashes + "\\\"" : backslashes + backslashes;
        }) + "\"";
    }

    private static bool IsPipelineCommand(string[] args)
    {
        for (int i = 0; i < args.Length; ++i)
        {
            string arg = args[i];
            if (arg == "-c" || arg == "-C" || arg == "--git-dir" || arg == "--work-tree" ||
                arg == "--namespace" || arg == "--config-env") { ++i; continue; }
            if (arg.StartsWith("--git-dir=") || arg.StartsWith("--work-tree=") ||
                arg.StartsWith("--config-env=") || arg == "--no-pager" || arg == "--paginate" ||
                arg == "--no-optional-locks" || arg == "--literal-pathspecs") continue;
            return arg == "commit" || arg == "push" || arg == "pull" || arg == "merge";
        }
        return false;
    }

    public static int Main(string[] args)
    {
        try
        {
            string[] paths = File.ReadAllLines(Assembly.GetExecutingAssembly().Location + ".paths", Encoding.UTF8);
            if (paths.Length != 3) throw new InvalidDataException("Expected the Git, Bash and adapter paths.");
            // .NET Framework creates its StandardInput writer with
            // Console.InputEncoding. Suppress an extra UTF-8 preamble on
            // the native pipe; the caller's bytes are forwarded separately.
            Console.InputEncoding = new UTF8Encoding(false);
            var start = new ProcessStartInfo();
            bool managed = IsPipelineCommand(args);
            start.FileName = managed ? paths[1] : paths[0];
            start.Arguments = managed ? Quote(paths[2]) : "";
            foreach (string argument in args) start.Arguments += " " + Quote(argument);
            start.EnvironmentVariables["KNEWROVA_REAL_GIT"] = paths[0].Replace('\\', '/');
            start.UseShellExecute = false;
            start.CreateNoWindow = true;
            start.RedirectStandardOutput = true;
            start.RedirectStandardError = true;
            start.RedirectStandardInput = true;
            using (Process child = Process.Start(start))
            {
                Task output = child.StandardOutput.BaseStream.CopyToAsync(Console.OpenStandardOutput());
                Task error = child.StandardError.BaseStream.CopyToAsync(Console.OpenStandardError());
                // Git may consume binary or NUL-delimited input. Relay bytes, closing
                // the child input when the caller's stream is exhausted.
                Task.Run(async delegate {
                    try { await Console.OpenStandardInput().CopyToAsync(child.StandardInput.BaseStream); }
                    catch (IOException) { }
                    finally { try { child.StandardInput.BaseStream.Close(); } catch (ObjectDisposedException) { } }
                });
                child.WaitForExit();
                Task.WaitAll(output, error);
                return child.ExitCode;
            }
        }
        catch (Exception error)
        {
            Console.Error.WriteLine("[Knewrova] " + error.Message);
            return 1;
        }
    }
}
'@
Add-Type -TypeDefinition $source -Language CSharp -OutputAssembly $exe -OutputType ConsoleApplication
$adapter = Join-Path $PSScriptRoot 'sync.sh'
$adapter = (Resolve-Path -LiteralPath $adapter).ProviderPath
[IO.File]::WriteAllLines("$exe.paths", @($GitExe,$BashExe,$adapter), (New-Object Text.UTF8Encoding($false)))
& $exe --version
if ($LASTEXITCODE -ne 0) { throw 'Git adapter self-test failed.' }
$launcherAvailable = $true
} catch {
    Write-Warning "Native launcher unavailable: $_. No execution-policy bypass will be attempted."
    Write-Warning "Approved manual fallback: bash .knewrova/sync.sh sync"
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
    Write-AtomicText $data ($object | ConvertTo-Json -Depth 50)
    if ($launcherAvailable) { Write-Host "Set Obsidian Git > Custom Git binary path once during deployment to: $exe" }
}
Set-ManagedHooks -Root $root
Set-GitConfig $root knewrova.pipeline true
if ($launcherAvailable) { Write-Host "Knewrova Git adapter: $exe" } else { Write-Warning "Automatic Git disabled; use approved manual sync." }

}

# Local, administrator-reviewed desired state. Do not infer ownership from a
# remote nickname or enumerate every share directory.
function Read-Topology([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return [pscustomobject]@{} }
    Assert-PlainItem $Path
    $value = Get-Content -LiteralPath $Path -Encoding UTF8 -Raw | ConvertFrom-Json
    if ($null -eq $value -or $value -is [array]) { throw 'Topology must be a JSON object.' }
    return $value
}
function Assert-RelativePath([string]$Path) {
    if (-not $Path -or $Path -match '(^/|\\|:|[\x00-\x1f]|(^|/)\.{1,2}(/|$)|(^|/)\.git(/|$)|(^|/)MyWork(/|$)|//|/$)') {
        throw "Unsafe shared path: $Path"
    }
}
function Get-Submodules([string]$Root) {
    if (-not (Test-Path -LiteralPath (Join-Path $Root '.gitmodules'))) { return }
    Assert-PlainItem (Join-Path $Root '.gitmodules')
    $keys = @(Get-GitValue -C $Root config -f .gitmodules --name-only --get-regexp '^submodule\..*\.path$')
    foreach ($key in $keys) {
        $path = Run-Git -C $Root config -f .gitmodules --get $key
        Assert-RelativePath $path
        $prefix = $key.Substring(0,$key.Length-5)
        $url = Run-Git -C $Root config -f .gitmodules --get "$prefix.url"
        $branch = Get-GitValue -C $Root config -f .gitmodules --get "$prefix.branch"
        if (-not $branch) { $branch='main' }
        [pscustomobject]@{path=$path;url=$url;branch=$branch;key=$prefix}
    }
}
function Get-ApprovedChild([string]$Url,[string]$Path,[string]$Root,[hashtable]$Config,$Topology) {
    $target = Resolve-LocalPath $Url
    $approved = $false
    foreach ($entry in @($Topology.submodules)) {
        if ($null -ne $entry -and $entry.path -eq $Path -and (Resolve-LocalPath $entry.url) -eq $target) { $approved=$true }
    }
    if ($Config['SUBMODULE_ROOT']) {
        $base=(Resolve-LocalPath $Config['SUBMODULE_ROOT']).TrimEnd('\','/')
        Assert-PlainItem $base
        if ($target.StartsWith($base+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)) { $approved=$true }
    }
    if (-not $approved) { throw "Unapproved submodule: $Path ($Url); review topology or SUBMODULE_ROOT." }
    return (Assert-BareRepo $target)
}
function Set-GitConfig([string]$Root,[string]$Key,[string]$Value) {
    $old=@(Get-GitValue -C $Root config --local --get-all $Key)
    if ($old.Count -ne 1 -or $old[0] -cne $Value) {
        Run-Git -C $Root config --local --replace-all $Key $Value
    }
}
function Set-ManagedHooks([string]$Root,[string]$HookPath=(Join-Path $PSScriptRoot 'hooks')) {
    $Root=(Resolve-Path -LiteralPath $Root).ProviderPath
    $HookPath=(Resolve-Path -LiteralPath $HookPath).ProviderPath.Replace('\','/')
    $desired=[ordered]@{
        'core.hooksPath'=$HookPath
        'core.autocrlf'='false'
        'core.quotepath'='false'
        'core.longpaths'='true'
        'fetch.recurseSubmodules'='false'
    }
    if (@(Run-Git -C $Root remote) -contains 'upstream') { $desired['remote.upstream.pushurl']='DISABLED' }
    foreach ($entry in $desired.GetEnumerator()) { Set-GitConfig $Root $entry.Key $entry.Value }
    foreach ($entry in @(Get-Submodules $Root)) {
        $child=Join-Path $Root $entry.path
        if (Test-Path -LiteralPath (Join-Path $child '.git')) {
            Assert-PlainItem $child
            Set-ManagedHooks -Root $child -HookPath $HookPath
        }
    }
}
function Register-SafeDirectories($Topology) {
    $known=@(Get-GitValue config --global --get-all safe.directory)
    if ($known -contains '*') { Write-Warning 'Global safe.directory=* already exists. Review with the administrator.' }
    foreach ($path in @($Topology.trustedDirectories)) {
        if (-not $path) { continue }
        if ($path -match '[*?]') { throw 'Wildcard safe.directory entries are forbidden.' }
        $absolute=Resolve-LocalPath $path
        Assert-PlainItem $absolute
        if (-not (Test-Path -LiteralPath (Join-Path $absolute 'HEAD') -PathType Leaf) -or
            -not (Test-Path -LiteralPath (Join-Path $absolute 'objects') -PathType Container)) {
            throw "Only explicitly reviewed bare repositories may be trusted: $absolute"
        }
        $normalized=$absolute.Replace('\','/')
        if ($known -notcontains $normalized) { Run-Git config --global --add safe.directory $normalized; $known+= $normalized }
    }
}
function Sync-Submodules([string]$Root,[hashtable]$Config,$Topology,[string]$Prefix='') {
    $entries=@(Get-Submodules $Root)
    if (-not $Prefix) {
        foreach ($desired in @($Topology.submodules)) {
            if ($null -eq $desired) { continue }
            Assert-RelativePath $desired.path
            $target=Get-ApprovedChild $desired.url $desired.path $Root $Config $Topology
            $match=@($entries | Where-Object {$_.path -eq $desired.path})
            if ($match.Count -gt 1) { throw "Duplicate submodule definition: $($desired.path)" }
            if ($match.Count) {
                if ((Resolve-LocalPath $match[0].url) -ne $target -or ($desired.branch -and $desired.branch -ne $match[0].branch)) {
                    throw "Existing definition differs: $($desired.path)"
                }
                continue
            }
            $destination=Join-Path $Root $desired.path
            if (Test-Path -LiteralPath $destination) {
                Assert-PlainItem $destination
                if (@(Get-ChildItem -LiteralPath $destination -Force).Count) { throw "Nonempty new child path: $destination" }
            }
            $branch=if ($desired.branch) {$desired.branch} else {'main'}
            Run-Git -C $Root check-ref-format --branch $branch | Out-Null
            Run-Git -C $Root -c protocol.file.allow=always submodule add -b $branch -- $target.Replace('\','/') $desired.path
        }
        $entries=@(Get-Submodules $Root)
    }
    foreach ($entry in $entries) {
        $path=$entry.path
        $fullPath=$Prefix+$path
        $target=Get-ApprovedChild $entry.url $fullPath $Root $Config $Topology
        $destination=Join-Path $Root $path
        $link=Run-Git -C $Root ls-files --stage -- $path
        if (@($link).Count -ne 1 -or $link -notmatch '^160000 ([0-9a-f]+) 0\s') { throw "Unregistered or unmerged gitlink: $fullPath" }
        $expected=$Matches[1]
        # An explicitly omitted sparse child stays omitted, but existing children are checked.
        if (-not (Test-Path -LiteralPath $destination) -and (Get-GitValue -C $Root config --get core.sparseCheckout) -eq 'true') {
            $flag=Run-Git -C $Root ls-files -t -- $path
            if ($flag -match '^S ') { continue }
        }
        if (Test-Path -LiteralPath $destination) { Assert-PlainItem $destination }
        if (-not (Test-Path -LiteralPath (Join-Path $destination '.git'))) {
            if ((Test-Path -LiteralPath $destination) -and @(Get-ChildItem -LiteralPath $destination -Force).Count) { throw "Nonempty uninitialized child: $fullPath" }
            Run-Git -C $Root submodule sync -- $path
            Run-Git -C $Root -c protocol.file.allow=always submodule update --init --checkout -- $path
        }
        $actual=Run-Git -C $destination remote get-url origin
        if ((Resolve-LocalPath $actual) -ne $target) { throw "Child remote differs: $fullPath" }
        $head=Run-Git -C $destination rev-parse HEAD
        if ($expected -ne $head) { throw "Child differs from recorded gitlink; preserve local work and use doctor: $fullPath" }
        $spec=@($Topology.submodules | Where-Object {$_.path -eq $fullPath})
        $owned=($spec.Count -eq 1 -and $spec[0].managed -eq $true)
        if (-not $owned) {
            Set-GitConfig $destination knewrova.autoChild false
        }
        if ($owned) {
            $branch=$entry.branch
            if (-not (Test-CleanTree $destination)) { throw "Owned child is dirty: $fullPath" }
            $current=Get-GitValue -C $destination symbolic-ref --quiet --short HEAD
            if ($current -and $current -ne $branch) { throw "Unexpected child branch: $fullPath" }
            if (-not $current) {
                $existing=Get-GitValue -C $destination for-each-ref --format='%(objectname)' "refs/heads/$branch"
                if ($existing -and $existing -ne $head) { throw "Child branch and detached HEAD differ: $fullPath" }
                if ($existing) { Run-Git -C $destination switch $branch }
                else { Run-Git -C $destination switch -c $branch }
            }
            $desired=@{'knewrova.autoChild'='true';'knewrova.childBranch'=$branch
                'knewrova.allowedRemote'=$target.Replace('\','/');'knewrova.allowMain'='true'}
            foreach ($key in $desired.Keys) { Set-GitConfig $destination $key $desired[$key] }
            # A submodule has its own local config; parent's identity does not
            # automatically carry over to automatic child commits.
            foreach ($key in @('user.name','user.email')) {
                $identity=Get-GitValue -C $Root config --get $key
                if ($identity) { Set-GitConfig $destination $key $identity }
            }
        }
        Sync-Submodules -Root $destination -Config $Config -Topology $Topology -Prefix "$fullPath/"
    }
}
function Initialize-Workspace([string]$Root,[hashtable]$Config,$Topology,[string]$CloneFrom) {
    Register-SafeDirectories $Topology
    if (-not $CloneFrom) { $CloneFrom=$Config['REPO_PATH'] }
    if (-not (Test-Path -LiteralPath (Join-Path $Root '.git'))) {
        if (-not $CloneFrom) { throw 'Specify -CloneFrom with an approved personal/team bare repository.' }
        if ((Test-Path -LiteralPath $Root) -and @(Get-ChildItem -LiteralPath $Root -Force).Count) { throw 'Clone target is not empty.' }
        $source=Assert-BareRepo $CloneFrom
        Run-Git clone -- $source $Root
    }
    Assert-PlainItem $Root
    if ((Run-Git -C $Root rev-parse --is-inside-work-tree) -ne 'true' -or
        [IO.Path]::GetFullPath((Run-Git -C $Root rev-parse --show-toplevel)) -ne $Root) { throw 'Expected shared worktree root.' }
    Run-Git --version | Out-Null
    $remotes=@(Run-Git -C $Root remote)
    if ($remotes -notcontains 'origin') { throw 'Configure the reviewed origin first.' }
    $origin=Assert-BareRepo (Run-Git -C $Root remote get-url origin)
    if ($CloneFrom -and (Assert-BareRepo $CloneFrom) -ne $origin) { throw 'Origin differs from requested clone source.' }
    $push=@(Run-Git -C $Root remote get-url --push --all origin)
    if ($push.Count -ne 1 -or (Resolve-LocalPath $push[0]) -ne $origin) { throw 'Origin push URL differs from reviewed fetch URL.' }
    Set-GitConfig $Root knewrova.allowedRemote $origin.Replace('\','/')
    Set-GitConfig $Root knewrova.allowMain true
    if ($Config['TEAM_REPO']) {
        $upstream=Assert-BareRepo $Config['TEAM_REPO']
        if ($upstream -ne $origin) {
            if ($remotes -contains 'upstream') {
                if ((Resolve-LocalPath (Run-Git -C $Root remote get-url upstream)) -ne $upstream) { throw 'Existing upstream differs.' }
            } else { Run-Git -C $Root remote add upstream $upstream.Replace('\','/') }
            Set-GitConfig $Root remote.upstream.pushurl DISABLED
        }
    }
    if ($Config['GIT_USER_NAME']) { Set-GitConfig $Root user.name $Config['GIT_USER_NAME'] }
    if ($Config['GIT_USER_EMAIL']) { Set-GitConfig $Root user.email $Config['GIT_USER_EMAIL'] }
    if ($Topology.sparsePaths) {
        $paths=@('.knewrova','__Templates','__Attachments')
        foreach ($path in @($Topology.sparsePaths)) { Assert-RelativePath $path; $paths+=$path }
        $paths=@($paths | Sort-Object -Unique)
        $current=@()
        if ((Get-GitValue -C $Root config --get core.sparseCheckout) -eq 'true') {
            $current=@(Run-Git -C $Root sparse-checkout list | Sort-Object -Unique)
        }
        if (($current -join [char]0) -cne ($paths -join [char]0)) {
            if (-not (Test-CleanTree $Root)) { throw 'Cannot change sparse checkout with local edits.' }
            Run-Git -C $Root sparse-checkout set --cone -- @paths
        }
    }
    Sync-Submodules -Root $Root -Config $Config -Topology $Topology
    Set-ManagedHooks -Root $Root
    Set-GitConfig $Root knewrova.pipeline true
    if ($Config['UPLOAD_ROOT']) {
        $media=Resolve-LocalPath $Config['UPLOAD_ROOT']
        Assert-PlainItem $media
        Set-GitConfig $Root knewrova.mediaRoot $media.Replace('\','/')
    }
    Write-Host 'Workspace initialized. Review staged gitlinks before publishing.'
}
function Sync-Obsidian([string]$Root,[hashtable]$Config,[string]$ManifestSha256,[switch]$DryRun,[switch]$Y) {
    $obs=Join-Path $Root '.obsidian'
    if (-not (Test-Path -LiteralPath $obs)) {
        if ($Config['PLUGINS_SOURCE_DIR']) { throw 'Install reviewed Obsidian workspace and plugin skeletons first.' }
        return
    }
    Assert-PlainItem $obs
    if (-not $DryRun -and (Get-Process -Name Obsidian -ErrorAction SilentlyContinue)) { throw 'Close Obsidian before applying configuration.' }
    if ($Config['PLUGINS_SOURCE_DIR'] -or $ManifestSha256) {
        Sync-Plugins -RepoRoot $Root -settings $Config -ManifestSha256 $ManifestSha256 -DryRun:$DryRun -Y:$Y
    }
    foreach ($file in Get-ChildItem -LiteralPath $obs -Recurse -File -Filter '*.default.json') {
        Assert-PlainItem $file.FullName
        $target=$file.FullName -replace '\.default\.json$','.json'
        if (Test-Path -LiteralPath $target) { continue }
        $content=[IO.File]::ReadAllText($file.FullName).Replace('{USER_ID}',(Get-UserId))
        $null=$content | ConvertFrom-Json
        Write-Host "Create $target"
        if (-not $DryRun) { Write-AtomicText $target $content }
    }
    $layout=[ordered]@{
        'app.json'=@{attachmentFolderPath='__Attachments'}
        'templates.json'=@{folder='__Templates'}
    }
    if (Test-Path -LiteralPath (Join-Path $obs 'plugins/templater-obsidian') -PathType Container) {
        $layout['plugins/templater-obsidian/data.json']=@{templates_folder='__Templates';user_scripts_folder='__Templates'}
    }
    foreach ($entry in $layout.GetEnumerator()) {
        $target=Join-Path $obs $entry.Key
        $object=[pscustomobject]@{}
        if (Test-Path -LiteralPath $target) {
            Assert-PlainItem $target
            $object=Get-Content -LiteralPath $target -Raw -Encoding UTF8 | ConvertFrom-Json
        }
        $changed=$false
        foreach ($key in $entry.Value.Keys) {
            if ($object.$key -cne $entry.Value[$key]) {
                $object | Add-Member -NotePropertyName $key -NotePropertyValue $entry.Value[$key] -Force
                $changed=$true
            }
        }
        if ($changed -and -not $DryRun) { Write-AtomicText $target ($object | ConvertTo-Json -Depth 50) }
    }

}
function Show-LockState([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return }
    Assert-PlainItem $Path
    try {
        $handle=[IO.File]::Open($Path,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::None)
        try { Write-Host "Lock file reusable (no active handle): $Path" } finally { $handle.Dispose() }
    } catch [IO.IOException] { Write-Warning "Lock busy or unavailable: $Path" }
}
function Invoke-Doctor([string]$Root,[string]$GitExe,[string]$BashExe,[switch]$Fix) {
    Run-Adapter $GitExe $BashExe (Join-Path $PSScriptRoot 'sync.sh') @('doctor',$Root)
    $state=Join-Path (Run-Git -C $Root rev-parse --absolute-git-dir) 'knewrova-state'
    Show-LockState (Join-Path $state 'pipeline.lock')
    if (@(Run-Git -C $Root remote) -contains 'origin') {
        $urls=@(Run-Git -C $Root remote get-url --push --all origin)
        if ($urls.Count -eq 1) {
            try { $bare=Resolve-LocalPath $urls[0]; Show-LockState (Join-Path $bare 'knewrova-push.lock') }
            catch { Write-Warning "Origin lock not inspectable: $_" }
        }
    }
    if (Test-Path -LiteralPath (Join-Path $state 'media-pending.json')) { Write-Warning 'Pending media journal. Preserve the workspace; retry the adapter after reviewing .knewrova/docs/guide.md.' }
    if ($Fix) {
        Set-ManagedHooks -Root $Root
        Write-Host 'Current hook configuration applied. No worktree reset performed.'
    }
}
function Initialize-Bares($Topology,[string]$Root,[switch]$DryRun) {
    if (-not $Topology.bareRepositories) { throw 'Provide reviewed bareRepositories entries in -TopologyFile.' }
    foreach ($entry in @($Topology.bareRepositories)) {
        $path=Resolve-LocalPath $entry.path
        $branch=if ($entry.branch) {$entry.branch} else {'main'}
        Run-Git check-ref-format --branch $branch | Out-Null
        if ($entry.seed) { $seed=Assert-BareRepo $entry.seed }
        Write-Host "Ensure bare repository: $path"
        if ($DryRun) { continue }
        if (-not (Test-Path -LiteralPath $path)) {
            Assert-PlainItem (Split-Path -Parent $path)
            Run-Git init --bare --initial-branch=$branch -- $path
        }
        $null=Assert-BareRepo $path
        Set-GitConfig $path receive.denyNonFastForwards true
        Set-GitConfig $path receive.denyDeletes true
        $refs=@(Run-Git -C $path for-each-ref --format='%(refname)' refs/heads)
        if (-not $refs.Count) {
            $temp=Join-Path ([IO.Path]::GetTempPath()) "knewrova-seed-$([Guid]::NewGuid().ToString('N'))"
            try {
                if ($entry.seed) { Run-Git clone --branch $branch -- $seed $temp }
                else {
                    Run-Git init --initial-branch=$branch -- $temp
                    Run-Git -C $temp -c user.name=Knewrova -c user.email=knewrova@localhost commit --allow-empty -m 'Initialize repository'
                }
                Run-Git -C $temp push -- $path "HEAD:refs/heads/$branch"
            } finally {
                if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Recurse -Force }
            }
        }
    }
}

if ($Command -eq "lock-run") { Invoke-LockedCommand; exit }
if (-not $RepoRoot) { $RepoRoot=Split-Path -Parent $PSScriptRoot }
$ErrorActionPreference='Stop'
[Console]::OutputEncoding=New-Object Text.UTF8Encoding($false)
if (-not $EnvFile) { $EnvFile=Join-Path $RepoRoot '.knewrova/.env' }
$config=Read-Config $EnvFile
if (-not $GitExe -and $config['GIT_EXE']) { $GitExe=[Environment]::ExpandEnvironmentVariables($config['GIT_EXE']) }
$GitExe=Resolve-Git $GitExe
if ($BashExe) { $BashExe=(Resolve-Path -LiteralPath $BashExe).ProviderPath } else { $BashExe=Resolve-Bash $GitExe }
if (-not $TopologyFile) { $TopologyFile=Join-Path $RepoRoot '.knewrova/user-map.json' }
$topology=Read-Topology $TopologyFile
$RepoRoot=[IO.Path]::GetFullPath($RepoRoot)
switch ($Command) {
    'init' {
        if ($DryRun) { throw 'init is an explicit apply operation. Use doctor to inspect current state.' }
        Initialize-Workspace -Root $RepoRoot -Config $config -Topology $topology -CloneFrom $CloneFrom
        Sync-Obsidian -Root $RepoRoot -Config $config -ManifestSha256 $ManifestSha256 -Y:$Y
        if ($EnableAutomaticSync -or $ManualOnly) {
            Install-Adapter -RepoRoot $RepoRoot -GitExe $GitExe -BashExe $BashExe -ObsidianCli $ObsidianCli -VaultId $VaultId -ManualOnly:$ManualOnly
        }
    }
    'install-hooks' {
        if ($DryRun) { throw 'install-hooks is an explicit apply operation.' }
        Set-ManagedHooks -Root $RepoRoot
        if ($EnableAutomaticSync -or $ManualOnly) {
            Install-Adapter -RepoRoot $RepoRoot -GitExe $GitExe -BashExe $BashExe -ObsidianCli $ObsidianCli -VaultId $VaultId -ManualOnly:$ManualOnly
        }
    }
    'doctor' { Invoke-Doctor -Root $RepoRoot -GitExe $GitExe -BashExe $BashExe -Fix:($Fix -and -not $DryRun) }
    'obsidian' {
        Sync-Obsidian -Root $RepoRoot -Config $config -ManifestSha256 $ManifestSha256 -DryRun:$DryRun -Y:$Y
        if (($EnableAutomaticSync -or $ManualOnly) -and -not $DryRun) {
            Install-Adapter -RepoRoot $RepoRoot -GitExe $GitExe -BashExe $BashExe -ObsidianCli $ObsidianCli -VaultId $VaultId -ManualOnly:$ManualOnly
        }
    }
    'admin-init-bare' { Initialize-Bares -Topology $topology -Root $RepoRoot -DryRun:$DryRun }
    'sync' {
        if ($DryRun) { throw 'sync is an explicit apply operation.' }
        Run-Adapter $GitExe $BashExe (Join-Path $PSScriptRoot 'sync.sh') @('sync',$RepoRoot)
    }
    'init-personal' {
        if (-not $PersonalPath -or $DryRun) { throw 'Specify a new -PersonalPath outside the shared clone.' }
        Run-Adapter $GitExe $BashExe (Join-Path $PSScriptRoot 'sync.sh') @('init-personal',$PersonalPath)
    }
}
