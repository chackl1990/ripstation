# Run on a disposable windows-latest runner. This installs AviSynth+.
param([Parameter(Mandatory=$true)][string]$Stage)
. "$PSScriptRoot\..\install\common.ps1"
. "$PSScriptRoot\..\install\video.ps1"
$packages = Get-Content -Raw -LiteralPath "$Root\install\packages.json" | ConvertFrom-Json
# Exercise the exact server repair entry point inside the disposable installation.
Copy-Item -Recurse -LiteralPath "$Root\install" -Destination "$Stage\install"
Copy-Item -Recurse -LiteralPath "$Root\app" -Destination "$Stage\app"
Copy-Item -LiteralPath "$Root\VERSION" -Destination "$Stage\VERSION"
# A second installation must validate and retain a healthy runtime, without
# downloading any archive or installing the same gems a second time.
& {
    $Root = $Stage
    $build = Get-StationRubyVersion "$Stage\runtime\bin\ruby.exe"
    if (!$build) { throw 'Installed RubyInstaller version is missing' }
    function Install-ArchiveTool { throw 'Attempt to reinstall a current Ruby runtime' }
    Install-RubyRuntime "$Stage\repeat" @{version=$build} $packages
    Write-Output "Reused RubyInstaller $build"
}
Install-VideoApp $Stage 'AviSynth+' $packages.avisynth
if (!(Test-Path -LiteralPath "$env:SystemRoot\System32\avisynth.dll")) { throw 'AviSynth+ x64 missing' }
# Public nine-frame AVC/MVC decoder conformance sample used by MVCSource.
$fixtures = 'https://raw.githubusercontent.com/jens-duttke/mvc-source/v0.17.2/tests/fixtures'
Get-VerifiedFile "$fixtures/mvc_base.264" '18e34aee15468abe63ae74374db457f60eb3fa24a0bf6edaa59e1017dd9e6d49' "$Stage\mvc_base.264"
Get-VerifiedFile "$fixtures/mvc_dependent.mvc" '416f44296b56705d0e668cbcdd0f46c6619c832378a0b040a5705529ec310e53' "$Stage\mvc_dependent.mvc"
& "$Stage\runtime\bin\ruby.exe" "$PSScriptRoot\windows_preview.rb" $Stage
if ($LASTEXITCODE -ne 0) { throw 'Windows drive or preview check failed' }
