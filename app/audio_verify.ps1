# CUETools 2.2.6. Read the actual WAV from disk, including after repair.
# Run in a separate process so each drive has independent library state.
param([string]$Libraries, [string]$Wave, [string]$Layout, [long]$Offset,
      [long]$Bytes, [string]$Repaired, [switch]$Repair)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
foreach ($lib in 'Codecs','CDImage','Parity','AccurateRip','CTDB.Types','CTDB') {
    [void][Reflection.Assembly]::LoadFrom([IO.Path]::Combine($Libraries, "CUETools.$lib.dll"))
}

function Read-AudioData($Path, $Start, $Length, $Consumer, $OutputStream) {
    $stream = [IO.File]::OpenRead($Path)
    try {
        $stream.Position = $Start
        $data = [byte[]]::new(2352 * 128)
        $buffer = [CUETools.Codecs.AudioBuffer]::new([CUETools.Codecs.AudioPCMConfig]::RedBook, $data.Length / 4)
        $remaining = $Length
        $last = -1
        while ($remaining -gt 0) {
            $count = [int][Math]::Min([long]$data.Length, [long]$remaining)
            $used = 0
            while ($used -lt $count) {
                $n = $stream.Read($data, $used, $count - $used)
                if (!$n) { throw 'Incomplete WAV data' }
                $used += $n
            }
            $buffer.Prepare($data, $count / 4)
            $Consumer.Write($buffer)
            if ($OutputStream) { $OutputStream.Write($buffer.Bytes, 0, $count) }
            $remaining -= $count
            $percent = [int](100 * ($Length - $remaining) / $Length)
            if ($percent -ne $last) {
                [Console]::WriteLine("PCM $percent")
                $last = $percent
            }
        }
        $Consumer.Close()
    } finally { $stream.Dispose() }
}

function Write-RepairedWave($Source, $Target, $Start, $Length, $Fix) {
    # Keep the original intact until a fresh CUETools read verifies the copy.
    [IO.File]::Copy($Source, $Target, $false)
    $dest = [IO.File]::OpenWrite($Target)
    try {
        $dest.Position = $Start
        Read-AudioData $Source $Start $Length $Fix $dest
    } finally { $dest.Dispose() }
}

function Get-AccurateRipResult($Verifier) {
    if ($Verifier.ARStatus) {
        if ($Verifier.ARStatus -eq 'disk not present in database') { return 'Not found' }
        return 'Unavailable'
    }
    for ($i = 0; $i -lt $Verifier.TOC.AudioTracks; $i++) {
        if ($Verifier.Confidence($i) -eq 0) { return 'No match' }
    }
    return 'Verified'
}

function Test-AudioWave($Toc, $Path, $Start, $Length, $Target, $AllowRepair) {
    if ($Toc.AudioLength * 2352 -ne $Length -or $Toc.AudioTracks -lt 1) { throw 'CD layout and WAV length differ' }
    $ar = [CUETools.AccurateRip.AccurateRipVerify]::new($Toc, [Net.WebRequest]::GetSystemWebProxy())
    $db = [CUETools.CTDB.CUEToolsDB]::new($Toc, $null)
    $db.Init($ar)
    $id = [CUETools.AccurateRip.AccurateRipVerify]::CalculateAccurateRipId($Toc)
    try { $ar.ContactAccurateRip($id) } catch { $ar.ExceptionStatus = 'UnknownError' }
    [Console]::WriteLine('Checking CTDB')
    $ct = 'Unavailable'
    try {
        # PowerShell coerces $null to "" for .NET string arguments. The
        # library chooses its default server only for an actual null string.
        $empty = [System.Management.Automation.Language.NullString]::Value
        $db.ContactDB($empty, 'RipStation / CUETools 2.2.6', $empty, $true, $false, [CUETools.CTDB.CTDBMetadataSearch]::None)
        if ($db.DBStatus -eq 'disk not present in database') { $ct = 'Not found' }
    } catch { $ct = 'Unavailable' }
    Read-AudioData $Path $Start $Length $ar $null
    $result = @{ ar = (Get-AccurateRipResult $ar); ctdb = $ct; repaired = $false; samples = 0 }
    if ($db.DBStatus) { return $result }
    try { $db.DoVerify() } catch { return $result }
    if ($db.Confidence -gt 0) {
        $result.ctdb = 'Verified'
        return $result
    }
    $result.ctdb = 'No match'
    if (!$AllowRepair) { return $result }
    $candidates = @($db.Entries | Where-Object {
        $_.hasErrors -and $_.canRecover -and $_.conf -gt 0 -and $_.toc.ToString() -eq $Toc.ToString()
    } | Sort-Object conf -Descending)
    if (!$candidates.Count) { return $result }
    if (@($candidates | Select-Object -ExpandProperty crc -Unique).Count -ne 1) {
        $result.ctdb = 'Ambiguous repair'
        return $result
    }
    return Restore-AudioWave $ar $db $candidates[0] $Path $Target $Start $Length $result
}

function Restore-AudioWave($Ar, $Db, $Entry, $Path, $Target, $Start, $Length, $Result) {
    [Console]::WriteLine('Repairing WAV')
    Write-RepairedWave $Path $Target $Start $Length $entry.repair
    [Console]::WriteLine('Checking repaired WAV')
    $check = [CUETools.AccurateRip.AccurateRipVerify]::new($ar.TOC, $null)
    $check.AccDisks.AddRange($ar.AccDisks)
    $check.ExceptionStatus = $ar.ExceptionStatus
    $check.ResponseStatus = $ar.ResponseStatus
    $db.Init($check)
    Read-AudioData $Target $Start $Length $check $null
    $shift = 0
    $errorsFound = $true
    $matched = $db.Verify.FindOffset($entry.syndrome, $entry.crc, [ref]$shift, [ref]$errorsFound)
    if (!$matched -or $errorsFound) {
        $result.ctdb = 'Repair failed verification'
        return $result
    }
    $result.repaired = $true
    $result.samples = $entry.repair.CorrectableErrors
    $result.before_ar = $result.ar
    $result.ar = Get-AccurateRipResult $check
    $result.ctdb = 'Verified'
    return $result
}

# Tests dot-source these functions and exercise the real libraries offline.
if ($MyInvocation.InvocationName -ne '.') {
    # Prefix mixed-mode layouts so a leading data track is never parsed as a switch.
    $toc = [CUETools.CDImage.CDImageLayout]::FromString(($Layout -replace '^toc:', ''))
    $result = Test-AudioWave $toc $Wave $Offset $Bytes $Repaired $Repair.IsPresent
    [Console]::WriteLine('RESULT ' + ($result | ConvertTo-Json -Compress))
}
