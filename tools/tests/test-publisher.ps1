$ErrorActionPreference = 'Stop'
$publisher = (Resolve-Path (Join-Path $PSScriptRoot '..\publish-build.ps1')).Path
$temp = Join-Path ([IO.Path]::GetTempPath()) ('RearviewPublisherTest-' + [guid]::NewGuid().ToString('N'))
$build = Join-Path $temp 'build con espacios'
[void][IO.Directory]::CreateDirectory((Join-Path $build 'Rearview_Data'))
[IO.File]::WriteAllText((Join-Path $build 'Rearview.exe'), ('test executable fixture ' * 20))
[IO.File]::WriteAllText((Join-Path $build 'Rearview_Data\data.bin'), 'data fixture')
[IO.File]::WriteAllText((Join-Path $build '.hidden'), 'hidden fixture')
$notes = Join-Path $temp 'notes.md'
[IO.File]::WriteAllText($notes, "Correccion de conduccion.`nSegunda linea.")
$output = Join-Path $temp 'output'
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $publisher -Version '0.8.7' -BuildDirectory $build -NotesFile $notes -OutputDirectory $output
if ($LASTEXITCODE -ne 0) { throw 'Fallo en preparacion local.' }
$manifestFile = Get-ChildItem -LiteralPath $output -Filter latest.json -Recurse | Select-Object -First 1
$manifest = Get-Content -LiteralPath $manifestFile.FullName -Raw | ConvertFrom-Json
$archive = Join-Path $manifestFile.DirectoryName 'Rearview-v0.8.7-windows.zip'
if ($manifest.version -ne '0.8.7' -or $manifest.sha256 -ne (Get-FileHash $archive).Hash.ToLowerInvariant()) { throw 'Hash/version incorrectos.' }
if ($manifest.notes -ne [IO.File]::ReadAllText($notes)) { throw 'Notas alteradas.' }
if ($manifest.download_url -ne 'https://github.com/alejo-dev28/RearviewBuilds/releases/download/v0.8.7/Rearview-v0.8.7-windows.zip') { throw 'URL incorrecta.' }
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [IO.Compression.ZipFile]::OpenRead($archive)
try {
    $names = @($zip.Entries | ForEach-Object { $_.FullName.Replace('\','/') })
    foreach ($name in @('Rearview.exe','Rearview_Data/data.bin','.hidden')) { if ($names -notcontains $name) { throw "Falta $name en ZIP." } }
} finally { $zip.Dispose() }
. (Join-Path $PSScriptRoot '..\incremental.ps1')
[IO.File]::WriteAllText((Join-Path $build 'Rearview_Data\data.bin'), 'new data fixture')
[IO.File]::WriteAllText((Join-Path $build 'added.bin'), 'added fixture')
Remove-Item -LiteralPath (Join-Path $build '.hidden')
$deltaArchive = Join-Path $temp 'delta.zip'
$delta = New-IncrementalPackage $build $archive $deltaArchive
if ($delta.changedCount -ne 2 -or @($delta.files).Count -ne 3) { throw 'La comparacion incremental no detecto los cambios correctamente.' }
$deltaZip = [IO.Compression.ZipFile]::OpenRead($deltaArchive)
try {
    $deltaNames = @($deltaZip.Entries | ForEach-Object { $_.FullName.Replace('\','/') })
    if ($deltaNames -notcontains 'Rearview_Data/data.bin' -or $deltaNames -notcontains 'added.bin' -or $deltaNames -contains 'Rearview.exe' -or $deltaNames -contains '.hidden') { throw 'Contenido incorrecto del parche incremental.' }
} finally { $deltaZip.Dispose() }
$ErrorActionPreference = 'Continue'
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $publisher -Version '../invalid' -BuildDirectory $build -OutputDirectory $output 2>&1 | Out-Null
if ($LASTEXITCODE -eq 0) { throw 'Se acepto una version invalida.' }
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $publisher -Version '0.8.8' -BuildDirectory $build -OutputDirectory (Join-Path $build 'output') 2>&1 | Out-Null
if ($LASTEXITCODE -eq 0) { throw 'Se acepto salida dentro del build.' }
$ErrorActionPreference = 'Stop'
$harness = Join-Path $temp 'mock.ps1'
@'
param($Publisher, $Build, $Output, $Log, $FailUpload, $AutoVersion, $ResumeDir, $PreviousVersion, $NewBase)
if ($ResumeDir -eq 'NO_RESUME') { $ResumeDir = '' }
$global:mockPreviousVersion = $PreviousVersion
$global:mockOutput = $Output
function global:gh {
    [IO.File]::AppendAllText($Log, (($args -join '|') + "`n"))
    $global:LASTEXITCODE = 0
    switch ($args[0]) {
        'repo' { '{"isPrivate":false,"viewerPermission":"WRITE"}' }
        'api' { if (($args -join '|') -match 'releases/123' -and $ResumeDir) { $assets = @('latest.json','release-notes.md') | ForEach-Object { @{name=$_; state='uploaded'; digest=('sha256:' + (Get-FileHash -LiteralPath (Join-Path $ResumeDir $_) -Algorithm SHA256).Hash.ToLowerInvariant())} }; @{draft=$true; tag_name='v0.8.7'; assets=@($assets)} | ConvertTo-Json -Depth 5 -Compress } elseif (($args -join '|') -match 'releases/123') { '{"draft":true,"assets":[]}' } elseif (($args -join '|') -match '@tsv') { if ($ResumeDir) { "123`tv0.8.7`ttrue" } elseif ($AutoVersion -eq 'yes') { "123`tv0.9.4`ttrue" } else { "123`tv0.8.9`ttrue" } } elseif ($AutoVersion -eq 'yes') { "v0.9.2`nv0.9.3" } else { '' } }
        'release' {
            if ($args[1] -eq 'list') { if ($global:mockPreviousVersion) { '[{"tagName":"v' + $global:mockPreviousVersion + '","isLatest":true}]' } else { '[]' } }
            if ($args[1] -eq 'download') {
                $dir = $args[[array]::IndexOf($args, '--dir') + 1]
                $pattern = $args[[array]::IndexOf($args, '--pattern') + 1]
                $baseDir = Get-ChildItem -LiteralPath $global:mockOutput -Directory -Filter 'v0.8.7-*' | Select-Object -First 1
                Copy-Item -LiteralPath (Join-Path $baseDir.FullName $pattern) -Destination (Join-Path $dir $pattern)
            }
        }
    }
}
$global:failedOnce = $false
$upload = { param($Path, $Url) [IO.File]::AppendAllText($Log, ("upload|" + [IO.Path]::GetFileName($Path) + "`n")); if ($FailUpload -eq 'yes' -or ($FailUpload -eq 'once' -and -not $global:failedOnce)) { $global:failedOnce = $true; throw 'Simulated upload failure' } }
if ($ResumeDir) { & $Publisher -ResumeDirectory $ResumeDir -UploadAssetOverride $upload }
elseif ($AutoVersion -eq 'yes') { & $Publisher -BuildDirectory $Build -OutputDirectory $Output -Publish -UploadAssetOverride $upload }
elseif ($NewBase -eq 'yes') { & $Publisher -Version '0.8.9' -BuildDirectory $Build -OutputDirectory $Output -Publish -NewBase -UploadAssetOverride $upload }
else { & $Publisher -Version '0.8.9' -BuildDirectory $Build -OutputDirectory $Output -Publish -UploadAssetOverride $upload }
exit $LASTEXITCODE
'@ | Set-Content -LiteralPath $harness -Encoding utf8
$log = Join-Path $temp 'success.log'
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $harness $publisher $build $output $log 'no'
if ($LASTEXITCODE -ne 0) { throw 'Fallo publicacion simulada.' }
$autoLog = Join-Path $temp 'auto.log'
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $harness $publisher $build $output $autoLog 'no' 'yes'
if ($LASTEXITCODE -ne 0 -or -not ([IO.File]::ReadAllText($autoLog).Contains('release|create|v0.9.4|'))) { throw 'Fallo la seleccion automatica de version.' }
$calls = [IO.File]::ReadAllText($log)
if ($calls.IndexOf('release|create|') -lt 0 -or $calls.IndexOf('release|edit|') -le $calls.IndexOf('release|create|')) { throw 'Orden de publicacion incorrecto.' }
foreach ($asset in @('Rearview-v0.8.9-windows.zip','latest.json','release-notes.md')) { if (-not $calls.Contains("upload|$asset")) { throw "Falta la subida simulada de $asset." } }
if ($calls.IndexOf('release|edit|') -le $calls.IndexOf('upload|release-notes.md')) { throw 'Se publico antes de terminar las subidas.' }
$retryLog = Join-Path $temp 'retry.log'
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $harness $publisher $build $output $retryLog 'once'
$retryCalls = [IO.File]::ReadAllText($retryLog)
if ($LASTEXITCODE -ne 0 -or ([regex]::Matches($retryCalls, 'upload\|latest\.json').Count -ne 2) -or -not $retryCalls.Contains('release|edit|')) { throw 'No se reintento y publico correctamente tras un fallo temporal.' }
$deltaLog = Join-Path $temp 'delta-publication.log'
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $harness $publisher $build $output $deltaLog 'no' 'no' 'NO_RESUME' '0.8.7'
$deltaCalls = [IO.File]::ReadAllText($deltaLog)
if ($LASTEXITCODE -ne 0 -or -not $deltaCalls.Contains('upload|Rearview-v0.8.9-delta.zip') -or -not $deltaCalls.Contains('upload|incremental.json') -or $deltaCalls.Contains('upload|Rearview-v0.8.9-windows.zip')) { throw 'No se publico solo el parche incremental.' }
$deltaDir = Get-ChildItem -LiteralPath $output -Directory -Filter 'v0.8.9-*' | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'incremental.json') } | Select-Object -First 1
$deltaManifest = Get-Content -LiteralPath (Join-Path $deltaDir.FullName 'incremental.json') -Raw | ConvertFrom-Json
if ($deltaManifest.download_url -notmatch '/v0\.8\.7/' -or $deltaManifest.delta_from -ne '0.8.7') { throw 'El parche normal no apunta a la base anterior.' }
$baseLog = Join-Path $temp 'new-base.log'
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $harness $publisher $build $output $baseLog 'no' 'no' 'NO_RESUME' '0.8.7' 'yes'
$baseCalls = [IO.File]::ReadAllText($baseLog)
if ($LASTEXITCODE -ne 0) { throw 'Fallo la publicacion de una nueva base.' }
foreach ($asset in @('Rearview-v0.8.9-windows.zip','Rearview-v0.8.9-delta.zip','incremental.json','latest.json')) { if (-not $baseCalls.Contains("upload|$asset")) { throw "La nueva base no subio $asset." } }
$baseDir = Get-ChildItem -LiteralPath $output -Directory -Filter 'v0.8.9-*' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
$baseIncremental = Get-Content -LiteralPath (Join-Path $baseDir.FullName 'incremental.json') -Raw | ConvertFrom-Json
$baseLatest = Get-Content -LiteralPath (Join-Path $baseDir.FullName 'latest.json') -Raw | ConvertFrom-Json
$newBaseUrl = 'https://github.com/alejo-dev28/RearviewBuilds/releases/download/v0.8.9/Rearview-v0.8.9-windows.zip'
if ($baseIncremental.download_url -ne $newBaseUrl -or $baseLatest.download_url -ne $newBaseUrl -or $baseIncremental.delta_from -ne '0.8.7' -or $baseIncremental.sha256 -ne (Get-FileHash (Join-Path $baseDir.FullName 'Rearview-v0.8.9-windows.zip')).Hash.ToLowerInvariant()) { throw 'Los manifiestos de la nueva base son incorrectos.' }
if (-not (Test-Path -LiteralPath (Join-Path $output 'base-cache\Rearview-v0.8.9-windows.zip'))) { throw 'La nueva base no se guardo en cache.' }
$resumeLog = Join-Path $temp 'resume.log'
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $harness $publisher $build $output $resumeLog 'no' 'no' $manifestFile.DirectoryName
$resumeCalls = [IO.File]::ReadAllText($resumeLog)
if ($LASTEXITCODE -ne 0 -or -not $resumeCalls.Contains('upload|Rearview-v0.8.7-windows.zip') -or $resumeCalls.Contains('upload|latest.json') -or -not $resumeCalls.Contains('release|edit|')) { throw 'No se reanudo el borrador correctamente.' }
$failureLog = Join-Path $temp 'failure.log'
$ErrorActionPreference = 'Continue'
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $harness $publisher $build $output $failureLog 'yes' 2>&1 | Out-Null
$ErrorActionPreference = 'Stop'
if ($LASTEXITCODE -eq 0 -or [IO.File]::ReadAllText($failureLog).Contains('release|edit|')) { throw 'Se activo una subida fallida.' }
Write-Host "OK: ZIP completo, SHA-256, notas, URL, validaciones, publicacion y subida fallida. Fixtures: $temp"
