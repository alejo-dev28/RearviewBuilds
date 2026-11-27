[CmdletBinding()]
param(
    [string]$Version,
    [string]$BuildDirectory,
    [string]$ResumeDirectory,
    [string]$NotesFile,
    [string]$Repository = 'alejo-dev28/RearviewBuilds',
    [string]$Executable = 'Rearview.exe',
    [string]$OutputDirectory = (Join-Path $PSScriptRoot '..\publisher-output'),
    [switch]$Publish,
    [switch]$NewBase,
    [string]$PendingChangelog,
    [string]$WebsiteDirectory,
    [switch]$SkipChangelog,
    [scriptblock]$UploadAssetOverride
)
$ErrorActionPreference = 'Stop'
if (-not $PendingChangelog) { $PendingChangelog = Join-Path $PSScriptRoot '..\..\Rearview\CHANGELOG-pendiente.json' }
if (-not $WebsiteDirectory) { $WebsiteDirectory = Join-Path $PSScriptRoot '..\..\play-rearview' }
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot 'incremental.ps1')

function Invoke-Github([string[]]$Arguments) {
    $result = & gh @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) { throw "GitHub: $($result -join [Environment]::NewLine)" }
    return ($result -join [Environment]::NewLine)
}

function Find-DraftReleaseId([string]$Repository, [string]$Tag) {
    # Evita comillas en la expresion jq: Windows PowerShell 5.1 las altera al llamar a gh.exe.
    for ($attempt = 1; $attempt -le 6; $attempt++) {
        $rows = Invoke-Github @('api', "repos/$Repository/releases", '--paginate', '--jq', '.[] | [.id, .tag_name, .draft] | @tsv')
        $matchesForTag = @()
        foreach ($row in ($rows -split '\r?\n')) {
            $fields = $row -split "`t"
            if ($fields.Count -eq 3 -and $fields[1] -eq $Tag) { $matchesForTag += ,$fields }
        }
        if ($matchesForTag.Count -eq 1 -and $matchesForTag[0][0] -match '^\d+$' -and $matchesForTag[0][2] -eq 'true') { return $matchesForTag[0][0] }
        if ($matchesForTag.Count -gt 0) { throw "La release $Tag existe pero no es un borrador unico; revisa GitHub." }
        if ($attempt -lt 6) { Write-Host "Esperando que GitHub confirme el borrador $Tag..."; Start-Sleep -Seconds 2 }
    }
    throw "GitHub no devolvio el borrador $Tag. Revisa GitHub antes de reintentar."
}

function Send-ReleaseAsset([string]$Path, [string]$UploadUrl, [string]$Token) {
    $uri = [Uri]$UploadUrl
    if ($uri.Scheme -ne 'https' -or $uri.Host -ne 'uploads.github.com') { throw 'La URL de subida de GitHub no es valida.' }
    $file = Get-Item -LiteralPath $Path
    $uriText = $uri.AbsoluteUri + '?name=' + [Uri]::EscapeDataString($file.Name)
    $request = [Net.HttpWebRequest]::Create($uriText)
    $request.Method = 'POST'
    $request.UserAgent = 'RearviewPublisher'
    $request.Accept = 'application/vnd.github+json'
    $request.Headers['Authorization'] = 'Bearer ' + $Token
    $request.ContentType = 'application/octet-stream'
    $request.ContentLength = $file.Length
    $request.AllowWriteStreamBuffering = $false
    # GitHub procesa el archivo completo antes de responder; con paquetes de >1 GiB tarda varios minutos.
    $request.Timeout = 30 * 60 * 1000
    $request.ReadWriteTimeout = 60000
    $request.ServicePoint.Expect100Continue = $false
    $source = [IO.File]::OpenRead($file.FullName)
    try {
        $target = $request.GetRequestStream()
        try {
            $buffer = New-Object byte[] (256 * 1024)
            [long]$sent = 0
            $watch = [Diagnostics.Stopwatch]::StartNew()
            $lastReport = -5.0
            Write-Host "Subiendo $($file.Name) ($([math]::Round($file.Length / 1MB, 1)) MiB)..."
            while (($count = $source.Read($buffer, 0, $buffer.Length)) -gt 0) {
                $target.Write($buffer, 0, $count)
                $sent += $count
                if ($watch.Elapsed.TotalSeconds - $lastReport -ge 5 -or $sent -eq $file.Length) {
                    $seconds = [math]::Max($watch.Elapsed.TotalSeconds, 0.001)
                    $percent = if ($file.Length) { 100.0 * $sent / $file.Length } else { 100.0 }
                    Write-Host ('Enviado: {0:N1}% ({1:N1}/{2:N1} MiB) - promedio {3:N2} MiB/s' -f $percent, ($sent / 1MB), ($file.Length / 1MB), ($sent / 1MB / $seconds))
                    $lastReport = $watch.Elapsed.TotalSeconds
                }
            }
        } finally { $target.Dispose() }
        Write-Host 'Esperando confirmacion de GitHub...'
        $response = $request.GetResponse()
        try { if ([int]$response.StatusCode -ne 201) { throw "GitHub respondio $([int]$response.StatusCode)." } } finally { $response.Dispose() }
        Write-Host "GitHub confirmo $($file.Name)."
    } catch {
        $request.Abort()
        throw "No se pudo subir $($file.Name). Revisa la conexion y el borrador en GitHub. $($_.Exception.Message)"
    } finally { $source.Dispose() }
}

