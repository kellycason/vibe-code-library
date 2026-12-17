<#
.SYNOPSIS
  Generates concise, zero-slop customer Solution Documentation (solution-documentation.md)
  from migration-contract.json plus optional deploy-receipt.json, verify-migration.json,
  and reachability.json.
#>
param(
  [Parameter(Mandatory)][string]$ContractPath,
  [Parameter(Mandatory)][string]$OutPath,
  [string]$DeployReceiptPath,
  [string]$VerifyPath,
  [string]$ReachabilityPath,
  [string]$AppReceiptPath
)

$ErrorActionPreference = 'Stop'
$c = Get-Content -LiteralPath (Resolve-Path -LiteralPath $ContractPath).Path -Raw | ConvertFrom-Json
$receipt = if ($DeployReceiptPath -and (Test-Path -LiteralPath $DeployReceiptPath)) { Get-Content -LiteralPath $DeployReceiptPath -Raw | ConvertFrom-Json } else { $null }
$verify  = if ($VerifyPath -and (Test-Path -LiteralPath $VerifyPath)) { Get-Content -LiteralPath $VerifyPath -Raw | ConvertFrom-Json } else { $null }
$reach   = if ($ReachabilityPath -and (Test-Path -LiteralPath $ReachabilityPath)) { Get-Content -LiteralPath $ReachabilityPath -Raw | ConvertFrom-Json } else { $null }
$appRec  = if ($AppReceiptPath -and (Test-Path -LiteralPath $AppReceiptPath)) { Get-Content -LiteralPath $AppReceiptPath -Raw | ConvertFrom-Json } else { $null }

$sb = New-Object System.Text.StringBuilder
$envLabel = if ($receipt -and $receipt.environmentUrl) { $receipt.environmentUrl } else { 'Planned (not yet deployed)' }
$statusLabel = if ($verify -and -not $verify.dryRun) {
  if ($verify.allRowCountsMatch -and $verify.errorCount -eq 0) { 'Deployed & Verified' } else { "Deployed with $($verify.errorCount) issue(s)" }
} elseif ($receipt -and -not $receipt.dryRun) { 'Schema Deployed' } else { 'Blueprint / Pre-Deploy' }

[void]$sb.AppendLine("# Solution Documentation — $($c.decisions.solutionName)")
[void]$sb.AppendLine("")
[void]$sb.AppendLine("| Field | Value |")
[void]$sb.AppendLine("| --- | --- |")
[void]$sb.AppendLine("| **Legacy Source** | ``$($c.source.fileName)`` (SHA-256: ``$($c.source.sha256.Substring(0,12))...``) |")
[void]$sb.AppendLine("| **Solution / Prefix** | ``$($c.decisions.solutionName)`` / ``$($c.decisions.publisherPrefix)`` |")
[void]$sb.AppendLine("| **Target App UX** | ``$($c.decisions.primaryAppTarget)`` |")
[void]$sb.AppendLine("| **Security Model** | $($c.decisions.securityModel.ownership) ownership · Roles: $($c.decisions.securityModel.roles -join ', ') |")
[void]$sb.AppendLine("| **Environment / Status** | $envLabel — **$statusLabel** |")
if ($appRec -and $appRec.appUrl) {
  [void]$sb.AppendLine("| **Published App** | [$($appRec.displayName)]($($appRec.appUrl)) (``$($appRec.uniqueName)``) |")
}
[void]$sb.AppendLine("")

