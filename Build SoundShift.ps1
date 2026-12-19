param(
    [string]$OutputName = 'SoundShift.exe',
    [string]$OutputDirectory = $PSScriptRoot
)

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
if ([System.IO.Path]::GetFileName($OutputName) -ne $OutputName -or -not $OutputName.EndsWith('.exe')) {
    throw 'OutputName must be an executable filename in the project folder.'
}
if (-not (Test-Path -LiteralPath $OutputDirectory -PathType Container)) {
    throw 'OutputDirectory must already exist.'
}
$output = Join-Path (Resolve-Path -LiteralPath $OutputDirectory) $OutputName
$compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$automation = Get-ChildItem (Join-Path $env:WINDIR 'Microsoft.NET\assembly\GAC_MSIL\System.Management.Automation') -Recurse -Filter System.Management.Automation.dll | Select-Object -First 1
if (-not (Test-Path -LiteralPath $compiler) -or -not $automation) {
    throw 'The Windows .NET Framework compiler and Windows PowerShell assembly are required.'
}
$arguments = @(
    '/nologo', '/target:winexe', '/platform:x64',
    "/out:$output",
    "/reference:$($automation.FullName)", '/reference:System.Windows.Forms.dll',
    "/resource:$root\SoundShift.ps1,SoundShift.ps1",
    "/resource:$root\SoundShift.Release.json,SoundShift.Release.json",
    "$root\SoundShift.Launcher.cs",
    "$root\SoundShift.Updater.cs"
)
& $compiler @arguments
if ($LASTEXITCODE -ne 0) { throw "Compiler exited with code $LASTEXITCODE." }
Write-Host "Built $output"
