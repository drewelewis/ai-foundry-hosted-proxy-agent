<#
.SYNOPSIS
    Builds, creates, and starts a hosted agent in Azure AI Foundry.
    Reads configuration from .env (written by postprovision hook).
#>
param(
    [string]$AgentName = "msft-learn-mcp-agent",
    [int]$PollIntervalSeconds = 15,
    [int]$MaxPollAttempts = 60
)

$ErrorActionPreference = "Stop"

# --- Load .env ---
Write-Host "`n=== Loading .env ===" -ForegroundColor Cyan
$envFile = Join-Path (Join-Path $PSScriptRoot "..") ".env"
if (-not (Test-Path $envFile)) { throw ".env file not found at $envFile" }

Get-Content $envFile | ForEach-Object {
    if ($_ -match '^([^#][^=]+)=(.*)$') {
        $key = $Matches[1].Trim()
        $val = $Matches[2].Trim().Trim('"')
        [System.Environment]::SetEnvironmentVariable($key, $val)
        Write-Host "  $key = $($val.Substring(0, [Math]::Min(60, $val.Length)))..."
    }
}

$projectEndpoint = $env:AZURE_AI_PROJECT_ENDPOINT
$acrEndpoint     = $env:AZURE_CONTAINER_REGISTRY_ENDPOINT
$modelDeployment = $env:AZURE_AI_MODEL_DEPLOYMENT_NAME
$acrName         = $acrEndpoint -replace '\.azurecr\.io$', ''

if (-not $projectEndpoint) { throw "AZURE_AI_PROJECT_ENDPOINT not set in .env" }
if (-not $acrEndpoint)     { throw "AZURE_CONTAINER_REGISTRY_ENDPOINT not set in .env" }
if (-not $modelDeployment) { throw "AZURE_AI_MODEL_DEPLOYMENT_NAME not set in .env" }

# --- Step 1: Build and push Docker image via ACR cloud build ---
$tag   = Get-Date -Format "yyyyMMddHHmm"
$image = "${acrEndpoint}/${AgentName}:${tag}"

Write-Host "`n=== Building Docker image: $image ===" -ForegroundColor Cyan
$srcDir = Join-Path $PSScriptRoot ".."
Push-Location $srcDir
try {
    az acr build --registry $acrName --image "${AgentName}:${tag}" --platform linux/amd64 --file Dockerfile . --no-logs
    if ($LASTEXITCODE -ne 0) { throw "ACR build failed with exit code $LASTEXITCODE" }
} finally {
    Pop-Location
}
Write-Host "Image pushed: $image" -ForegroundColor Green

# --- Step 2: Get access token ---
Write-Host "`n=== Acquiring access token ===" -ForegroundColor Cyan
$token = az account get-access-token --resource "https://ai.azure.com" --query accessToken -o tsv
if ($LASTEXITCODE -ne 0 -or -not $token) { throw "Failed to acquire access token" }

$headers = @{
    "Authorization"    = "Bearer $token"
    "Content-Type"     = "application/json"
    "Foundry-Features" = "HostedAgents=V1Preview"
}

# --- Step 3: Check if agent already exists ---
Write-Host "`n=== Checking for existing agent: $AgentName ===" -ForegroundColor Cyan
$agentExists = $false
try {
    $existing = Invoke-RestMethod -Uri "${projectEndpoint}/agents/${AgentName}?api-version=v1" -Method Get -Headers $headers
    $agentExists = $true
    Write-Host "  Agent already exists (version $($existing.versions.latest.version))"
} catch {
    Write-Host "  Agent does not exist, will create"
}

# --- Step 4: Create or update the hosted agent ---
$agentDefinition = @{
    kind = "hosted"
    image = $image
    cpu = "1"
    memory = "2Gi"
    container_protocol_versions = @(
        @{ protocol = "responses"; version = "v1" }
    )
    environment_variables = @{
        AZURE_AI_MODEL_DEPLOYMENT_NAME     = $modelDeployment
        AZURE_AI_PROJECT_ENDPOINT          = $projectEndpoint
        APPLICATIONINSIGHTS_CONNECTION_STRING = $env:APPLICATIONINSIGHTS_CONNECTION_STRING
    }
}

if ($agentExists) {
    # Update: POST a new version
    Write-Host "`n=== Updating agent: $AgentName ===" -ForegroundColor Cyan
    $updateBody = @{ definition = $agentDefinition } | ConvertTo-Json -Depth 5
    $updateUri = "${projectEndpoint}/agents/${AgentName}/versions?api-version=v1"
    Write-Host "  POST $updateUri"

    $agentResponse = Invoke-RestMethod -Uri $updateUri -Method Post -Headers $headers -Body $updateBody
    Write-Host "  Agent updated (version $($agentResponse.version))" -ForegroundColor Green
} else {
    # Create: POST to /agents
    Write-Host "`n=== Creating hosted agent: $AgentName ===" -ForegroundColor Cyan
    $createBody = @{
        name       = $AgentName
        definition = $agentDefinition
    } | ConvertTo-Json -Depth 5
    $createUri = "${projectEndpoint}/agents?api-version=v1"
    Write-Host "  POST $createUri"

    $agentResponse = Invoke-RestMethod -Uri $createUri -Method Post -Headers $headers -Body $createBody
    Write-Host "  Agent created successfully" -ForegroundColor Green
}

