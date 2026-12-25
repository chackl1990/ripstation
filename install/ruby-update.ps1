param(
    [ValidatePattern('^[0-9a-f]{32}$')][string]$Id,
    [ValidatePattern('^\d+\.\d+\.\d+-\d+$')][string]$Build,
    [ValidatePattern('^[0-9a-f]{64}$')][string]$Digest
)
. "$PSScriptRoot\common.ps1"
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
try {
    $current = Get-StationRubyVersion "$Root\runtime\bin\ruby.exe"
    $package = Get-RubyRelease
    $newer = Test-RubyNewer $package.version $current
    if (!$Id) {
        @{installed=$current;version=$package.version;digest=$package.sha256;newer=$newer} | ConvertTo-Json -Compress
        exit 0
    }
    if (!$newer -or $package.version -cne $Build -or $package.sha256 -cne $Digest) {
        throw 'RubyInstaller release changed. Check for updates again.'
    }
    $stage = Join-Path $TempRoot "ruby-$Id"
    if (Test-Path -LiteralPath $stage) { throw 'Runtime staging folder already exists' }
    [IO.Directory]::CreateDirectory($stage) | Out-Null
    $packages = Get-Content -Raw -LiteralPath "$Root\install\packages.json" | ConvertFrom-Json
    Install-RubyRuntime $stage $package $packages
} catch {
    Write-Output "Ruby update failed. $($_.Exception.Message)"
    exit 1
}
