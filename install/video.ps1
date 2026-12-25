# Video tools are optional for ISO and audio users. Keep interactive desktop
# installers out of the web server, the scheduled task and unattended CI.
function Test-VerifiedFile($Path, $Hash) {
    return (Test-Path -LiteralPath $Path -PathType Leaf) -and $Hash -match '^[0-9a-f]{64}$' -and
        (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash -eq $Hash
}

function Install-VideoApp($Stage, $Name, $Package) {
    Write-Host "Preparing $Name"
    $file = Join-Path $Stage ([IO.Path]::GetFileName($Package.url))
    $cached = Join-Path (Join-Path $Root 'tools/setup') ([IO.Path]::GetFileName($file))
    if (Test-VerifiedFile $cached $Package.sha256) {
        Copy-Item -LiteralPath $cached -Destination $file
        if (!(Test-VerifiedFile $file $Package.sha256)) { throw "Invalid cached $Name setup" }
    } else {
        Get-VerifiedFile $Package.url $Package.sha256 $file
    }
    if ($Name -eq 'AviSynth+') {
        $setup = Start-Process -FilePath $file -ArgumentList @('/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART','/SP-') -Wait -PassThru
    } else {
        Write-Host "Complete the $Name setup to use $Name for MKV extraction."
        $setup = Start-Process -FilePath $file -Wait -PassThru
    }
    if ($setup.ExitCode -ne 0) { throw "$Name installer returned $($setup.ExitCode)" }
}

function Install-MvcSource($Stage, $Package) {
    # Keep an incomplete or unverified download outside the tools directory.
    $mvc = Join-Path $Stage 'libavsmvc.dll'
    $installed = Join-Path $Root 'tools/mvc/libavsmvc.dll'
    if (Test-VerifiedFile $installed $Package.sha256) {
        Copy-Item -LiteralPath $installed -Destination $mvc
        if (!(Test-VerifiedFile $mvc $Package.sha256)) { throw 'Invalid cached MVCSource plug-in' }
    } else {
        Get-VerifiedFile $Package.url $Package.sha256 $mvc
    }
    $folder = Join-Path $Stage 'tools\mvc'
    [IO.Directory]::CreateDirectory($folder) | Out-Null
    Move-Item -LiteralPath $mvc -Destination $folder
}

function Install-VideoTools($Stage) {
    $packages = Get-Content -Raw -LiteralPath "$Root\install\packages.json" | ConvertFrom-Json
    try {
        Install-ArchiveTool $Stage 'mkvmerge' $packages.mkvmerge
    } catch {
        if (Test-Path -LiteralPath "$Root\tools\mkvmerge\mkvmerge.exe" -PathType Leaf) {
            throw "Keeping existing installation. MKVToolNix update failed. $_"
        }
        Write-Warning "Dual-layer Dolby Vision unavailable. MKVToolNix installation failed. $_"
    }
    try {
        Install-MvcSource $Stage $packages.mvc
    } catch {
        if (Test-Path -LiteralPath "$Root\tools\mvc\libavsmvc.dll" -PathType Leaf) {
            throw "Keeping existing installation. MVCSource update failed. $_"
        }
        Write-Warning "Automatic 3D encoding and test mode unavailable. MVCSource download failed. $_"
    }
    if ((Test-Path -LiteralPath "$Stage\tools\mvc\libavsmvc.dll") -and
        !(Test-Path -LiteralPath "$env:SystemRoot\System32\avisynth.dll")) {
        try { Install-VideoApp $Stage 'AviSynth+' $packages.avisynth }
        catch { Write-Warning "3D encoding requires AviSynth+. $_" }
    }
    $found = @(@([Environment]::GetFolderPath('ProgramFilesX86'), [Environment]::GetFolderPath('ProgramFiles')) |
        Where-Object { $_ -and ((Test-Path -LiteralPath "$_\MakeMKV\makemkvcon64.exe") -or
                               (Test-Path -LiteralPath "$_\MakeMKV\makemkvcon.exe")) })
    if (!$found.Count) {
        try { Install-VideoApp $Stage 'MakeMKV' $packages.makemkv }
        catch { Write-Warning "MakeMKV unavailable. FFmpeg extraction remains available for supported sources. $_" }
    }
}
