<#
.SYNOPSIS
    Runs Clone-Login.sql against every SQL Server in an estate from a jumpbox.

.DESCRIPTION
    Iterates a list of SQL Server hostnames, invokes Clone-Login.sql against
    each one via sqlcmd (with output in text mode), captures the generated
    T-SQL, and either writes it to disk for review or executes it immediately
    on each target server.

    Intended for SQL-Auth estates (no AD integration). The source login must
    exist on each target server independently — the script does NOT create
    the source login anywhere, it only reads the existing access and
    reproduces it under the new target name.

.PARAMETER Servers
    Array of SQL Server hostnames or instances. E.g.
        @('sqlsrv01','sqlsrv02','sqlsrv03\prod')

.PARAMETER SourceLogin
    The existing login whose access should be cloned.

.PARAMETER TargetLogin
    The new login name to create on each server.

.PARAMETER TargetPassword
    Password for the new SQL Auth target login. Ignored for Windows logins.
    Consider passing via a SecureString parameter in production; the script
    uses plain text here to keep the tool self-contained and auditable.

.PARAMETER SqlUser
.PARAMETER SqlPassword
    Credentials to connect to each server. If omitted, uses Windows
    Integrated Authentication.

.PARAMETER OutputDir
    Directory to write the generated T-SQL per server.

.PARAMETER ExecuteOnTarget
    If set, executes the generated script on each server immediately after
    generation. If omitted, only writes to disk for human review.

.EXAMPLE
    .\Clone-AccessAllServers.ps1 `
        -Servers @('sqlsrv01','sqlsrv02','sqlsrv03') `
        -SourceLogin 'app_user_old' `
        -TargetLogin 'app_user_new' `
        -TargetPassword 'StrongTempPass#2026' `
        -SqlUser 'sa' -SqlPassword 'SaPass' `
        -OutputDir 'C:\temp\login-clone' `
        -ExecuteOnTarget:$false

.NOTES
    Requires sqlcmd.exe (ships with SSMS / SQL Server client tools).
    Author : Viktor Frigola Jacobik
    License: MIT
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string[]] $Servers,
    [Parameter(Mandatory)] [string]   $SourceLogin,
    [Parameter(Mandatory)] [string]   $TargetLogin,
    [string]   $TargetPassword = '',
    [string]   $SqlUser,
    [string]   $SqlPassword,
    [string]   $OutputDir       = '.\clone-output',
    [switch]   $ExecuteOnTarget
)

$ErrorActionPreference = 'Stop'

if (-not (Get-Command sqlcmd.exe -ErrorAction SilentlyContinue)) {
    Write-Error "sqlcmd.exe not found in PATH. Install SQL Server client tools."
    return
}

if (-not (Test-Path $OutputDir)) {
    New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
}

# Load the generator SQL template and inject the three variables
$template = Get-Content -Path (Join-Path $PSScriptRoot 'Clone-Login.sql') -Raw
$injected = $template `
    -replace "DECLARE @src\s+sysname\s+=\s+N'source_login';",            "DECLARE @src             sysname       = N'$SourceLogin';" `
    -replace "DECLARE @tgt\s+sysname\s+=\s+N'target_login';",            "DECLARE @tgt             sysname       = N'$TargetLogin';" `
    -replace "DECLARE @target_password nvarchar\(128\)\s+=\s+N'[^']*';", "DECLARE @target_password nvarchar(128) = N'$TargetPassword';"

$tempTemplate = Join-Path $OutputDir "_generator.sql"
Set-Content -Path $tempTemplate -Value $injected -Encoding UTF8

$summary = New-Object System.Collections.Generic.List[object]

foreach ($srv in $Servers) {
    Write-Host ">>> $srv" -ForegroundColor Cyan

    $safeName   = ($srv -replace '[^a-zA-Z0-9]+','_')
    $outputSql  = Join-Path $OutputDir "$safeName.generated.sql"

    # Build sqlcmd auth args
    $auth = @('-S', $srv)
    if ($SqlUser -and $SqlPassword) {
        $auth += @('-U', $SqlUser, '-P', $SqlPassword)
    } else {
        $auth += '-E'   # Windows Integrated
    }

    # Generate the script
    try {
        & sqlcmd.exe @auth -i $tempTemplate -o $outputSql -W -h-1 -s '|' -y 0 -Y 0
        if ($LASTEXITCODE -ne 0) { throw "sqlcmd exited with $LASTEXITCODE" }
        Write-Host "    generated -> $outputSql" -ForegroundColor DarkGray
    } catch {
        Write-Warning ("generation failed on {0}: {1}" -f $srv, $_)
        $summary.Add([pscustomobject]@{ Server = $srv; Stage = 'generate'; Result = 'FAIL'; Detail = $_.ToString() })
        continue
    }

    if ($ExecuteOnTarget) {
        try {
            & sqlcmd.exe @auth -i $outputSql -b
            if ($LASTEXITCODE -ne 0) { throw "sqlcmd exited with $LASTEXITCODE" }
            Write-Host "    executed OK" -ForegroundColor Green
            $summary.Add([pscustomobject]@{ Server = $srv; Stage = 'execute'; Result = 'OK'; Detail = $outputSql })
        } catch {
            Write-Warning ("execute failed on {0}: {1}" -f $srv, $_)
            $summary.Add([pscustomobject]@{ Server = $srv; Stage = 'execute'; Result = 'FAIL'; Detail = $_.ToString() })
        }
    } else {
        $summary.Add([pscustomobject]@{ Server = $srv; Stage = 'generate'; Result = 'OK'; Detail = $outputSql })
    }
}

Remove-Item $tempTemplate -Force -ErrorAction SilentlyContinue

Write-Host "`n=== Summary ===" -ForegroundColor Cyan
$summary | Format-Table -AutoSize
$summary | Export-Csv -Path (Join-Path $OutputDir 'summary.csv') -NoTypeInformation -Encoding UTF8
Write-Host "Summary: $(Join-Path $OutputDir 'summary.csv')"
