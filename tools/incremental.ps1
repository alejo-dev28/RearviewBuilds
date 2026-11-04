function Get-ZipHashes([string]$Archive) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $hashes = @{}
    $zip = [IO.Compression.ZipFile]::OpenRead($Archive)
    try {
        foreach ($entry in $zip.Entries) {
            if ($entry.FullName.EndsWith('/')) { continue }
            $name = $entry.FullName.Replace('\', '/')
            if ($hashes.ContainsKey($name)) { throw "La build anterior contiene archivos duplicados: $name" }
            $stream = $entry.Open(); $sha = [Security.Cryptography.SHA256]::Create()
            try { $hashes[$name] = ([BitConverter]::ToString($sha.ComputeHash($stream))).Replace('-', '').ToLowerInvariant() }
            finally { $sha.Dispose(); $stream.Dispose() }
        }
    } finally { $zip.Dispose() }
    return $hashes
}

function Get-IncrementalPlan([string]$Build, [hashtable]$BaseHashes) {
    $fileEntries = New-Object System.Collections.ArrayList
    $changed = New-Object System.Collections.ArrayList
    [long]$totalBytes = 0
    [long]$changedBytes = 0
    $root = (Resolve-Path -LiteralPath $Build).Path.TrimEnd('\') + '\'
    foreach ($file in @(Get-ChildItem -LiteralPath $Build -Recurse -Force -File)) {
        $relative = $file.FullName.Substring($root.Length).Replace('\', '/')
        if ($relative -in @('.installed-version', '.bytepunk-gateway')) { throw "El build contiene un archivo reservado: $relative" }
        $hash = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
        [void]$fileEntries.Add(@{path=$relative; sha256=$hash})
        $totalBytes += $file.Length
        if (-not $BaseHashes.ContainsKey($relative) -or $BaseHashes[$relative] -ne $hash) {
            [void]$changed.Add(@{path=$relative; full=$file.FullName})
            $changedBytes += $file.Length
        }
    }
    return @{files=@($fileEntries); changed=@($changed); changedCount=$changed.Count; changedBytes=$changedBytes; totalBytes=$totalBytes}
}

function Write-IncrementalArchive($Plan, [string]$OutputArchive) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $stream = [IO.File]::Open($OutputArchive, [IO.FileMode]::CreateNew)
    try {
        $zip = New-Object IO.Compression.ZipArchive($stream, [IO.Compression.ZipArchiveMode]::Create)
        try { foreach ($item in $Plan.changed) { [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $item.full, $item.path, [IO.Compression.CompressionLevel]::Optimal) } }
        finally { $zip.Dispose() }
    } finally { $stream.Dispose() }
}

function New-IncrementalPackage([string]$Build, [string]$BaseArchive, [string]$OutputArchive) {
    $plan = Get-IncrementalPlan $Build (Get-ZipHashes $BaseArchive)
    Write-IncrementalArchive $plan $OutputArchive
    return $plan
}
