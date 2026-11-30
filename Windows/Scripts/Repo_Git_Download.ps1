
param(
    [Parameter(Mandatory)]
    [string]$RepoUrl
)

$ErrorActionPreference = 'Stop'

$DownloadsDir = Join-Path $HOME 'Downloads'

# Extract repository name (supports HTTPS and SSH URLs)
$RepoName = (($RepoUrl.Trim() -replace '[?#].*$', '').TrimEnd('/') -split '[:/]')[-1] -replace '\.git$', ''

if ([string]::IsNullOrWhiteSpace($RepoName)) {
    throw 'Could not determine repository name from URL.'
}

$RepoPath = Join-Path $DownloadsDir $RepoName
$ZipPath = Join-Path $DownloadsDir "${RepoName}-with-git.zip"

# Ensure Downloads exists
New-Item -ItemType Directory -Path $DownloadsDir -Force | Out-Null

# --------------------------------------------------
# 1. Clone once, reuse afterwards
# --------------------------------------------------

if (-not (Test-Path -LiteralPath $RepoPath)) {

    Write-Host "Cloning repository: $RepoName"

    & git clone $RepoUrl $RepoPath

    if ($LASTEXITCODE -ne 0) {
        throw 'Git clone failed.'
    }
} else {
    Write-Host "Using existing repository: $RepoName"
}

# --------------------------------------------------
# 2. Validate existing repository and remote
# --------------------------------------------------

$ExistingUrl = & git -C $RepoPath remote get-url origin

if ($LASTEXITCODE -ne 0) {
    throw 'Existing directory is not a valid Git repository with an origin remote.'
}

if ($ExistingUrl.Trim().TrimEnd('/') -ne $RepoUrl.Trim().TrimEnd('/')) {
    throw "Repository URL mismatch. Expected: $RepoUrl ; Found: $ExistingUrl"
}

# --------------------------------------------------
# 3. Ensure working tree is clean
# --------------------------------------------------

$WorkingTreeStatus = & git -C $RepoPath status --porcelain

if ($LASTEXITCODE -ne 0) {
    throw 'Could not check Git working tree status.'
}

if ($WorkingTreeStatus) {
    throw 'Repository has local modifications. Commit or stash them before updating.'
}

# --------------------------------------------------
# 4. Fetch upstream changes
# --------------------------------------------------

$UpstreamRef = & git -C $RepoPath rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>$null

if ($LASTEXITCODE -ne 0 -or -not $UpstreamRef) {
    throw 'Current branch does not have a configured upstream.'
}

$UpstreamRef = $UpstreamRef.Trim()

Write-Host "Fetching upstream: $UpstreamRef"

& git -C $RepoPath fetch --prune

if ($LASTEXITCODE -ne 0) {
    throw 'Git fetch failed.'
}

# --------------------------------------------------
# 5. Update local branch to upstream
# --------------------------------------------------

Write-Host "Updating local branch from $UpstreamRef"

& git -C $RepoPath merge --ff-only $UpstreamRef

if ($LASTEXITCODE -ne 0) {
    throw 'Could not fast-forward to upstream. Check for local commits or branch divergence.'
}

# --------------------------------------------------
# 6. Create ZIP including .git
# --------------------------------------------------

Write-Host 'Creating ZIP archive...'

# Temporary ZIP prevents overwriting the existing archive
# until the new archive has been successfully created.
$TempZipPath = Join-Path $DownloadsDir "$RepoName-with-git.$([guid]::NewGuid().ToString('N')).zip"

try {
    & tar.exe -a -c -f $TempZipPath -C $DownloadsDir $RepoName

    if ($LASTEXITCODE -ne 0) {
        throw 'ZIP creation failed.'
    }

    # Replace previous ZIP
    Move-Item -LiteralPath $TempZipPath -Destination $ZipPath -Force

    Write-Host "ZIP successfully created: $ZipPath"
} finally {
    # Clean up temporary archive if necessary
    if (Test-Path -LiteralPath $TempZipPath) {
        Remove-Item -LiteralPath $TempZipPath -Force
    }
}
