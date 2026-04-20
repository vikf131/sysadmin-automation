<#
.SYNOPSIS
    Batch robocopy migration of SMB shares to a new file server.

.DESCRIPTION
    Given a mapping table of (source, destination, log-name), runs robocopy
    for each pair with the flags proven out during real migrations:

        /E         - copy subdirectories including empty ones
        /COPYALL   - copy all file info (data + attributes + timestamps + NTFS
                     ACLs + owner + auditing info)
        /B         - backup mode: allows the robocopy process to bypass NTFS
                     permissions it would otherwise lack (requires SeBackup /
                     SeRestore privileges, i.e. run as local admin or backup
                     operator). This was mandatory for folders with restricted
                     ACLs that the service account could not otherwise read.
        /256       - turns off very-long-path (>256 char) support: if a path
                     exceeds the limit, robocopy will log and skip it cleanly
                     instead of failing the entire file with 0x00000002
                     (ERROR_FILE_NOT_FOUND). Encountered in a deep
                     document-imaging share during a real migration.
        /R:1 /W:1  - retry once with a 1-second wait (vs defaults of 1M retries
                     with 30s wait, which make hung shares block the entire run)
        /MT:16     - 16 concurrent threads per share
        /XD DfsrPrivate - skip the DFSR metadata folder that lives on
                     replicated shares
        /TEE       - write to both console and log
        /V         - verbose logging

    Each share gets its own log in $LogDir so you can audit per-share results
    after the run.

.PARAMETER MappingCsv
    CSV file with columns: Source, Destination, LogName
    Source and Destination are Windows paths. LogName is used to name the
    per-share log file inside $LogDir.

.PARAMETER LogDir
    Directory to write per-share logs. Default: C:\temp\robocopy-logs

.PARAMETER DryRun
    If set, adds /L (list only) to every robocopy invocation. Nothing is copied.

.EXAMPLE
    # mapping.csv:
    # Source,Destination,LogName
    # Z:\data\finance\q1,E:\data\finance\q1,finance_q1
    # Z:\data\ops\reports,E:\data\ops\reports,ops_reports

    .\03-robocopy-migration.ps1 -MappingCsv .\mapping.csv -LogDir C:\temp\migration -DryRun

.NOTES
    Author : Viktor Frigola Jacobik
    License: MIT
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $MappingCsv,
    [string] $LogDir = 'C:\temp\robocopy-logs',
    [switch] $DryRun
)

if (-not (Test-Path $LogDir)) {
    New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
}

$mappings = Import-Csv -Path $MappingCsv
if (-not $mappings) {
    Write-Error "No mappings found in $MappingCsv"
    return
}

Write-Host "Loaded $($mappings.Count) mapping(s) from $MappingCsv" -ForegroundColor Cyan
Write-Host "Logs    : $LogDir"
Write-Host "Dry run : $($DryRun.IsPresent)`n"

$summary = New-Object System.Collections.Generic.List[object]

foreach ($m in $mappings) {
    $src = $m.Source
    $dst = $m.Destination
    $lg  = Join-Path $LogDir ("robo_{0}.log" -f $m.LogName)

    $args = @(
        $src, $dst,
        '/E','/COPYALL',
        '/B','/256',
        '/R:1','/W:1',
        '/MT:16',
        '/XD','DfsrPrivate',
        '/TEE','/V',
        "/LOG:$lg"
    )
    if ($DryRun) { $args += '/L' }

    Write-Host ">>> $src  ->  $dst" -ForegroundColor Yellow
    $start = Get-Date
    & robocopy @args | Out-Null
    $code  = $LASTEXITCODE
    $elapsed = (Get-Date) - $start

    # Robocopy exit codes:
    # 0    no files copied, no mismatches
    # 1    files copied successfully
    # 2    extra files/dirs (not an error)
    # 4    mismatched files (warning)
    # 8+   actual failures
    $status = if ($code -lt 8) { 'OK' } else { 'ERROR' }

    $summary.Add([pscustomobject]@{
        Source      = $src
        Destination = $dst
        ExitCode    = $code
        Status      = $status
        Minutes     = [math]::Round($elapsed.TotalMinutes, 1)
        Log         = $lg
    })
    Write-Host "    exit=$code status=$status elapsed=$([math]::Round($elapsed.TotalMinutes,1))min`n"
}

$summary | Format-Table -AutoSize
$summary | Export-Csv -Path (Join-Path $LogDir 'summary.csv') -NoTypeInformation -Encoding UTF8
Write-Host "Summary written to $(Join-Path $LogDir 'summary.csv')" -ForegroundColor Green
