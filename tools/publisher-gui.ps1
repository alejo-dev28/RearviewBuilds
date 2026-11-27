Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()
$form = New-Object Windows.Forms.Form
$form.Text = 'Rearview - Publicador de actualizaciones'
$form.Size = New-Object Drawing.Size(760, 660)
$form.MinimumSize = $form.Size
$form.StartPosition = 'CenterScreen'
function Add-Label($text, $y) {
    $label = New-Object Windows.Forms.Label
    $label.Text = $text; $label.Location = New-Object Drawing.Point(16,$y)
    $label.Size = New-Object Drawing.Size(690,22); $form.Controls.Add($label)
}
function Add-Input($text, $y) {
    $box = New-Object Windows.Forms.TextBox
    $box.Text = $text; $box.Location = New-Object Drawing.Point(16,$y)
    $box.Size = New-Object Drawing.Size(600,25); $form.Controls.Add($box)
    return $box
}
Add-Label '1. Carpeta del build de Unity (debe contener Rearview.exe)' 16
$settingsPath = Join-Path $env:LOCALAPPDATA 'RearviewPublisher\settings.json'
$defaultBuild = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Rearview'
if (Test-Path -LiteralPath $settingsPath) {
    try { $saved = Get-Content -LiteralPath $settingsPath -Raw | ConvertFrom-Json; if ($saved.buildDirectory) { $defaultBuild = $saved.buildDirectory } } catch { }
}
$buildBox = Add-Input $defaultBuild 40
$browse = New-Object Windows.Forms.Button
$browse.Text = 'Elegir...'; $browse.Location = New-Object Drawing.Point(624,38)
$form.Controls.Add($browse)
$browse.Add_Click({
    $dialog = New-Object Windows.Forms.FolderBrowserDialog
    if ($dialog.ShowDialog() -eq 'OK') { $buildBox.Text = $dialog.SelectedPath }
    $dialog.Dispose()
})
Add-Label '2. Version (dejar vacio para incrementar automaticamente)' 78
$versionBox = Add-Input '' 102
Add-Label '3. Repositorio publico de builds en GitHub' 138
$repoBox = Add-Input 'alejo-dev28/RearviewBuilds' 162
Add-Label '4. Notas (vacio = usar el registro de cambios de Rearview)' 198
$notesBox = Add-Input '' 222
$notesBox.Multiline = $true; $notesBox.ScrollBars = 'Vertical'
$notesBox.Size = New-Object Drawing.Size(690,105)
$publish = New-Object Windows.Forms.Button
$publish.Text = 'Publicar actualizacion'; $publish.Size = New-Object Drawing.Size(220,32)
$publish.Location = New-Object Drawing.Point(16,340); $form.Controls.Add($publish)
$retry = New-Object Windows.Forms.Button
$retry.Text = 'Cancelar y reintentar'; $retry.Size = New-Object Drawing.Size(200,32)
$retry.Location = New-Object Drawing.Point(250,340); $retry.Enabled = $false; $form.Controls.Add($retry)
$logBox = Add-Input 'Listo. Pulsa Publicar actualizacion para comenzar.' 386
$logBox.Multiline = $true; $logBox.ReadOnly = $true; $logBox.ScrollBars = 'Vertical'
$logBox.Size = New-Object Drawing.Size(690,220)
$script:worker = $null
$script:logFile = $null
$script:attachedWorker = $false
$script:publisherPath = Join-Path $PSScriptRoot 'publish-build.ps1'
function Quote-Value([string]$value) { return "'" + $value.Replace("'", "''") + "'" }
function Find-RunningPublisher {
    # Las ventanas anteriores pueden haber terminado mientras el proceso hijo sigue activo.
    foreach ($process in @(Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe'" -ErrorAction SilentlyContinue)) {
        if ($process.CommandLine -notmatch '(?i)-EncodedCommand\s+([A-Za-z0-9+/=]+)') { continue }
        try {
            $decoded = [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($Matches[1]))
            $quotedPublisher = Quote-Value $script:publisherPath
            if (-not $decoded.StartsWith('& ' + $quotedPublisher + ' ')) { continue }
            if ($decoded -notmatch "\*>\s+'((?:[^']|'')+)'\s*;") { continue }
            $path = $Matches[1].Replace("''", "'")
            $worker = Get-Process -Id $process.ProcessId -ErrorAction Stop
            return @{ Worker = $worker; LogFile = $path }
        } catch { continue }
    }
    return $null
}
function Attach-RunningPublisher {
    $running = Find-RunningPublisher
    if (-not $running) { return $false }
    $script:worker = $running.Worker
    $script:logFile = $running.LogFile
    $script:attachedWorker = $true
    $publish.Enabled = $false
    $retry.Enabled = $true
    $logBox.Text = 'Hay una publicacion en curso. Recuperando su estado...'
    return $true
}
function Start-Publish {
    if (Attach-RunningPublisher) { return }
    if (-not $buildBox.Text) {
        [void][Windows.Forms.MessageBox]::Show('Selecciona la carpeta del build.'); return
    }
    try {
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $settingsPath))
        [IO.File]::WriteAllText($settingsPath, (@{ buildDirectory = $buildBox.Text } | ConvertTo-Json), (New-Object Text.UTF8Encoding($false)))
    } catch { }
    $work = Join-Path ([IO.Path]::GetTempPath()) ('RearviewPublisher-' + [guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($work)
    $noteFile = Join-Path $work 'notes.md'
    $script:logFile = Join-Path $work 'publisher.log'
    [IO.File]::WriteAllText($noteFile, $notesBox.Text, (New-Object Text.UTF8Encoding($false)))
    $command = '& ' + (Quote-Value $script:publisherPath) + ' -BuildDirectory ' + (Quote-Value $buildBox.Text) + ' -Repository ' + (Quote-Value $repoBox.Text) + ' -NotesFile ' + (Quote-Value $noteFile)
    if ($versionBox.Text.Trim()) { $command += ' -Version ' + (Quote-Value $versionBox.Text.Trim()) }
    $command += ' -Publish'
    $command += ' *> ' + (Quote-Value $script:logFile) + '; exit $LASTEXITCODE'
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
    $script:worker = Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-EncodedCommand',$encoded) -WindowStyle Hidden -PassThru
    $script:attachedWorker = $false
    $publish.Enabled = $false; $retry.Enabled = $true; $logBox.Text = 'Iniciando...'
}
$publish.Add_Click({ Start-Publish })
$retry.Add_Click({
    $isRunning = $script:worker -and -not $script:worker.HasExited
    if (-not $script:logFile) { return }
    try {
        $stream = [IO.File]::Open($script:logFile, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        try { $reader = New-Object IO.StreamReader($stream, $true); try { $currentLog = $reader.ReadToEnd() } finally { $reader.Dispose() } } finally { $stream.Dispose() }
        if ($currentLog -notmatch '(?m)^Preparado: ([^\r\n]+)' -or $currentLog -notmatch 'Subiendo ZIP, manifiesto|Creando borrador en GitHub|Intento [1-5] de 5:' -or $currentLog -match 'Activando la nueva version|PUBLICADO:') { throw 'No hay un borrador con paquete preparado disponible para reintentar.' }
        if ($isRunning -and $currentLog -notmatch 'Subiendo ZIP, manifiesto|Intento [1-5] de 5:') { throw 'El publicador esta creando el borrador. Espera unos segundos y vuelve a intentar.' }
        $null = $currentLog -match '(?m)^Preparado: ([^\r\n]+)'
        $prepared = $Matches[1].Trim()
        $manifestPath = Join-Path $prepared 'latest.json'
        if (Test-Path -LiteralPath (Join-Path $prepared 'incremental.json') -PathType Leaf) { $manifestPath = Join-Path $prepared 'incremental.json' }
        $preparedManifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
        $packageSuffix = if ($manifestPath.EndsWith('incremental.json')) { '-delta.zip' } else { '-windows.zip' }
        if ($preparedManifest.version -notmatch '^\d+\.\d+\.\d+$' -or -not (Test-Path -LiteralPath (Join-Path $prepared ("Rearview-v" + $preparedManifest.version + $packageSuffix)) -PathType Leaf)) { throw 'No se encontro un paquete preparado valido.' }
        if ($isRunning) {
            $workerId = $script:worker.Id
            # Windows puede crear un conhost.exe para el proceso oculto; no es una subida.
            $children = @(Get-CimInstance Win32_Process -Filter "ParentProcessId = $workerId" -ErrorAction Stop | Where-Object { $_.Name -ne 'conhost.exe' })
            foreach ($child in $children) {
                if ($child.Name -ne 'gh.exe' -or $child.CommandLine -notmatch ('release\s+(create|upload)\s+v' + [regex]::Escape($preparedManifest.version) + '(\s|$)')) { throw 'El publicador esta verificando o publicando. Espera unos segundos y vuelve a intentar.' }
            }
            Stop-Process -Id $workerId -ErrorAction Stop
            foreach ($child in $children) { Stop-Process -Id $child.ProcessId -ErrorAction SilentlyContinue }
            foreach ($child in $children) { Wait-Process -Id $child.ProcessId -Timeout 10 -ErrorAction SilentlyContinue; if (Get-Process -Id $child.ProcessId -ErrorAction SilentlyContinue) { throw 'No se pudo detener la subida anterior.' } }
        }
        if ($script:worker) { $script:worker.Dispose(); $script:worker = $null }
        $work = Join-Path ([IO.Path]::GetTempPath()) ('RearviewPublisher-' + [guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($work)
        $script:logFile = Join-Path $work 'publisher.log'
        $command = '& ' + (Quote-Value $script:publisherPath) + ' -ResumeDirectory ' + (Quote-Value $prepared) + ' *> ' + (Quote-Value $script:logFile) + '; exit $LASTEXITCODE'
        $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
        $script:worker = Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-EncodedCommand',$encoded) -WindowStyle Hidden -PassThru
        $script:attachedWorker = $false
        $publish.Enabled = $false; $retry.Enabled = $true
        $logBox.Text = 'Reanudando la publicacion y verificando el paquete...'
    } catch { [void][Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Publicador de Rearview') }
})
$timer = New-Object Windows.Forms.Timer
$timer.Interval = 600
$timer.Add_Tick({
    if ($script:worker) {
        if (Test-Path -LiteralPath $script:logFile) {
            try {
                # PowerShell mantiene el archivo abierto mientras ejecuta el publicador.
                # Permitir escrituras compartidas para mostrar el avance en tiempo real.
                $stream = [IO.File]::Open($script:logFile, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
                try {
                    $reader = New-Object IO.StreamReader($stream, $true)
                    try { $content = $reader.ReadToEnd() } finally { $reader.Dispose() }
                } finally { $stream.Dispose() }
                $display = "Hay una publicacion en curso:`r`n`r`n" + $content
                if ($display -ne $logBox.Text) {
                    $logBox.Text = $display; $logBox.SelectionStart = $logBox.Text.Length; $logBox.ScrollToCaret()
                }
            } catch { }
        }
        if ($script:worker.HasExited) {
            $logBox.Text = $logBox.Text -replace '^Hay una publicacion en curso:\r?\n\r?\n', ''
            if ($script:attachedWorker) {
                if ($content -match 'PUBLICADO:') { $logBox.AppendText("`r`nProceso terminado: publicacion completada.") }
                else { $logBox.AppendText("`r`nEl proceso termino. Revisa el registro y GitHub para confirmar el resultado.") }
            } else { $logBox.AppendText("`r`nProceso terminado. Codigo: $($script:worker.ExitCode)") }
            $script:worker.Dispose(); $script:worker = $null
            $publish.Enabled = $true
            $retry.Enabled = $content -match '(?m)^Preparado: ' -and $content -match 'Creando borrador en GitHub|Subiendo ZIP, manifiesto|Intento [1-5] de 5:' -and $content -notmatch 'Activando la nueva version|PUBLICADO:'
        }
    }
})
if (-not (Attach-RunningPublisher)) {
    # Recupera el ultimo intento fallido aunque la ventana se haya cerrado.
    $recent = Get-ChildItem -LiteralPath ([IO.Path]::GetTempPath()) -Directory -Filter 'RearviewPublisher-*' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($recent) {
        $recentLog = Join-Path $recent.FullName 'publisher.log'
        try {
            $recentContent = [IO.File]::ReadAllText($recentLog)
            if ($recentContent -match '(?m)^Preparado: ' -and $recentContent -match 'Creando borrador en GitHub|Subiendo ZIP, manifiesto|Intento [1-5] de 5:' -and $recentContent -notmatch 'Activando la nueva version|PUBLICADO:') {
                $script:logFile = $recentLog
                $logBox.Text = "Ultimo intento incompleto; puedes reintentarlo:`r`n`r`n" + $recentContent
                $retry.Enabled = $true
            }
        } catch { }
    }
}
$timer.Start()
[void]$form.ShowDialog()
$timer.Dispose(); $form.Dispose()
