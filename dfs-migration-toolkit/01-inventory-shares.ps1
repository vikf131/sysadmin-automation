<#
.SYNOPSIS
    Inventory all SMB shares on the source file server prior to a DFS migration.

.DESCRIPTION
    Exports every non-administrative SMB share on the target server to CSV,
    enriched with on-disk size, file count, and existence checks. The resulting
    CSV is the left-hand input to the Varonis cross-reference
    (02-varonis-reconciliation.py) that decides which shares actually need to
    be migrated.

    Administrative shares (ADMIN$, C$, IPC$, print$, and any share ending in $)
    are excluded automatically.

.PARAMETER Server
    Source file server FQDN or NetBIOS name.

.PARAMETER OutputCsv
    Path to write the CSV report. Default: .\share-inventory.csv

.EXAMPLE
    .\01-inventory-shares.ps1 -Server "FILESRV-01.contoso.local" -OutputCsv ".\inventory.csv"

.NOTES
    Author : Viktor Frigola Jacobik
    License: MIT
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Server,
    [string] $OutputCsv = ".\share-inventory.csv"
)

$ErrorActionPreference = 'Continue'
$results = New-Object System.Collections.Generic.List[object]

Write-Host "Enumerating shares on $Server ..." -ForegroundColor Cyan

# Pull shares via CIM (works against Windows Server 2012+ without WinRM tuning)
$shares = Get-CimInstance -ComputerName $Server -ClassName Win32_Share |
          Where-Object { $_.Name -notmatch '\$$' -and $_.Name -ne 'print$' }

foreach ($s in $shares) {
    $uncPath = "\\$Server\$($s.Name)"
    $sizeMB  = $null
    $fileCt  = $null
    $exists  = Test-Path -LiteralPath $uncPath

    if ($exists) {
        try {
            $items = Get-ChildItem -LiteralPath $uncPath -Recurse -File -Force -ErrorAction SilentlyContinue
            $sizeMB = [math]::Round((($items | Measure-Object Length -Sum).Sum / 1MB), 2)
            $fileCt = $items.Count
        } catch {
            Write-Warning "Could not size $uncPath : $_"
        }
    }

    $results.Add([pscustomobject]@{
        Name        = $s.Name
        UNCPath     = $uncPath
        LocalPath   = $s.Path
        Description = $s.Description
        Exists      = $exists
        SizeMB      = $sizeMB
        FileCount   = $fileCt
    })
}

$results | Sort-Object Name | Export-Csv -Path $OutputCsv -NoTypeInformation -Encoding UTF8
Write-Host "Wrote $($results.Count) share(s) to $OutputCsv" -ForegroundColor Green
return $results
