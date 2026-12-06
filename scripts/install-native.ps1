#requires -Version 7.0
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$PackageDirectory = (Join-Path $PSScriptRoot '..\dist\native-win-x64')
)

$ErrorActionPreference = 'Stop'
$package = (Resolve-Path -LiteralPath $PackageDirectory).ProviderPath
$install = Join-Path $env:LOCALAPPDATA 'Programs\CodexLanguageFix'
$installed = Join-Path $install 'CodexLanguageFix.exe'
$candidate = Join-Path $package 'CodexLanguageFix.exe'
$rollback = Join-Path $install 'rollback'
$previous = Join-Path $rollback 'CodexLanguageFix.exe'
$pending = Join-Path $rollback 'CodexLanguageFix.pending.exe'
$staged = Join-Path $install 'CodexLanguageFix.staged.exe'
$restart = Join-Path $PSScriptRoot 'start-independent.ps1'

function Get-Sha256([string]$Path) {
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}

function Assert-RegularPath([string]$Path) {
    if ((Get-Item -LiteralPath $Path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw "Unexpected reparse point: $Path"
    }
}

function Get-AppProcesses {
    Get-CimInstance Win32_Process -Filter "Name='CodexLanguageFix.exe'"
}

function Test-Worker($Process) {
    $Process.CommandLine -match '\s--composer-worker\s'
}

function Stop-AppProcess($Process) {
    $current = Get-CimInstance Win32_Process -Filter "ProcessId=$($Process.ProcessId)"
    if (-not $current) { return }
    if ($current.ExecutablePath -ne $installed -or $current.CreationDate -ne $Process.CreationDate) {
        throw 'A process changed before it could be stopped.'
    }
    Stop-Process -Id $current.ProcessId
}

function Stop-InstalledApp {
    $processes = @(Get-AppProcesses)
    if ($processes | Where-Object { $_.ExecutablePath -ne $installed -or -not $_.CommandLine }) {
        throw 'A Codex Language Fix process belongs to a different or unidentified installation.'
    }
    $main = @($processes | Where-Object { -not (Test-Worker $_) })
    if ($main.Count -gt 1) { throw 'More than one main process was found.' }
    if ($main.Count -eq 1) { Stop-AppProcess $main[0] }
    for ($attempt = 0; $attempt -lt 50; $attempt++) {
        if (-not (Get-AppProcesses)) { return }
        Start-Sleep -Milliseconds 100
    }
    $remaining = @(Get-AppProcesses)
    if ($remaining | Where-Object { $_.ExecutablePath -ne $installed -or -not (Test-Worker $_) }) {
        throw 'An unexpected app process is still running.'
    }
    foreach ($worker in $remaining) { Stop-AppProcess $worker }
    for ($attempt = 0; $attempt -lt 50; $attempt++) {
        if (-not (Get-AppProcesses)) { return }
        Start-Sleep -Milliseconds 100
    }
    throw 'A worker did not exit.'
}

foreach ($directory in $package, $install, (Join-Path $package 'licenses'), (Join-Path $install 'licenses')) {
    Assert-RegularPath $directory
}
foreach ($executable in $candidate, $installed) {
    Assert-RegularPath $executable
    $version = (Get-Item -LiteralPath $executable).VersionInfo
    if ($version.OriginalFilename -ne 'CodexLanguageFix.exe' -or $version.FileMajorPart -lt 2) {
        throw "Expected a native Codex Language Fix executable: $executable"
    }
}

# This updater replaces the executable. Verify the other installed package files before reuse.
foreach ($file in 'THIRD_PARTY_NOTICES.md', 'licenses\dotnet-runtime.LICENSE.TXT', 'licenses\nlohmann-json.LICENSE.MIT') {
    $existing = Join-Path $install $file
    $packaged = Join-Path $package $file
    Assert-RegularPath $existing
    Assert-RegularPath $packaged
    $existingText = [IO.File]::ReadAllText($existing).Replace("`r`n", "`n")
    $packagedText = [IO.File]::ReadAllText($packaged).Replace("`r`n", "`n")
    if ($existingText -cne $packagedText) {
        throw "The installed package support file differs: $file"
    }
}

if (-not $PSCmdlet.ShouldProcess($installed, 'Update the native executable and retain its verified predecessor')) { return }

$lockPath = Join-Path $install '.native-update.lock'
$lock = [IO.FileStream]::new($lockPath, [IO.FileMode]::CreateNew, [IO.FileAccess]::ReadWrite,
    [IO.FileShare]::None, 1, [IO.FileOptions]::DeleteOnClose)
try {
    if (Test-Path -LiteralPath $rollback) { Assert-RegularPath $rollback }
    if (Test-Path -LiteralPath $previous) { Assert-RegularPath $previous }
    if ((Test-Path -LiteralPath $staged) -or (Test-Path -LiteralPath $pending)) {
        throw 'An interrupted update left a staging or rollback file. Inspect it before retrying.'
    }
    $oldHash = Get-Sha256 $installed
    $newHash = Get-Sha256 $candidate
    if ($oldHash -eq $newHash) {
        [pscustomobject]@{ Status = 'unchanged'; Path = $installed; Sha256 = $oldHash }
        return
    }

    $wasRunning = [bool](Get-AppProcesses)
    [void][IO.Directory]::CreateDirectory($rollback)
    $replaced = $false
    try {
        Copy-Item -LiteralPath $installed -Destination $pending
        Copy-Item -LiteralPath $candidate -Destination $staged
        if ((Get-Sha256 $pending) -ne $oldHash -or (Get-Sha256 $staged) -ne $newHash) {
            throw 'The rollback or staged executable hash did not match.'
        }

        Stop-InstalledApp
        if ((Get-Sha256 $installed) -ne $oldHash) { throw 'The installation changed during the update.' }
        [IO.File]::Move($staged, $installed, $true)
        $replaced = $true
        $mainId = & $restart -ExecutablePath $installed
        for ($attempt = 0; $attempt -lt 50; $attempt++) {
            $processes = @(Get-AppProcesses)
            $main = @($processes | Where-Object {
                $_.ExecutablePath -eq $installed -and $_.ProcessId -eq $mainId -and -not (Test-Worker $_)
            })
            $workers = @($processes | Where-Object {
                $_.ExecutablePath -eq $installed -and $_.ParentProcessId -eq $mainId -and (Test-Worker $_)
            })
            if ($main.Count -eq 1 -and $workers.Count -eq 1 -and $processes.Count -eq 2) { break }
            Start-Sleep -Milliseconds 100
        }
        if ($attempt -eq 50 -or (Get-Sha256 $installed) -ne $newHash -or (Get-Sha256 $pending) -ne $oldHash) {
            throw 'Installation verification failed.'
        }
        [IO.File]::Move($pending, $previous, $true)
        $replaced = $false
    } catch {
        if ($replaced) {
            Stop-InstalledApp
            if ((Get-Sha256 $pending) -ne $oldHash) { throw "Rollback verification failed: $pending" }
            [IO.File]::Move($pending, $installed, $true)
            $replaced = $false
            if ((Get-Sha256 $installed) -ne $oldHash) { throw "Restored executable verification failed: $installed" }
        }
        if ($wasRunning -and -not (Get-AppProcesses)) { $null = & $restart -ExecutablePath $installed }
        throw
    } finally {
        if (Test-Path -LiteralPath $staged) { Remove-Item -LiteralPath $staged }
        if (-not $replaced -and (Test-Path -LiteralPath $pending)) { Remove-Item -LiteralPath $pending }
    }
    [pscustomobject]@{ Status = 'installed'; Path = $installed; Sha256 = $newHash; RollbackPath = $previous; RollbackSha256 = $oldHash }
} finally {
    $lock.Dispose()
}
