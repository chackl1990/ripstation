param([string]$Output = 'RipStation.zip')
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$items = @('app','wwwroot','install','docs','VERSION','start.bat','stop.bat','README.md','LICENSE') | ForEach-Object { Join-Path $root $_ }
Compress-Archive -LiteralPath $items -DestinationPath $Output -Force