Write-Host ($agentResponse | ConvertTo-Json -Depth 5)

# --- Step 5: Poll for active status ---
Write-Host "`n=== Waiting for agent version to reach active state ===" -ForegroundColor Cyan

# Refresh token in case the build took a while
$token = az account get-access-token --resource "https://ai.azure.com" --query accessToken -o tsv
$headers["Authorization"] = "Bearer $token"

$statusUri = "${projectEndpoint}/agents/${AgentName}?api-version=v1"

for ($i = 1; $i -le $MaxPollAttempts; $i++) {
    try {
        $statusResponse = Invoke-RestMethod -Uri $statusUri -Method Get -Headers $headers
        $latestVersion = $statusResponse.versions.latest
        $versionStatus = $latestVersion.status
        Write-Host "  [$i/$MaxPollAttempts] Version: $($latestVersion.version), Status: $versionStatus"

        if ($versionStatus -eq "active") {
            Write-Host "`nAgent version is ACTIVE" -ForegroundColor Green
            break
        }
        if ($versionStatus -eq "failed" -or $versionStatus -eq "Failed") {
            Write-Host ($statusResponse | ConvertTo-Json -Depth 5)
            throw "Agent failed to activate"
        }
    } catch [System.Net.WebException] {
        Write-Host "  [$i/$MaxPollAttempts] Poll error: $($_.Exception.Message)" -ForegroundColor Yellow
    }

    # Refresh token periodically
    if ($i % 6 -eq 0) {
        $token = az account get-access-token --resource "https://ai.azure.com" --query accessToken -o tsv
        $headers["Authorization"] = "Bearer $token"
    }

    Start-Sleep -Seconds $PollIntervalSeconds
}

if ($versionStatus -ne "active") {
    throw "Agent did not reach active state within $($MaxPollAttempts * $PollIntervalSeconds) seconds"
}

# --- Step 6: Start the agent container ---
Write-Host "`n=== Starting agent container ===" -ForegroundColor Cyan

$token = az account get-access-token --resource "https://ai.azure.com" --query accessToken -o tsv
$startHeaders = @{
    "Authorization"    = "Bearer $token"
    "Content-Type"     = "application/json"
    "Foundry-Features" = "HostedAgents=V1Preview,AgentEndpoints=V1Preview"
}

$startUri = "${projectEndpoint}/agents/${AgentName}?api-version=v1"
$startBody = '{"container":{"action":"start","min_replicas":1,"max_replicas":1}}'

$startResponse = Invoke-RestMethod -Uri $startUri -Method Patch -Headers $startHeaders -Body $startBody
Write-Host "  Container start requested" -ForegroundColor Green

# --- Step 7: Poll for container Running state ---
Write-Host "`n=== Waiting for container to reach Running state ===" -ForegroundColor Cyan

$invokeUri = "${projectEndpoint}/openai/v1/responses"
$testBody = @"
{"model":"gpt-4o-mini","input":"ping","agent_reference":{"name":"$AgentName","type":"agent_reference"}}
"@

for ($i = 1; $i -le $MaxPollAttempts; $i++) {
    try {
        $invokeHeaders = @{
            "Authorization" = "Bearer $token"
            "Content-Type"  = "application/json"
        }
        $testResp = Invoke-WebRequest -UseBasicParsing -Uri $invokeUri -Method Post -Headers $invokeHeaders -Body $testBody -TimeoutSec 120
        $statusCode = $testResp.StatusCode
        Write-Host "  [$i/$MaxPollAttempts] Invoke status: $statusCode"

        if ($statusCode -eq 200) {
            Write-Host "`nAgent '$AgentName' is RUNNING and responding!" -ForegroundColor Green
            exit 0
        }
    } catch {
        $errMsg = $_.ErrorDetails.Message
        if (-not $errMsg) { $errMsg = $_.Exception.Message }

        if ($errMsg -match "not in Running state") {
            Write-Host "  [$i/$MaxPollAttempts] Container still starting..."
        } else {
            Write-Host "  [$i/$MaxPollAttempts] $errMsg" -ForegroundColor Yellow
        }
    }

    # Refresh token periodically
    if ($i % 6 -eq 0) {
        $token = az account get-access-token --resource "https://ai.azure.com" --query accessToken -o tsv
    }

    Start-Sleep -Seconds $PollIntervalSeconds
}

Write-Host "`nWarning: Container did not confirm Running within timeout, but agent is active." -ForegroundColor Yellow
Write-Host "The container may still be starting. Try invoking manually." -ForegroundColor Yellow
exit 0
