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

function Invoke-KnewrovaGit {
    & git @args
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
