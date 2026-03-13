#Requires -Version 5.1
<#
.SYNOPSIS
    Builds the Perpetuum Server solution and deploys to the live server folder.

.PARAMETER SkipBuild
    Skip the MSBuild step (use existing bin\x64\Release\Perpetuum.Server output).

.PARAMETER SkipBackup
    Skip backing up current server files before deploying.

.EXAMPLE
    .\deploy.ps1
    .\deploy.ps1 -SkipBuild
#>
param(
    [switch]$SkipBuild,
    [switch]$SkipBackup
)

$ErrorActionPreference = "Stop"

$SolutionDir  = $PSScriptRoot
$SolutionFile = Join-Path $SolutionDir "Perpetuum.sln"
$BuildOutput  = Join-Path $SolutionDir "bin\x64\Release\Perpetuum.Server"
$ServerDir    = "C:\PerpetuumServer"
$StagedDir    = Join-Path $ServerDir "Staged"

# Files/folders in the live server that must never be overwritten
$Preserve = @(
    "admincreds.json",
    "startserver.bat",
    "toggletrainingzone.bat",
    "toggletrainingzone.sql",
    "data",
    "license",
    "Staged"
)

# Additional build output folders to merge into the server dir
$ExtraSourceFolders = @(
    (Join-Path $SolutionDir "bin\x64\Release\Perpetuum.AdminTool")
)

# Files from the build output that should NOT be deployed
$ExcludeFromDeploy = @(
    "*.application",
    "*.manifest",
    "app.publish"
)

# ---------------------------------------------------------------------------
# Step 1: Build
# ---------------------------------------------------------------------------
if (-not $SkipBuild) {
    Write-Host "`n==> Finding MSBuild..." -ForegroundColor Cyan

    $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    if (-not (Test-Path $vswhere)) {
        Write-Error "vswhere.exe not found. Is Visual Studio installed?"
    }

    $vsPath = & $vswhere -latest -requires Microsoft.Component.MSBuild -property installationPath
    if (-not $vsPath) {
        Write-Error "Could not locate a Visual Studio installation with MSBuild."
    }

    $msbuild = Join-Path $vsPath "MSBuild\Current\Bin\MSBuild.exe"
    if (-not (Test-Path $msbuild)) {
        Write-Error "MSBuild.exe not found at: $msbuild"
    }

    Write-Host "==> Building solution (Release|Any CPU)..." -ForegroundColor Cyan
    & $msbuild $SolutionFile /p:Configuration=Release /p:Platform="Any CPU" /verbosity:minimal /nologo
    if ($LASTEXITCODE -ne 0) {
        Write-Error "MSBuild failed with exit code $LASTEXITCODE. Aborting deploy."
    }
    Write-Host "==> Build succeeded." -ForegroundColor Green
} else {
    Write-Host "==> Skipping build (using existing output)." -ForegroundColor Yellow
}

# ---------------------------------------------------------------------------
# Step 2: Verify build output exists
# ---------------------------------------------------------------------------
if (-not (Test-Path $BuildOutput)) {
    Write-Error "Build output folder not found: $BuildOutput"
}

if (-not (Test-Path (Join-Path $BuildOutput "Perpetuum.Server.exe"))) {
    Write-Error "Perpetuum.Server.exe not found in build output. Build may have failed."
}

# ---------------------------------------------------------------------------
# Step 3: Check if server process is running
# ---------------------------------------------------------------------------
$serverProc = Get-Process -Name "Perpetuum.Server" -ErrorAction SilentlyContinue
if ($serverProc) {
    Write-Warning "Perpetuum.Server.exe is currently running (PID $($serverProc.Id))."
    $answer = Read-Host "Stop the server and continue? [y/N]"
    if ($answer -notmatch '^[Yy]$') {
        Write-Host "Aborted." -ForegroundColor Red
        exit 1
    }
    $serverProc | Stop-Process -Force
    Start-Sleep -Seconds 2
    Write-Host "==> Server stopped." -ForegroundColor Yellow
}

# ---------------------------------------------------------------------------
# Step 4: Backup current server files
# ---------------------------------------------------------------------------
if (-not $SkipBackup) {
    $timestamp  = Get-Date -Format "yyyy-MM-dd_HH-mm-ss"
    $backupDir  = Join-Path $StagedDir $timestamp

    Write-Host "`n==> Backing up current server files to: $backupDir" -ForegroundColor Cyan
    New-Item -ItemType Directory -Path $backupDir -Force | Out-Null

    Get-ChildItem -Path $ServerDir -File | ForEach-Object {
        Copy-Item -Path $_.FullName -Destination $backupDir
    }
    Write-Host "==> Backup complete." -ForegroundColor Green
} else {
    Write-Host "==> Skipping backup." -ForegroundColor Yellow
}

# ---------------------------------------------------------------------------
# Step 5: Deploy files
# ---------------------------------------------------------------------------
Write-Host "`n==> Deploying files to: $ServerDir" -ForegroundColor Cyan

$deployed = 0
$skippedPreserve = 0
$skippedExclude = 0

Get-ChildItem -Path $BuildOutput | ForEach-Object {
    $item = $_

    # Skip excluded build artifacts (ClickOnce, etc.)
    foreach ($pattern in $ExcludeFromDeploy) {
        if ($item.Name -like $pattern) {
            $skippedExclude++
            return
        }
    }

    # Skip files/folders that must be preserved in the live server
    if ($Preserve -contains $item.Name) {
        $skippedPreserve++
        return
    }

    $dest = Join-Path $ServerDir $item.Name
    Copy-Item -Path $item.FullName -Destination $dest -Force -Recurse
    Write-Host "  Copied: $($item.Name)"
    $deployed++
}

# ---------------------------------------------------------------------------
# Step 6: Deploy AdminTool
# ---------------------------------------------------------------------------
foreach ($extraSource in $ExtraSourceFolders) {
    if (-not (Test-Path $extraSource)) {
        Write-Warning "Extra source folder not found, skipping: $extraSource"
        continue
    }
    Write-Host "`n==> Deploying extra folder: $extraSource" -ForegroundColor Cyan
    Get-ChildItem -Path $extraSource | ForEach-Object {
        $item = $_
        foreach ($pattern in $ExcludeFromDeploy) {
            if ($item.Name -like $pattern) { return }
        }
        if ($Preserve -contains $item.Name) { return }
        $dest = Join-Path $ServerDir $item.Name
        Copy-Item -Path $item.FullName -Destination $dest -Force -Recurse
        Write-Host "  Copied: $($item.Name)"
        $deployed++
    }
}

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
Write-Host "`n==> Deploy complete!" -ForegroundColor Green
Write-Host "    Files deployed : $deployed"
Write-Host "    Preserved      : $skippedPreserve (admincreds.json, data\, etc.)"
Write-Host "    Skipped        : $skippedExclude (ClickOnce artifacts)"
Write-Host "`nTo start the server: cd $ServerDir; .\startserver.bat" -ForegroundColor Cyan
