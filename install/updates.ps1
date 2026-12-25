# Only files belonging to the application can be swapped. GitHub source
# archives contain an extra top-level folder and development files.
$StationItems = @('app','wwwroot','install','VERSION','start.bat','stop.bat','README.md','LICENSE')
$StationGuide = 'docs/network-login.md'

function Expand-StationUpdate($Zip, $Request, $Stage) {
    $main = $Request.ref -cmatch '\A[0-9a-f]{40}\z'
    if (!$main -and $Request.ref -cnotmatch '\Av\d+\.\d+\.\d+(?:-[0-9A-Za-z]+(?:[.-][0-9A-Za-z]+)*)?\z') {
        throw 'Invalid update reference'
    }
    if ($Request.digest -cnotmatch '\A[0-9a-f]{64}\z') { throw 'Missing update SHA-256' }
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $stream = [IO.File]::OpenRead($Zip)
    try {
        # Verify the same locked file handle that the extractor will read.
        if ((Get-FileHash -Algorithm SHA256 -InputStream $stream).Hash -ne $Request.digest) {
            throw 'Update ZIP failed SHA-256 verification'
        }
        $stream.Position = 0
        $archive = [IO.Compression.ZipArchive]::new($stream, [IO.Compression.ZipArchiveMode]::Read)
        try {
            $total = 0
            $prefix = $null
            foreach ($entry in $archive.Entries) {
                $path = $entry.FullName.Replace('\','/')
                if ($main) {
                    if ($path -cnotmatch '^([^/]+)/(.+)?$') { throw 'Invalid main ZIP layout' }
                    if (!$prefix) { $prefix = $Matches[1] }
                    if ($Matches[1] -cne $prefix) { throw 'Unexpected folder in main ZIP' }
                    $path = $path.Substring($prefix.Length + 1)
                }
                if (!$path -or $path.EndsWith('/')) { continue }
                $parts = $path.Split('/')
                if ($parts[0] -cnotin $StationItems -and $path -cne $StationGuide) { continue }
                foreach ($part in $parts) {
                    if (!$part -or $part -match '[\x00-\x1f<>:"|?*]|[. ]$|^(con|prn|aux|nul|com\d|lpt\d)(\.|$)') {
                        throw 'Unsafe update path'
                    }
                }
                $total += $entry.Length
                if ($total -gt 256MB) { throw 'Update contents too large' }
                $dest = Join-Path $Stage $path
                [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($dest)) | Out-Null
                [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $dest, $false)
            }
        } finally { $archive.Dispose() }
    } finally { $stream.Dispose() }
    foreach ($name in @('app/ripstation.rb','install/launch.ps1','wwwroot/index.html','VERSION','start.bat','stop.bat','README.md','LICENSE')) {
        if (![IO.File]::Exists((Join-Path $Stage $name))) { throw "Missing $name in update ZIP" }
    }
    $version = [IO.File]::ReadAllText((Join-Path $Stage 'VERSION')).Trim()
    if ($version -cnotmatch '\A\d+\.\d+\.\d+(?:-[0-9A-Za-z]+(?:[.-][0-9A-Za-z]+)*)?\z' -or
        (!$main -and "v$version" -cne $Request.ref)) { throw 'Release version mismatch' }
    $meta = @{ref=$Request.ref;version=$version} | ConvertTo-Json -Compress
    [IO.File]::WriteAllText((Join-Path $Stage 'app/update-source.json'), $meta)
}

function Install-StationUpdate($Request) {
    $stage = New-Stage
    try {
        Expand-StationUpdate "$TempRoot\update.zip" $Request $stage
        & "$Root\runtime\bin\ruby.exe" -c "$stage\app\ripstation.rb" | Out-Host
        if ($LASTEXITCODE -ne 0) { throw 'Ruby validation failed' }
    } catch {
        Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
        throw
    }
    return Switch-StationApp $stage
}

function Switch-StationApp($Stage) {
    # Older releases omit the guide. Never replace the user's entire docs folder.
    $items = $StationItems
    if ([IO.File]::Exists((Join-Path $Stage $StationGuide))) { $items += $StationGuide }
    return Switch-Station $Stage $items 'app'
}

function Install-StationRubyUpdate($Request) {
    if ($Request.ruby_id -cnotmatch '\A[0-9a-f]{32}\z' -or
        $Request.ref -cnotmatch '\ARuby (\d+\.\d+\.\d+-\d+)\z') { throw 'Invalid Ruby update request' }
    $build = $Matches[1]
    $stage = Join-Path $TempRoot "ruby-$($Request.ruby_id)"
    $ruby = "$stage\runtime\bin\ruby.exe"
    $installed = Get-StationRubyVersion "$Root\runtime\bin\ruby.exe"
    if (!(Test-RubyNewer $build $installed) -or (Get-StationRubyVersion $ruby) -cne $build) {
        throw 'Ruby version changed before restart. Check for updates again.'
    }
    & $ruby "$Root\install\check.rb" $stage 'ruby-only' | Out-Host
    if ($LASTEXITCODE -ne 0) { throw 'Staged Ruby failed validation' }
    return Switch-Station $stage @('runtime') 'ruby'
}

function Write-UpdateResult([bool]$Ok, [string]$Message) {
    Write-StationEvent $Message
    $result = "$TempRoot\update-result.json"
    try {
        $json = @{ok=$Ok;message=$Message} | ConvertTo-Json -Compress
        [IO.File]::WriteAllText("$result.new", $json)
        [IO.File]::Delete($result)
        [IO.File]::Move("$result.new", $result)
    } catch { Write-StationEvent "Could not save update result: $_" }
}
