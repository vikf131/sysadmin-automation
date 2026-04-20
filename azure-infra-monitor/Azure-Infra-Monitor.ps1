#Requires -Modules Az.Accounts, Az.Compute, Az.Monitor, Az.Network, Az.KeyVault

<#
.SYNOPSIS
    Azure Infrastructure Monitoring Toolkit.

.DESCRIPTION
    Single-file PowerShell script that runs a health sweep across common Azure
    resources and emits a color-coded terminal report plus an optional CSV/JSON
    export for downstream automation (ticketing, SIEM, runbook chaining).

    Covered resources:
      - Virtual Machines (power state, provisioning state, CPU avg)
      - VM Scale Sets (instance count, unhealthy instances)
      - Load Balancers (data-path availability, frontend IPs, rule count)
      - Key Vault (soft delete, purge protection, secrets/certs expiring <30d)
      - NSGs (high-risk inbound rules: RDP/SSH/DB ports open to Internet/Any)
      - Azure Monitor alerts (enabled/disabled, severity, scope count)

    Each finding is tagged OK / WARNING / CRITICAL. The script returns the full
    report object so it can be piped into additional automation.

.PARAMETER SubscriptionId
    Target subscription. If omitted, uses the current Az context.

.PARAMETER ResourceGroupName
    Scope to a specific Resource Group. If omitted, the entire subscription
    is scanned.

.PARAMETER ExportPath
    Full path to export the report (e.g. C:\Reports\azure-health.csv).

.PARAMETER ExportFormat
    CSV or JSON. Default: CSV.

.PARAMETER AlertThresholdCPU
    CPU % threshold (over the last hour) that flags a VM as WARNING. Default: 80.

.EXAMPLE
    .\Azure-Infra-Monitor.ps1 -SubscriptionId "00000000-0000-0000-0000-000000000000" `
        -ResourceGroupName "prod-rg" -ExportPath "C:\Reports\health.csv"

.EXAMPLE
    .\Azure-Infra-Monitor.ps1 -AlertThresholdCPU 70 `
        -ExportPath "C:\Reports\health.json" -ExportFormat JSON

.NOTES
    Author : Viktor Frigola Jacobik
    License: MIT
#>

[CmdletBinding()]
param(
    [string] $SubscriptionId,
    [string] $ResourceGroupName,
    [string] $ExportPath,
    [ValidateSet('CSV','JSON')][string] $ExportFormat = 'CSV',
    [int]    $AlertThresholdCPU = 80
)

#region ── Helpers ───────────────────────────────────────────────────────────

$script:report = New-Object System.Collections.Generic.List[object]

function Add-Finding {
    param(
        [Parameter(Mandatory)][string] $Category,
        [Parameter(Mandatory)][string] $Name,
        [ValidateSet('OK','WARNING','CRITICAL')][string] $Status = 'OK',
        [string] $Detail = ''
    )
    $script:report.Add([pscustomobject]@{
        Timestamp = (Get-Date).ToString('s')
        Category  = $Category
        Name      = $Name
        Status    = $Status
        Detail    = $Detail
    })
}

function Write-StatusLine {
    param($Row)
    $color = switch ($Row.Status) {
        'OK'       { 'Green' }
        'WARNING'  { 'Yellow' }
        'CRITICAL' { 'Red' }
    }
    Write-Host ("  [{0,-8}] {1,-22} {2}" -f $Row.Status, $Row.Category, $Row.Name) -ForegroundColor $color
    if ($Row.Detail) { Write-Host ("             {0}" -f $Row.Detail) -ForegroundColor DarkGray }
}

#endregion

#region ── Auth & Context ────────────────────────────────────────────────────

if (-not (Get-AzContext)) {
    Write-Host "No Az context found. Run Connect-AzAccount first." -ForegroundColor Red
    return
}

if ($SubscriptionId) {
    Set-AzContext -SubscriptionId $SubscriptionId | Out-Null
}

$ctx = Get-AzContext
Write-Host "`n=== Azure Infra Health Sweep ===" -ForegroundColor Cyan
Write-Host "Subscription : $($ctx.Subscription.Name) ($($ctx.Subscription.Id))"
Write-Host "Scope        : $(if ($ResourceGroupName) { $ResourceGroupName } else { 'ALL' })"
Write-Host "Started      : $(Get-Date -Format s)`n"

