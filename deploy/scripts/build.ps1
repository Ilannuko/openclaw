#Requires -Version 5.1
<#
.SYNOPSIS
    Build the OpenClaw agent Docker image.
.DESCRIPTION
    Builds the hardened Docker image from Dockerfile.agent using the repo root
    as build context. Supports optional Chromium install for browser automation.
.PARAMETER Tag
    Image tag (default: openclaw-agent:local)
.PARAMETER InstallBrowser
    Set to include Chromium + Xvfb (~300 MB larger image)
.PARAMETER NoCache
    Force a clean build with --no-cache
#>
[CmdletBinding()]
param(
    [string]$Tag = "openclaw-agent:local",
    [switch]$InstallBrowser,
    [switch]$NoCache
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

$DeployDir = Split-Path -Parent $PSScriptRoot  # deploy/
$RepoRoot  = Split-Path -Parent $DeployDir      # repo root

Write-Host "=== OpenClaw Docker Build ===" -ForegroundColor Cyan
Write-Host "  Image tag    : $Tag"
Write-Host "  Build context: $RepoRoot"
Write-Host "  Dockerfile   : $DeployDir\Dockerfile.agent"
Write-Host ""

# Build arguments
$buildArgs = @(
    "build",
    "-f", "$DeployDir/Dockerfile.agent",
    "-t", $Tag
)

if ($InstallBrowser) {
    $buildArgs += "--build-arg", "OPENCLAW_INSTALL_BROWSER=1"
    Write-Host "  [+] Including Chromium for browser automation" -ForegroundColor Yellow
}

if ($NoCache) {
    $buildArgs += "--no-cache"
    Write-Host "  [+] Building with --no-cache" -ForegroundColor Yellow
}

$buildArgs += $RepoRoot

Write-Host ""
Write-Host "Running: docker $($buildArgs -join ' ')" -ForegroundColor DarkGray
Write-Host ""

docker @buildArgs

if ($LASTEXITCODE -ne 0) {
    Write-Error "Docker build failed with exit code $LASTEXITCODE"
    exit $LASTEXITCODE
}

Write-Host ""
Write-Host "=== Build complete: $Tag ===" -ForegroundColor Green

# Show image size
docker image ls --format "table {{.Repository}}\t{{.Tag}}\t{{.Size}}\t{{.CreatedAt}}" $Tag
