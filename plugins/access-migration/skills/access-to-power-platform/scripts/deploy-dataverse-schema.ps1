<#
.SYNOPSIS
  Idempotently deploys Dataverse Solution, Global Choices, Tables, Columns, Relationships,
  and Alternate Keys from migration-contract.json via the Dataverse Web API.
  Use -DryRun to validate and preview all planned operations without modifying Dataverse.
#>
param(
  [Parameter(Mandatory)][string]$ContractPath,
  [string]$EnvironmentUrl,
  [string]$AccessToken,
  [string]$ReceiptOutPath = ".\deploy-receipt.json",
  [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$Contract = Get-Content -LiteralPath (Resolve-Path -LiteralPath $ContractPath).Path -Raw | ConvertFrom-Json
$prefix = $Contract.decisions.publisherPrefix
$solutionName = $Contract.decisions.solutionName

function New-Label([string]$text) {
  return @{ '@odata.type' = 'Microsoft.Dynamics.CRM.Label'; LocalizedLabels = @(@{ '@odata.type' = 'Microsoft.Dynamics.CRM.LocalizedLabel'; Label = $text; LanguageCode = 1033 }) }
}

function Build-ColumnMetadata($col, [string]$tableLogical, [hashtable]$choiceIdMap = @{}) {
  $reqLevel = if ($col.required) { 'ApplicationRequired' } else { 'None' }
  $base = @{
    SchemaName = $col.logicalName
    DisplayName = New-Label $col.displayName
    RequiredLevel = @{ Value = $reqLevel; CanBeChanged = $true }
  }
  switch ($col.dataverseType) {
    'SingleLineText' {
      $fmtName = switch ($col.format) { 'Email'{'Email'} 'Phone'{'Phone'} 'URL'{'Url'} default{'Text'} }
      $base['@odata.type'] = 'Microsoft.Dynamics.CRM.StringAttributeMetadata'
      $base['MaxLength'] = if ($col.maxLength) { [int]$col.maxLength } else { 100 }
      $base['FormatName'] = @{ Value = $fmtName }
    }
    'MultilineText' {
      $base['@odata.type'] = 'Microsoft.Dynamics.CRM.MemoAttributeMetadata'
      $base['MaxLength'] = if ($col.maxLength) { [int]$col.maxLength } else { 2000 }
      $base['Format'] = if ($col.format -eq 'RichText') { 'RichText' } else { 'TextArea' }
    }
    'WholeNumber' {
      $base['@odata.type'] = 'Microsoft.Dynamics.CRM.IntegerAttributeMetadata'
      $base['Format'] = 'None'
      $base['MinValue'] = if ($null -ne $col.minValue) { [int]$col.minValue } else { -2147483648 }
      $base['MaxValue'] = if ($null -ne $col.maxValue) { [int]$col.maxValue } else { 2147483647 }
    }
    'BigInt' {
      $base['@odata.type'] = 'Microsoft.Dynamics.CRM.BigIntAttributeMetadata'
      $base['MinValue'] = -9223372036854775807
      $base['MaxValue'] = 9223372036854775807
    }
    'Currency' {
      $base['@odata.type'] = 'Microsoft.Dynamics.CRM.MoneyAttributeMetadata'
      $base['PrecisionSource'] = 2
      $base['MinValue'] = -922337203685477.0
      $base['MaxValue'] = 922337203685477.0
    }
    'Decimal' {
      $prec = if ($col.precision) { [int]$col.precision } else { 2 }
      $base['@odata.type'] = 'Microsoft.Dynamics.CRM.DecimalAttributeMetadata'
      $base['Precision'] = $prec
      $base['MinValue'] = -100000000000.0
      $base['MaxValue'] = 100000000000.0
    }
    'YesNo' {
      $base['@odata.type'] = 'Microsoft.Dynamics.CRM.BooleanAttributeMetadata'
      $base['DefaultValue'] = $false
      $base['OptionSet'] = @{
        '@odata.type' = 'Microsoft.Dynamics.CRM.BooleanOptionSetMetadata'
        TrueOption  = @{ Value = 1; Label = New-Label 'Yes' }
        FalseOption = @{ Value = 0; Label = New-Label 'No' }
      }
    }
    'DateTime' {
      $base['@odata.type'] = 'Microsoft.Dynamics.CRM.DateTimeAttributeMetadata'
      $base['Format'] = if ($col.dateBehavior -eq 'DateOnly') { 'DateOnly' } else { 'DateAndTime' }
      $base['DateTimeBehavior'] = @{ Value = if ($col.dateBehavior -eq 'DateOnly') { 'DateOnly' } else { 'UserLocal' } }
    }
    'Choice' {
      $base['@odata.type'] = 'Microsoft.Dynamics.CRM.PicklistAttributeMetadata'
      $cid = $choiceIdMap[$col.globalChoice]
      if (-not $cid) { throw "GlobalOptionSet MetadataId missing for $($col.globalChoice)" }
      $base['GlobalOptionSet@odata.bind'] = "/GlobalOptionSetDefinitions($cid)"
    }
    'File_Or_Image_ManualExtract' {
      $base['@odata.type'] = 'Microsoft.Dynamics.CRM.FileAttributeMetadata'
      $base['MaxSizeInKB'] = 32768
    }
    default { return $null }
  }
  return $base
}

$receipt = [ordered]@{
  deployedAt = (Get-Date).ToString('o')
  dryRun = [bool]$DryRun
  environmentUrl = $EnvironmentUrl
  solutionName = $solutionName
  publisherPrefix = $prefix
  globalChoices = @()
  tables = @()
  relationships = @()
  alternateKeys = @()
  manualActions = @()
}

if ($DryRun) {
  Write-Output "=== DRY RUN: Dataverse Schema Deployment Plan ==="
  Write-Output "Solution: $solutionName (prefix: $prefix)"
  foreach ($gc in $Contract.targetModel.globalChoices) {
    Write-Output "  [GlobalChoice] $($gc.logicalName) ($($gc.options.Count) options)"
    $receipt.globalChoices += [ordered]@{ logicalName = $gc.logicalName; status = 'planned' }
  }
  foreach ($t in $Contract.targetModel.tables) {
    $act = if ($t.targetAction) { $t.targetAction } else { 'create_custom' }
    $createCols = @($t.columns | Where-Object { $_.dataverseType -ne 'Lookup' -and $_.columnAction -ne 'map_existing' })
    $mapCols = @($t.columns | Where-Object { $_.columnAction -eq 'map_existing' })
    $fileCols = @($t.columns | Where-Object { $_.dataverseType -eq 'File_Or_Image_ManualExtract' })
    Write-Output "  [Table:$act] $($t.logicalName) (PrimaryName=$($t.primaryNameColumn), NewCols=$($createCols.Count), MappedStdCols=$($mapCols.Count), AltKeys=$($t.alternateKeys.Count), Owner=$($t.ownership))"
    foreach ($fc in $fileCols) {
      $receipt.manualActions += "Upload extracted OLE binaries for $($t.sourceTable).$($fc.sourceField) into Dataverse File column $($t.logicalName).$($fc.logicalName)"
    }
    $receipt.tables += [ordered]@{
      sourceTable = $t.sourceTable; logicalName = $t.logicalName; targetAction = $act; entitySetName = "$($t.logicalName)s"
      columns = $createCols.Count; mappedStandardColumns = $mapCols.Count; status = 'planned'
    }
    foreach ($ak in $t.alternateKeys) {
      $receipt.alternateKeys += [ordered]@{ table = $t.logicalName; key = $ak.name; columns = $ak.columns; status = 'planned' }
    }
  }
  foreach ($r in $Contract.targetModel.relationships) {
    Write-Output "  [Relationship N:1] $($r.childTable).$($r.lookupColumn) -> $($r.parentTable) (Self=$($r.isSelfReference), Delete=$($r.deleteBehavior))"
    $receipt.relationships += [ordered]@{ child = $r.childTable; parent = $r.parentTable; lookup = $r.lookupColumn; status = 'planned' }
  }
  $receipt | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $ReceiptOutPath -Encoding UTF8
  Write-Output "Dry-run receipt written: $ReceiptOutPath"
  exit 0
}

if ([string]::IsNullOrWhiteSpace($EnvironmentUrl)) {
  throw "EnvironmentUrl is required when not running with -DryRun (e.g. https://org.crm.dynamics.com)."
}
$baseUrl = $EnvironmentUrl.TrimEnd('/')
$apiBase = "$baseUrl/api/data/v9.2"

if ([string]::IsNullOrWhiteSpace($AccessToken)) {
  $AccessToken = (& az account get-access-token --resource $baseUrl --query accessToken -o tsv)
  if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($AccessToken)) {
    throw "Could not obtain Dataverse bearer token via 'az account get-access-token --resource $baseUrl'. Run 'az login' or pass -AccessToken."
  }
}

$headers = @{
  'Authorization' = "Bearer $AccessToken"
  'OData-MaxVersion' = '4.0'
  'OData-Version' = '4.0'
  'Accept' = 'application/json'
  'Content-Type' = 'application/json; charset=utf-8'
}

function Invoke-Dv($method, $relUrl, $bodyObj = $null, [switch]$WithSolution, [int]$maxRetries = 4) {
  $h = $headers.Clone()
  if ($WithSolution) { $h['MSCRM.SolutionUniqueName'] = $solutionName }
  $uri = "$apiBase/$($relUrl.TrimStart('/'))"
  $params = @{ Method = $method; Uri = $uri; Headers = $h }
  if ($null -ne $bodyObj) { $params['Body'] = ($bodyObj | ConvertTo-Json -Depth 15 -Compress) }
  for ($attempt = 1; $attempt -le $maxRetries; $attempt++) {
    try {
      return Invoke-RestMethod @params
    } catch {
      $detail = $_.ErrorDetails.Message
      if (-not $detail -and $_.Exception.Response) {
        try {
          $sr = New-Object System.IO.StreamReader($_.Exception.Response.GetResponseStream())
          $detail = $sr.ReadToEnd()
        } catch {}
      }
      $isTransient = ($detail -match '0x80040216|0x8004f011|0x80044150|0x80060888|429|Too Many Requests|503|Service Unavailable|timeout') -or ($_.Exception.Message -match '429|500|502|503|504')
      if ($isTransient -and $attempt -lt $maxRetries) {
        Start-Sleep -Seconds ($attempt * 3)
        continue
      }
      throw "Dataverse $method $relUrl failed: $($_.Exception.Message) | $detail"
    }
  }
}

function Get-DvWithRetry([string]$relUrl, [int]$maxAttempts = 6) {
  for ($a = 1; $a -le $maxAttempts; $a++) {
    try { return Invoke-Dv 'GET' $relUrl }
    catch {
      if ($a -eq $maxAttempts) { throw }
      Start-Sleep -Seconds ($a * 2)
    }
  }
}

# 1. Ensure Publisher & Solution exist
$solDisplay = if ($Contract.decisions.solutionDisplayName) { $Contract.decisions.solutionDisplayName } else { $solutionName }
$pubName = "${prefix}_publisher"
$pubRes = Invoke-Dv 'GET' "publishers?`$filter=customizationprefix eq '$prefix'&`$select=publisherid,uniquename,customizationoptionvalueprefix"
if ($pubRes.value.Count -gt 0) {
  $pubId = $pubRes.value[0].publisherid
  $pubOptPrefix = [int]$pubRes.value[0].customizationoptionvalueprefix
  Write-Output "Using existing publisher '$($pubRes.value[0].uniquename)' (prefix=$prefix, optionPrefix=$pubOptPrefix)"
} else {
  $pubOptPrefix = if ($Contract.decisions.optionValuePrefix) { [int]$Contract.decisions.optionValuePrefix } else { 10000 }
  $pubBody = @{ uniquename = $pubName; friendlyname = "$solDisplay Publisher"; customizationprefix = $prefix; customizationoptionvalueprefix = $pubOptPrefix }
  [void](Invoke-Dv 'POST' 'publishers' $pubBody)
  $pubId = (Invoke-Dv 'GET' "publishers?`$filter=uniquename eq '$pubName'&`$select=publisherid").value[0].publisherid
  Write-Output "Created publisher '$pubName' (prefix=$prefix, optionPrefix=$pubOptPrefix)"
}

$solRes = Invoke-Dv 'GET' "solutions?`$filter=uniquename eq '$solutionName'&`$select=solutionid"
if ($solRes.value.Count -eq 0) {
  $solBody = @{ uniquename = $solutionName; friendlyname = $solDisplay; version = '1.0.0.0'; 'publisherid@odata.bind' = "/publishers($pubId)" }
  [void](Invoke-Dv 'POST' 'solutions' $solBody)
  Write-Output "Created unmanaged solution: $solutionName ($solDisplay)"
} else {
  Write-Output "Using existing solution: $solutionName"
}

# 2. Global Choices
$choiceIdMap = @{}
foreach ($gc in $Contract.targetModel.globalChoices) {
  $meta = $null
  try { $meta = Invoke-Dv 'GET' "GlobalOptionSetDefinitions(Name='$($gc.logicalName)')" } catch {}
  if ($null -eq $meta) {
    $optArr = @($gc.options | ForEach-Object { @{ Value = [int]$_.value; Label = New-Label $_.label } })
    $gcBody = @{
      '@odata.type' = 'Microsoft.Dynamics.CRM.OptionSetMetadata'
      Name = $gc.logicalName; DisplayName = New-Label $gc.displayName
      IsGlobal = $true; OptionSetType = 'Picklist'; Options = $optArr
    }
    [void](Invoke-Dv 'POST' 'GlobalOptionSetDefinitions' $gcBody -WithSolution)
    $meta = Get-DvWithRetry "GlobalOptionSetDefinitions(Name='$($gc.logicalName)')"
    $st = 'created'
  } else { $st = 'exists' }
  $choiceIdMap[$gc.logicalName] = $meta.MetadataId
  Write-Output "  [GlobalChoice] $($gc.logicalName): $st ($($meta.MetadataId))"
  $receipt.globalChoices += [ordered]@{ logicalName = $gc.logicalName; metadataId = $meta.MetadataId; status = $st }
}

# 3. Tables & non-lookup columns (supports create_custom AND reuse_existing CDM tables)
foreach ($t in $Contract.targetModel.tables) {
  $tAction = if ($t.targetAction) { $t.targetAction } else { 'create_custom' }
  $entityExists = $false
  $entMeta = $null
  try { $entMeta = Invoke-Dv 'GET' "EntityDefinitions(LogicalName='$($t.logicalName)')?`$select=EntitySetName,LogicalName,MetadataId"; $entityExists = $true } catch {}

  if ($tAction -eq 'reuse_existing') {
    if (-not $entityExists) { throw "Contract requests reuse_existing for '$($t.logicalName)', but table does not exist in target Dataverse environment." }
    # Add reused table shell into the solution (without pulling all subcomponents)
    try {
      [void](Invoke-Dv 'POST' 'AddSolutionComponent' @{
        ComponentId = $entMeta.MetadataId; ComponentType = 1; SolutionUniqueName = $solutionName
        AddRequiredComponents = $false; DoNotIncludeSubcomponents = $true
      })
    } catch {}
    $tStatus = 'reused_existing'
  } else {
    $primCol = $t.columns | Where-Object { $_.isPrimaryName } | Select-Object -First 1
    if (-not $entityExists) {
      $primMeta = Build-ColumnMetadata $primCol $t.logicalName $choiceIdMap
      $primMeta['IsPrimaryName'] = $true
      $ownType = if ($t.ownership -eq 'Organization') { 'OrganizationOwned' } else { 'UserOwned' }
      $entBody = @{
        '@odata.type' = 'Microsoft.Dynamics.CRM.EntityMetadata'
        SchemaName = $t.logicalName
        DisplayName = New-Label $t.displayName
        DisplayCollectionName = New-Label $t.pluralName
        OwnershipType = $ownType
        HasNotes = $false; HasActivities = $false
        Attributes = @($primMeta)
      }
      [void](Invoke-Dv 'POST' 'EntityDefinitions' $entBody -WithSolution)
      Start-Sleep -Seconds 2
      $entMeta = Get-DvWithRetry "EntityDefinitions(LogicalName='$($t.logicalName)')?`$select=EntitySetName,LogicalName,MetadataId"
      $tStatus = 'created'
    } else { $tStatus = 'exists' }
  }

  $existingAttrs = (Get-DvWithRetry "EntityDefinitions(LogicalName='$($t.logicalName)')/Attributes?`$select=LogicalName").value | ForEach-Object { $_.LogicalName }
  $createdCols = 0
  foreach ($col in $t.columns) {
    if ($col.isPrimaryName -or $col.dataverseType -eq 'Lookup' -or $col.columnAction -eq 'map_existing') { continue }
    if ($existingAttrs -contains $col.logicalName) { continue }
    $meta = Build-ColumnMetadata $col $t.logicalName $choiceIdMap
    if ($null -ne $meta) {
      [void](Invoke-Dv 'POST' "EntityDefinitions(LogicalName='$($t.logicalName)')/Attributes" $meta -WithSolution)
      $createdCols++
    }
  }

  Write-Output "  [Table] $($t.logicalName) ($($entMeta.EntitySetName)): $tStatus (+$createdCols custom cols)"
  $receipt.tables += [ordered]@{
    sourceTable = $t.sourceTable; logicalName = $t.logicalName; targetAction = $tAction
    entitySetName = $entMeta.EntitySetName; status = $tStatus; newColumnsCreated = $createdCols
  }
}

# 4. Relationships (N:1 Lookups including Self-References)
foreach ($r in $Contract.targetModel.relationships) {
  $relSchema = if ($r.schemaName) { $r.schemaName } elseif ($r.parentTable.StartsWith("${prefix}_")) { "$($r.parentTable)_$($r.childTable)_$($r.lookupColumn)" } else { "${prefix}_$($r.parentTable)_$($r.childTable)_$($r.lookupColumn)" }
  $relExists = $false
  try { [void](Invoke-Dv 'GET' "RelationshipDefinitions(SchemaName='$relSchema')"); $relExists = $true } catch {}
  if (-not $relExists) {
    $childTableObj = $Contract.targetModel.tables | Where-Object { $_.logicalName -eq $r.childTable } | Select-Object -First 1
    $lkpCol = $childTableObj.columns | Where-Object { $_.logicalName -eq $r.lookupColumn } | Select-Object -First 1
    $reqLvl = if ($lkpCol -and $lkpCol.required) { 'ApplicationRequired' } else { 'None' }
    $delBeh = if ($r.isSelfReference) { 'RemoveLink' } elseif ($r.deleteBehavior -eq 'Cascade') { 'Cascade' } else { 'Restrict' }
    $relBody = @{
      '@odata.type' = 'Microsoft.Dynamics.CRM.OneToManyRelationshipMetadata'
      SchemaName = $relSchema
      ReferencedEntity = $r.parentTable
      ReferencingEntity = $r.childTable
      CascadeConfiguration = @{ Delete = $delBeh; Assign = 'NoCascade'; Share = 'NoCascade'; Unshare = 'NoCascade'; Reparent = 'NoCascade'; Merge = 'NoCascade' }
      Lookup = @{
        '@odata.type' = 'Microsoft.Dynamics.CRM.LookupAttributeMetadata'
        SchemaName = $r.lookupColumn
        DisplayName = New-Label $(if($lkpCol){$lkpCol.displayName}else{$r.lookupColumn})
        RequiredLevel = @{ Value = $reqLvl; CanBeChanged = $true }
      }
    }
    [void](Invoke-Dv 'POST' 'RelationshipDefinitions' $relBody -WithSolution)
    $rSt = 'created'
  } else { $rSt = 'exists' }
  Write-Output "  [Rel] $relSchema : $rSt"
  $receipt.relationships += [ordered]@{ schemaName = $relSchema; child = $r.childTable; parent = $r.parentTable; lookup = $r.lookupColumn; status = $rSt }
}

# 5. Alternate Keys (after relationships so composite FK alternate keys work)
foreach ($t in $Contract.targetModel.tables) {
  $existingKeys = (Invoke-Dv 'GET' "EntityDefinitions(LogicalName='$($t.logicalName)')/Keys?`$select=LogicalName").value | ForEach-Object { $_.LogicalName }
  foreach ($ak in $t.alternateKeys) {
    if ($existingKeys -contains $ak.name) {
      $receipt.alternateKeys += [ordered]@{ table = $t.logicalName; key = $ak.name; status = 'exists' }
      continue
    }
    $keyBody = @{
      SchemaName = $ak.name
      DisplayName = New-Label $ak.name
      KeyAttributes = @($ak.columns)
    }
    [void](Invoke-Dv 'POST' "EntityDefinitions(LogicalName='$($t.logicalName)')/Keys" $keyBody -WithSolution)
    Write-Output "  [AltKey] $($t.logicalName).$($ak.name): created"
    $receipt.alternateKeys += [ordered]@{ table = $t.logicalName; key = $ak.name; status = 'created' }
  }
}

# 6. Publish all customizations
Write-Output "Publishing all customizations..."
[void](Invoke-Dv 'POST' 'PublishAllXml' @{})

# 7. Poll Alternate Keys until Active (up to 150s)
Write-Output "Waiting for Alternate Key SQL indexes to become Active..."
$deadline = (Get-Date).AddSeconds(150)
do {
  $pending = 0
  foreach ($akRec in $receipt.alternateKeys) {
    $kMeta = (Invoke-Dv 'GET' "EntityDefinitions(LogicalName='$($akRec.table)')/Keys?`$select=LogicalName,EntityKeyIndexStatus").value | Where-Object { $_.LogicalName -eq $akRec.key } | Select-Object -First 1
    if ($kMeta) {
      $akRec.indexStatus = $kMeta.EntityKeyIndexStatus
      if ($kMeta.EntityKeyIndexStatus -ne 'Active') { $pending++ }
    }
  }
  if ($pending -gt 0) { Start-Sleep -Seconds 5 }
} while ($pending -gt 0 -and (Get-Date) -lt $deadline)
Write-Output "Alternate key check finished (remaining non-active: $pending)"

$receipt | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $ReceiptOutPath -Encoding UTF8
Write-Output "Deployment complete -> $ReceiptOutPath"
