function Move-StationItem($Source, $Target) {
    if ([IO.Directory]::Exists($Source)) { [IO.Directory]::Move($Source, $Target) }
    else {
        [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Target)) | Out-Null
        [IO.File]::Move($Source, $Target)
    }
}

function Restore-Station($Backup) {
    foreach ($name in $Backup.Moved) {
        Move-StationItem (Join-Path $Root $name) (Join-Path $Backup.Stage $name)
    }
    foreach ($name in $Backup.Saved) {
        Move-StationItem (Join-Path $Backup.Dir $name) (Join-Path $Root $name)
    }
}

# Move only application files. A failed swap is rolled back in reverse phases.
function Switch-Station($Stage, $Names, $Category) {
    $old = Join-Path (Join-Path $Root '.releases') "$Category-old"
    if (Test-Path -LiteralPath $old) { Move-StationItem $old (Join-Path $Stage 'previous') }
    [IO.Directory]::CreateDirectory($old) | Out-Null
    $backup = @{ Dir=$old; Stage=$Stage; Saved=@(); Moved=@() }
    try {
        foreach ($name in $Names) {
            $current = Join-Path $Root $name
            if (Test-Path -LiteralPath $current) {
                Move-StationItem $current (Join-Path $old $name)
                $backup.Saved += $name
            }
            Move-StationItem (Join-Path $Stage $name) $current
            $backup.Moved += $name
        }
        return $backup
    } catch {
        Restore-Station $backup
        throw
    }
}
