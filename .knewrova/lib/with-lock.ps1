#Requires -Version 5.1
$ErrorActionPreference = 'Stop'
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
    $handle = [IO.File]::Open($path, 'OpenOrCreate', 'ReadWrite', 'None')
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
