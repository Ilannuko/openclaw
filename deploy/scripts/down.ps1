#Requires -Version 5.1
<#
.SYNOPSIS
    Stop and remove the OpenClaw deployment stack.
.DESCRIPTION
    Tears down all containers, networks. Optionally removes volumes.
.PARAMETER Volumes
    Also remove named volumes (qdrant_storage, openclaw_data). DATA LOSS!
.PARAMETER Prune
    Run docker system prune after teardown
#>
[CmdletBinding()]
param(
    [switch]$Volumes,
    [switch]$Prune
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

$DeployDir = Split-Path -Parent $PSScriptRoot

Write-Host "=== OpenClaw Stack — Stopping ===" -ForegroundColor Cyan

Push-Location $DeployDir
try {
    $composeArgs = @("compose", "down", "--remove-orphans")

    if ($Volumes) {
        Write-Host "[!] WARNING: Removing volumes — all Qdrant data and app data will be lost!" -ForegroundColor Red
        $confirm = Read-Host "Type YES to confirm volume removal"
        if ($confirm -ne "YES") {
            Write-Host "Aborted." -ForegroundColor Yellow
            exit 0
        }
        $composeArgs += "--volumes"
    }

    Write-Host "Running: docker $($composeArgs -join ' ')" -ForegroundColor DarkGray
    docker @composeArgs

    if ($LASTEXITCODE -ne 0) {
        Write-Error "docker compose down failed with exit code $LASTEXITCODE"
        exit $LASTEXITCODE
    }

    Write-Host ""
    Write-Host "=== Stack is down ===" -ForegroundColor Green

    if ($Prune) {
        Write-Host ""
        Write-Host "Running docker system prune..." -ForegroundColor Yellow
        docker system prune -f
    }
} finally {
    Pop-Location
}
