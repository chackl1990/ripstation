$ErrorActionPreference = 'Stop'
$WarningPreference = 'SilentlyContinue'
$ProgressPreference = 'SilentlyContinue'
Set-StrictMode -Version Latest
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)

function Get-NetworkComputers {
    # Ask Explorer for its Network view. Do not probe a range of addresses.
    $shell = New-Object -ComObject Shell.Application
    $network = $shell.NameSpace(18)
    $names = @()
    if ($network) {
        $names = @($network.Items() | ForEach-Object {
            if ($_.Path -match '^\\\\([^\\]+)\\?$') { $Matches[1] }
        } | Sort-Object -Unique)
    }
    return @{hosts=$names}
}

function Get-ImageLetter($Image) {
    $volumes = @($Image | Get-Volume | Where-Object { $_.DriveLetter -match '^[A-Za-z]$' })
    if ($volumes.Count -eq 1) { return ([string]$volumes[0].DriveLetter).ToUpperInvariant() }
}

function Mount-StationImage($Path) {
    $file = Get-Item -LiteralPath $Path -Force
    if ($file -isnot [IO.FileInfo] -or $file.Extension -ine '.iso' -or !$file.Length) {
        throw 'Choose a readable, non-empty ISO file.'
    }
    $image = Get-DiskImage -ImagePath $file.FullName -StorageType ISO
    $created = !$image.Attached
    if ($created) {
        $image = Mount-DiskImage -ImagePath $file.FullName -StorageType ISO -Access ReadOnly -PassThru
    }
    try {
        # The volume and its letter can appear after Mount-DiskImage returns.
        for ($i=0; $i -lt 30; $i++) {
            $letter = $null
            try {
                $image = Get-DiskImage -ImagePath $file.FullName -StorageType ISO
                if ($image.Attached) { $letter = Get-ImageLetter $image }
            } catch { $letter = $null }
            if ($letter) {
                return @{path=$image.ImagePath;letter=$letter;created=$created}
            }
            Start-Sleep -Milliseconds 400
        }
        throw 'Windows did not assign a drive letter to the ISO.'
    } catch {
        if ($created) { $null = Dismount-DiskImage -ImagePath $file.FullName -StorageType ISO -ErrorAction SilentlyContinue }
        throw
    }
}

function Get-StationImage($Request) {
    # Query the virtual CD device again at confirmation time. A letter can
    # already have been reassigned to another image or a physical drive.
    if ($Request.device -notmatch '^\\\\\.\\CDROM[0-9]+$' -or $Request.letter -cnotmatch '^[A-Z]$') {
        throw 'Invalid optical drive.'
    }
    if ($Request.action -eq 'eject') {
        # Resolve the confirmed file, then match it back to its current
        # volume. A drive letter alone is not sufficient for dismounting.
        $image = Get-DiskImage -ImagePath $Request.path -StorageType ISO
    } else {
        $image = Get-DiskImage -DevicePath $Request.device
    }
    if (!$image.Attached -or $image.ImagePath -notmatch '\.iso$' -or (Get-ImageLetter $image) -ne $Request.letter) {
        throw 'The mounted ISO changed. Refresh the dashboard.'
    }
    return $image
}

try {
    $request = $env:RIPSTATION_IMAGE | ConvertFrom-Json
    $result = switch ($request.action) {
        'discover' { Get-NetworkComputers }
        'mount' { Mount-StationImage $request.path }
        'inspect' {
            $image = Get-StationImage $request
            @{path=$image.ImagePath;letter=$request.letter}
        }
        'eject' {
            $image = Get-StationImage $request
            if ($image.ImagePath -ine $request.path) { throw 'A different ISO is now mounted. Refresh the dashboard.' }
            # Storage can return a disk object as well as performing the
            # dismount. Only the confirmation below belongs in the JSON reply.
            $null = Dismount-DiskImage -ImagePath $image.ImagePath -StorageType ISO -ErrorAction Stop
            for ($i=0; $i -lt 30; $i++) {
                $current = Get-DiskImage -ImagePath $image.ImagePath -StorageType ISO
                if (!$current.Attached) { break }
                Start-Sleep -Milliseconds 200
            }
            if ($current.Attached) { throw 'Windows has not released the ISO yet.' }
            @{ok=$true}
        }
        default { throw 'Unknown ISO operation.' }
    }
    [Console]::WriteLine(($result | ConvertTo-Json -Compress -Depth 4))
} catch {
    $cause = $_.Exception.GetBaseException()
    [Console]::WriteLine((@{error=$cause.Message;code=($cause.HResult -band 65535)} | ConvertTo-Json -Compress))
    exit 1
}
