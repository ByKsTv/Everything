param (
    [string]$Url = (Read-Host 'Enter GitHub commit URL')
)

$ErrorActionPreference = 'Stop'
$Downloads = Join-Path $env:USERPROFILE 'Downloads'

# Extract repository owner, name and commit hash
$Pattern = '^https://github\.com/([^/]+)/([^/]+)/(?:commit/|pull/\d+/(?:changes|commits)/)([a-fA-F0-9]{7,40})(?:[/?#].*)?$'

if ($Url.Trim() -match $Pattern) {
    $Owner = $Matches[1]
    $Repo = $Matches[2]
    $Commit = $Matches[3]
} else {
    Write-Host 'Invalid GitHub commit URL.' -ForegroundColor Red
    exit 1
}

# Construct patch URL and output path
$DownloadUrl = "https://github.com/$Owner/$Repo/commit/$Commit.patch"
$OutputPath = Join-Path $Downloads "$Commit.patch"

# Download patch
try {
    Invoke-WebRequest -Uri $DownloadUrl -OutFile $OutputPath -UseBasicParsing
    Write-Host "Downloaded: $OutputPath" -ForegroundColor Green
} catch {
    Write-Host "Download failed: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