# ER Diagram
[void]$sb.AppendLine("## 1. Dataverse ER Diagram")
[void]$sb.AppendLine("")
[void]$sb.AppendLine('```mermaid')
[void]$sb.AppendLine("erDiagram")
foreach ($r in $c.targetModel.relationships) {
  $card = if ($r.isSelfReference) { 'o|--o{' } else { '||--o{' }
  $lbl = if ($r.isSelfReference) { "$($r.lookupColumn) (self)" } else { $r.lookupColumn }
  [void]$sb.AppendLine("  $($r.parentTable) $card $($r.childTable) : `"$lbl`"")
}
[void]$sb.AppendLine('```')
[void]$sb.AppendLine("")

# As-Was -> To-Be Table Map
[void]$sb.AppendLine("## 2. Table & Key Reference (As-Was → To-Be)")
[void]$sb.AppendLine("")
[void]$sb.AppendLine("| Access Table | Dataverse Table | Strategy | Primary Name | Rows | Alternate Keys |")
[void]$sb.AppendLine("| --- | --- | --- | --- | ---: | --- |")
foreach ($t in $c.targetModel.tables) {
  $keys = ($t.alternateKeys | ForEach-Object { "``($($_.columns -join ', '))``" }) -join ', '
  if (-not $keys) { $keys = '—' }
  $strat = if ($t.targetAction -eq 'reuse_existing') { 'Reuse Existing' } else { 'Create Custom' }
  [void]$sb.AppendLine("| ``$($t.sourceTable)`` | ``$($t.logicalName)`` | $strat | ``$($t.primaryNameColumn)`` | $($t.rowCount) | $keys |")
}
[void]$sb.AppendLine("")

# Global Choices
if ($c.targetModel.globalChoices.Count -gt 0) {
  [void]$sb.AppendLine("## 3. Global Choices")
  [void]$sb.AppendLine("")
  [void]$sb.AppendLine("| Choice Logical Name | Source Field | Options |")
  [void]$sb.AppendLine("| --- | --- | --- |")
  foreach ($gc in $c.targetModel.globalChoices) {
    $opts = ($gc.options | ForEach-Object { "$($_.label) ($($_.value))" }) -join ', '
    [void]$sb.AppendLine("| ``$($gc.logicalName)`` | ``$($gc.sourceField)`` | $opts |")
  }
  [void]$sb.AppendLine("")
}

# Column-level reference (compact per table)
[void]$sb.AppendLine("## 4. Column Mapping Details")
[void]$sb.AppendLine("")
foreach ($t in $c.targetModel.tables) {
  [void]$sb.AppendLine("### ``$($t.logicalName)`` (from ``$($t.sourceTable)``)")
  [void]$sb.AppendLine("| Dataverse Column | Source Field | Type | Constraints / Target |")
  [void]$sb.AppendLine("| --- | --- | --- | --- |")
  foreach ($col in $t.columns) {
    $meta = @()
    if ($col.columnAction -eq 'map_existing') { $meta += 'Standard CDM' }
    if ($col.isPrimaryName) { $meta += 'PrimaryName' }
    if ($col.required) { $meta += 'Required' }
    if ($col.format) { $meta += $col.format }
    if ($col.maxLength) { $meta += "max=$($col.maxLength)" }
    if ($col.precision) { $meta += "precision=$($col.precision)" }
    if ($col.dateBehavior) { $meta += $col.dateBehavior }
    if ($col.targetTable) { $meta += "→ ``$($col.targetTable)``" + $(if($col.isSelfReference){' (self)'}else{''}) }
    if ($col.globalChoice) { $meta += "Choice: ``$($col.globalChoice)``" }
    [void]$sb.AppendLine("| ``$($col.logicalName)`` | ``$($col.sourceField)`` | $($col.dataverseType) | $($meta -join ' · ') |")
  }
  [void]$sb.AppendLine("")
}

# Data Migration & Known Exceptions
[void]$sb.AppendLine("## 5. Data Migration, Rules & Known Exceptions")
[void]$sb.AppendLine("")
[void]$sb.AppendLine("- **Load order:** ``$($c.dataMigrationPlan.loadOrder -join ' → ')``")
if ($c.dataMigrationPlan.twoPassSelfRefTables.Count -gt 0) {
  [void]$sb.AppendLine("- **2-pass self-lookup tables:** ``$($c.dataMigrationPlan.twoPassSelfRefTables -join ', ')``")
}
if ($c.facts.dataAnomalies.Count -gt 0) {
  [void]$sb.AppendLine("- **Source data anomalies:**")
  foreach ($a in $c.facts.dataAnomalies) { [void]$sb.AppendLine("  - $a") }
}
if ($c.decisions.dataCleanupDecisions.Count -gt 0) {
  [void]$sb.AppendLine("- **Approved business / cleanup rules:**")
  foreach ($d in $c.decisions.dataCleanupDecisions) { [void]$sb.AppendLine("  - $d") }
}
if ($c.facts.compatibilityIssues.Count -gt 0) {
  [void]$sb.AppendLine("- **Compatibility findings handled:**")
  foreach ($ci in $c.facts.compatibilityIssues) { [void]$sb.AppendLine("  - **[$($ci.severity)]** ``$($ci.table).$($ci.field)``: $($ci.issue)") }
}
if ($receipt -and $receipt.manualActions -and $receipt.manualActions.Count -gt 0) {
  [void]$sb.AppendLine("- **Post-deploy manual actions:**")
  foreach ($ma in $receipt.manualActions) { [void]$sb.AppendLine("  - $ma") }
}
[void]$sb.AppendLine("")

# Automation & Logic Migration (if present)
if ($c.automationPlan -and $c.automationPlan.Count -gt 0) {
  [void]$sb.AppendLine("## 5A. Automation & Logic Migration Plan")
  [void]$sb.AppendLine("")
  [void]$sb.AppendLine("| Legacy Object | Kind | Reachability | Target | Trigger / Summary | Status |")
  [void]$sb.AppendLine("| --- | --- | --- | --- | --- | --- |")
  foreach ($ap in $c.automationPlan) {
    $desc = @($ap.trigger, $ap.summary) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    $descTxt = if ($desc.Count -gt 0) { $desc -join ' — ' } else { '—' }
    [void]$sb.AppendLine("| ``$($ap.sourceObject)`` | $($ap.sourceKind) | $($ap.reachability) | ``$($ap.targetType)`` | $descTxt | $($ap.status) |")
  }
  [void]$sb.AppendLine("")
}

# Legacy Reachability / Quarantined Objects (if present)
if ($reach -and ($reach.quarantinedObjects.Count -gt 0 -or $reach.dynamicCodeFlags.Count -gt 0)) {
  [void]$sb.AppendLine("## 6. Legacy Logic Audit")
  [void]$sb.AppendLine("")
  if ($reach.dynamicCodeFlags.Count -gt 0) {
    [void]$sb.AppendLine("- **Dynamic/External VBA patterns flagged:**")
    foreach ($df in $reach.dynamicCodeFlags) { [void]$sb.AppendLine("  - ``$($df.source)`` — $($df.pattern)") }
  }
  if ($reach.quarantinedObjects.Count -gt 0) {
    [void]$sb.AppendLine("- **Quarantined / unreferenced objects (confirm retire):**")
    foreach ($qo in $reach.quarantinedObjects) { [void]$sb.AppendLine("  - [$($qo.kind)] ``$($qo.name)``") }
  }
  [void]$sb.AppendLine("")
}

# Verification Results (if run)
if ($verify -and $verify.tableChecks) {
  [void]$sb.AppendLine("## 7. Reconciliation Results ($(if($verify.dryRun){'Dry-Run'}else{'Live'}))")
  [void]$sb.AppendLine("")
  [void]$sb.AppendLine("| Table | Expected Rows | $(if($verify.dryRun){'Exported Rows'}else{'Dataverse Rows'}) | Match |")
  [void]$sb.AppendLine("| --- | ---: | ---: | --- |")
  foreach ($tc in $verify.tableChecks) {
    $act = if ($verify.dryRun) { $tc.exportedRows } else { $tc.actualRows }
    $ok = if ($tc.match) { 'PASS' } else { 'FAIL' }
    [void]$sb.AppendLine("| ``$($tc.table)`` | $($tc.expectedRows) | $act | **$ok** |")
  }
  [void]$sb.AppendLine("")
}

$parent = Split-Path -Parent $OutPath
if ($parent) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
$sb.ToString() | Set-Content -LiteralPath $OutPath -Encoding UTF8
Write-Output "Documentation written: $OutPath"
