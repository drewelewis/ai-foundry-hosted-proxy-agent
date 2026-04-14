# Solution Design & Deployment Instructions

## Architecture

This repo is a self-contained Azure AI Foundry hosted agent that uses `azd up` to provision all infrastructure and deploy the agent in a single command.

### Components

```
┌─────────────────────────────────────────────────────────────┐
│  Azure Resource Group (rg-{env})                            │
│                                                             │
│  ┌──────────────────────────┐  ┌─────────────────────────┐  │
│  │ AI Services Account      │  │ Container Registry (ACR)│  │
│  │ (Microsoft.Cognitive     │  │  - Agent Docker image   │  │
│  │  Services/accounts)      │  │  - AcrPull role for     │  │
│  │  kind: AIServices        │  │    project identity     │  │
│  │                          │  └─────────────────────────┘  │
│  │  ├── AI Project          │                               │
│  │  │   └── ACR Connection  │  ┌─────────────────────────┐  │
│  │  ├── Capability Host     │  │ Log Analytics + App     │  │
│  │  │   (agents)            │  │ Insights (monitoring)   │  │
│  │  └── Model Deployment    │  └─────────────────────────┘  │
│  │      (gpt-4o-mini)       │                               │
│  └──────────────────────────┘                               │
└─────────────────────────────────────────────────────────────┘
```

### Agent Application

- **Runtime**: Python 3.11 (containerized)
- **Framework**: Microsoft Agent Framework + `azure-ai-agentserver-agentframework`
- **Protocol**: Responses v1
- **Tool**: Hosted MCP tool pointing to `https://learn.microsoft.com/api/mcp`
- **Model**: gpt-4o-mini (deployed as part of infrastructure)
- **Port**: 8088

## Project Structure

```
├── main.py                    # Agent code (ChatAgent + HostedMCPTool)
├── agent.yaml                 # Agent manifest (name, protocol, env vars, resources)
├── Dockerfile                 # Python 3.11-slim container, exposes 8088
├── requirements.txt           # Python dependencies
├── azure.yaml                 # azd config with postprovision hooks
├── .env                       # Written by postprovision hook (not committed)
├── scripts/
│   └── deploy-agent.ps1       # ACR build → agent create → start → poll
└── infra/
    ├── main.bicep             # Subscription-scoped entry point
    ├── main.parameters.json   # azd parameter bindings
    ├── abbreviations.json     # Resource naming prefixes
    └── core/
        ├── ai/
        │   ├── ai-project.bicep          # AI account, project, capability host, model, RBAC
        │   ├── connection.bicep          # Project connection module
        │   └── acr-role-assignment.bicep # AcrPull role assignment
        ├── host/
        │   └── acr.bicep                 # ACR (AVM module) + Foundry connection
        └── monitor/
            ├── loganalytics.bicep        # Log Analytics workspace
            └── applicationinsights.bicep # App Insights
```

## Deployment Flow (`azd up`)

`azd up` runs two phases automatically:

### Phase 1: Provision (Bicep)

Creates all Azure resources:

1. Resource group
2. AI Services account (kind: AIServices) with nested project
3. gpt-4o-mini model deployment (GlobalStandard, capacity 30)
4. Capability host for hosted agents
5. Azure Container Registry with AcrPull role for the project identity
6. ACR connection on the project
7. Log Analytics + Application Insights
8. RBAC: AI Developer, Cognitive Services User, Cognitive Services Contributor

### Phase 2: Post-Provision Hook

After infrastructure is ready, the `postprovision` hook in `azure.yaml` runs automatically:

1. **Write `.env`** — Extracts azd output values (project endpoint, ACR, subscription, etc.) into `.env`
2. **Run `scripts/deploy-agent.ps1`** which:
   - Reads `.env` for all configuration
   - Builds the Docker image via ACR cloud build (`az acr build --no-logs`)
   - Creates the hosted agent via Foundry REST API (`POST /agents`)
   - Polls until the agent version reaches `active` state
   - Starts the container via `PATCH /agents/{name}` with `{"container":{"action":"start"}}`
   - Polls until the container is `Running` (verifies via invoke endpoint)

### `.env` Variables

Written automatically by the postprovision hook — never commit this file:

| Variable | Description |
|----------|-------------|
| `AZURE_AI_PROJECT_ENDPOINT` | Foundry project endpoint URL |
| `AZURE_AI_MODEL_DEPLOYMENT_NAME` | Model deployment name (`gpt-4o-mini`) |
| `AZURE_CONTAINER_REGISTRY_ENDPOINT` | ACR login server (e.g. `crXXX.azurecr.io`) |
| `AZURE_SUBSCRIPTION_ID` | Azure subscription ID |
| `AZURE_RESOURCE_GROUP` | Resource group name |
| `APPLICATIONINSIGHTS_CONNECTION_STRING` | App Insights connection string |

## Prerequisites

- Azure Developer CLI (`azd`) >= 1.23.15
- Azure CLI (`az`) with active login
- PowerShell 7+ (pwsh)
- Sufficient permissions: Owner or User Access Administrator on subscription (for RBAC assignments)

## Commands

```bash
# First time: login, init environment, provision + deploy
azd auth login
azd init -e dev1
azd up

# Tear down everything
azd down --force --purge
```

## Region Requirements

The capability host for hosted agents requires specific regions. Supported:
- **East US 2** (recommended)
- Sweden Central
- North Central US

Set region before provisioning: `azd env set AZURE_LOCATION eastus2`

## Redeployment

After code changes, run `azd up` again. The postprovision hook will:
- Rebuild the Docker image with a new timestamp tag
- Update the hosted agent with the new image
- Restart and verify the container

## API Reference

All API calls use `api-version=v1` and token audience `https://ai.azure.com`.

### Agent Management

| Operation | Method | URL | Headers |
|-----------|--------|-----|---------|
| Create agent | `POST` | `{endpoint}/agents?api-version=v1` | `Foundry-Features: HostedAgents=V1Preview` |
| Get agent | `GET` | `{endpoint}/agents/{name}?api-version=v1` | `Foundry-Features: HostedAgents=V1Preview` |
| Create version | `POST` | `{endpoint}/agents/{name}/versions?api-version=v1` | `Foundry-Features: HostedAgents=V1Preview` |
| Start container | `PATCH` | `{endpoint}/agents/{name}?api-version=v1` | `Foundry-Features: HostedAgents=V1Preview,AgentEndpoints=V1Preview` |

**Start container body:** `{"container":{"action":"start"}}`

**Create body:** `{"name":"...", "definition":{"kind":"hosted","image":"...","cpu":"1","memory":"2Gi","container_protocol_versions":[{"protocol":"responses","version":"v1"}],"environment_variables":{...}}}`

### Invoke Agent

| Operation | Method | URL |
|-----------|--------|-----|
| Invoke | `POST` | `{endpoint}/openai/v1/responses` |

> **Important:** The `/v1/` is in the URL path, NOT as a query parameter.

**Invoke body:**
```json
{
  "model": "gpt-4o-mini",
  "input": "Your question here",
  "agent_reference": {
    "name": "msft-learn-mcp-agent",
    "type": "agent_reference"
  }
}
```

### SDK Compatibility

- `azure-ai-projects==1.0.0b11` — Required (has `agents` property on `AIProjectClient`)
- `azure-ai-projects>=1.1.0b4` — **Breaks** backward compatibility (removed `agents` property)
- `AzureAIAgentClient` uses kwargs `project_endpoint` and `model_deployment_name` (NOT `endpoint`)
