# DFS Migration Toolkit

A four-step workflow for migrating SMB file shares between servers behind a DFS namespace, with **Varonis stale-data reconciliation** baked in so you don't waste a weekend migrating folders nobody has touched in three years.

## Why I built this

During a real DFS migration (a legacy Windows file server → a new Nutanix-backed Windows Server), the source box had 140+ shares accumulated over a decade. Blindly copying all of it would have taken days and half of it was dead data. But we couldn't just trust file-modified timestamps either — the org used Varonis for data governance and it had a clean signal for "this folder hasn't been touched in X months". So the problem turned into: **cross-reference the server's share list against the Varonis report, and only migrate what's either active or not-in-Varonis-at-all** (because "not in Varonis" most likely means "Varonis never scanned it, could still be alive").

This toolkit codifies that exact workflow, plus the two robocopy flags (`/B /256`) that took us about an hour of head-scratching to land on.

## Workflow

```
  01-inventory-shares.ps1  →  share-inventory.csv
                                     │
                                     ▼
  02-varonis-reconciliation.py  ←  varonis-export.xlsx
                                     │
                                     ▼
                         migration-candidates.csv
                                     │
                                     ▼
  03-robocopy-migration.ps1   (with mapping.csv derived from candidates)
                                     │
                                     ▼
  04-cutover-runbook.md       (human-driven DFS namespace retargeting)
```

### 1. `01-inventory-shares.ps1`

Enumerates every non-admin SMB share on the source server, sized and counted.
Output: `share-inventory.csv` with `Name`, `UNCPath`, `LocalPath`, `Exists`, `SizeMB`, `FileCount`.

```powershell
.\01-inventory-shares.ps1 -Server "FILESRV-01.contoso.local" -OutputCsv .\share-inventory.csv
```

### 2. `02-varonis-reconciliation.py`

Joins the inventory against a Varonis "stale data by folder" export. For each share:

- **In Varonis + stale=Yes** → SKIP
- **In Varonis + stale=No** → MIGRATE
- **Not in Varonis at all** → MIGRATE (we can't prove it's stale, so play it safe)

```bash
pip install openpyxl
python 02-varonis-reconciliation.py \
    --inventory share-inventory.csv \
    --varonis   varonis-export.xlsx \
    --sheet     "Export" \
    --header-row 13 \
    --out       migration-candidates.csv
```

The column indices (`--path-idx`, `--stale-idx`, `--size-idx`) are parametric because Varonis exports shift slightly between versions. Defaults match a recent DatAdvantage export.

### 3. `03-robocopy-migration.ps1`

Takes a `mapping.csv` of `Source,Destination,LogName` tuples and runs robocopy for each one. Flags chosen:

| Flag | Why |
|---|---|
| `/E /COPYALL` | Full tree including empty dirs, with all NTFS ACLs, owners, timestamps, auditing info |
| `/B` | Backup mode — allows the process to bypass ACLs it doesn't have (requires `SeBackup`/`SeRestore` — run as local admin) |
| `/256` | Disables long-path (>256 char) support. Counter-intuitive: **enables** the job to skip individual over-long paths cleanly instead of erroring out the entire parent folder with `0x00000002`. This was the fix for deep document-imaging trees in a real migration. |
| `/R:1 /W:1` | Sane retry/wait — robocopy's defaults (1M retries × 30s) will wedge your run forever on a hung share |
| `/MT:16` | 16 threads per share — diminishing returns above that on SMB |
| `/XD DfsrPrivate` | Skip DFSR metadata folder |
| `/TEE /V` + `/LOG:` | Per-share log + console echo |

```powershell
.\03-robocopy-migration.ps1 -MappingCsv .\mapping.csv -LogDir C:\temp\migration -DryRun
# review output, then run for real:
.\03-robocopy-migration.ps1 -MappingCsv .\mapping.csv -LogDir C:\temp\migration
```

### 4. `04-cutover-runbook.md`

A human-driven runbook for the actual DFS namespace cutover. It's a template — you walk through it during the change window. Includes a **backout plan** because the first-time-I-did-this rule is "always plan the undo".

## Lessons learned

- **Trust Varonis but verify absence.** "Not in report" ≠ "active". It often means Varonis never scanned the share (auth issue, permission, scan scope). Treat "not in report" as "migrate to be safe", never as "skip".
- **`/B /256` are not the default for a reason, but they save you on legacy file servers.** If you hit `0x00000002` on deep paths during a run, add `/256`. If you hit permission-denied on folders you can *see* but not read, add `/B` and run the process as local admin.
- **Absolute thresholds beat percentage thresholds on large disks.** Post-migration, a 3TB disk at 5% free is 150GB free — still fine. A 100GB disk at 5% is 5GB — full. Switch monitoring thresholds to absolute GB floors after consolidation.
- **Always delta-copy during the change window.** The bulk copy is done days earlier; the 15-minute delta at cutover time catches the files that changed since.
- **Don't remove the old DFS targets on cutover day.** Disable them. Leave them for ≥24h in case you need to flip back.

## License

MIT.