function Send-AssetWithRetry([string]$Path, [string]$UploadUrl, [string]$Token, [string]$Repository, [string]$ReleaseId, [scriptblock]$Override) {
    $file = Get-Item -LiteralPath $Path
    $expectedHash = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
    $lastError = $null
    for ($attempt = 1; $attempt -le 5; $attempt++) {
        if ($attempt -gt 1) {
            $delay = [Math]::Min(30, 5 * ($attempt - 1))
            Write-Host "Esperando $delay segundos antes de comprobar y reintentar $($file.Name)..."
            if (-not $Override) { Start-Sleep -Seconds $delay }
            try {
                $release = Invoke-Github @('api', "repos/$Repository/releases/$ReleaseId") | ConvertFrom-Json
                if (-not $release -or -not $release.draft -or $null -eq $release.assets) { throw 'No se pudo confirmar el estado del borrador.' }
                $matching = @($release.assets | Where-Object { $_.name -eq $file.Name })
                if ($matching.Count -gt 1) { throw 'GitHub devolvio archivos duplicados; revisa el borrador.' }
                if ($matching.Count -eq 1) {
                    if ($matching[0].state -eq 'uploaded' -and $matching[0].digest -eq "sha256:$expectedHash") {
                        Write-Host "GitHub ya recibio y verifico $($file.Name)."
                        return
                    }
                    throw "Ya existe un archivo diferente o incompleto llamado $($file.Name); revisa el borrador antes de continuar."
                }
            } catch {
                $lastError = $_
                Write-Host "No se pudo confirmar si GitHub recibio el archivo; no se duplicara. $($_.Exception.Message)"
                continue
            }
        }
        try {
            Write-Host "Intento $attempt de 5: $($file.Name)"
            if ($Override) { & $Override $Path $UploadUrl }
            else { Send-ReleaseAsset $Path $UploadUrl $Token }
            return
        } catch {
            $lastError = $_
            Write-Host "Fallo el intento $attempt de 5: $($_.Exception.Message)"
        }
    }
    throw "No se pudo confirmar la subida de $($file.Name) tras 5 intentos o comprobaciones. El borrador se conserva. $lastError"
}

function New-FullArchive([string]$Build, [string]$Archive) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Compression.ZipFile]::CreateFromDirectory($Build, $Archive, [IO.Compression.CompressionLevel]::Optimal, $false)
    $size = (Get-Item -LiteralPath $Archive).Length
    if ($size -ge 2GB) { throw 'GitHub exige assets menores de 2 GiB. El ZIP supera el limite.' }
    return @{sha256=(Get-FileHash -LiteralPath $Archive -Algorithm SHA256).Hash.ToLowerInvariant(); size=$size}
}

