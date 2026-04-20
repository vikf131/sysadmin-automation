# Azure Infrastructure Monitor

A single-file PowerShell script that runs a fast health sweep across common Azure resources and emits a color-coded terminal report plus an optional CSV or JSON export.

## Why I built this

While operating Azure infrastructure for a managed services client (25 VMs across two countries), I kept running the same five or six PowerShell queries every morning to check that nothing had quietly gone sideways overnight — VMs in weird provisioning states, Key Vault secrets about to expire, NSG rules that someone had loosened "just for five minutes", alerts silently disabled, and so on.

Azure Monitor workbooks and dashboards are good for ongoing visibility, but I wanted a **one-shot command** that I could run from any jumpbox, that produces a report in <60 seconds, and whose output I can pipe into a ticket, a Slack post, or a follow-up automation. That's this script.

## What it checks

| Area | Signals surfaced |
|---|---|
| **Virtual Machines** | Power state, provisioning state, 1-hour average CPU vs. configurable threshold |
| **VM Scale Sets** | SKU and capacity, unhealthy instance count |
| **Load Balancers** | Frontend IP count, rule count |
| **Key Vault** | Soft-delete and purge-protection flags, secrets and certificates expiring within 30 days |
| **NSGs** | Wide-open inbound rules (source `*` / `Internet` / `Any` / `0.0.0.0/0`) hitting risky ports: 22, 3389, 1433, 3306, 5432, 6379, 27017 |
| **Azure Monitor alerts** | Enabled/disabled state, severity, scope count |

Every finding is tagged `OK` / `WARNING` / `CRITICAL` and the script returns the full report object so you can pipe it into downstream automation.

## Usage

```powershell
# One-time module install (first run only)
Install-Module -Name Az -Repository PSGallery -Force -AllowClobber
Connect-AzAccount

# Scope to a resource group + CSV export
.\Azure-Infra-Monitor.ps1 `
    -SubscriptionId "00000000-0000-0000-0000-000000000000" `
    -ResourceGroupName "prod-rg" `
    -ExportPath "C:\Reports\health.csv"

# Full subscription, stricter CPU threshold, JSON export
.\Azure-Infra-Monitor.ps1 `
    -AlertThresholdCPU 70 `
    -ExportPath "C:\Reports\health.json" `
    -ExportFormat JSON
```

## Prerequisites

- PowerShell 5.1+ or PowerShell 7+
- The following `Az.*` modules: `Accounts`, `Compute`, `Monitor`, `Network`, `KeyVault`
- The executing account needs **Reader** on the subscription (or scoped Resource Group)

## Design notes

- **Single file on purpose.** I optimized for "copy to any jumpbox and run" rather than a proper PowerShell module. No manifest, no install step beyond the Az modules.
- **Returns an object, not just text.** The colored terminal output is for humans, but the script ends with `return $script:report` so you can do `$r = .\Azure-Infra-Monitor.ps1 …` and then filter, pipe, or forward.
- **Risky-port list is opinionated.** SSH, RDP, SQL Server, MySQL, PostgreSQL, Redis, MongoDB. Add/remove to match your environment.
- **CPU metric uses 5-minute granularity over the last hour.** Gives you a reasonable "is this machine under load?" signal without burning through Metrics API quota.

## What I'd do differently

- Add managed-identity auth path for running inside Azure VMs / Runbooks without `Connect-AzAccount`
- Pull **Defender for Cloud secure score** for an overall security posture number
- Include **Sentinel workspace ingestion health** (ingestion delay, dropped events)
- Pipe findings into a Log Analytics custom table so history is queryable in KQL
- Parallelize per-resource calls with `-ThrottleLimit` (currently sequential)

## License

MIT.
