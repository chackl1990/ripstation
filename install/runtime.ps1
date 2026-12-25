# Shared by install.bat, update.bat and the Windows dashboard helper.
function Get-StationRubyVersion($Ruby) {
    if (!(Test-Path -LiteralPath $Ruby -PathType Leaf)) { return }
    $version = & $Ruby -rruby_installer/runtime/package_version -e 'print RubyInstaller::Runtime::PACKAGE_VERSION'
    if ($LASTEXITCODE -ne 0 -or $version -cnotmatch '^\d+\.\d+\.\d+-\d+$') {
        throw 'Cannot determine the installed RubyInstaller build.'
    }
    return $version
}

function Test-RubyNewer($Version, $Installed) {
    return !$Installed -or [version]$Version.Replace('-', '.') -gt [version]$Installed.Replace('-', '.')
}

function Get-RubyRelease {
    $api = 'https://api.github.com/repos/oneclick/rubyinstaller2/releases/latest'
    $release = Invoke-RestMethod -Uri $api -UserAgent 'RipStation' -TimeoutSec 25 -UseBasicParsing
    if ($release.draft -ne $false -or $release.prerelease -ne $false -or
        $release.tag_name -cnotmatch '^RubyInstaller-(\d+\.\d+\.\d+-\d+)$') {
        throw 'Invalid stable RubyInstaller release.'
    }
    $build = $Matches[1]
    # The bundled HTTP parser links to the RubyInstaller 4.0 UCRT DLL.
    # Do not offer a runtime that would leave the dashboard unable to start.
    if ($build -cnotmatch '^4\.0\.') {
        throw 'This Ruby release needs a new Windows Puma build. Update RipStation first.'
    }
    $file = "rubyinstaller-$build-x64.7z"
    $asset = @($release.assets | Where-Object { $_.name -ceq $file })
    $url = "https://github.com/oneclick/rubyinstaller2/releases/download/RubyInstaller-$build/$file"
    if ($asset.Count -ne 1 -or $asset[0].browser_download_url -cne $url -or
        $asset[0].digest -cnotmatch '^sha256:([a-f0-9]{64})$') {
        throw 'No verified RubyInstaller x64 archive in the latest stable release.'
    }
    return @{version=$build;url=$url;sha256=$Matches[1]}
}

function Get-InstallerRuby($Packages) {
    try { return Get-RubyRelease }
    catch {
        Write-Warning "RubyInstaller check failed. Using the pinned installer package. $_"
        if ($Packages.ruby.url -cnotmatch '/rubyinstaller-(\d+\.\d+\.\d+-\d+)-x64\.7z$') {
            throw 'Invalid Ruby package in installer manifest.'
        }
        return @{version=$Matches[1];url=$Packages.ruby.url;sha256=$Packages.ruby.sha256}
    }
}

function Install-RubyRuntime($Stage, $Package, $Packages) {
    $current = "$Root\runtime\bin\ruby.exe"
    $installed = Get-StationRubyVersion $current
    if (Test-RubyNewer $Package.version $installed) {
        Write-Host "Preparing RubyInstaller $($Package.version) x64"
        Install-ArchiveTool $Stage 'ruby' $Package
        $expected = $Package.version
    } else {
        & $current "$Root\install\check.rb" $Stage 'ruby-only'
        if ($LASTEXITCODE -eq 0) {
            Write-Host "RubyInstaller $installed is already current. Keeping the installed runtime."
            return
        }
        # Repair gems in a copy. Never replace a newer Ruby with an older one.
        Write-Host "Checking dependencies of RubyInstaller $installed"
        Copy-Item -Recurse -LiteralPath "$Root\runtime" -Destination "$Stage\runtime"
        $expected = $installed
    }
    $ruby = "$Stage\runtime\bin\ruby.exe"
    if ((Get-StationRubyVersion $ruby) -cne $expected) { throw 'Unexpected staged Ruby version' }
    $gemDir = & $ruby -rrubygems -e 'print Gem.default_dir'
    if ($LASTEXITCODE -ne 0 -or !$gemDir) { throw 'RubyGems directory unavailable' }
    # Puma and nio4r ship with the application, including app-only updates.
    Install-ArchiveTool $Stage 'ffi' $Packages.ffi
    $file = Join-Path $Stage ([IO.Path]::GetFileName($Packages.ffi.url))
    & $ruby "$Stage\runtime\bin\gem" install --local --no-document --install-dir $gemDir $file
    if ($LASTEXITCODE -ne 0) { throw 'Gem install failed: ffi' }
    & $ruby "$Root\install\check.rb" $Stage 'ruby-only'
    if ($LASTEXITCODE -ne 0) { throw 'Ruby or Windows bindings failed validation' }
}
