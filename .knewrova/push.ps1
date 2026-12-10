#Requires -Version 5.1
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Remote, [string]$RepoRoot = (Get-Location).Path)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')

if ((& git -C $RepoRoot config --local --get knewrova.pipeline) -eq 'true') {
    $adapter = Join-Path $PSScriptRoot '../.script/knewrova-hooks/knewrova-sync.sh'
    & bash $adapter -C $RepoRoot push $Remote
    exit $LASTEXITCODE
}
$branch = Invoke-KnewrovaGit -C $RepoRoot symbolic-ref --quiet HEAD
$urls = @(Invoke-KnewrovaGit -C $RepoRoot remote get-url --push --all -- $Remote)
if ($urls.Count -ne 1) { throw 'Expected exactly one push URL.' }
$target = Resolve-KnewrovaLocalPath $urls[0]
Assert-KnewrovaPlainItem $target
if ((Invoke-KnewrovaGit -C $target rev-parse --is-bare-repository) -ne 'true') {
    throw 'Expected a bare repository.'
}
$lock = Open-KnewrovaLock (Join-Path $target 'knewrova-push.lock')
try {
    # Push to the exact resolved URL that was locked, even if local remote config changes.
    Invoke-KnewrovaGit -C $RepoRoot -c push.followTags=false push --recurse-submodules=no -- $target "${branch}:${branch}"
} finally {
    $lock.Dispose()
}
