param([switch]$Force)

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$config = Get-Content -LiteralPath (Join-Path $root 'SoundShift.Release.json') -Raw | ConvertFrom-Json
$version = [version]$config.Version
if ($version.Build -lt 0) { throw 'Use a version like 1.0.0.' }
$releaseDirectory = Join-Path $root 'releases'
New-Item -ItemType Directory -Path $releaseDirectory -Force | Out-Null
$releaseZip = Join-Path $releaseDirectory "SoundShift-Windows-v$version.zip"
if ((Test-Path -LiteralPath $releaseZip) -and -not $Force) {
    throw "Release $version already exists. Increase Version in SoundShift.Release.json."
}
$stage = Join-Path $root ('.release-build-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $stage | Out-Null
try {
    & (Join-Path $root 'Build SoundShift.ps1') -OutputDirectory $stage
    $exe = Join-Path $stage 'SoundShift.exe'
    $check = Start-Process -FilePath $exe -ArgumentList '--check' -PassThru -Wait
    if ($check.ExitCode -ne 0) { throw 'SoundShift startup check failed.' }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $package = Join-Path $stage 'package.zip'
    $archive = [IO.Compression.ZipFile]::Open($package, [IO.Compression.ZipArchiveMode]::Create)
    try {
        [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, $exe, 'SoundShift/SoundShift.exe') | Out-Null
        [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, (Join-Path $root 'Distribution README.txt'), 'SoundShift/README.txt') | Out-Null
    } finally { $archive.Dispose() }
    $original = Join-Path $root 'SoundShift.exe'
    $backup = Join-Path $stage 'previous.exe'
    if (Test-Path -LiteralPath $original) { Move-Item -LiteralPath $original -Destination $backup }
    try { Move-Item -LiteralPath $exe -Destination $original }
    catch {
        if (Test-Path -LiteralPath $backup) { Move-Item -LiteralPath $backup -Destination $original }
        throw
    }
    Copy-Item -LiteralPath $package -Destination (Join-Path $root 'SoundShift-Windows.zip') -Force
    Copy-Item -LiteralPath $package -Destination $releaseZip -Force:$Force
    Write-Host "Release ready at $releaseZip"
    Write-Host 'Upload this ZIP to a published GitHub release tagged v' -NoNewline
    Write-Host $version
} finally {
    # Remove only files generated in this build directory.
    foreach ($name in @('package.zip','SoundShift.exe','previous.exe')) {
        $file = Join-Path $stage $name
        if (Test-Path -LiteralPath $file) {
            try { Remove-Item -LiteralPath $file -ErrorAction Stop } catch { Write-Warning "Could not remove $file" }
        }
    }
    if (@(Get-ChildItem -LiteralPath $stage -Force).Count -eq 0) { Remove-Item -LiteralPath $stage }
}
