#Requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Position=0)][ValidateSet('init','sync','doctor','obsidian','install-hooks','admin-init-bare','init-personal')][string]$Command='doctor',
    [string]$RepoRoot=(Split-Path -Parent $PSScriptRoot),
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
$ErrorActionPreference='Stop'
[Console]::OutputEncoding=New-Object Text.UTF8Encoding($false)
Import-Module (Join-Path $PSScriptRoot 'lib/Knewrova.Core.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib/Knewrova.Topology.psm1') -Force
if (-not $EnvFile) { $EnvFile=Join-Path $RepoRoot '.knewrova/.env' }
$config=Read-KnewrovaEnv $EnvFile
if (-not $GitExe -and $config['GIT_EXE']) { $GitExe=[Environment]::ExpandEnvironmentVariables($config['GIT_EXE']) }
$GitExe=Set-KnewrovaGit $GitExe
if ($BashExe) { $BashExe=(Resolve-Path -LiteralPath $BashExe).ProviderPath } else { $BashExe=Get-KnewrovaBash $GitExe }
if (-not $TopologyFile) { $TopologyFile=Join-Path $RepoRoot '.knewrova/user-map.json' }
$topology=Get-KnewrovaTopology $TopologyFile
$RepoRoot=[IO.Path]::GetFullPath($RepoRoot)
switch ($Command) {
    'init' {
        if ($DryRun) { throw 'init is an explicit apply operation. Use doctor to inspect current state.' }
        Initialize-KnewrovaWorkspace -Root $RepoRoot -Config $config -Topology $topology -CloneFrom $CloneFrom
        Sync-KnewrovaObsidianWorkspace -Root $RepoRoot -Config $config -ManifestSha256 $ManifestSha256 -Y:$Y
        if ($EnableAutomaticSync -or $ManualOnly) {
            Install-KnewrovaAdapter -RepoRoot $RepoRoot -GitExe $GitExe -BashExe $BashExe -ObsidianCli $ObsidianCli -VaultId $VaultId -ManualOnly:$ManualOnly
        }
    }
    'install-hooks' {
        if ($DryRun) { throw 'install-hooks is an explicit apply operation.' }
        Set-KnewrovaHooks -Root $RepoRoot
        if ($EnableAutomaticSync -or $ManualOnly) {
            Install-KnewrovaAdapter -RepoRoot $RepoRoot -GitExe $GitExe -BashExe $BashExe -ObsidianCli $ObsidianCli -VaultId $VaultId -ManualOnly:$ManualOnly
        }
    }
    'doctor' { Invoke-KnewrovaDoctor -Root $RepoRoot -GitExe $GitExe -BashExe $BashExe -Fix:($Fix -and -not $DryRun) }
    'obsidian' {
        Sync-KnewrovaObsidianWorkspace -Root $RepoRoot -Config $config -ManifestSha256 $ManifestSha256 -DryRun:$DryRun -Y:$Y
        if (($EnableAutomaticSync -or $ManualOnly) -and -not $DryRun) {
            Install-KnewrovaAdapter -RepoRoot $RepoRoot -GitExe $GitExe -BashExe $BashExe -ObsidianCli $ObsidianCli -VaultId $VaultId -ManualOnly:$ManualOnly
        }
    }
    'admin-init-bare' { Initialize-KnewrovaBares -Topology $topology -Root $RepoRoot -DryRun:$DryRun }
    'sync' {
        if ($DryRun) { throw 'sync is an explicit apply operation.' }
        Invoke-KnewrovaBashEntry $GitExe $BashExe (Join-Path $PSScriptRoot 'knewrova') @('sync',$RepoRoot)
        if ($LASTEXITCODE) { throw 'Synchronization stopped. Run doctor.' }
    }
    'init-personal' {
        if (-not $PersonalPath -or $DryRun) { throw 'Specify a new -PersonalPath outside the shared clone.' }
        Invoke-KnewrovaBashEntry $GitExe $BashExe (Join-Path $PSScriptRoot 'knewrova') @('init-personal',$PersonalPath)
        if ($LASTEXITCODE) { throw 'Personal Vault creation failed.' }
    }
}
