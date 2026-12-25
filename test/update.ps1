$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. "$PSScriptRoot/../install/files.ps1"
. "$PSScriptRoot/../install/updates.ps1"
$base = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
$Root = Join-Path $base 'installed app'
$stage = Join-Path $base 'staged'
$zip = Join-Path $base 'release.zip'
$version = (Get-Content -Raw -LiteralPath "$PSScriptRoot/../VERSION").Trim()
function Assert-Rejected($File, $Request, $Expected) {
    try { Expand-StationUpdate $File $Request (Join-Path $base ([guid]::NewGuid().ToString())) }
    catch {
        if ($_.Exception.Message -like "*$Expected*") { return }
        throw
    }
    throw "Accepted an invalid package. Expected $Expected"
}

try {
    [IO.Directory]::CreateDirectory((Join-Path $Root 'config')) | Out-Null
    [IO.File]::WriteAllText((Join-Path $Root 'VERSION'), 'original')
    [IO.File]::WriteAllText((Join-Path $Root 'config/admin.json'), 'preserved')
    & "$PSScriptRoot/../install/package.ps1" -Output $zip
    $digest = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
    $release = @{ref="v$version";digest=$digest}
    Assert-Rejected $zip @{ref="v$version";digest=('0'*64)} 'SHA-256'
    Assert-Rejected $zip @{ref='v99.88.77';digest=$digest} 'version mismatch'
    Assert-Rejected $zip @{ref='../main';digest=$digest} 'Invalid update reference'
    Expand-StationUpdate $zip $release $stage
    [IO.Directory]::CreateDirectory((Join-Path $Root 'docs')) | Out-Null
    [IO.File]::WriteAllText((Join-Path $Root 'docs/local-notes.txt'), 'preserved')
    $backup = Switch-StationApp $stage
    if (!(Test-Path -LiteralPath (Join-Path $Root 'docs/local-notes.txt'))) { throw 'Local notes removed' }
    if (!(Test-Path -LiteralPath (Join-Path $Root 'docs/network-login.md'))) { throw 'Missing release login guide' }
    $licenseHash = (Get-FileHash -LiteralPath "$PSScriptRoot/../LICENSE").Hash
    if ((Get-FileHash -LiteralPath (Join-Path $Root 'LICENSE')).Hash -ne $licenseHash) { throw 'Incorrect release license' }
    $parser = 'app/vendor/windows/puma/puma_http11.so'
    $hash = (Get-FileHash -LiteralPath (Join-Path "$PSScriptRoot/.." $parser)).Hash
    if ((Get-FileHash -LiteralPath (Join-Path $Root $parser)).Hash -ne $hash) { throw 'Damaged release Puma parser' }
    $meta = Get-Content -Raw -LiteralPath (Join-Path $Root 'app/update-source.json') | ConvertFrom-Json
    if ($meta.ref -ne "v$version") { throw 'Incorrect release identity' }
    Restore-Station $backup
    if (Test-Path -LiteralPath (Join-Path $Root 'LICENSE')) { throw 'License rollback failed' }
    if (Test-Path -LiteralPath (Join-Path $Root 'docs/network-login.md')) { throw 'Guide rollback failed' }
    if ((Get-Content -Raw -LiteralPath (Join-Path $Root 'VERSION')) -ne 'original') { throw 'Rollback failed' }
    if ((Get-Content -Raw -LiteralPath (Join-Path $Root 'config/admin.json')) -ne 'preserved') { throw 'User data changed' }

    $sourceZip = Join-Path $base 'main.zip'
    [IO.Directory]::CreateDirectory((Join-Path $stage 'config')) | Out-Null
    [IO.File]::WriteAllText((Join-Path $stage 'config/admin.json'), 'ignore')
    [IO.Compression.ZipFile]::CreateFromDirectory($stage, $sourceZip, [IO.Compression.CompressionLevel]::Fastest, $true)
    $main = @{ref=('b'*40);digest=(Get-FileHash -LiteralPath $sourceZip).Hash.ToLowerInvariant()}
    $next = Join-Path $base 'new station'
    Expand-StationUpdate $sourceZip $main $next
    if (!(Test-Path -LiteralPath (Join-Path $next 'docs/network-login.md'))) { throw 'Missing main login guide' }
    if ((Get-FileHash -LiteralPath (Join-Path $next 'LICENSE')).Hash -ne $licenseHash) { throw 'Incorrect main license' }
    if ((Get-FileHash -LiteralPath (Join-Path $next $parser)).Hash -ne $hash) { throw 'Damaged main Puma parser' }
    if (Test-Path -LiteralPath (Join-Path $next 'config')) { throw 'Copied files outside the application' }
    $meta = Get-Content -Raw -LiteralPath (Join-Path $next 'app/update-source.json') | ConvertFrom-Json
    if ($meta.ref -ne $main.ref) { throw 'Incorrect main commit' }

    $archive = [IO.Compression.ZipFile]::Open($sourceZip, [IO.Compression.ZipArchiveMode]::Update)
    ($archive.Entries | Where-Object { $_.FullName.Replace('\','/') -ceq 'staged/LICENSE' }).Delete()
    $archive.Dispose()
    $main.digest = (Get-FileHash -LiteralPath $sourceZip).Hash.ToLowerInvariant()
    Assert-Rejected $sourceZip $main 'Missing LICENSE'
    $archive = [IO.Compression.ZipFile]::Open($sourceZip, [IO.Compression.ZipArchiveMode]::Update)
    ($archive.Entries | Where-Object { $_.FullName.Replace('\','/') -ceq 'staged/VERSION' }).Delete()
    $archive.Dispose()
    $main.digest = (Get-FileHash -LiteralPath $sourceZip).Hash.ToLowerInvariant()
    Assert-Rejected $sourceZip $main 'Missing VERSION'
    $archive = [IO.Compression.ZipFile]::Open($sourceZip, [IO.Compression.ZipArchiveMode]::Update)
    $archive.CreateEntry('staged/app/../../config/unsafe.txt') | Out-Null
    $archive.Dispose()
    $main.digest = (Get-FileHash -LiteralPath $sourceZip).Hash.ToLowerInvariant()
    Assert-Rejected $sourceZip $main 'Unsafe update path'
    Write-Output 'Release ZIP, main ZIP, verification, application-only swap and rollback OK'
} finally {
    Remove-Item -Recurse -Force -LiteralPath $base
}
