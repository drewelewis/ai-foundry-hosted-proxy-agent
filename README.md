# 📚 Microsoft Learn Agent

> **Your AI-powered documentation companion** - Instantly access the vast knowledge of Microsoft Learn with intelligent search and contextual answers.

<div align="center">

![Agent Framework](https://img.shields.io/badge/Agent_Framework-1.0.0-blue?style=for-the-badge)
![Python](https://img.shields.io/badge/Python-3.8+-green?style=for-the-badge)
![Azure AI](https://img.shields.io/badge/Azure_AI-Powered-orange?style=for-the-badge)
![MCP](https://img.shields.io/badge/MCP-Enabled-purple?style=for-the-badge)

</div>

## 🌟 What Makes This Special?

This intelligent agent leverages the power of **Model Context Protocol (MCP)** and **Microsoft Agent Framework** to provide seamless access to Microsoft Learn documentation. Whether you're a developer learning Azure Functions, exploring .NET, or diving into AI services, this agent delivers precise, up-to-date answers from the official Microsoft documentation.

### ✨ Key Features

- 🔍 **Smart Documentation Search** - Natural language queries across Microsoft Learn
- 🧠 **Context-Aware Responses** - Understands your intent and provides relevant code examples
- 🚀 **Real-Time Access** - Always up-to-date with the latest Microsoft documentation
- 🔧 **Easy Integration** - Drop into any Azure AI project with minimal setup
- 💬 **Interactive Mode** - Ask follow-up questions and get clarifications

## 🚀 Quick Start

### Prerequisites

- [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli) installed
- [Azure Developer CLI (azd)](https://aka.ms/install-azd) installed
- Azure subscription with Contributor or Owner access

### Deploy Everything with `azd up`

This repo includes all the infrastructure-as-code (Bicep) needed to provision a complete Foundry environment — **no external templates required**.

`azd up` will:

**Phase 1 — Provision (Bicep):**
- **AI Foundry account** (AI Services) + **project**
- **Azure Container Registry** for hosting agent images
- **gpt-4o-mini** model deployment
- **Capability host** for hosted agents
- **Log Analytics** + **Application Insights** for monitoring
- **Managed identity** + **RBAC** role assignments

**Phase 2 — Post-Provision Hook (automatic):**
- Write `.env` with all output values (project endpoint, ACR, subscription, etc.)
- Build the Docker image via ACR cloud build
- Create the hosted agent via Foundry REST API
- Poll until the agent reaches `active` state

```bash
# 1. Log in to Azure
azd auth login

# 2. Create a new environment
azd init -e <your-env-name>

# 3. Provision infrastructure AND deploy the agent
azd up
```

`azd` will prompt you for a **subscription** and **location**. Pick a region that supports hosted agents (e.g., `eastus2`, `swedencentral`, `northcentralus`).

### Verify

Once `azd up` completes, verify the agent is active and test it:

```powershell
# Check agent status (should show "active")
$token = az account get-access-token --resource "https://ai.azure.com" --query accessToken -o tsv
$endpoint = (azd env get-value AZURE_AI_PROJECT_ENDPOINT)
Invoke-RestMethod -Uri "$endpoint/agents/msft-learn-mcp-agent?api-version=v1" `
  -Headers @{ Authorization = "Bearer $token"; "Foundry-Features" = "HostedAgents=V1Preview" } |
  Select-Object -ExpandProperty versions |
  Select-Object -ExpandProperty latest |
  Select-Object version, status
```

Send a test message via the OpenAI Responses API:

```powershell
# Invoke the agent
$body = @{
  model = "gpt-4o-mini"
  input = "How do I create an Azure Function in Python?"
  agent_reference = @{
    name = "msft-learn-mcp-agent"
    type = "agent_reference"
  }
} | ConvertTo-Json -Depth 3

Invoke-RestMethod -Uri "$endpoint/openai/v1/responses" `
  -Method Post `
  -Headers @{
    Authorization  = "Bearer $token"
    "Content-Type" = "application/json"
  } `
  -Body $body
```

> **Note:** The first invoke after deployment may take 2-3 minutes while the container cold-starts. Subsequent requests are fast.

### Environment Outputs

After `azd up`, all key values are stored as azd environment variables. View them with:

```bash
azd env get-values
```

| Output | Description |
|--------|-------------|
| `AZURE_AI_PROJECT_ENDPOINT` | Foundry project endpoint |
| `AZURE_OPENAI_ENDPOINT` | OpenAI model endpoint |
| `AZURE_CONTAINER_REGISTRY_ENDPOINT` | ACR login server |
| `AZURE_AI_PROJECT_NAME` | Project name |

### Clean Up

```bash
azd down
```

> **⚠️** This deletes **all** provisioned resources including the Foundry account, agents, model deployments, and ACR.

## 💬 Example Conversations

### Query Azure Functions

```
You: "How do I create an HTTP-triggered Azure Function in Python?"

Agent: "I'll help you create an HTTP-triggered Azure Function in Python! Here's a complete guide:

## Prerequisites
- Azure Functions Core Tools
- Python 3.8-3.11
- Azure CLI

## Step-by-Step Instructions
1. Create a new function app:
   ```bash
   func init MyFunctionApp --python
   cd MyFunctionApp
   ```

2. Create an HTTP trigger function:
   ```bash
   func new --name HttpExample --template "HTTP trigger"
   ```

[Provides complete code example and deployment instructions...]"
```

## 📖 Learn More

- 🔗 [Microsoft Agent Framework](https://github.com/microsoft/agent-framework) - Official SDK documentation
- 🔗 [Model Context Protocol](https://modelcontextprotocol.io/) - Learn about MCP
- 🔗 [Azure AI Foundry](https://learn.microsoft.com/azure/ai-studio/) - Platform documentation
- 🔗 [Microsoft Learn](https://learn.microsoft.com/) - Source of documentation
