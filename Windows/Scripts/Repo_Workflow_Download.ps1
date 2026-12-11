# Repository configuration
$repo = 'owner/repo'
$runId = 'runID'
$folder = "logs-$runId"
$token = gh auth token

# Create output directory
New-Item -ItemType Directory -Force -Path $folder | Out-Null

# Retrieve ALL jobs, including previous attempts
$pages = gh api --paginate --slurp "repos/$repo/actions/runs/$runId/jobs?per_page=100&filter=all"

if ($LASTEXITCODE -ne 0) {
    throw 'Failed to retrieve jobs'
}

$jobs = @(($pages | ConvertFrom-Json) | ForEach-Object { $_.jobs })
$total = $jobs.Count

Write-Host "Found $total jobs" -ForegroundColor Cyan

if ($total -eq 0) {
    throw 'No jobs found'
}

# Save job metadata for diagnosis
$jobs | ConvertTo-Json -Depth 30 |
    Set-Content "$folder/jobs.json" -Encoding UTF8

$success = 0
$failed = @()
$i = 0

# Download every individual job log
foreach ($job in $jobs) {
    $i++
    $id = $job.id
    $name = $job.name -replace '[\\/:*?"<>|]', '_'

    if ($name.Length -gt 100) {
        $name = $name.Substring(0, 100)
    }

    $file = "$folder/$id-$name.txt"

    Write-Host "[$i/$total] Downloading $name"

    curl.exe -f -s -S -L --retry 3 `
        -H "Authorization: Bearer $token" `
        -H 'Accept: application/vnd.github+json' `
        "https://api.github.com/repos/$repo/actions/jobs/$id/logs" `
        -o "$file.tmp"

    if (($LASTEXITCODE -eq 0) -and
        (Test-Path "$file.tmp") -and
        ((Get-Item "$file.tmp").Length -gt 0)) {
        Move-Item "$file.tmp" $file -Force
        $success++
    } else {
        Write-Host "FAILED: $name" -ForegroundColor Red
        $failed += "$id - $name"
        Remove-Item "$file.tmp" -ErrorAction SilentlyContinue
    }
}

# Save download failures
$failed | Set-Content "$folder/download-failures.txt"

# Create a new ZIP archive locally
Compress-Archive -Path "$folder/*" `
    -DestinationPath "$folder.zip" -Force

# Print summary
Write-Host ''
Write-Host "Total jobs: $total"
Write-Host "Downloaded: $success" -ForegroundColor Green
Write-Host "Failed: $($failed.Count)"
Write-Host "Archive: $folder.zip" -ForegroundColor Cyan
