# sysadmin-automation-toolkit

Practical automation scripts I've built while operating SaaS-heavy and hybrid Windows/Azure environments across multiple clients. Each subfolder is a self-contained project with its own README, script(s), and lessons learned.

> These are **anonymized** versions of production scripts. Client names, server names, tenant/subscription IDs, and file share specifics have been replaced with generic placeholders (`SERVER-01`, `contoso.local`, etc.). The logic and structure are intact — adapt the variables at the top of each script to your environment.

## Projects

| Folder | What it does | Stack |
|---|---|---|
| [`azure-infra-monitor`](./azure-infra-monitor) | Single-file PowerShell health report across VMs, Scale Sets, Load Balancers, Key Vault, NSGs and Azure Monitor alerts. CSV/JSON export, color-coded terminal output. | PowerShell, `Az.*` modules |
| [`dfs-migration-toolkit`](./dfs-migration-toolkit) | Four-step DFS file server migration: share inventory → Varonis stale-data reconciliation → robocopy batch (handles long paths via `/B /256`) → cutover runbook. | PowerShell, Python, robocopy |
| [`sql-login-cloner`](./sql-login-cloner) | Clone a SQL Server login's full access (server roles, DB roles, object grants) to a new login, across N servers from a jumpbox. Works with SQL Auth (no AD required). | T-SQL, PowerShell, `sqlcmd` |

## Why I built these

All three started as real operational problems I hit while managing infrastructure — not hypothetical exercises. The READMEs in each folder describe the problem they solved, the approach I took, and what I'd do differently next time.

## License

MIT — see [`LICENSE`](./LICENSE).