function Save-BaseCache([string]$Archive) {
    # La proxima version compara contra esta build sin volver a descargarla.
    if (-not (Test-Path -LiteralPath $Archive -PathType Leaf)) { return }
    try {
        $cache = Join-Path (Split-Path -Parent (Split-Path -Parent $Archive)) 'base-cache'
        [void][IO.Directory]::CreateDirectory($cache)
        Copy-Item -LiteralPath $Archive -Destination (Join-Path $cache (Split-Path -Leaf $Archive)) -Force
    } catch { Write-Host "La version se publico, pero no se pudo guardar la base en cache: $($_.Exception.Message)" }
}

function Show-PublicationNotification([string]$PublishedVersion) {
    try {
        Add-Type -AssemblyName System.Windows.Forms
        Add-Type -AssemblyName System.Drawing
        $notification = New-Object System.Windows.Forms.NotifyIcon
        try {
            $notification.Icon = [System.Drawing.SystemIcons]::Information
            $notification.Text = 'Publicador de Rearview'
            $notification.Visible = $true
            $notification.ShowBalloonTip(8000, 'Actualizacion publicada', "Rearview $PublishedVersion ya esta disponible en el launcher.", [System.Windows.Forms.ToolTipIcon]::Info)
            Start-Sleep -Seconds 8
        } finally { $notification.Visible = $false; $notification.Dispose() }
    } catch { Write-Host 'La publicacion termino, pero Windows no pudo mostrar la notificacion.' }
}

# Registro de cambios: ../Rearview/CHANGELOG-pendiente.json se convierte en la nueva version
# de la pagina de Novedades y del feed del launcher (play-rearview/tools/add-release.js).
function Invoke-Tool([string]$File, [string[]]$Arguments) {
    $oldPreference = $ErrorActionPreference
    $oldEncoding = [Console]::OutputEncoding
    $ErrorActionPreference = 'Continue'
    try {
        [Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)
        $lines = @(& $File @Arguments 2>&1 | ForEach-Object { "$_" })
        $code = $LASTEXITCODE
    } finally { $ErrorActionPreference = $oldPreference; [Console]::OutputEncoding = $oldEncoding }
    return [pscustomobject]@{ Code = $code; Output = ($lines -join "`n") }
}

function Get-ChangelogTool {
    if ($SkipChangelog -or -not (Test-Path -LiteralPath $PendingChangelog -PathType Leaf)) { return $null }
    $node = Get-Command node.exe -ErrorAction SilentlyContinue
    $script = Join-Path $WebsiteDirectory 'tools\add-release.js'
    if (-not $node -or -not (Test-Path -LiteralPath $script -PathType Leaf)) { return $null }
    return [pscustomobject]@{ Node = $node.Source; Script = (Resolve-Path -LiteralPath $script).Path; Site = (Resolve-Path -LiteralPath $WebsiteDirectory).Path; Pending = (Resolve-Path -LiteralPath $PendingChangelog).Path }
}

function Get-PendingReleaseNotes {
    $tool = Get-ChangelogTool
    if (-not $tool) { return $null }
    $result = Invoke-Tool $tool.Node @($tool.Script, '--pending', $tool.Pending, '--notes')
    if ($result.Code -ne 0) { return $null }
    Write-Host 'Notas tomadas del registro de cambios pendiente.'
    return $result.Output
}

