param([Parameter(Mandatory=$true)][ValidateSet('install','update','remove','start','stop')][string]$Mode)
. "$PSScriptRoot\common.ps1"
. "$PSScriptRoot\video.ps1"
$task = Get-StationTask
if ($Mode -eq 'start') { Start-Station; exit 0 }
if ($Mode -eq 'stop') { Stop-Station; exit 0 }
if ($Mode -eq 'remove') {
    Write-Host '1. Unregister the logon task only'
    Write-Host '2. Also remove the local runtime and tools'
    Write-Host '3. Also remove local settings, TMDB token, recovery copy, history and logs'
    Write-Host 'Other input cancels. Application files and NAS data are kept.'
    $choice = Read-Host 'Choice'
    if ($choice -notin @('1','2','3')) { exit 0 }
    if ($choice -eq '3' -and (Read-Host 'Type DELETE to confirm local data removal') -cne 'DELETE') { exit 0 }
    Stop-Station
    if ($task) { Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false }
    $items = @()
    if ($choice -ne '1') { $items += @('runtime','tools','.releases','tmp') }
    if ($choice -eq '3') { $items += @('config','logs','data','demo','backups\before-import.json') }
    foreach ($item in $items) {
        if (Test-Path -LiteralPath "$Root\$item") { Remove-Item -LiteralPath "$Root\$item" -Recurse -Force }
    }
    Write-Host 'You can now remove the remaining application files.'
    exit 0
}
if ($Mode -eq 'update' -and !$task) { throw 'Run install.bat first.' }
if ($Root.StartsWith('\\')) { throw 'Extract RipStation to a local folder first.' }
$stage = New-Stage
$wasRunning = $task -and $task.State -eq 'Running'
Get-Runtime $stage
Install-VideoTools $stage
Stop-Station
$backup = $null
try {
    $items = @('tools')
    if (Test-Path -LiteralPath "$stage\runtime") { $items += 'runtime' }
    $backup = Switch-Station $stage $items 'runtime'
    if ($Mode -eq 'install') {
        $user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
        $act = New-ScheduledTaskAction -Execute $Shell -WorkingDirectory $Root -Argument ('-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy RemoteSigned -File "' + $Launcher + '"')
        $trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
        $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
        $options = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
        Register-ScheduledTask -TaskName $TaskName -Action $act -Trigger $trigger -Settings $options -Principal $principal -Force | Out-Null
    }
    if ($Mode -eq 'install' -or $wasRunning) { Start-Station }
} catch {
    $failure = $_
    if ($backup) {
        $now = Get-StationTask
        if ($now -and $now.State -eq 'Running') { Stop-Station }
        if (!$task -and $now) { Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false }
        Restore-Station $backup
    }
    if ($wasRunning) { Start-Station }
    throw $failure
}
Remove-Item -LiteralPath $stage -Recurse -Force
if ($Mode -eq 'install') { Start-Process (Get-StationUrl) }
