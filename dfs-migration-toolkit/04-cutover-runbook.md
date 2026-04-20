# DFS Namespace Cutover Runbook

Template for cutting over DFS namespace links from an old file server to a new one after data has been migrated. Adapt the placeholders (`OLD-SRV-01`, `NEW-SRV-01`, `ROOT-01`, etc.) to your environment before executing.

## Pre-cutover checklist

- [ ] Robocopy run #1 (bulk copy) completed with exit code < 8
- [ ] Users notified of maintenance window
- [ ] Change request approved
- [ ] DFS Management console accessible from the server you will cut over from
- [ ] New server (`NEW-SRV-01`) has all target shares created and permissions validated
- [ ] Old server (`OLD-SRV-01`) E$ drive mapped locally on new server as `Z:` (allows delta robocopy without going over UNC)
- [ ] Logs from previous robocopy runs moved out of `C:\temp\` so new logs are clean
- [ ] Backout plan reviewed and attached to the change

## Cutover steps

1. **Announce cutover start.** Post in the ops channel: "DFS cutover starting now, expect ~15–30 minutes of impact on `\\\\NAMESPACE\\ROOT-01\\*` paths."

2. **Block writes on the source shares** (optional but recommended) — temporarily change share permissions to read-only on `OLD-SRV-01` so no new writes land during cutover.

3. **Delta robocopy run.** Rerun the same robocopy commands from `03-robocopy-migration.ps1`. It will only move files that changed since the bulk run.

4. **DFS Management console → namespace `\\\\NAMESPACE\\ROOT-01`:**
   - For every DFS link that currently points to `\\\\OLD-SRV-01\\<share>`:
     - Add a new target pointing to `\\\\NEW-SRV-01\\<share>` — set to **ONLINE**
     - Disable (do not remove yet) the old `OLD-SRV-01` target — keep available for backout

5. **Smoke test.** From a non-admin workstation, browse to `\\\\NAMESPACE\\ROOT-01\\<share>` for three different links. Confirm the path resolves to the new server (`Get-DfsnFolderTarget` or `dfsutil cache referral`).

6. **Disable replication group membership** for any DFSR replication groups that still reference `OLD-SRV-01`.

7. **Monitor for 24 hours.** Check new server CPU, disk I/O, and connection count. Check the ticket queue for file-access complaints referencing the affected namespace.

8. **T+24h: remove** the disabled `OLD-SRV-01` targets from DFS namespace (once confident, not before).

## Backout

If smoke tests fail or users report widespread issues within 15 minutes of cutover:

1. DFS Management console → namespace `\\\\NAMESPACE\\ROOT-01`
2. For every link: re-enable the `OLD-SRV-01` target, disable the `NEW-SRV-01` target
3. Confirm via `Get-DfsnFolderTarget` that old paths resolve again
4. Post rollback notice in ops channel
5. Hold a blameless postmortem within one business day

## Post-cutover

- [ ] Decommission plan for `OLD-SRV-01` drafted (after 30-day grace period)
- [ ] Monitoring thresholds adjusted for `NEW-SRV-01` (absolute GB free, not %, for large drives)
- [ ] Documentation updated with new paths
- [ ] Change request closed
