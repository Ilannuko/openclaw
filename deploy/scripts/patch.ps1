#Requires -Version 5.1
<#
.SYNOPSIS
    Patch and update all OpenClaw Docker images, rebuild, and re-audit.
.DESCRIPTION
    1. Pulls latest base images (node, qdrant, squid)
    2. Rebuilds the openclaw-agent image
    3. Recreates containers with updated images
    4. Reruns the security audit
.PARAMETER Tag
    Image tag for openclaw-agent (default: openclaw-agent:local)
.PARAMETER SkipAudit
    Skip the post-patch audit
#>
[CmdletBinding()]
param(
    [string]$Tag = "openclaw-agent:local",
    [switch]$SkipAudit
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

$ScriptDir = $PSScriptRoot
$DeployDir = Split-Path -Parent $ScriptDir

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host " OpenClaw Patch & Update" -ForegroundColor Cyan
Write-Host " $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')" -ForegroundColor DarkGray
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

# ── Step 1: Pull latest base images ────────────────────────────────────────
Write-Host "--- Step 1: Pulling latest base images ---" -ForegroundColor White

$images = @(
    "node:22-bookworm-slim",
    "qdrant/qdrant:v1.13.2",
    "ubuntu/squid:6.6-24.04_edge"
)

foreach ($img in $images) {
    Write-Host "  Pulling $img ..." -ForegroundColor DarkGray
    docker pull $img
    if ($LASTEXITCODE -ne 0) {
        Write-Warning "Failed to pull $img — continuing with cached version"
    }
}

Write-Host ""

# ── Step 2: Rebuild openclaw-agent image ───────────────────────────────────
Write-Host "--- Step 2: Rebuilding openclaw-agent image ---" -ForegroundColor White

& "$ScriptDir/build.ps1" -Tag $Tag -NoCache

if ($LASTEXITCODE -ne 0) {
    Write-Error "Build failed — aborting patch"
    exit 1
}

Write-Host ""

# ── Step 3: Recreate containers ────────────────────────────────────────────
Write-Host "--- Step 3: Recreating containers with updated images ---" -ForegroundColor White

Push-Location $DeployDir
try {
    # Check if stack is running
    $running = docker compose ps --format "{{.Name}}" 2>$null
    if ($running) {
        Write-Host "  Stopping existing stack..." -ForegroundColor DarkGray
        docker compose down --remove-orphans

        Write-Host "  Starting updated stack..." -ForegroundColor DarkGray
        docker compose up -d --remove-orphans --force-recreate

        if ($LASTEXITCODE -ne 0) {
            Write-Error "Failed to restart stack"
            exit 1
        }

        Write-Host "  Waiting for health checks..." -ForegroundColor DarkGray
        Start-Sleep -Seconds 15

        Write-Host ""
        Write-Host "  Container status:" -ForegroundColor White
        docker compose ps --format "table {{.Name}}\t{{.Status}}\t{{.Image}}"
    } else {
        Write-Host "  Stack is not running — skipping container recreation" -ForegroundColor Yellow
        Write-Host "  Run up.ps1 to start the stack with updated images" -ForegroundColor Yellow
    }
} finally {
    Pop-Location
}

Write-Host ""

# ── Step 4: Rerun security audit ──────────────────────────────────────────
if ($SkipAudit) {
    Write-Host "--- Step 4: Security audit SKIPPED (-SkipAudit) ---" -ForegroundColor Yellow
} else {
    Write-Host "--- Step 4: Running post-patch security audit ---" -ForegroundColor White
    & "$ScriptDir/audit.ps1" -ImageTag $Tag
}

Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host " Patch complete" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Cyan
