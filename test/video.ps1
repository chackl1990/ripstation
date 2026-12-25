$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. "$PSScriptRoot/../install/video.ps1"
. "$PSScriptRoot/../install/tools.ps1"
$Root = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
$stage = Join-Path $Root 'next version'
$manifest = Get-Content -Raw -LiteralPath "$PSScriptRoot/../install/packages.json" | ConvertFrom-Json
foreach ($key in @('avisynth','makemkv','mvc','ffmpeg')) {
    if ($manifest.$key.sha256 -notmatch '^[0-9a-f]{64}$' -or $manifest.$key.url -notmatch '^https://') {
        throw "Invalid package definition for $key"
    }
}
if ($manifest.mkvmerge.sha512 -notmatch '^[0-9a-f]{128}$' -or
    $manifest.mkvmerge.url -notmatch '^https://mkvtoolnix\.download/windows/releases/.+\.7z$') {
    throw 'Invalid MKVToolNix package definition'
}
try {
    [IO.Directory]::CreateDirectory((Join-Path $stage 'tools')) | Out-Null
    function Get-VerifiedFile($Url, $Hash, $Dest) { [IO.File]::WriteAllText($Dest, 'installer fixture') }
    function Start-Process($FilePath, $ArgumentList, [switch]$Wait, [switch]$PassThru) {
        if (!$Wait -or !$PassThru) { throw 'Installer status not checked' }
        $script:arguments = $ArgumentList -join ' '
        return @{ExitCode=0}
    }
    Install-VideoApp $stage 'AviSynth+' $manifest.avisynth
    if ($script:arguments -ne '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP-') { throw 'AviSynth+ not silent' }
    Install-VideoApp $stage 'MakeMKV' $manifest.makemkv
    if ($script:arguments) { throw 'Unexpected MakeMKV arguments' }
    Write-Output 'Verified video installer arguments'

    $script:downloads = 0
    function Get-VerifiedFile($Url, $Hash, $Dest) {
        $script:downloads++
        [IO.File]::WriteAllText($Dest, 'installer fixture')
    }
    $testPackage = @{ url='https://example.test/setup.exe'; sha256=(Get-FileHash -LiteralPath (Join-Path $stage ([IO.Path]::GetFileName($manifest.makemkv.url))) -Algorithm SHA256).Hash }
    Repair-StationTool (Join-Path $Root 'first') 'mvc' $testPackage
    $mvc = Join-Path $Root 'tools/mvc/libavsmvc.dll'
    if (!(Test-VerifiedFile $mvc $testPackage.sha256)) { throw 'MVCSource repair failed' }
    $second = Join-Path $Root 'update'
    [IO.Directory]::CreateDirectory($second) | Out-Null
    Install-MvcSource $second $testPackage
    if ($script:downloads -ne 1 -or !(Test-VerifiedFile (Join-Path $second 'tools/mvc/libavsmvc.dll') $testPackage.sha256)) {
        throw 'Verified MVCSource was not retained during update'
    }
    $script:arguments = 'no launches'
    Repair-StationTool (Join-Path $Root 'third') 'makemkv' $testPackage
    Repair-StationTool (Join-Path $Root 'fourth') 'makemkv' $testPackage
    if ($script:downloads -ne 2 -or $script:arguments -ne 'no launches') { throw 'Setup cache or silent staging failed' }
    function Expand-Tool($Archive, $Dir) {
        $bin = Join-Path $Dir 'package/bin'
        [IO.Directory]::CreateDirectory($bin) | Out-Null
        [IO.File]::WriteAllText((Join-Path $bin 'ffmpeg.exe'), 'new encoder')
        [IO.File]::WriteAllText((Join-Path $bin 'ffprobe.exe'), 'new probe')
    }
    $bin = Join-Path $Root 'tools/ffmpeg/bin'
    [IO.Directory]::CreateDirectory($bin) | Out-Null
    [IO.File]::WriteAllText((Join-Path $bin 'ffmpeg.exe'), 'working encoder')
    [IO.File]::WriteAllText((Join-Path $bin 'ffprobe.exe'), '')
    Repair-StationTool (Join-Path $Root 'fifth') 'ffmpeg' $testPackage
    if ([IO.File]::ReadAllText((Join-Path $bin 'ffmpeg.exe')) -ne 'working encoder' -or
        [IO.File]::ReadAllText((Join-Path $bin 'ffprobe.exe')) -ne 'new probe') { throw 'Partial tool repair failed' }
    $legacy = (Get-FileHash -LiteralPath (Join-Path $bin 'ffmpeg.exe') -Algorithm SHA256).Hash
    $upgrade = [pscustomobject]@{ url=$testPackage.url; sha256=$testPackage.sha256
        essentials=@{ffmpeg=@{sha256=$legacy}; ffprobe=@{sha256=$legacy}} }
    [IO.File]::WriteAllText((Join-Path $bin 'ffprobe.exe'), 'custom probe')
    Repair-StationTool (Join-Path $Root 'upgrade') 'ffmpeg' $upgrade
    if ([IO.File]::ReadAllText((Join-Path $bin 'ffmpeg.exe')) -ne 'new encoder' -or
        [IO.File]::ReadAllText((Join-Path $bin 'ffprobe.exe')) -ne 'custom probe') { throw 'FFmpeg migration failed' }
    function Get-VerifiedFile($Url, $Hash, $Dest) {
        [IO.File]::WriteAllText($Dest, 'bad')
        throw 'SHA-256 mismatch'
    }
    [IO.File]::Delete($mvc)
    $failed = $false
    try { Repair-StationTool (Join-Path $Root 'sixth') 'mvc' $testPackage } catch { $failed = $_.Exception.Message -like '*SHA-256 mismatch*' }
    if (!$failed -or (Test-Path -LiteralPath $mvc)) { throw 'Failed download reached the live tools folder' }
    function Get-VerifiedFile($Url, $Hash, $Dest, $Algorithm) {
        if ($Algorithm -ne 'SHA512' -or $Hash -ne $manifest.mkvmerge.sha512) { throw 'Missing MKVToolNix checksum' }
        [IO.File]::WriteAllText($Dest, 'bad')
        throw 'SHA-512 mismatch'
    }
    $failed = $false
    $stage = Join-Path $Root 'mkvmerge-check'
    [IO.Directory]::CreateDirectory($stage) | Out-Null
    try { Repair-StationTool $stage 'mkvmerge' $manifest.mkvmerge } catch { $failed = $_.Exception.Message -like '*SHA-512 mismatch*' }
    if (!$failed -or (Test-Path -LiteralPath (Join-Path $Root 'tools/mkvmerge'))) { throw 'Unverified MKVToolNix download' }
    Write-Output 'Verified plugin reuse, setup caching, missing files and rejected downloads'
} finally {
    Remove-Item -Recurse -Force -LiteralPath $Root
}
