function Read-KnewrovaEnv([string]$Path) {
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
function Set-KnewrovaGit([string]$GitExe) {
    if (-not $GitExe) {
        $portable = Join-Path $env:USERPROFILE 'Software/PortableGit/cmd/git.exe'
        $GitExe = if (Test-Path -LiteralPath $portable) { $portable } else { (Get-Command git.exe -ErrorAction Stop).Source }
    }
    $script:KnewrovaGit = (Resolve-Path -LiteralPath $GitExe).ProviderPath
    return $script:KnewrovaGit
}
function Invoke-KnewrovaGit {
    if (-not $script:KnewrovaGit) { [void](Set-KnewrovaGit) }
    & $script:KnewrovaGit @args
    if ($LASTEXITCODE -ne 0) { throw "Git failed with exit code $LASTEXITCODE." }
}

function Open-KnewrovaLock([string]$Path) {
    try {
        return [IO.File]::Open($Path, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    } catch [IO.IOException] {
        throw "Cannot acquire lock: $Path. Check for a running operation and retry."
    }
}

function Resolve-KnewrovaLocalPath([string]$Value) {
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

function Assert-KnewrovaPlainItem([string]$Path) {
    $item = Get-Item -LiteralPath $Path -Force
    while ($null -ne $item) {
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Reparse point: $($item.FullName)" }
        $item = if ($item.PSIsContainer) { $item.Parent } else { $item.Directory }
    }
}

function Read-KnewrovaGitValue {
    if (-not $script:KnewrovaGit) { [void](Set-KnewrovaGit) }
    $value = & $script:KnewrovaGit @args
    if ($LASTEXITCODE -gt 1) { throw "Git query failed ($LASTEXITCODE): $args" }
    if ($LASTEXITCODE -eq 0) { $value }
}
function Write-KnewrovaAtomicText([string]$Path,[string]$Content) {
    $tmp = "$Path.knewrova-$([Guid]::NewGuid().ToString('N')).tmp"
    try {
        [IO.File]::WriteAllText($tmp,$Content,(New-Object Text.UTF8Encoding($false)))
        if (Test-Path -LiteralPath $Path) {
            Assert-KnewrovaPlainItem $Path
            [IO.File]::Replace($tmp,$Path,"$Path.knewrova-$([Guid]::NewGuid().ToString('N')).bak")
        } else { [IO.File]::Move($tmp,$Path) }
    } finally { if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force } }
}
function Get-KnewrovaUserId {
    if ($env:USERNAME) { return $env:USERNAME }
    if ($env:USERPROFILE) { return (Split-Path -Leaf $env:USERPROFILE) }
    throw 'Cannot determine user ID.'
}
function Get-KnewrovaBash([string]$GitExe) {
    $path = Join-Path (Split-Path -Parent (Split-Path -Parent $GitExe)) 'bin/bash.exe'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw 'Approved Git for Windows Bash is required.' }
    return $path
}
function Assert-KnewrovaBare([string]$Path) {
    $resolved = Resolve-KnewrovaLocalPath $Path
    Assert-KnewrovaPlainItem $resolved
    if ((Invoke-KnewrovaGit -C $resolved rev-parse --is-bare-repository) -ne 'true') { throw "Expected a bare repository: $resolved" }
    return $resolved
}
function Test-KnewrovaClean([string]$Root) {
    return -not @(Invoke-KnewrovaGit -C $Root status --porcelain --untracked-files=normal --ignore-submodules=none).Count
}

function Invoke-KnewrovaBashEntry([string]$GitExe,[string]$BashExe,[string]$ScriptPath,[string[]]$Arguments) {
    $old=$env:KNEWROVA_REAL_GIT
    try {
        $env:KNEWROVA_REAL_GIT=$GitExe
        & $BashExe $ScriptPath @Arguments
        if ($LASTEXITCODE) { throw "Knewrova exited with code $LASTEXITCODE." }
    } finally { $env:KNEWROVA_REAL_GIT=$old }
}