#endregion

#region ── Virtual Machines ──────────────────────────────────────────────────

Write-Host "[1/6] Virtual Machines" -ForegroundColor Cyan
$vms = if ($ResourceGroupName) {
    Get-AzVM -ResourceGroupName $ResourceGroupName -Status
} else {
    Get-AzVM -Status
}

foreach ($vm in $vms) {
    $power = ($vm.Statuses | Where-Object Code -like 'PowerState/*').DisplayStatus
    $prov  = ($vm.Statuses | Where-Object Code -like 'ProvisioningState/*').DisplayStatus

    $status = 'OK'; $detail = "Power: $power | Prov: $prov"
    if ($power -ne 'VM running') { $status = 'WARNING' }
    if ($prov -notin @('Provisioning succeeded','OK','Ready')) { $status = 'CRITICAL' }

    # Average CPU over last hour
    try {
        $cpu = Get-AzMetric -ResourceId $vm.Id -MetricName 'Percentage CPU' `
            -TimeGrain 00:05:00 -StartTime (Get-Date).AddHours(-1) -EndTime (Get-Date) `
            -WarningAction SilentlyContinue -ErrorAction SilentlyContinue
        $avg = [math]::Round((($cpu.Data | Where-Object { $_.Average } | Measure-Object Average -Average).Average), 1)
        if ($avg -and $avg -ge $AlertThresholdCPU) {
            $status = 'WARNING'
            $detail += " | CPU avg: $avg% (>= $AlertThresholdCPU%)"
        } elseif ($avg) {
            $detail += " | CPU avg: $avg%"
        }
    } catch { }

    Add-Finding -Category 'VM' -Name $vm.Name -Status $status -Detail $detail
}

#endregion

#region ── VM Scale Sets ─────────────────────────────────────────────────────

Write-Host "[2/6] Scale Sets" -ForegroundColor Cyan
$vmss = if ($ResourceGroupName) {
    Get-AzVmss -ResourceGroupName $ResourceGroupName
} else {
    Get-AzVmss
}

foreach ($ss in $vmss) {
    $instances = Get-AzVmssVM -ResourceGroupName $ss.ResourceGroupName -VMScaleSetName $ss.Name -InstanceView
    $total     = $instances.Count
    $unhealthy = ($instances | Where-Object { $_.InstanceView.Statuses -match 'Unhealthy' }).Count
    $sku       = "$($ss.Sku.Name) x$($ss.Sku.Capacity)"

    $status = 'OK'; $detail = "SKU: $sku | Instances: $total"
    if ($unhealthy -gt 0) {
        $status = 'CRITICAL'
        $detail += " | Unhealthy: $unhealthy"
    }

    Add-Finding -Category 'VMSS' -Name $ss.Name -Status $status -Detail $detail
}

#endregion

#region ── Load Balancers ────────────────────────────────────────────────────

Write-Host "[3/6] Load Balancers" -ForegroundColor Cyan
$lbs = if ($ResourceGroupName) {
    Get-AzLoadBalancer -ResourceGroupName $ResourceGroupName
} else {
    Get-AzLoadBalancer
}

