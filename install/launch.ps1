. "$PSScriptRoot\common.ps1"
. "$PSScriptRoot\updates.ps1"
$env:RIPSTATION_LAUNCHED = '1'
$env:RIPSTATION_RUBY_UPDATES = '1'
[IO.Directory]::CreateDirectory("$Root\logs") | Out-Null
[IO.Directory]::CreateDirectory($TempRoot) | Out-Null
$log = "$Root\logs\launcher.log"

function Write-StationEvent($Message) {
    Add-Content -LiteralPath $log -Value "$(Get-Date -Format o) $Message" -Encoding UTF8
}

$backup = $null
$env:RIPSTATION_UPDATE_RESUME = $null
while ($true) {
    $process = $null
    try {
        $process = Start-Process -FilePath "$Root\runtime\bin\ruby.exe" -ArgumentList 'app\ripstation.rb' -WorkingDirectory $Root -WindowStyle Hidden -PassThru
        $nativeHandle = $process.Handle
        if ($backup) {
            $ready = $false
            for ($i=0; $i -lt 30; $i++) {
                Start-Sleep -Milliseconds 500
                if ($process.HasExited) { break }
                if (Test-Ready) { $ready=$true; break }
            }
            if (!$ready) { throw 'The dashboard did not start' }
        }
    } catch {
        if (!$backup) { throw }
        $failure = $_
        if ($process -and !$process.HasExited) { $process.Kill(); $process.WaitForExit() }
        Restore-Station $backup
        Write-UpdateResult $false "Update to $($request.ref) failed. Previous installation restored. $failure"
        $backup = $null
        continue
    }
    $env:RIPSTATION_UPDATE_RESUME = $null
    if ($backup) {
        Write-UpdateResult $true "Installed $($request.ref). Dashboard started successfully."
        Remove-Item -LiteralPath $backup.Stage -Recurse -Force -ErrorAction Continue
        $backup = $null
    }
    $process.WaitForExit()
    $code = $process.ExitCode
    if ($code -eq 20) { continue }
    if ($code -ne 21) { exit $code }
    try {
        $request = Get-Content -Raw -Encoding UTF8 -LiteralPath "$TempRoot\release.json" | ConvertFrom-Json
        $env:RIPSTATION_UPDATE_RESUME = $request.resume | ConvertTo-Json -Compress -Depth 3
        Write-StationEvent "Installing $($request.ref)"
        if ($request.PSObject.Properties['ruby_id']) {
            $backup = Install-StationRubyUpdate $request
        } else {
            $backup = Install-StationUpdate $request
        }
    } catch {
        Write-UpdateResult $false "Update failed. $_"
    } finally {
        Remove-Item -LiteralPath "$TempRoot\release.json","$TempRoot\update.zip" -Force -ErrorAction SilentlyContinue
    }
}
