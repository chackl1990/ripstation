param(
    [Parameter(Mandatory=$true)][ValidateSet('dd','cue','ffmpeg','mkvmerge','mvc','avisynth','makemkv')][string]$Tool,
    [Parameter(Mandatory=$true)][string]$Stage
)
. "$PSScriptRoot\common.ps1"
. "$PSScriptRoot\video.ps1"
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
try {
    $packages = Get-Content -Raw -LiteralPath "$Root\install\packages.json" | ConvertFrom-Json
    Repair-StationTool $Stage $Tool $packages.$Tool
} catch {
    Write-Output "Repair failed: $($_.Exception.Message)"
    exit 1
}
