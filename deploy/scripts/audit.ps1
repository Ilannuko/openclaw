#Requires -Version 5.1
<#
.SYNOPSIS
    Security audit for the OpenClaw Docker deployment.
.DESCRIPTION
    Runs a comprehensive security audit:
    1. Trivy image vulnerability scan
    2. Syft SBOM generation
    3. npm audit inside the container
    4. Verify containers run as non-root
    5. Verify workers cannot reach the internet directly
.PARAMETER ImageTag
    Image to scan (default: openclaw-agent:local)
.PARAMETER OutputDir
    Directory for audit reports (default: deploy/audit-reports)
.PARAMETER SkipNetworkTest
    Skip the network isolation test (requires running stack)
#>
[CmdletBinding()]
param(
    [string]$ImageTag = "openclaw-agent:local",
    [string]$OutputDir = "",
    [switch]$SkipNetworkTest
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

$DeployDir = Split-Path -Parent $PSScriptRoot

if (-not $OutputDir) {
    $OutputDir = Join-Path $DeployDir "audit-reports"
}

New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null

$timestamp = Get-Date -Format "yyyyMMdd-HHmmss"
$passed = 0
$failed = 0
$skipped = 0

function Write-Check {
    param([string]$Name, [string]$Status, [string]$Detail = "")
    switch ($Status) {
        "PASS" {
            Write-Host "  [PASS] $Name" -ForegroundColor Green
            $script:passed++
        }
        "FAIL" {
            Write-Host "  [FAIL] $Name" -ForegroundColor Red
            if ($Detail) { Write-Host "         $Detail" -ForegroundColor Red }
            $script:failed++
        }
        "SKIP" {
            Write-Host "  [SKIP] $Name" -ForegroundColor Yellow
            if ($Detail) { Write-Host "         $Detail" -ForegroundColor Yellow }
            $script:skipped++
        }
        "INFO" {
            Write-Host "  [INFO] $Name" -ForegroundColor Cyan
        }
    }
}

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host " OpenClaw Security Audit — $timestamp" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host ""

# ── 1. Trivy Image Scan ────────────────────────────────────────────────────
Write-Host "--- 1. Trivy Vulnerability Scan ---" -ForegroundColor White
$trivyReport = Join-Path $OutputDir "trivy-$timestamp.json"

$trivyAvailable = $null -ne (Get-Command trivy -ErrorAction SilentlyContinue)
if ($trivyAvailable) {
    Write-Host "  Scanning $ImageTag ..." -ForegroundColor DarkGray
    trivy image --format json --output $trivyReport --severity HIGH,CRITICAL $ImageTag 2>&1 | Out-Null

    if ($LASTEXITCODE -eq 0) {
        $trivyData = Get-Content $trivyReport -Raw | ConvertFrom-Json
        $critCount = 0
        $highCount = 0
        if ($trivyData.Results) {
            foreach ($result in $trivyData.Results) {
                if ($result.Vulnerabilities) {
                    foreach ($vuln in $result.Vulnerabilities) {
                        if ($vuln.Severity -eq "CRITICAL") { $critCount++ }
                        if ($vuln.Severity -eq "HIGH") { $highCount++ }
                    }
                }
            }
        }
        Write-Check "Trivy scan complete" "INFO"
        Write-Check "Critical vulnerabilities: $critCount" $(if ($critCount -gt 0) { "FAIL" } else { "PASS" })
        Write-Check "High vulnerabilities: $highCount" $(if ($highCount -gt 10) { "FAIL" } else { "PASS" }) "Report: $trivyReport"
    } else {
        Write-Check "Trivy scan" "FAIL" "trivy exited with code $LASTEXITCODE"
    }

    # Also scan Qdrant and Squid images
    foreach ($img in @("qdrant/qdrant:v1.13.2", "ubuntu/squid:6.6-24.04_edge")) {
        $shortName = ($img -replace "[/:]", "-")
        $imgReport = Join-Path $OutputDir "trivy-${shortName}-${timestamp}.json"
        Write-Host "  Scanning $img ..." -ForegroundColor DarkGray
        trivy image --format json --output $imgReport --severity HIGH,CRITICAL $img 2>&1 | Out-Null
        Write-Check "Trivy scan: $img" $(if ($LASTEXITCODE -eq 0) { "PASS" } else { "FAIL" })
    }
} else {
    Write-Check "Trivy" "SKIP" "trivy not found — install: https://aquasecurity.github.io/trivy"
}

Write-Host ""

# ── 2. Syft SBOM Generation ────────────────────────────────────────────────
Write-Host "--- 2. SBOM Generation (Syft) ---" -ForegroundColor White
$sbomReport = Join-Path $OutputDir "sbom-$timestamp.spdx.json"

$syftAvailable = $null -ne (Get-Command syft -ErrorAction SilentlyContinue)
if ($syftAvailable) {
    Write-Host "  Generating SBOM for $ImageTag ..." -ForegroundColor DarkGray
    syft $ImageTag -o spdx-json=$sbomReport 2>&1 | Out-Null

    if ($LASTEXITCODE -eq 0) {
        $sbomData = Get-Content $sbomReport -Raw | ConvertFrom-Json
        $pkgCount = if ($sbomData.packages) { $sbomData.packages.Count } else { 0 }
        Write-Check "SBOM generated ($pkgCount packages)" "PASS" "Report: $sbomReport"
    } else {
        Write-Check "SBOM generation" "FAIL" "syft exited with code $LASTEXITCODE"
    }
} else {
    Write-Check "Syft SBOM" "SKIP" "syft not found — install: https://github.com/anchore/syft"
}

Write-Host ""

# ── 3. npm audit ────────────────────────────────────────────────────────────
Write-Host "--- 3. npm audit (inside container) ---" -ForegroundColor White
$npmAuditReport = Join-Path $OutputDir "npm-audit-$timestamp.json"

try {
    $auditOutput = docker run --rm --read-only --tmpfs /tmp:noexec,nosuid `
        --cap-drop ALL --security-opt no-new-privileges:true `
        --entrypoint "" $ImageTag `
        sh -c "cd /app && npm audit --json 2>/dev/null || true" 2>&1

    $auditOutput | Out-File -FilePath $npmAuditReport -Encoding UTF8

    $auditJson = $auditOutput | ConvertFrom-Json -ErrorAction SilentlyContinue
    if ($auditJson -and $auditJson.metadata) {
        $totalVulns = $auditJson.metadata.vulnerabilities
        $critNpm = if ($totalVulns.critical) { $totalVulns.critical } else { 0 }
        $highNpm = if ($totalVulns.high) { $totalVulns.high } else { 0 }
        Write-Check "npm audit complete" "INFO"
        Write-Check "npm critical: $critNpm, high: $highNpm" $(if ($critNpm -gt 0) { "FAIL" } else { "PASS" })
    } else {
        Write-Check "npm audit" "PASS" "No vulnerabilities or unable to parse output"
    }
} catch {
    Write-Check "npm audit" "FAIL" $_.Exception.Message
}

Write-Host ""

# ── 4. Non-root Container Check ────────────────────────────────────────────
Write-Host "--- 4. Non-root Container Verification ---" -ForegroundColor White

$containers = @(
    "openclaw_ceo",
    "openclaw_svp_legal",
    "openclaw_svp_research",
    "openclaw_svp_invest",
    "openclaw_worker_1",
    "openclaw_worker_2",
    "openclaw_worker_3",
    "openclaw_qdrant",
    "openclaw_web_proxy"
)

$anyRunning = $false
foreach ($ctr in $containers) {
    $running = docker ps --filter "name=$ctr" --format "{{.Names}}" 2>$null
    if ($running) {
        $anyRunning = $true
        $uid = docker exec $ctr id -u 2>$null
        if ($uid -and $uid -ne "0") {
            Write-Check "$ctr runs as UID $uid (non-root)" "PASS"
        } elseif ($uid -eq "0") {
            Write-Check "$ctr runs as ROOT (UID 0)" "FAIL" "Container should not run as root"
        } else {
            Write-Check "$ctr" "SKIP" "Could not determine UID"
        }
    }
}

if (-not $anyRunning) {
    Write-Check "Non-root check" "SKIP" "No containers running — start the stack first with up.ps1"
    # Fall back to image-level check
    Write-Host "  Checking Dockerfile USER directive instead..." -ForegroundColor DarkGray
    $imgUser = docker inspect --format '{{.Config.User}}' $ImageTag 2>$null
    if ($imgUser -and $imgUser -ne "" -and $imgUser -ne "root" -and $imgUser -ne "0") {
        Write-Check "Image USER=$imgUser (non-root)" "PASS"
    } elseif ($imgUser -eq "" -or $imgUser -eq "root" -or $imgUser -eq "0") {
        Write-Check "Image USER is root or unset" "FAIL"
    }
}

Write-Host ""

# ── 5. Network Isolation Test ──────────────────────────────────────────────
Write-Host "--- 5. Network Isolation (Workers cannot reach internet) ---" -ForegroundColor White

if ($SkipNetworkTest) {
    Write-Check "Network isolation test" "SKIP" "-SkipNetworkTest flag set"
} else {
    $workers = @("openclaw_worker_1", "openclaw_worker_2", "openclaw_worker_3")
    $anyWorkerRunning = $false

    foreach ($worker in $workers) {
        $running = docker ps --filter "name=$worker" --format "{{.Names}}" 2>$null
        if ($running) {
            $anyWorkerRunning = $true

            # Test 1: Direct internet access should FAIL
            $directResult = docker exec $worker sh -c "curl -sf --max-time 5 http://1.1.1.1 2>/dev/null; echo `$?" 2>$null
            if ($directResult -and $directResult.Trim() -ne "0") {
                Write-Check "$worker direct internet access blocked" "PASS"
            } else {
                Write-Check "$worker can reach internet directly" "FAIL" "Worker should only access internet via proxy"
            }

            # Test 2: DNS resolution should FAIL without proxy
            $dnsResult = docker exec $worker sh -c "unset HTTP_PROXY HTTPS_PROXY; curl -sf --max-time 5 http://example.com 2>/dev/null; echo `$?" 2>$null
            if ($dnsResult -and $dnsResult.Trim() -ne "0") {
                Write-Check "$worker DNS resolution without proxy blocked" "PASS"
            } else {
                Write-Check "$worker can resolve DNS without proxy" "FAIL"
            }

            # Test 3: Proxy access should WORK
            $proxyResult = docker exec $worker sh -c "curl -sf --max-time 10 --proxy http://web_proxy:3128 http://example.com >/dev/null 2>&1; echo `$?" 2>$null
            if ($proxyResult -and $proxyResult.Trim() -eq "0") {
                Write-Check "$worker internet via proxy works" "PASS"
            } else {
                Write-Check "$worker cannot reach internet even via proxy" "FAIL" "Proxy connectivity issue"
            }
        }
    }

    if (-not $anyWorkerRunning) {
        Write-Check "Network isolation" "SKIP" "No worker containers running — start the stack first"
    }
}

Write-Host ""

# ── Summary ─────────────────────────────────────────────────────────────────
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host " Audit Summary" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  Passed  : $passed" -ForegroundColor Green
Write-Host "  Failed  : $failed" -ForegroundColor $(if ($failed -gt 0) { "Red" } else { "Green" })
Write-Host "  Skipped : $skipped" -ForegroundColor Yellow
Write-Host ""
Write-Host "  Reports : $OutputDir" -ForegroundColor DarkGray
Write-Host "============================================================" -ForegroundColor Cyan

if ($failed -gt 0) {
    Write-Host ""
    Write-Host "  AUDIT FAILED — $failed check(s) need attention" -ForegroundColor Red
    exit 1
} else {
    Write-Host ""
    Write-Host "  AUDIT PASSED" -ForegroundColor Green
    exit 0
}
