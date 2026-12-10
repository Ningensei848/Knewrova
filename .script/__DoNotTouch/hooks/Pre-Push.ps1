#Requires -Version 5.1
param([string]$RemoteName, [string]$RemoteUrl)
$ErrorActionPreference = 'Stop'
$common = Join-Path $PSScriptRoot '../../../.knewrova/common.ps1'
. $common

$identity = Split-Path -Leaf $env:USERPROFILE
if ($identity -notmatch '^[A-Za-z0-9_.-]+$' -or $identity -in @('.', '..')) {
    throw 'Cannot identify the local profile.'
}
$root = Invoke-KnewrovaGit rev-parse --show-toplevel
$parent = Invoke-KnewrovaGit rev-parse --show-superproject-working-tree
$settingsRoot = if ($parent) { $parent } else { $root }
$settings = Read-KnewrovaEnv (Join-Path $settingsRoot '.env')
$allowed = @(
    "R:/UsersVault/$identity.git"
    "R:/Submodule/Shared/User/$identity.git"
    "R:/Submodule/Shared/Project/$identity.git"
)
if ($settings['TEAM_REPO']) { $allowed += $settings['TEAM_REPO'] }
$destination = Resolve-KnewrovaLocalPath $RemoteUrl
$destinations = @($allowed | ForEach-Object { Resolve-KnewrovaLocalPath $_ })
if ($destination -notin $destinations) { throw 'Push destination is not in the configured allowlist.' }

while ($null -ne ($line = [Console]::In.ReadLine())) {
    if ($line -notmatch '^\S+ ([0-9a-f]{40}|[0-9a-f]{64}) (refs/\S+) ([0-9a-f]{40}|[0-9a-f]{64})$') {
        throw 'Invalid Git ref update.'
    }
    if ($Matches[2] -eq 'refs/heads/main' -and [IO.Path]::GetFileNameWithoutExtension($destination) -ne $identity) {
        throw 'Only the designated owner can push main under the client policy.'
    }
}