function Publish-WebChangelog([string]$PublishedVersion) {
    if ($SkipChangelog -or $UploadAssetOverride) { return }
    try {
        $tool = Get-ChangelogTool
        if (-not $tool) { Write-Host "Registro de cambios: no se encontro $PendingChangelog, Node.js o play-rearview; la web no se actualizo."; return }
        Write-Host 'Actualizando la pagina de Novedades y el feed del launcher...'
        $pull = Invoke-Tool 'git' @('-C', $tool.Site, 'pull', '--ff-only')
        if ($pull.Code -ne 0) { throw "git pull en play-rearview fallo: $($pull.Output)" }
        $add = Invoke-Tool $tool.Node @($tool.Script, '--pending', $tool.Pending, '--version', $PublishedVersion)
        if ($add.Code -ne 0) {
            if ($add.Output -match 'No hay cambios pendientes') { Write-Host 'Registro de cambios vacio: la web no se modifico.'; return }
            throw $add.Output
        }
        Write-Host $add.Output
        foreach ($step in @(
            @('-C', $tool.Site, 'add', 'changelog.json', 'patch-notes.json'),
            @('-C', $tool.Site, 'commit', '-m', "Add game update $PublishedVersion to the changelog", '--', 'changelog.json', 'patch-notes.json')
        )) {
            $git = Invoke-Tool 'git' $step
            if ($git.Code -ne 0) { throw "git fallo: $($git.Output)" }
        }
        $push = Invoke-Tool 'git' @('-C', $tool.Site, 'push')
        if ($push.Code -ne 0) { throw "La version $PublishedVersion quedo guardada en play-rearview, pero el push fallo. Ejecuta git push en play-rearview. $($push.Output)" }
        [void](Invoke-Tool $tool.Node @($tool.Script, '--pending', $tool.Pending, '--clear-only'))
        Write-Host "WEB ACTUALIZADA: Rearview $PublishedVersion ya aparece en Novedades (GitHub Pages tarda 1-2 minutos)."
    } catch {
        Write-Host "AVISO: la build se publico, pero la pagina de Novedades no se actualizo: $($_.Exception.Message)"
        Write-Host 'El registro pendiente se conserva; puedes repetir con: node play-rearview/tools/add-release.js --pending <archivo> --version <version>'
    }
}

