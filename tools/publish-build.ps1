param(
    [Parameter(Mandatory = $true)]
    [string]$Version,

    [Parameter(Mandatory = $true)]
    [string]$GithubUser,

    [string]$Repo = "RearviewBuilds"
)

$tag = "v$Version"
$releaseBaseUrl = "https://github.com/$GithubUser/$Repo/releases/download/$tag"

Write-Host "Release tag: $tag"
Write-Host "Windows asset URL: $releaseBaseUrl/Rearview-$tag-windows.zip"
Write-Host "Linux asset URL:   $releaseBaseUrl/Rearview-$tag-linux.zip"
Write-Host "Mac asset URL:     $releaseBaseUrl/Rearview-$tag-mac.zip"
Write-Host ""
Write-Host "Despues de subir los .zip a GitHub Releases, actualiza latest.json y manifests/$tag.json."
