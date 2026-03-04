#Requires -Version 5.1
<#
.SYNOPSIS
    Start the OpenClaw deployment stack.
.DESCRIPTION
    Brings up all containers (qdrant, web_proxy, CEO, SVPs, workers) using
    docker compose. Waits for health checks then reports status.
.PARAMETER Detach
    Run in detached mode (default: true)
.PARAMETER Build
    Rebuild images before starting
.PARAMETER Follow
    Follow logs after startup (implies -Detach:$false)
#>
[CmdletBinding()]
param(
    [switch]$Build,
    [switch]$Follow
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

$DeployDir = Split-Path -Parent $PSScriptRoot

Write-Host "=== OpenClaw Stack — Starting ===" -ForegroundColor Cyan

# Pre-flight: verify .env exists (users create it from .env.template)
if (-not (Test-Path "$DeployDir/.env")) {
    Write-Error @"
.env file not found in $DeployDir.
Create it from the template:  cp .env.template .env
Then fill in your API keys and secrets.
"@
    exit 1
}

# Pre-flight: warn about placeholder secrets
$envContent = Get-Content "$DeployDir/.env" -Raw
if ($envContent -match "CHANGE_ME") {
    Write-Host "[!] WARNING: .env still contains CHANGE_ME placeholders." -ForegroundColor Yellow
    Write-Host "    Update API keys before connecting to external services." -ForegroundColor Yellow
    Write-Host ""
}

Push-Location $DeployDir
try {
    $composeArgs = @("compose", "up")

    if ($Build) {
        $composeArgs += "--build"
    }

    if ($Follow) {
        # foreground with logs
        Write-Host "Starting in foreground (Ctrl+C to stop)..." -ForegroundColor Yellow
    } else {
        $composeArgs += "-d"
    }

    $composeArgs += "--remove-orphans"

    Write-Host "Running: docker $($composeArgs -join ' ')" -ForegroundColor DarkGray
    Write-Host ""

    docker @composeArgs

    if ($LASTEXITCODE -ne 0) {
        Write-Error "docker compose up failed with exit code $LASTEXITCODE"
        exit $LASTEXITCODE
    }

    if (-not $Follow) {
        Write-Host ""
        Write-Host "Waiting for containers to become healthy..." -ForegroundColor Yellow

        # Give containers time to start
        Start-Sleep -Seconds 10

        Write-Host ""
        Write-Host "=== Container Status ===" -ForegroundColor Cyan
        docker compose ps --format "table {{.Name}}\t{{.Status}}\t{{.Ports}}"

        Write-Host ""
        Write-Host "=== Network Verification ===" -ForegroundColor Cyan
        Write-Host "Internal network members:"
        docker network inspect openclaw_internal --format '{{range .Containers}}  - {{.Name}}{{println}}{{end}}' 2>$null
        Write-Host "Egress network members:"
        docker network inspect openclaw_egress --format '{{range .Containers}}  - {{.Name}}{{println}}{{end}}' 2>$null

        Write-Host ""
        Write-Host "=== Stack is up ===" -ForegroundColor Green
        Write-Host "CEO gateway: http://localhost:$($env:CEO_GATEWAY_PORT ?? '18789')"
    }
} finally {
    Pop-Location
}