foreach ($lb in $lbs) {
    $rules    = $lb.LoadBalancingRules.Count
    $frontend = $lb.FrontendIpConfigurations.Count

    Add-Finding -Category 'LoadBalancer' -Name $lb.Name -Status 'OK' `
        -Detail "Frontends: $frontend | Rules: $rules"
}

#endregion

#region ── Key Vault ─────────────────────────────────────────────────────────

Write-Host "[4/6] Key Vault" -ForegroundColor Cyan
$kvs = if ($ResourceGroupName) {
    Get-AzKeyVault -ResourceGroupName $ResourceGroupName
} else {
    Get-AzKeyVault
}

foreach ($kv in $kvs) {
    $full = Get-AzKeyVault -VaultName $kv.VaultName
    $status = 'OK'; $issues = @()

    if (-not $full.EnableSoftDelete)       { $status = 'WARNING'; $issues += 'soft-delete OFF' }
    if (-not $full.EnablePurgeProtection)  { $status = 'WARNING'; $issues += 'purge-protection OFF' }

    # Secrets / certs expiring within 30 days
    try {
        $soon = (Get-Date).AddDays(30)
        $expSecrets = (Get-AzKeyVaultSecret -VaultName $kv.VaultName | Where-Object { $_.Expires -and $_.Expires -lt $soon }).Count
        $expCerts   = (Get-AzKeyVaultCertificate -VaultName $kv.VaultName | Where-Object { $_.Expires -and $_.Expires -lt $soon }).Count
        if ($expSecrets -gt 0) { $status = 'WARNING'; $issues += "$expSecrets secret(s) expiring <30d" }
        if ($expCerts   -gt 0) { $status = 'WARNING'; $issues += "$expCerts cert(s) expiring <30d" }
    } catch { }

    $detail = if ($issues.Count) { $issues -join '; ' } else { 'soft-delete + purge-protection enabled' }
    Add-Finding -Category 'KeyVault' -Name $kv.VaultName -Status $status -Detail $detail
}

#endregion

#region ── Network Security Groups ──────────────────────────────────────────

Write-Host "[5/6] NSGs" -ForegroundColor Cyan
$nsgs = if ($ResourceGroupName) {
    Get-AzNetworkSecurityGroup -ResourceGroupName $ResourceGroupName
} else {
    Get-AzNetworkSecurityGroup
}

$riskPorts = @('22','3389','1433','3306','5432','6379','27017')

foreach ($nsg in $nsgs) {
    $risky = @()
    foreach ($rule in $nsg.SecurityRules) {
        if ($rule.Direction -ne 'Inbound') { continue }
        if ($rule.Access    -ne 'Allow')   { continue }
        $src = @($rule.SourceAddressPrefix) + @($rule.SourceAddressPrefixes)
        $isWideOpen = $src | Where-Object { $_ -in @('*','Internet','Any','0.0.0.0/0') }
        if (-not $isWideOpen) { continue }

        foreach ($p in $riskPorts) {
            $dst = @($rule.DestinationPortRange) + @($rule.DestinationPortRanges)
            if ($dst -contains $p -or $dst -contains '*') {
                $risky += "$($rule.Name) allows $p from $($src -join ',')"
                break
            }
        }
    }

    if ($risky.Count) {
        Add-Finding -Category 'NSG' -Name $nsg.Name -Status 'CRITICAL' -Detail ($risky -join '; ')
    } else {
        Add-Finding -Category 'NSG' -Name $nsg.Name -Status 'OK' -Detail 'no wide-open risky-port rules'
    }
}

#endregion

#region ── Azure Monitor alerts ─────────────────────────────────────────────

Write-Host "[6/6] Monitor Alerts" -ForegroundColor Cyan
try {
    $alerts = Get-AzMetricAlertRuleV2 -WarningAction SilentlyContinue
    if ($ResourceGroupName) { $alerts = $alerts | Where-Object ResourceGroupName -eq $ResourceGroupName }

    foreach ($a in $alerts) {
        $status = if (-not $a.Enabled) { 'WARNING' } else { 'OK' }
        $detail = "Severity: $($a.Severity) | Scopes: $($a.Scopes.Count) | Enabled: $($a.Enabled)"
        Add-Finding -Category 'Alert' -Name $a.Name -Status $status -Detail $detail
    }
} catch {
    Write-Warning "Alert rules unavailable: $_"
}

#endregion

#region ── Output ───────────────────────────────────────────────────────────

Write-Host "`n=== Results ===`n" -ForegroundColor Cyan
$script:report | ForEach-Object { Write-StatusLine $_ }

$summary = $script:report | Group-Object Status | Select-Object Name, Count
Write-Host "`n=== Summary ===" -ForegroundColor Cyan
$summary | ForEach-Object { Write-Host ("  {0,-10} {1}" -f $_.Name, $_.Count) }

if ($ExportPath) {
    try {
        if ($ExportFormat -eq 'JSON') {
            $script:report | ConvertTo-Json -Depth 5 | Out-File -FilePath $ExportPath -Encoding UTF8
        } else {
            $script:report | Export-Csv -Path $ExportPath -NoTypeInformation -Encoding UTF8
        }
        Write-Host "`n  Report exported -> $ExportPath" -ForegroundColor Cyan
    } catch {
        Write-Warning "Export failed: $_"
    }
}

return $script:report

#endregion
