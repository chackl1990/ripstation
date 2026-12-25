# Run the actual Windows launcher against a disposable install. Both builds
# use the same VERSION so the HTTP check must work for main updates too.
param([Parameter(Mandatory=$true)][string]$Stage)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$station = Join-Path $Stage 'launcher test'
$source = Split-Path -Parent $PSScriptRoot
$next = Join-Path $station 'candidate'
$version = [IO.File]::ReadAllText("$source\VERSION").Trim()
$zip = "$station\tmp\update.zip"
$report = "$station\tmp\update-result.json"
foreach ($path in @('app','tmp','config','candidate\app','candidate\wwwroot')) {
    [IO.Directory]::CreateDirectory((Join-Path $station $path)) | Out-Null
}
Copy-Item -Recurse -LiteralPath "$Stage\runtime" -Destination "$station\runtime"
Copy-Item -Recurse -LiteralPath "$source\install" -Destination "$station\install"
Copy-Item -Recurse -LiteralPath "$source\install" -Destination "$next\install"
Copy-Item -Recurse -Path "$source\app\*" -Destination "$next\app"
foreach ($name in @('VERSION','README.md','LICENSE','start.bat','stop.bat')) {
    Copy-Item -LiteralPath "$source\$name" -Destination $next
}
[IO.File]::WriteAllText("$station\config\admin.json", 'preserve')
[IO.File]::WriteAllText("$station\VERSION", $version)
[IO.File]::WriteAllText("$station\app\ripstation.rb", "exit(File.exist?('tmp/release.json') ? 21 : 0)")
[IO.File]::WriteAllText("$next\wwwroot\index.html", 'ready')
Copy-Item -LiteralPath "$source\wwwroot\login.html" -Destination "$next\wwwroot"
$server = @'
require_relative 'web'
raise 'Lost queue state' unless JSON.parse(ENV.fetch('RIPSTATION_UPDATE_RESUME'))['paused']
station = RipStation::Station.new(Dir.pwd, RipStation::Demo.new, {}, autostart: false)
server = RipStation::Web.new(station, port: 0, home: Dir.pwd)
File.write('tmp/listener.port', server.port.to_s)
Thread.new do
  300.times { break if File.file?('tmp/update-result.json'); sleep 0.1 }
  server.shutdown
end
server.start
'@
Add-Type -AssemblyName System.IO.Compression.FileSystem
foreach ($success in @($false, $true)) {
    [IO.File]::Delete($report)
    $program = if ($success) { $server } else { 'exit 42' }
    [IO.File]::WriteAllText("$next\app\ripstation.rb", $program)
    [IO.Compression.ZipFile]::CreateFromDirectory($next, $zip)
    $request = @{ref="v$version";digest=(Get-FileHash $zip).Hash.ToLowerInvariant();resume=@{paused=$true;discs=@{}}}
    [IO.File]::WriteAllText("$station\tmp\release.json", ($request | ConvertTo-Json -Compress -Depth 4))
    & powershell.exe -NoProfile -NonInteractive -File "$station\install\launch.ps1"
    if ($LASTEXITCODE -ne 0) { throw 'Launcher test exited unexpectedly' }
    $result = Get-Content -Raw -LiteralPath $report | ConvertFrom-Json
    if ($result.ok -ne $success -or (!$success -and $result.message -notlike '*restored*')) { throw $result.message }
    if ([IO.File]::ReadAllText("$station\config\admin.json") -ne 'preserve') { throw 'Admin file changed' }
    Write-Output $result.message
}

# Use a disposable copy with an older package label so CI can exercise the
# real Ruby handoff and rollback using just one verified x64 download.
$meta = & "$station\runtime\bin\ruby.exe" -rruby_installer/runtime/package_version -e 'puts $LOADED_FEATURES.grep(%r{/ruby_installer/runtime/package_version.rb$}).first'
$build = & "$Stage\runtime\bin\ruby.exe" -rruby_installer/runtime/package_version -e 'print RubyInstaller::Runtime::PACKAGE_VERSION'
if (!$meta -or !([IO.Path]::GetFullPath($meta).StartsWith("$station\runtime\", [StringComparison]::OrdinalIgnoreCase))) {
    throw 'Missing RubyInstaller metadata in launcher fixture'
}
[IO.File]::WriteAllText($meta, [IO.File]::ReadAllText($meta).Replace($build, '1.0.0-1'))
foreach ($success in @($false, $true)) {
    [IO.File]::Delete($report)
    $id = [guid]::NewGuid().ToString('N')
    $folder = "$station\tmp\ruby-$id"
    [IO.Directory]::CreateDirectory($folder) | Out-Null
    Copy-Item -Recurse -LiteralPath "$Stage\runtime" -Destination "$folder\runtime"
    $program = "exit 21 if File.file?('tmp/release.json')`nexit 0 if File.file?('tmp/update-result.json')`n"
    if ($success) { $program += $server } else { $program += 'exit 42' }
    [IO.File]::WriteAllText("$station\app\ripstation.rb", $program)
    $request = @{ref="Ruby $build";ruby_id=$id;resume=@{paused=$true;discs=@{}}}
    [IO.File]::WriteAllText("$station\tmp\release.json", ($request | ConvertTo-Json -Compress -Depth 4))
    & powershell.exe -NoProfile -NonInteractive -File "$station\install\launch.ps1"
    if ($LASTEXITCODE -ne 0) { throw 'Ruby launcher test exited unexpectedly' }
    $result = Get-Content -Raw -LiteralPath $report | ConvertFrom-Json
    if ($result.ok -ne $success -or (!$success -and $result.message -notlike '*restored*')) { throw $result.message }
    $expected = if ($success) { $build } else { '1.0.0-1' }
    $actual = & "$station\runtime\bin\ruby.exe" -rruby_installer/runtime/package_version -e 'print RubyInstaller::Runtime::PACKAGE_VERSION'
    if ($actual -ne $expected) { throw 'Wrong runtime after launcher restart' }
    Write-Output $result.message
}
