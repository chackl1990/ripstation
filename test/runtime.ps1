$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. "$PSScriptRoot/../install/runtime.ps1"
. "$PSScriptRoot/../install/updates.ps1"
. "$PSScriptRoot/../install/files.ps1"
$base = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
$Root = Join-Path $base 'installed app'
$TempRoot = Join-Path $Root 'tmp'
$build = '4.0.10-2'
$url = "https://github.com/oneclick/rubyinstaller2/releases/download/RubyInstaller-$build/rubyinstaller-$build-x64.7z"
$asset = @{name="rubyinstaller-$build-x64.7z";browser_download_url=$url;digest='sha256:' + ('a' * 64)}
$release = @{tag_name="RubyInstaller-$build";draft=$false;prerelease=$false;assets=@($asset)}
function Invoke-RestMethod { return $release }
function Assert-Rejected {
    $rejected = $false
    try { Get-RubyRelease | Out-Null } catch { $rejected = $true }
    if (!$rejected) { throw 'Accepted an unsafe RubyInstaller package.' }
}
$verified = Get-RubyRelease
if ($verified.version -ne $build -or $verified.sha256 -ne ('a'*64) -or $verified.url -ne $url) { throw 'Wrong version' }
$release.tag_name = 'RubyInstaller-4.1.0-1'
try {
    Get-RubyRelease | Out-Null
    throw 'Offered an incompatible Ruby ABI'
} catch {
    if ($_.Exception.Message -notlike '*Puma build*') { throw }
}
$release.tag_name = "RubyInstaller-$build"
foreach ($previous in @('4.0.9-10','4.0.10-1',$null)) {
    if (!(Test-RubyNewer $build $previous)) { throw 'Update missed' }
}
foreach ($current in @($build,'4.0.10-3','4.1.0-1')) {
    if (Test-RubyNewer $build $current) { throw 'Downgrade or repeat install' }
}
$release.prerelease = $true
Assert-Rejected
$release.prerelease = $false
$asset.browser_download_url = 'https://example.invalid/ruby.7z'
Assert-Rejected
$asset.browser_download_url = $url
$asset.digest = ''
Assert-Rejected

# Only a newer, tested stage with a server-generated ID can reach the swap.
try {
    $id = 'a' * 32
    $stage = Join-Path $TempRoot "ruby-$id"
    [IO.Directory]::CreateDirectory((Join-Path $Root 'runtime')) | Out-Null
    [IO.Directory]::CreateDirectory((Join-Path $stage 'runtime')) | Out-Null
    [IO.File]::WriteAllText((Join-Path $Root 'runtime/old'), 'old')
    $request = [pscustomobject]@{ruby_id='../staged';ref="Ruby $build"}
    $rejected = $false
    try { Install-StationRubyUpdate $request } catch { $rejected = $_.Exception.Message -like '*Invalid Ruby*' }
    if (!$rejected) { throw 'Invalid stage accepted' }
    $request.ruby_id = $id
    function Get-StationRubyVersion { return '4.1.0-1' }
    $rejected = $false
    try { Install-StationRubyUpdate $request } catch { $rejected = $_.Exception.Message -like '*version changed*' }
    if (!$rejected -or !(Test-Path -LiteralPath (Join-Path $Root 'runtime/old'))) { throw 'Unexpected runtime change' }
} finally {
    Remove-Item -Recurse -Force -LiteralPath $base
}
Write-Output 'Stable x64 asset, numeric Ruby build comparison, no downgrade and stage checks OK'
