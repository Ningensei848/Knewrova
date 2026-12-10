#Requires -Version 5.1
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
