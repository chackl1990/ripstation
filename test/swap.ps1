$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. "$PSScriptRoot/../install/files.ps1"
$Root = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
$stage = Join-Path $Root 'next version'
try {
    foreach ($base in @($Root, $stage)) {
        [IO.Directory]::CreateDirectory((Join-Path $base 'app')) | Out-Null
        [IO.File]::WriteAllText((Join-Path $base 'VERSION'),$base)
    }
    $version = Join-Path $Root 'VERSION'
    $config = Join-Path $Root 'settings.json'
    [IO.File]::WriteAllText($config,'original')
    $backup = Switch-Station $stage @('app','VERSION') 'app'
    if ([IO.File]::ReadAllText($version) -ne $stage) { throw 'Upgrade failed' }
    Restore-Station $backup
    if ([IO.File]::ReadAllText($version) -ne $Root) { throw 'Rollback failed' }
    $failed = $false
    try { Switch-Station $stage @('app','VERSION','missing') 'app' } catch { $failed = $true }
    if (!$failed -or [IO.File]::ReadAllText($version) -ne $Root -or !(Test-Path (Join-Path $Root 'app'))) {
        throw 'Rollback after partial swap failed'
    }
    if ([IO.File]::ReadAllText($config) -ne 'original') { throw 'User data changed' }
    Write-Output 'Upgrade, explicit rollback, mid-swap rollback and data retention OK'
} finally {
    Remove-Item -Recurse -Force -LiteralPath $Root
}
