
param(
    [Parameter(Position = 0)]
    [string]$RunUrl
)

# ============================================================
# Get GitHub Actions run URL
# ============================================================

if ([string]::IsNullOrWhiteSpace($RunUrl)) {
    $RunUrl = Read-Host 'Enter the GitHub Actions run URL'
}

$RunUrl = $RunUrl.Trim()

# Validate URL and extract repository and run ID
$pattern = '^https://github\.com/(?<repo>[\w.-]+/[\w.-]+)/actions/runs/(?<runId>\d+)/?(?:[?#].*)?$'

if ($RunUrl -notmatch $pattern) {
    throw 'Invalid GitHub Actions run URL. Expected: https://github.com/owner/repo/actions/runs/runID'
}

# ============================================================
# Repository configuration
# ============================================================

$repo = $Matches['repo']
$runId = $Matches['runId']

$downloads = Join-Path $env:USERPROFILE 'Downloads'
$folder = Join-Path $downloads "logs-$runId"

# Avoid mixing logs with previous downloads
$suffix = 1

while ((Test-Path $folder) -or (Test-Path "$folder.zip")) {
    $folder = Join-Path $downloads "logs-$runId-$suffix"
    $suffix++
}

# Check required tools
if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
    throw 'GitHub CLI (gh) is not installed.'
}

if (-not (Get-Command curl.exe -ErrorAction SilentlyContinue)) {
    throw 'curl.exe is not installed.'
}

# Retrieve GitHub authentication token
$token = gh auth token --hostname github.com

if (($LASTEXITCODE -ne 0) -or
    [string]::IsNullOrWhiteSpace($token)) {
    throw 'GitHub authentication failed. Please run: gh auth login'
}

# Display configuration
Write-Host ''
Write-Host '========================================' -ForegroundColor Cyan
Write-Host ' GitHub Actions Log Downloader' -ForegroundColor Cyan
Write-Host '========================================' -ForegroundColor Cyan
Write-Host "Repository: $repo"
Write-Host "Run ID:     $runId"
Write-Host "Output:     $folder"
Write-Host ''

# ============================================================
# Create output directory
# ============================================================

New-Item -ItemType Directory -Force -Path $folder `
    -ErrorAction Stop | Out-Null

# ============================================================
# Retrieve ALL jobs, including previous attempts
# ============================================================

Write-Host 'Retrieving workflow jobs...' -ForegroundColor Cyan

$pages = gh api --hostname github.com --paginate --slurp `
    "repos/$repo/actions/runs/$runId/jobs?per_page=100&filter=all"

if ($LASTEXITCODE -ne 0) {
    throw 'Failed to retrieve jobs.'
}

$jobs = @(
    ($pages -join "`n" | ConvertFrom-Json -ErrorAction Stop) |
        ForEach-Object { $_.jobs }
)

$total = $jobs.Count

Write-Host "Found $total jobs" -ForegroundColor Cyan

if ($total -eq 0) {
    throw 'No jobs found.'
}

# ============================================================
# Save job metadata for diagnosis
# ============================================================

ConvertTo-Json -InputObject $jobs -Depth 30 |
    Set-Content -LiteralPath "$folder/jobs.json" `
        -Encoding UTF8 -ErrorAction Stop

$success = 0
$failed = @()
$i = 0

# ============================================================
# Download every individual job log
# ============================================================

foreach ($job in $jobs) {
    $i++
    $id = $job.id

    # Remove invalid Windows filename characters
    $name = $job.name -replace '[\\/:*?"<>|\x00-\x1F]', '_'

    # Limit filename length
    if ($name.Length -gt 100) {
        $name = $name.Substring(0, 100)
    }

    $file = Join-Path $folder "$id-$name.txt"
    $tempFile = "$file.tmp"

    $percent = [int](($i / $total) * 100)

    Write-Progress `
        -Activity 'Downloading GitHub Actions logs' `
        -Status "[$i/$total] $name" `
        -PercentComplete $percent

    Write-Host "[$i/$total] Downloading $name"

    curl.exe -f -s -S -L --retry 3 `
        -H "Authorization: Bearer $token" `
        -H 'Accept: application/vnd.github+json' `
        "https://api.github.com/repos/$repo/actions/jobs/$id/logs" `
        -o "$tempFile"

    $curlExitCode = $LASTEXITCODE

    if (($curlExitCode -eq 0) -and
        (Test-Path -LiteralPath $tempFile) -and
        ((Get-Item -LiteralPath $tempFile).Length -gt 0)) {

        Move-Item -LiteralPath $tempFile `
            -Destination $file -Force -ErrorAction Stop

        $success++

        Write-Host "SUCCESS: $name" -ForegroundColor Green

    } else {

        Write-Host "FAILED: $name" -ForegroundColor Red

        $failed += "$id - $name"

        Remove-Item -LiteralPath $tempFile `
            -ErrorAction SilentlyContinue
    }
}

Write-Progress `
    -Activity 'Downloading GitHub Actions logs' `
    -Completed

# ============================================================
# Save download failures
# ============================================================

$failed -join [Environment]::NewLine |
    Set-Content -LiteralPath "$folder/download-failures.txt" `
        -Encoding UTF8 -ErrorAction Stop

# ============================================================
# Create ZIP archive
# ============================================================

$zipFile = "$folder.zip"

Write-Host ''
Write-Host 'Creating ZIP archive...' -ForegroundColor Cyan

Compress-Archive `
    -Path "$folder/*" `
    -DestinationPath $zipFile `
    -Force `
    -ErrorAction Stop

# ============================================================
# Print summary
# ============================================================

Write-Host ''
Write-Host '========================================' -ForegroundColor Cyan
Write-Host ' Download Summary' -ForegroundColor Cyan
Write-Host '========================================' -ForegroundColor Cyan

Write-Host "Repository:  $repo"
Write-Host "Run ID:      $runId"
Write-Host "Total jobs:  $total"
Write-Host "Downloaded:  $success" -ForegroundColor Green

if ($failed.Count -gt 0) {
    Write-Host "Failed:      $($failed.Count)" -ForegroundColor Red
} else {
    Write-Host 'Failed:      0' -ForegroundColor Green
}

Write-Host ''
Write-Host "Logs folder: $folder" -ForegroundColor Cyan
Write-Host "ZIP archive: $zipFile" -ForegroundColor Cyan
Write-Host ''

if ($failed.Count -eq 0) {
    Write-Host 'All logs downloaded successfully!' -ForegroundColor Green
} else {
    Write-Host 'Download completed with errors.' -ForegroundColor Yellow
    Write-Host 'See download-failures.txt for details.'
}
