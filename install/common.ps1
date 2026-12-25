$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$Root = Split-Path -Parent $PSScriptRoot
$TaskName = 'RipStation-' + [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$TempRoot = Join-Path $Root 'tmp'
$Launcher = Join-Path $Root 'install\launch.ps1'
$Shell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$env:GEM_HOME = $null
$env:GEM_PATH = $null
$env:RUBYLIB = $null
$env:RUBYOPT = $null

function New-Stage {
    $dir = Join-Path $TempRoot ([guid]::NewGuid().ToString('N'))
    [IO.Directory]::CreateDirectory($dir) | Out-Null
    return $dir
}

function Get-VerifiedFile($Url, $Hash, $Dest, [ValidateSet('SHA256','SHA512')]$Algorithm='SHA256') {
    $bits = $Algorithm.Substring(3)
    if (!$Hash -or $Hash -notmatch '^[0-9a-f]+$' -or $Hash.Length -ne ([int]$bits / 4)) { throw "Missing SHA-$bits" }
    $curl = Join-Path $env:SystemRoot 'System32\curl.exe'
    & $curl --proto '=https' --proto-redir '=https' --location --fail --retry 2 --connect-timeout 20 --max-time 1200 --output $Dest $Url
    if ($LASTEXITCODE -ne 0) { throw "Download failed: $Url" }
    if ((Get-FileHash -LiteralPath $Dest -Algorithm $Algorithm).Hash -ne $Hash) { throw "SHA-$bits mismatch: $Url" }
}

function Expand-Tool($Archive, $Dir) {
    [IO.Directory]::CreateDirectory($Dir) | Out-Null
    & "$env:SystemRoot\System32\tar.exe" -xf $Archive -C $Dir
    if ($LASTEXITCODE -ne 0) { throw "Cannot extract $Archive" }
}

. "$PSScriptRoot\tools.ps1"
. "$PSScriptRoot\runtime.ps1"

function Get-Runtime($Stage) {
    $packages = Get-Content -Raw -LiteralPath "$Root\install\packages.json" | ConvertFrom-Json
    $tools = "$Stage\tools"
    Install-RubyRuntime $Stage (Get-InstallerRuby $packages) $packages
    foreach ($key in @('dd','cue','ffmpeg')) {
        Install-ArchiveTool $Stage $key $packages.$key
    }
    $ruby = "$Stage\runtime\bin\ruby.exe"
    if (!(Test-Path -LiteralPath $ruby)) { $ruby = "$Root\runtime\bin\ruby.exe" }
    & $ruby "$Root\install\check.rb" $Stage
    if ($LASTEXITCODE -ne 0) { throw 'Ruby or Windows bindings failed validation' }
    & "$tools\dd\dd.exe" --version
    if ($LASTEXITCODE -ne 0) { throw 'dd failed validation' }
    & "$tools\ffmpeg\bin\ffmpeg.exe" -version
    if ($LASTEXITCODE -ne 0) { throw 'FFmpeg failed validation' }
    & "$tools\ffmpeg\bin\ffprobe.exe" -version
    if ($LASTEXITCODE -ne 0) { throw 'FFprobe failed validation' }
    foreach ($tool in @('ffmpeg','ffprobe')) {
        $exe = "$tools\ffmpeg\bin\$tool.exe"
        $demuxers = & $exe -hide_banner -demuxers
        $protocols = & $exe -hide_banner -protocols
        if (!($demuxers -match '\bdvdvideo\b') -or !($protocols -match '^\s*bluray\s*$')) {
            throw "$tool needs DVD-Video and Blu-ray input support"
        }
    }
    if (!(Test-Path -LiteralPath "$tools\cue\CUETools.Ripper.Console.exe")) { throw 'CUETools missing' }
}

. "$PSScriptRoot\files.ps1"

function Get-StationUrl {
    $port = 8080
    if (Test-Path -LiteralPath "$TempRoot\listener.port") {
        $port = [int](Get-Content -Raw -LiteralPath "$TempRoot\listener.port")
    } elseif (Test-Path -LiteralPath "$Root\config\settings.json") {
        $port = [int](Get-Content -Raw -Encoding UTF8 -LiteralPath "$Root\config\settings.json" | ConvertFrom-Json).port
    }
    return "http://127.0.0.1:$port"
}

function Test-Ready {
    try {
        $page = Invoke-WebRequest -UseBasicParsing -Uri "$(Get-StationUrl)/" -TimeoutSec 2
        return [string]$page.Headers['X-RipStation-Version'] -eq (Get-Content -Raw -LiteralPath "$Root\VERSION").Trim()
    } catch { return $false }
}

function Get-StationTask {
    $existing = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($existing -and !$existing.Actions[0].Arguments.Contains('"' + $Launcher + '"')) {
        throw 'A different installation already owns this task.'
    }
    return $existing
}

function Stop-Station {
    $task = Get-StationTask
    if (!$task -or $task.State -ne 'Running') { return }
    # The server checks for active jobs under its station lock when consuming the request.
    [IO.File]::Delete("$TempRoot\stop.refused")
    [IO.File]::WriteAllText("$TempRoot\stop",'stop')
    for ($i=0; $i -lt 40; $i++) {
        Start-Sleep -Milliseconds 500
        if (Test-Path -LiteralPath "$TempRoot\stop.refused") { throw 'Finish active jobs first.' }
        if ((Get-StationTask).State -ne 'Running') { return }
    }
    if (Test-Path -LiteralPath "$TempRoot\stop") { Remove-Item -LiteralPath "$TempRoot\stop" }
    throw 'Station did not stop safely. Check active jobs.'
}

function Start-Station {
    if (!(Get-StationTask)) { throw 'Run install\install.bat first.' }
    if ((Get-StationTask).State -ne 'Running') { Start-ScheduledTask -TaskName $TaskName }
    for ($i=0; $i -lt 35; $i++) {
        Start-Sleep -Milliseconds 500
        if (Test-Ready) { Write-Host "RipStation ready at $(Get-StationUrl)"; return }
    }
    throw 'Startup failed. See logs\startup.log and Task Scheduler.'
}
