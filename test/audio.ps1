param([Parameter(Mandatory=$true)][string]$Libraries)
. "$PSScriptRoot/../app/audio_verify.ps1" -Libraries $Libraries

# Independent local reference, no disc or online account required.
$dir = [IO.Directory]::CreateDirectory((Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString()))).FullName
try {
    $source = Join-Path $dir 'Audio source.wav'
    $target = Join-Path $dir 'Audio repaired.wav'
    $toc = [CUETools.CDImage.CDImageLayout]::FromString('0:900:1800')
    $length = 1800 * 2352
    $pcm = [byte[]]::new($length + 44)
    [Random]::new(340).NextBytes($pcm)
    [IO.File]::WriteAllBytes($source, $pcm)
    $ar = [CUETools.AccurateRip.AccurateRipVerify]::new($toc, $null)
    $db = [CUETools.CTDB.CUEToolsDB]::new($toc, $null)
    $db.Init($ar)
    Read-AudioData $source 44 $length $ar $null
    $reference = $ar.GetSyndrome(8, -1, 0)
    $crc = $db.Verify.CRC
    $disc = [CUETools.AccurateRip.AccDisk]::new()
    for ($i = 0; $i -lt 2; $i++) {
        $track = [CUETools.AccurateRip.AccTrack]::new()
        $track.CRC = $ar.CRC($i)
        $track.count = 2
        $disc.tracks.Add($track)
    }
    $pcm[500000] = $pcm[500000] -bxor 8
    [IO.File]::WriteAllBytes($source, $pcm)
    $bad = [CUETools.AccurateRip.AccurateRipVerify]::new($toc, $null)
    $db.Init($bad)
    Read-AudioData $source 44 $length $bad $null
    $bad.AccDisks.Add($disc)
    $bad.ExceptionStatus = 'Success'
    $before = Get-AccurateRipResult $bad
    if ($before -ne 'No match') { throw 'Incorrect AccurateRip result for damaged audio' }
    $fix = $db.Verify.VerifyParity($reference, $crc, 0)
    if (!$fix.CanRecover -or $fix.CorrectableErrors -ne 1) { throw 'Incorrect CTDB repair plan' }
    $entry = @{ repair = $fix; syndrome = $reference; crc = $crc }
    $result = Restore-AudioWave $bad $db $entry $source $target 44 $length @{ar=$before}
    if (!$result.repaired -or $result.ctdb -ne 'Verified') { throw 'CTDB verification failed' }
    if ($result.before_ar -ne 'No match' -or $result.ar -ne 'Verified') { throw 'AccurateRip verification failed' }
    $pcm[500000] = $pcm[500000] -bxor 8
    if ([Convert]::ToBase64String($pcm) -cne [Convert]::ToBase64String([IO.File]::ReadAllBytes($target))) {
        throw 'Repaired WAV differs'
    }
    if ([IO.File]::ReadAllBytes($source)[500000] -eq $pcm[500000]) { throw 'Original was overwritten' }
    Write-Host 'CUETools offline repair and independent WAV verification OK'
} finally {
    [IO.Directory]::Delete($dir, $true)
}
