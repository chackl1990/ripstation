# Shared by installation, updates and per-tool startup repairs.
function Install-ArchiveTool($Stage, $Key, $Package) {
    $file = Join-Path $Stage ([IO.Path]::GetFileName($Package.url))
    Write-Host "Preparing $Key"
    if ($Key -eq 'mkvmerge') {
        Get-VerifiedFile $Package.url $Package.sha512 $file 'SHA512'
    } else {
        Get-VerifiedFile $Package.url $Package.sha256 $file
    }
    if ($file.EndsWith('.gem')) { return }
    $unpack = Join-Path $Stage $Key
    Expand-Tool $file $unpack
    $contents = @(Get-ChildItem -LiteralPath $unpack -Directory)
    if ($contents.Count -ne 1) { throw "Unexpected archive layout: $Key" }
    $folder = $contents[0].FullName
    if ($Key -eq 'mkvmerge') {
        $banner = & (Join-Path $folder 'mkvmerge.exe') --version
        if ($LASTEXITCODE -ne 0 -or $banner -notmatch '^mkvmerge v104\.0\b') { throw 'MKVToolNix failed validation' }
    }
    $tools = Join-Path $Stage 'tools'
    [IO.Directory]::CreateDirectory($tools) | Out-Null
    switch ($Key) {
        'ruby' { [IO.Directory]::Move($folder, (Join-Path $Stage 'runtime')) }
        'dd' {
            $target = Join-Path $tools 'dd'
            [IO.Directory]::CreateDirectory($target) | Out-Null
            foreach ($name in @('dd.exe','LICENSE','README.md')) {
                Copy-Item -LiteralPath (Join-Path $folder $name) -Destination $target
            }
        }
        default { [IO.Directory]::Move($folder, (Join-Path $tools $Key)) }
    }
}

# Move a verified folder as a unit when possible. For an incomplete folder,
# fill gaps only and leave existing programs and user preferences in place.
function Add-MissingFiles($Source, $Target) {
    if (!(Test-Path -LiteralPath $Target)) {
        [IO.Directory]::Move($Source, $Target)
        return
    }
    foreach ($item in (Get-ChildItem -LiteralPath $Source -Force | Sort-Object { $_.Extension -eq '.exe' })) {
        $path = Join-Path $Target $item.Name
        if ($item.PSIsContainer) {
            Add-MissingFiles $item.FullName $path
        } elseif (!(Test-Path -LiteralPath $path)) {
            [IO.File]::Move($item.FullName, $path)
        } elseif ((Get-Item -LiteralPath $path).Length -eq 0) {
            [IO.File]::Replace($item.FullName, $path, (Join-Path $Source ([IO.Path]::GetRandomFileName())))
        }
    }
}

function Repair-StationTool($Stage, $Key, $Package) {
    $tools = Join-Path $Root 'tools'
    $stagedTools = Join-Path $Stage 'tools'
    [IO.Directory]::CreateDirectory($tools) | Out-Null
    [IO.Directory]::CreateDirectory($stagedTools) | Out-Null
    if ($Key -in @('avisynth','makemkv')) {
        # These installers can require an interactive session or elevation.
        # A server startup only downloads and verifies them.
        $folder = Join-Path $tools 'setup'
        [IO.Directory]::CreateDirectory($folder) | Out-Null
        $name = [IO.Path]::GetFileName($Package.url)
        $setup = Join-Path $folder $name
        if (!(Test-VerifiedFile $setup $Package.sha256)) {
            $file = Join-Path $Stage $name
            Get-VerifiedFile $Package.url $Package.sha256 $file
            Move-Item -LiteralPath $file -Destination $setup -Force
        }
        return
    }
    switch ($Key) {
        'mvc' { Install-MvcSource $Stage $Package }
        'dd' { Install-ArchiveTool $Stage $Key $Package }
        'cue' { Install-ArchiveTool $Stage $Key $Package }
        'ffmpeg' { Install-ArchiveTool $Stage $Key $Package }
        'mkvmerge' { Install-ArchiveTool $Stage $Key $Package }
        default { throw 'Unsupported tool' }
    }
    $required = @{
        dd = @('dd.exe')
        cue = @('CUETools.Ripper.Console.exe')
        ffmpeg = @('bin/ffmpeg.exe','bin/ffprobe.exe')
        mkvmerge = @('mkvmerge.exe')
        mvc = @('libavsmvc.dll')
    }
    $source = Join-Path $stagedTools $Key
    foreach ($name in $required[$Key]) {
        $path = Join-Path $source $name
        if (!(Test-Path -LiteralPath $path -PathType Leaf) -or (Get-Item -LiteralPath $path).Length -eq 0) {
            throw "Missing $name in verified package"
        }
    }
    if ($Key -eq 'ffmpeg' -and $Package.PSObject.Properties['essentials']) {
        # Only migrate exact copies of the old bundled Essentials binaries.
        foreach ($name in @('ffprobe','ffmpeg')) {
            $current = Join-Path $tools "ffmpeg\bin\$name.exe"
            if (Test-VerifiedFile $current $Package.essentials.$name.sha256) {
                [IO.File]::Replace((Join-Path $source "bin\$name.exe"), $current, (Join-Path $Stage "$name.old"))
            }
        }
    }
    Add-MissingFiles $source (Join-Path $tools $Key)
}
