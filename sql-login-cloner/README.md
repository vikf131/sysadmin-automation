# SQL Login Cloner

Clones a SQL Server login's complete access (server roles, database user mappings, database role memberships, explicit permissions) to a new login — across a whole estate of SQL Server instances from a jumpbox.

Works with **SQL Auth estates without Active Directory** (the common pattern on legacy SMB/ERP deployments).

## Why I built this

Managing an estate of 15 SQL Servers, SQL-Auth only, no AD integration. The recurring request: "User X is leaving, create user Y with the same access, across all servers." Doing that manually — `CREATE LOGIN`, map into every database, copy every role membership, copy every explicit grant — is hours of click-and-type even for one server, multiplied by 15 and by the inevitable "you forgot the grant on `dbo.InvoiceAudit`" follow-ups.

I needed a one-shot tool where I edit three variables (`@src`, `@tgt`, `@password`), paste into SSMS, get a ready-to-execute T-SQL script, review it, and run it. Then wrap that same generator in PowerShell so it runs across the whole estate from the jumpbox.

## Files

| File | Role |
|---|---|
| [`Clone-Login.sql`](./Clone-Login.sql) | The generator. Run it in SSMS text mode (Ctrl+T) against a target server. It emits a complete executable script that creates the new login and replicates the source login's access. |
| [`Clone-AccessAllServers.ps1`](./Clone-AccessAllServers.ps1) | PowerShell wrapper that runs the generator against an array of servers via `sqlcmd`, captures the generated SQL per-server, and optionally executes it. |

## What gets cloned

1. **The login itself** (`CREATE LOGIN`) — Windows or SQL Auth auto-detected from the source
2. **Server-level role memberships** (`ALTER SERVER ROLE … ADD MEMBER`)
3. **Per database**:
   - The user mapping (`CREATE USER … FOR LOGIN …`)
   - Database role memberships (`ALTER ROLE … ADD MEMBER`)
   - Explicit permissions: object-level grants, schema-level grants, database-level grants, with the original `GRANT` / `DENY` state preserved

Implicit permissions derived from role membership are not re-emitted as individual grants — they flow from the roles. This keeps the generated script clean and matches how SSMS's "Script As" feature works.

## Usage — single server (SSMS)

1. Open `Clone-Login.sql` in SSMS, connected to the target server
2. Switch results to **Text** (Ctrl+T)
3. Edit the three `DECLARE` lines at the top
4. Execute — the output panel will contain the generated script
5. Copy that output into a new query window, review, execute

## Usage — whole estate (PowerShell)

```powershell
.\Clone-AccessAllServers.ps1 `
    -Servers       @('sqlsrv01','sqlsrv02','sqlsrv03','sqlsrv04') `
    -SourceLogin   'app_user_old' `
    -TargetLogin   'app_user_new' `
    -TargetPassword 'StrongTempPass#2026' `
    -SqlUser       'sa' `
    -SqlPassword   'SaPassword' `
    -OutputDir     'C:\temp\login-clone'

# Review the generated .sql files in C:\temp\login-clone, then:
.\Clone-AccessAllServers.ps1 `
    -Servers       @('sqlsrv01','sqlsrv02','sqlsrv03','sqlsrv04') `
    -SourceLogin   'app_user_old' `
    -TargetLogin   'app_user_new' `
    -TargetPassword 'StrongTempPass#2026' `
    -SqlUser       'sa' `
    -SqlPassword   'SaPassword' `
    -OutputDir     'C:\temp\login-clone' `
    -ExecuteOnTarget
```

The PowerShell wrapper's **default is to generate only, not execute**. You always get a chance to eyeball the per-server generated SQL before firing it. Add `-ExecuteOnTarget` to execute it immediately.

For Windows Integrated Authentication, omit `-SqlUser` / `-SqlPassword` and the script will pass `-E` to `sqlcmd`.

## Design notes

- **Generator emits text, not executes.** The SQL file is a _generator_, not an executor. This was intentional: I want to see and review the full script before anything modifies the target. Too many bad surprises come from tools that "just do it".
- **No AD dependency.** The original estate I built this for was SQL Auth only — the generator handles both cases (`FROM WINDOWS` or `WITH PASSWORD = ...`) by reading `type_desc` from `sys.server_principals`.
- **`CHECK_POLICY = OFF, CHECK_EXPIRATION = OFF`** for SQL Auth logins by default, because the estate this was written for didn't enforce password policy on service logins. Tighten for your environment.
- **No user dropped.** The generator only adds — it never revokes the source login's access. If you're rotating credentials, drop the old login with a separate deliberate step.

## What I'd do differently

- Wrap the PowerShell in a `SecureString` input for the target password (currently plain text parameter — easier to demo, worse for production)
- Add a `-DryRun` option on the PowerShell wrapper that shows the diff of what _would_ change per-server without touching anything
- Capture the generated scripts into source control (one commit per rotation) for audit history
- Extend to also clone linked-server logins and endpoint permissions (not handled currently)

## License

MIT.