try {
    if ($ResumeDirectory) {
        $resume = (Resolve-Path -LiteralPath $ResumeDirectory).Path
        $manifestPath = Join-Path $resume 'latest.json'
        $incrementalManifestPath = Join-Path $resume 'incremental.json'
        $releaseNotes = Join-Path $resume 'release-notes.md'
        $isIncremental = Test-Path -LiteralPath $incrementalManifestPath -PathType Leaf
        $prepared = Get-Content -LiteralPath $(if ($isIncremental) { $incrementalManifestPath } else { $manifestPath }) -Raw | ConvertFrom-Json
        if ($prepared.version -notmatch '^\d+\.\d+\.\d+$' -or $prepared.sha256 -notmatch '^[a-fA-F0-9]{64}$') { throw 'El manifiesto preparado no es valido.' }
        $Version = $prepared.version
        $tag = "v$Version"
        $archiveName = "Rearview-$tag-windows.zip"
        $archive = Join-Path $resume $archiveName
        $preparedUrl = if ($isIncremental) { $prepared.delta_url } else { $prepared.download_url }
        $expectedName = if ($isIncremental) { "Rearview-$tag-delta.zip" } else { $archiveName }
        if ($preparedUrl -notmatch '^https://github\.com/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)/releases/download/([^/]+)/([^/]+)$' -or $Matches[2] -ne $tag -or $Matches[3] -ne $expectedName) { throw 'La URL del paquete preparado no es valida.' }
        $Repository = $Matches[1]
        if (-not (Test-Path -LiteralPath $releaseNotes -PathType Leaf) -or -not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) { throw 'Faltan archivos del paquete preparado.' }
        Write-Host "Preparado: $resume"
        Write-Host "Verificando paquete preparado de $tag..."
        # Una nueva base incremental sube tambien su build completa.
        $hasFullArchive = -not $isIncremental -or $prepared.download_url -eq "https://github.com/$Repository/releases/download/$tag/$archiveName"
        if ($hasFullArchive -and ((-not (Test-Path -LiteralPath $archive -PathType Leaf)) -or (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ine $prepared.sha256)) { throw 'El ZIP preparado no coincide con su manifiesto.' }
        if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
            $ghDirectory = Join-Path $env:ProgramFiles 'GitHub CLI'
            if (Test-Path -LiteralPath (Join-Path $ghDirectory 'gh.exe') -PathType Leaf) { $env:PATH = $ghDirectory + [IO.Path]::PathSeparator + $env:PATH }
        }
        if (-not (Get-Command gh -ErrorAction SilentlyContinue)) { throw 'No se encontro GitHub CLI.' }
        $releaseId = Find-DraftReleaseId $Repository $tag
        $remote = Invoke-Github @('api', "repos/$Repository/releases/$releaseId") | ConvertFrom-Json
        if (-not $remote.draft -or $remote.tag_name -ne $tag) { throw 'La release ya no es un borrador; no se modifico.' }
        $current = Invoke-Github @('release', 'list', '--repo', $Repository, '--limit', '100', '--json', 'tagName,isLatest') | ConvertFrom-Json
        foreach ($release in $current) { if ($release.isLatest -and $release.tagName -match '^v?(\d+\.\d+\.\d+)$' -and [version]$Version -le [version]$Matches[1]) { throw "La version debe ser mayor que $($release.tagName)." } }
        $token = if ($UploadAssetOverride) { '' } else { Invoke-Github @('auth', 'token', '--hostname', 'github.com') }
        if (-not $UploadAssetOverride -and [string]::IsNullOrWhiteSpace($token)) { throw 'No se pudo obtener la sesion de GitHub CLI.' }
        $uploadUrl = "https://uploads.github.com/repos/$Repository/releases/$releaseId/assets"
        $resumeAssets = @($manifestPath, $releaseNotes)
        if ($hasFullArchive) { $resumeAssets += $archive }
        if ($isIncremental) { $resumeAssets += $incrementalManifestPath }
        if ($prepared.PSObject.Properties['delta_url']) {
            $deltaName = "Rearview-$tag-delta.zip"
            $deltaPath = Join-Path $resume $deltaName
            if ($prepared.delta_url -ne "https://github.com/$Repository/releases/download/$tag/$deltaName" -or $prepared.delta_sha256 -notmatch '^[a-fA-F0-9]{64}$' -or -not (Test-Path -LiteralPath $deltaPath -PathType Leaf) -or (Get-FileHash -LiteralPath $deltaPath -Algorithm SHA256).Hash -ine $prepared.delta_sha256) { throw 'El paquete incremental preparado no coincide con el manifiesto.' }
            $resumeAssets += $deltaPath
        }
        foreach ($assetPath in $resumeAssets) {
            $item = Get-Item -LiteralPath $assetPath
            $existingAsset = @($remote.assets | Where-Object { $_.name -eq $item.Name })
            if ($existingAsset.Count -gt 1) { throw "Hay archivos duplicados: $($item.Name)." }
            if ($existingAsset.Count -eq 1) {
                $localHash = (Get-FileHash -LiteralPath $assetPath -Algorithm SHA256).Hash.ToLowerInvariant()
                if ($existingAsset[0].state -ne 'uploaded' -or $existingAsset[0].digest -ne "sha256:$localHash") { throw "El archivo remoto $($item.Name) no coincide; no se modifico el borrador." }
                Write-Host "GitHub ya recibio y verifico $($item.Name)."
            } else { Send-AssetWithRetry $assetPath $uploadUrl $token $Repository $releaseId $UploadAssetOverride }
        }
        $token = $null
        Write-Host 'Activando la nueva version para los launchers...'
        [void](Invoke-Github @('release', 'edit', $tag, '--repo', $Repository, '--draft=false', '--latest'))
        Write-Host "PUBLICADO: https://github.com/$Repository/releases/tag/$tag"
        if ($hasFullArchive) { Save-BaseCache $archive }
        Publish-WebChangelog $Version
        if (-not $UploadAssetOverride) { Show-PublicationNotification $Version }
        exit 0
    }
    $Version = $Version -replace '^v', ''
    if ($Version -and $Version -notmatch '^\d+\.\d+\.\d+$') { throw 'Usa una version como 0.8.7 (tres numeros).' }
    if (-not $Version -and -not $Publish) { throw 'Indica una version para la preparacion local.' }
    if ($Repository -notmatch '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$') { throw 'Repositorio invalido: usa propietario/repositorio.' }
    if ($Executable -notmatch '^[A-Za-z0-9 _.-]+\.exe$') { throw 'El ejecutable debe estar en la raiz del build y terminar en .exe.' }
    $build = (Resolve-Path -LiteralPath $BuildDirectory).Path
    if (-not (Test-Path -LiteralPath $build -PathType Container)) { throw 'Selecciona la carpeta del build.' }
    if (-not (Test-Path -LiteralPath (Join-Path $build $Executable) -PathType Leaf)) { throw "No existe $Executable en la carpeta seleccionada." }
    $outputRoot = [IO.Path]::GetFullPath($OutputDirectory)
    if ($outputRoot.TrimEnd('\') -eq $build.TrimEnd('\') -or $outputRoot.StartsWith($build.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) {
        throw 'La carpeta de salida debe estar fuera del build.'
    }
    $notes = $null
    if ($NotesFile) { $notes = [IO.File]::ReadAllText((Resolve-Path -LiteralPath $NotesFile).Path) }
    if ([string]::IsNullOrWhiteSpace($notes)) { $notes = Get-PendingReleaseNotes }
    $files = @(Get-ChildItem -LiteralPath $build -Recurse -Force)
    if (@($files | Where-Object { $_.Attributes -band [IO.FileAttributes]::ReparsePoint }).Count) { throw 'El build contiene enlaces simbolicos. Usa una carpeta con archivos reales.' }
    $previousVersion = $null
    if ($Publish) {
        # Windows may keep the old PATH in apps opened before GitHub CLI was installed.
        if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
            $ghDirectory = Join-Path $env:ProgramFiles 'GitHub CLI'
            if (Test-Path -LiteralPath (Join-Path $ghDirectory 'gh.exe') -PathType Leaf) {
                $env:PATH = $ghDirectory + [IO.Path]::PathSeparator + $env:PATH
            }
        }
        if (-not (Get-Command gh -ErrorAction SilentlyContinue)) { throw 'Instala GitHub CLI (winget install --id GitHub.cli) y ejecuta gh auth login.' }
        Write-Host 'Verificando acceso a GitHub...'
        $repoInfo = Invoke-Github @('repo', 'view', $Repository, '--json', 'isPrivate,viewerPermission') | ConvertFrom-Json
        if ($repoInfo.isPrivate) { throw 'El launcher necesita un repositorio publico para descargar sin credenciales.' }
        if ($repoInfo.viewerPermission -notin @('ADMIN', 'MAINTAIN', 'WRITE')) { throw 'Tu cuenta no tiene permiso de escritura en este repositorio.' }
        # A failed read (network/auth included) aborts rather than assuming no release exists.
        $existing = Invoke-Github @('api', "repos/$Repository/releases", '--paginate', '--jq', '.[].tag_name')
        if (-not $Version) {
            $highest = [version]'0.0.0'
            foreach ($existingTag in ($existing -split '\r?\n')) {
                if ($existingTag -match '^v?(\d+\.\d+\.\d+)$' -and [version]$Matches[1] -gt $highest) { $highest = [version]$Matches[1] }
            }
            $Version = '{0}.{1}.{2}' -f $highest.Major, $highest.Minor, ($highest.Build + 1)
            Write-Host "Version automatica: $Version"
        }
        if ($existing -split '\r?\n' -contains "v$Version") { throw "Ya existe v$Version. Usa otra version; si es un borrador fallido, revisalo en GitHub primero." }
        $current = Invoke-Github @('release', 'list', '--repo', $Repository, '--limit', '100', '--json', 'tagName,isLatest') | ConvertFrom-Json
        foreach ($release in $current) {
            if ($release.isLatest -and $release.tagName -match '^v?(\d+\.\d+\.\d+)$') {
                $previousVersion = $Matches[1]
                if ([version]$Version -le [version]$Matches[1]) { throw "La version debe ser mayor que $($release.tagName)." }
            }
        }
    }
    if ([string]::IsNullOrWhiteSpace($notes)) { $notes = "Actualizacion de Rearview $Version." }
    $tag = "v$Version"
    $output = Join-Path $outputRoot ($tag + '-' + [guid]::NewGuid().ToString('N').Substring(0,8))
    [void][IO.Directory]::CreateDirectory($output)
    $archiveName = "Rearview-$tag-windows.zip"
    $archive = Join-Path $output $archiveName
    $baseUrl = "https://github.com/$Repository/releases/download/$tag"
    $deltaPath = $null
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $manifestPath = Join-Path $output 'latest.json'
    $incrementalManifestPath = $null
    if ($Publish -and $previousVersion) {
        Write-Host 'Descargando el manifiesto de la version base...'
        [void](Invoke-Github @('release','download',"v$previousVersion",'--repo',$Repository,'--pattern','latest.json','--dir',$output))
        $base = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
        if ($base.version -notmatch '^\d+\.\d+\.\d+$' -or $base.sha256 -notmatch '^[a-fA-F0-9]{64}$' -or $base.launch_executable -ne $Executable) { throw 'El manifiesto base no es compatible.' }
        $baseTag = 'v' + $base.version
        $baseName = "Rearview-$baseTag-windows.zip"
        if ($base.download_url -ne "https://github.com/$Repository/releases/download/$baseTag/$baseName") { throw 'La URL de la version base no es valida.' }
        $previousIsBase = $base.version -eq $previousVersion
        $plan = $null
        if (-not $NewBase -or $previousIsBase) {
            $cache = Join-Path $outputRoot 'base-cache'
            [void][IO.Directory]::CreateDirectory($cache)
            $previousArchive = Join-Path $cache $baseName
            if (-not (Test-Path -LiteralPath $previousArchive -PathType Leaf)) {
                Write-Host "Descargando una sola vez la build base $baseTag..."
                [void](Invoke-Github @('release','download',$baseTag,'--repo',$Repository,'--pattern',$baseName,'--dir',$cache))
            }
            Write-Host "Verificando la build base $baseTag..."
            if ((Get-FileHash -LiteralPath $previousArchive -Algorithm SHA256).Hash -ine $base.sha256) { throw 'El ZIP base no coincide con el manifiesto; revisa base-cache.' }
            Write-Host "Comparando el build con $baseTag..."
            $plan = Get-IncrementalPlan $build (Get-ZipHashes $previousArchive)
            # Si casi todo cambio (p. ej. Mono -> IL2CPP), cada parche futuro repetiria esos archivos.
            if (-not $NewBase -and $plan.totalBytes -gt 0 -and $plan.changedBytes * 2 -ge $plan.totalBytes) {
                Write-Host ('Cambio el {0:N0}% del build respecto a {1}; se publicara como nueva base completa.' -f (100.0 * $plan.changedBytes / $plan.totalBytes), $baseTag)
                $NewBase = $true
            }
        }
        if ($NewBase -and -not $previousIsBase) {
            # Los jugadores tienen v$previousVersion: el parche de la nueva base se calcula contra su inventario.
            Write-Host "Descargando el inventario de v$previousVersion..."
            $previousDir = Join-Path $output 'previous'
            [void][IO.Directory]::CreateDirectory($previousDir)
            [void](Invoke-Github @('release','download',"v$previousVersion",'--repo',$Repository,'--pattern','incremental.json','--dir',$previousDir))
            $previousManifest = Get-Content -LiteralPath (Join-Path $previousDir 'incremental.json') -Raw | ConvertFrom-Json
            Remove-Item -LiteralPath $previousDir -Recurse -Force
            if ($previousManifest.version -ne $previousVersion -or -not $previousManifest.files) { throw 'El inventario de la version anterior no es valido.' }
            $previousHashes = @{}
            foreach ($entry in @($previousManifest.files)) {
                if (-not $entry.path -or $entry.sha256 -notmatch '^[a-fA-F0-9]{64}$' -or $previousHashes.ContainsKey($entry.path)) { throw 'El inventario de la version anterior no es valido.' }
                $previousHashes[$entry.path] = $entry.sha256.ToLowerInvariant()
            }
            $plan = Get-IncrementalPlan $build $previousHashes
        }
        $deltaFrom = if ($NewBase) { $previousVersion } else { $base.version }
        $deltaPath = Join-Path $output "Rearview-$tag-delta.zip"
        Write-Host "Preparando solo los archivos nuevos o modificados desde v$deltaFrom..."
        Write-IncrementalArchive $plan $deltaPath
        if ((Get-Item -LiteralPath $deltaPath).Length -ge 2GB) { throw 'El parche supera el limite de GitHub.' }
        $hash = (Get-FileHash -LiteralPath $deltaPath -Algorithm SHA256).Hash.ToLowerInvariant()
        $downloadUrl = $base.download_url
        $downloadSha = $base.sha256
        if ($NewBase) {
            Write-Host "Comprimiendo la nueva base completa ($($files.Count) entradas)... Puede tardar varios minutos."
            $full = New-FullArchive $build $archive
            $downloadUrl = "$baseUrl/$archiveName"
            $downloadSha = $full.sha256
            $fullManifest = [ordered]@{channel='stable'; version=$Version; download_url=$downloadUrl; sha256=$downloadSha; launch_executable=$Executable; notes=$notes; releasedAt=[DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ'); sizeBytes=$full.size}
            [IO.File]::WriteAllText($manifestPath, ($fullManifest | ConvertTo-Json -Depth 8), $utf8)
        }
        $manifest = [ordered]@{ channel='stable'; version=$Version; download_url=$downloadUrl; sha256=$downloadSha; launch_executable=$Executable; notes=$notes; delta_from=$deltaFrom; delta_url="$baseUrl/Rearview-$tag-delta.zip"; delta_sha256=$hash; files=@($plan.files) }
        $incrementalManifestPath = Join-Path $output 'incremental.json'
        [IO.File]::WriteAllText($incrementalManifestPath, ($manifest | ConvertTo-Json -Depth 8), $utf8)
        if ($NewBase) { Write-Host "Nueva base $tag. Parche para jugadores en v${deltaFrom}: $($plan.changedCount) archivos nuevos o modificados." }
        else { Write-Host "Parche acumulado: $($plan.changedCount) archivos nuevos o modificados desde $baseTag." }
    } else {
        Write-Host "Comprimiendo $($files.Count) entradas... Puede tardar varios minutos."
        $full = New-FullArchive $build $archive
        $hash = $full.sha256
        $manifest = [ordered]@{channel='stable'; version=$Version; download_url="$baseUrl/$archiveName"; sha256=$hash; launch_executable=$Executable; notes=$notes; releasedAt=[DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ'); sizeBytes=$full.size}
        [IO.File]::WriteAllText($manifestPath, ($manifest | ConvertTo-Json -Depth 8), $utf8)
    }
    $releaseNotes = Join-Path $output 'release-notes.md'
    [IO.File]::WriteAllText($releaseNotes, $notes, $utf8)
    Write-Host "Preparado: $output"
    Write-Host "SHA-256: $hash"
    if ($Publish) {
        Write-Host 'Creando borrador en GitHub...'
        [void](Invoke-Github @('release', 'create', $tag, '--repo', $Repository, '--draft', '--title', "Rearview $tag", '--notes-file', $releaseNotes))
        $releaseId = Find-DraftReleaseId $Repository $tag
        $token = if ($UploadAssetOverride) { '' } else { Invoke-Github @('auth', 'token', '--hostname', 'github.com') }
        if (-not $UploadAssetOverride -and [string]::IsNullOrWhiteSpace($token)) { throw 'No se pudo obtener la sesion de GitHub CLI.' }
        $uploadUrl = "https://uploads.github.com/repos/$Repository/releases/$releaseId/assets"
        $assets = @($manifestPath, $releaseNotes)
        if (-not $deltaPath -or $NewBase) { $assets += $archive }
        if ($deltaPath) { $assets += @($incrementalManifestPath, $deltaPath) }
        foreach ($assetPath in $assets) {
            Send-AssetWithRetry $assetPath $uploadUrl $token $Repository $releaseId $UploadAssetOverride
        }
        $token = $null
        Write-Host 'Activando la nueva version para los launchers...'
        [void](Invoke-Github @('release', 'edit', $tag, '--repo', $Repository, '--draft=false', '--latest'))
        Write-Host "PUBLICADO: https://github.com/$Repository/releases/tag/$tag"
        if (-not $deltaPath -or $NewBase) { Save-BaseCache $archive }
        Publish-WebChangelog $Version
        if (-not $UploadAssetOverride) { Show-PublicationNotification $Version }
    } else {
        Write-Host 'PREPARACION LOCAL: no se ha subido nada. Usa -Publish para publicar.'
    }
    if ($incrementalManifestPath) { Write-Host "Manifest incremental: https://github.com/$Repository/releases/latest/download/incremental.json" }
    else { Write-Host "Manifest del launcher: https://github.com/$Repository/releases/latest/download/latest.json" }
} catch {
    Write-Error $_ -ErrorAction Continue
    exit 1
}
