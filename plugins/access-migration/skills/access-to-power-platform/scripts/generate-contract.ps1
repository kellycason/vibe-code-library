<#
.SYNOPSIS
  Deterministically generates migration-contract.json from inventory.json + approved decisions.
  Guarantees zero hallucinated tables, columns, relationships, or load order.
#>
param(
  [Parameter(Mandatory)][string]$InventoryPath,
  [Parameter(Mandatory)][string]$OutPath,
  [string]$SolutionName = 'MigratedAccessSolution',
  [string]$SolutionDisplayName = '',
  [string]$PublisherPrefix = 'app',
  [int]$OptionValuePrefix = 10000,
  [ValidateSet('model_driven','model_driven_plus_custom','canvas','code_app','power_pages','dataverse_only')]
  [string]$PrimaryAppTarget = 'model_driven',
  [string]$ReportingTarget = 'none',
  [string]$Ownership = 'Organization',
  [string[]]$Roles = @('App Staff (Full CRUD)'),
  [string[]]$ConvertChoices = @(), # Format: "Table.Field"
  [string[]]$ReuseTables = @(),    # Format: "SourceTable=dataverse_logical_name" e.g. "Patrons=contact"
  [switch]$KeepLegacyIds = $true,
  [string[]]$DataAnomalies = @(),
  [string[]]$DataCleanupDecisions = @(),
  [string[]]$DateTimeWithTimeFields = @(), # Format: "Table.Field" that need UserLocal Date+Time instead of DateOnly
  [string]$ReachabilityPath = '',          # Optional path to reachability.json (auto-detected beside inventory.json if omitted)
  [string]$AutomationPlanPath = ''         # Optional JSON file with approved automationPlan[] entries from Phase 2
)

$ErrorActionPreference = 'Stop'
$inv = Get-Content -LiteralPath (Resolve-Path -LiteralPath $InventoryPath).Path -Raw | ConvertFrom-Json
$prefix = $PublisherPrefix.ToLowerInvariant() -replace '[^a-z0-9]',''
if ([string]::IsNullOrWhiteSpace($SolutionDisplayName)) { $SolutionDisplayName = $SolutionName }

# Load CDM standard table registry
$cdmPath = Join-Path (Split-Path $PSScriptRoot -Parent) 'references\cdm-mappings.json'
$cdmRegistry = @{}
if (Test-Path -LiteralPath $cdmPath) {
  $rawCdm = Get-Content -LiteralPath $cdmPath -Raw | ConvertFrom-Json
  foreach ($p in $rawCdm.PSObject.Properties) { $cdmRegistry[$p.Name.ToLowerInvariant()] = $p.Value }
}

# Parse ReuseTables ("Patrons=contact")
$reuseMap = @{}
foreach ($rt in $ReuseTables) {
  if ($rt -match '^([^=]+)=(.+)$') {
    $reuseMap[$Matches[1].Trim()] = $Matches[2].Trim().ToLowerInvariant()
  }
}

function To-Singular([string]$name) {
  if ($name -match 'ies$') { return ($name -replace 'ies$','y') }
  if ($name -match '(sses|uses|xes|zes|ches|shes)$') { return ($name -replace 'es$','') }
  if ($name -match 's$' -and $name -notmatch 'ss$|us$') { return ($name -replace 's$','') }
  return $name
}

function To-Logical([string]$p, [string]$name) {
  return "{0}_{1}" -f $p, (($name -replace '[^A-Za-z0-9]','').ToLowerInvariant())
}

function Ensure-Prefixed([string]$p, [string]$schema) {
  if ($schema.StartsWith("${p}_")) { return $schema }
  return "${p}_${schema}"
}

# Build table lookup + logical names (respecting reused existing tables)
$tableLogicalMap = @{}
foreach ($t in $inv.tables) {
  if ($reuseMap.ContainsKey($t.name)) {
    $tableLogicalMap[$t.name] = $reuseMap[$t.name]
  } else {
    $sing = To-Singular $t.name
    $tableLogicalMap[$t.name] = To-Logical $prefix $sing
  }
}

# Build FK lookup: "ForeignTable.ForeignField" -> ParentTable
$fkTargetMap = @{}
foreach ($r in $inv.relations) {
  foreach ($rf in $r.fields) {
    $fkTargetMap["$($r.foreignTable).$($rf.foreignField)"] = $r.table
  }
}

# Topological sort (Kahn's algorithm, ignoring self-references)
$inDegree = @{}
$adj = @{}
foreach ($t in $inv.tables) { $inDegree[$t.name] = 0; $adj[$t.name] = New-Object System.Collections.Generic.HashSet[string] }
foreach ($r in $inv.relations) {
  if ($r.table -eq $r.foreignTable) { continue }
  if ($adj[$r.table].Add($r.foreignTable)) { $inDegree[$r.foreignTable]++ }
}
$queue = New-Object System.Collections.Generic.Queue[string]
foreach ($k in ($inDegree.Keys | Sort-Object)) { if ($inDegree[$k] -eq 0) { $queue.Enqueue($k) } }
$loadOrder = New-Object System.Collections.ArrayList
while ($queue.Count -gt 0) {
  $cur = $queue.Dequeue()
  [void]$loadOrder.Add($cur)
  foreach ($nxt in ($adj[$cur] | Sort-Object)) {
    $inDegree[$nxt]--
    if ($inDegree[$nxt] -eq 0) { $queue.Enqueue($nxt) }
  }
}
# Append any cyclic tables at end so none are missed
foreach ($t in $inv.tables) { if ($loadOrder -notcontains $t.name) { [void]$loadOrder.Add($t.name) } }

# Build Global Choices
$globalChoices = New-Object System.Collections.ArrayList
$choiceMap = @{}
$baseOptionVal = [int]$OptionValuePrefix * 10000
$choiceOffset = 0
foreach ($cc in $inv.inferences.choiceCandidates) {
  $key = "$($cc.table).$($cc.field)"
  if ($ConvertChoices -contains $key) {
    $choiceName = To-Logical $prefix "$($cc.table)$($cc.field)"
    $opts = @()
    $i = 0
    if ($cc.valueMap) {
      foreach ($vm in $cc.valueMap) {
        $opts += [ordered]@{ label = $vm.label; value = ($baseOptionVal + $choiceOffset + $i); sourceRawValue = $vm.rawValue }
        $i++
      }
    } else {
      foreach ($v in $cc.values) {
        $opts += [ordered]@{ label = $v; value = ($baseOptionVal + $choiceOffset + $i); sourceRawValue = $v }
        $i++
      }
    }
    $choiceOffset += 100
    [void]$globalChoices.Add([ordered]@{
      logicalName = $choiceName
      displayName = "$($cc.table) $($cc.field)"
      sourceField = $key
      options = $opts
    })
    $choiceMap[$key] = $choiceName
  }
}

# Build target tables
$targetTables = New-Object System.Collections.ArrayList
$transformations = New-Object System.Collections.ArrayList

foreach ($t in $inv.tables) {
  $logical = $tableLogicalMap[$t.name]
  $sing = To-Singular $t.name
  $isReused = $reuseMap.ContainsKey($t.name)
  $cdmInfo = if ($isReused -and $cdmRegistry.ContainsKey($logical)) { $cdmRegistry[$logical] } else { $null }
  $targetAction = if ($isReused) { 'reuse_existing' } else { 'create_custom' }
  $platformComputedPrimaryName = if ($cdmInfo) { [bool]$cdmInfo.platformComputedPrimaryName } else { $false }
  $tableOwnership = if ($cdmInfo) { $cdmInfo.ownership } else { $Ownership }
  $tableDisplay = if ($cdmInfo) { $cdmInfo.displayName } else { $sing }
  $tablePlural  = if ($cdmInfo) { $cdmInfo.pluralName } else { $t.name }

  # Choose Primary Name column
  $primaryNameCol = $null
  $primaryNameSource = $null
  $derivedPrimaryName = $false
  $hasFirstLast = (($t.fields | Where-Object { $_.name -eq 'FirstName' }) -and ($t.fields | Where-Object { $_.name -eq 'LastName' }))

  if ($isReused) {
    $primaryNameCol = if ($cdmInfo) { $cdmInfo.primaryNameColumn } else { 'name' }
    $primaryNameSource = if ($platformComputedPrimaryName) { 'PLATFORM_COMPUTED' } else { 'MAPPED_EXISTING' }
  } else {
    $preferredNames = @('Title','Name',"${sing}Name",'CategoryName','PublisherName','StreetLine1')
    foreach ($pn in $preferredNames) {
      $match = $t.fields | Where-Object { $_.name -eq $pn -and $_.typeName -eq 'ShortText' }
      if ($match) { $primaryNameCol = To-Logical $prefix $match.name; $primaryNameSource = $match.name; break }
    }
    if (-not $primaryNameCol) {
      $nameFallback = $t.fields | Where-Object { $_.name -match 'Name$' -and $_.typeName -eq 'ShortText' -and $_.name -notmatch '^(First|Last|Middle)Name$' } | Select-Object -First 1
      if ($nameFallback) { $primaryNameCol = To-Logical $prefix $nameFallback.name; $primaryNameSource = $nameFallback.name }
    }
    if (-not $primaryNameCol) {
      $derivedPrimaryName = $true
      if ($hasFirstLast) {
        $primaryNameCol = To-Logical $prefix 'fullname'
        $primaryNameSource = 'DERIVED: FirstName + " " + LastName'
        [void]$transformations.Add([ordered]@{ table = $t.name; targetColumn = $primaryNameCol; rule = 'Concatenate FirstName + " " + LastName' })
      } else {
        $primaryNameCol = To-Logical $prefix 'name'
        $primaryNameSource = "DERIVED: $($sing.ToUpperInvariant())-{LegacyID}"
        [void]$transformations.Add([ordered]@{ table = $t.name; targetColumn = $primaryNameCol; rule = "Generate display label from $($t.primaryKey -join ',')" })
      }
    }
  }

  $cols = New-Object System.Collections.ArrayList
  if ($derivedPrimaryName) {
    [void]$cols.Add([ordered]@{
      logicalName = $primaryNameCol
      displayName = if ($hasFirstLast) { 'Full Name' } else { 'Name' }
      sourceField = $primaryNameSource
      dataverseType = 'SingleLineText'
      columnAction = 'create'
      format = 'Text'
      maxLength = 120
      required = $true
      isPrimaryName = $true
    })
  }

  $altKeys = New-Object System.Collections.ArrayList
  $mappedStandardCols = @{}

  foreach ($f in $t.fields) {
    $fullKey = "$($t.name).$($f.name)"
    # AutoNumber PK -> Legacy ID column
    if ($f.isPrimaryKey -and $f.isAutoNumber) {
      if ($KeepLegacyIds) {
        $legCol = To-Logical $prefix 'legacyid'
        [void]$cols.Add([ordered]@{
          logicalName = $legCol
          displayName = "Legacy $($f.name)"
          sourceField = $f.name
          dataverseType = 'WholeNumber'
          columnAction = 'create'
          required = $false
          isPrimaryName = $false
        })
        $akName = Ensure-Prefixed $prefix "${logical}_legacyid_key"
        [void]$altKeys.Add([ordered]@{ name = $akName; columns = @($legCol); purpose = 'Idempotent migration & FK remapping' })
      }
      continue
    }

    # Check CDM standard column match when reusing an existing table
    $matchedStd = $null
    if ($cdmInfo -and $cdmInfo.standardFieldPatterns) {
      foreach ($patProp in $cdmInfo.standardFieldPatterns.PSObject.Properties) {
        if ($f.name -match $patProp.Name) {
          $matchedStd = $patProp.Value
          break
        }
      }
    }

    $colLogical = if ($matchedStd) { $matchedStd } else { To-Logical $prefix $f.name }
    $colAction  = if ($matchedStd) { 'map_existing' } else { 'create' }
    if ($matchedStd) { $mappedStandardCols[$f.name] = $matchedStd }
    $isPrimName = ($colLogical -eq $primaryNameCol)

    # FK -> Lookup
    if ($fkTargetMap.ContainsKey($fullKey)) {
      $parentTable = $fkTargetMap[$fullKey]
      [void]$cols.Add([ordered]@{
        logicalName = $colLogical
        displayName = ($f.name -replace 'ID$','')
        sourceField = $f.name
        dataverseType = 'Lookup'
        columnAction = 'create'
        targetTable = $tableLogicalMap[$parentTable]
        sourceTargetTable = $parentTable
        isSelfReference = ($parentTable -eq $t.name)
        required = [bool]$f.required
        isPrimaryName = $false
      })
      continue
    }

    # Choice
    if ($choiceMap.ContainsKey($fullKey)) {
      [void]$cols.Add([ordered]@{
        logicalName = $colLogical
        displayName = $f.name
        sourceField = $f.name
        dataverseType = 'Choice'
        columnAction = 'create'
        globalChoice = $choiceMap[$fullKey]
        required = [bool]$f.required
        isPrimaryName = $false
      })
      continue
    }

    # Standard type mapping
    $dvType = 'SingleLineText'; $fmt = $null; $maxLen = $null; $min = $null; $max = $null; $prec = $null; $behavior = $null
    switch ($f.typeName) {
      'ShortText' {
        $dvType = 'SingleLineText'
        $maxLen = [math]::Max([int]$f.size, 50)
        if ($f.name -match 'Email') { $fmt = 'Email' }
        elseif ($f.name -match 'Phone') { $fmt = 'Phone' }
        elseif ($f.name -match 'Url|Website') { $fmt = 'URL' }
        else { $fmt = 'Text' }
      }
      'LongText' {
        $dvType = 'MultilineText'
        $maxLen = if ($f.profile.maxLen -and $f.profile.maxLen -gt 2000) { 10000 } else { 2000 }
        $fmt = if ($f.richText) { 'RichText' } else { 'TextArea' }
      }
      'Byte'     { $dvType = 'WholeNumber'; $min = 0; $max = 255 }
      'Integer'  { $dvType = 'WholeNumber' }
      'Long'     { $dvType = 'WholeNumber' }
      'BigInt'   { $dvType = 'BigInt' }
      'Currency' { $dvType = 'Currency' }
      'Decimal'  {
        $dvType = 'Decimal'
        $prec = [math]::Max([int]$f.definedScale, [int]$f.profile.maxObservedDecimals)
        if ($prec -lt 2) { $prec = 2 }
        if ($prec -gt 10) { $prec = 10 }
      }
      'Single'   {
        $dvType = 'Decimal'
        $prec = [math]::Max(2, [int]$f.profile.maxObservedDecimals)
        if ($prec -gt 10) { $prec = 10 }
      }
      'Double'   {
        $dvType = 'Decimal'
        $prec = [math]::Max(2, [int]$f.profile.maxObservedDecimals)
        if ($prec -gt 10) { $prec = 10 }
      }
      'Boolean'  { $dvType = 'YesNo' }
      'DateTime' {
        $dvType = 'DateTime'
        if (($DateTimeWithTimeFields -contains $fullKey) -or ($f.profile.hasTimeComponent -eq $true)) { $fmt = 'DateAndTime'; $behavior = 'UserLocal' }
        else { $fmt = 'DateOnly'; $behavior = 'DateOnly' }
      }
      'OLEObject' { $dvType = 'File_Or_Image_ManualExtract' }
      default    { $dvType = "Review($($f.typeName))" }
    }

    $colDef = [ordered]@{
      logicalName = $colLogical
      displayName = $f.name
      sourceField = $f.name
      dataverseType = $dvType
      columnAction = $colAction
      required = [bool]$f.required
      isPrimaryName = $isPrimName
    }
    if ($fmt) { $colDef['format'] = $fmt }
    if ($null -ne $maxLen) { $colDef['maxLength'] = $maxLen }
    if ($null -ne $min) { $colDef['minValue'] = $min }
    if ($null -ne $max) { $colDef['maxValue'] = $max }
    if ($null -ne $prec) { $colDef['precision'] = $prec }
    if ($behavior) { $colDef['dateBehavior'] = $behavior }
    [void]$cols.Add($colDef)
  }

  # Add inferred natural / composite alternate keys (skip standard columns on reused tables to avoid colliding with pre-existing org rows)
  foreach ($ak in $inv.inferences.alternateKeyCandidates) {
    if ($ak.table -eq $t.name) {
      if ($isReused) {
        $touchesStandard = $false
        foreach ($akf in $ak.fields) { if ($mappedStandardCols.ContainsKey($akf)) { $touchesStandard = $true; break } }
        if ($touchesStandard) { continue }
      }
      $akCols = @($ak.fields | ForEach-Object { if ($mappedStandardCols.ContainsKey($_)) { $mappedStandardCols[$_] } else { To-Logical $prefix $_ } })
      $akName = Ensure-Prefixed $prefix "${logical}_$(($ak.fields -join '_').ToLowerInvariant())_key"
      [void]$altKeys.Add([ordered]@{ name = $akName; columns = $akCols; purpose = $ak.reason })
    }
  }

  [void]$targetTables.Add([ordered]@{
    sourceTable = $t.name
    logicalName = $logical
    targetAction = $targetAction
    platformComputedPrimaryName = $platformComputedPrimaryName
    displayName = $tableDisplay
    pluralName = $tablePlural
    ownership = $tableOwnership
    primaryNameColumn = $primaryNameCol
    rowCount = $t.recordCount
    junctionKind = $t.junctionKind
    alternateKeys = $altKeys
    columns = $cols
  })
}

$targetRels = @()
foreach ($r in $inv.relations) {
  $pLog = $tableLogicalMap[$r.table]
  $cLog = $tableLogicalMap[$r.foreignTable]
  $lkpLog = To-Logical $prefix $r.fields[0].foreignField
  $targetRels += [ordered]@{
    sourceRelation = $r.name
    schemaName = Ensure-Prefixed $prefix "${pLog}_${cLog}_${lkpLog}"
    parentTable = $pLog
    childTable = $cLog
    lookupColumn = $lkpLog
    isSelfReference = [bool]$r.isSelfReference
    deleteBehavior = if ($r.cascadeDelete) { 'Cascade' } else { 'Restrict' }
  }
}

$twoPass = @($inv.inferences.selfReferences | ForEach-Object { $_.table } | Select-Object -Unique)

# Build automationPlan[] from approved AutomationPlanPath or auto-seed pending_review candidates from inventory + reachability
$automationPlan = New-Object System.Collections.ArrayList
if ($AutomationPlanPath -and (Test-Path -LiteralPath $AutomationPlanPath)) {
  $rawAuto = Get-Content -LiteralPath $AutomationPlanPath -Raw | ConvertFrom-Json
  foreach ($item in @($rawAuto)) { [void]$automationPlan.Add($item) }
} else {
  $reachPath = $ReachabilityPath
  if (-not $reachPath) {
    $cand = Join-Path (Split-Path -Parent (Resolve-Path -LiteralPath $InventoryPath).Path) 'reachability.json'
    if (Test-Path -LiteralPath $cand) { $reachPath = $cand }
  }
  $quarantinedSet = @{}
  if ($reachPath -and (Test-Path -LiteralPath $reachPath)) {
    $reachObj = Get-Content -LiteralPath $reachPath -Raw | ConvertFrom-Json
    foreach ($q in @($reachObj.quarantinedObjects)) { $quarantinedSet["$($q.kind.ToLowerInvariant()):$($q.name.ToLowerInvariant())"] = $true }
  }
  $macrosList = if ($inv.containers -and $inv.containers.Scripts) { @($inv.containers.Scripts) } else { @() }
  foreach ($mObj in $macrosList) {
    $mName = if ($mObj -is [string]) { $mObj } else { $mObj.name }
    if (-not $mName) { continue }
    $isDead = $quarantinedSet.ContainsKey("macro:$($mName.ToLowerInvariant())") -or $quarantinedSet.ContainsKey("script:$($mName.ToLowerInvariant())")
    $rec = if ($mName -ieq 'AutoExec') { 'app_navigation' } elseif ($isDead) { 'retire' } else { 'power_automate_flow' }
    [void]$automationPlan.Add([ordered]@{
      sourceObject = $mName; sourceKind = 'Macro'
      reachability = if ($isDead) { 'quarantined' } else { 'reachable' }
      recommendedTarget = $rec; targetType = if ($isDead) { 'retire' } else { 'pending_review' }
      status = 'pending_review'; trigger = ''; summary = ''; targetTables = @(); connectors = @()
    })
  }
  $modulesList = if ($inv.containers -and $inv.containers.Modules) { @($inv.containers.Modules) } else { @() }
  foreach ($modObj in $modulesList) {
    $modName = if ($modObj -is [string]) { $modObj } else { $modObj.name }
    if (-not $modName) { continue }
    $isDead = $quarantinedSet.ContainsKey("module:$($modName.ToLowerInvariant())")
    [void]$automationPlan.Add([ordered]@{
      sourceObject = $modName; sourceKind = 'VBAModule'
      reachability = if ($isDead) { 'quarantined' } else { 'reachable' }
      recommendedTarget = if ($isDead) { 'retire' } else { 'review_route' }
      targetType = if ($isDead) { 'retire' } else { 'pending_review' }
      status = 'pending_review'; trigger = ''; summary = ''; targetTables = @(); connectors = @()
    })
  }
  if ($inv.queries) {
    foreach ($qry in @($inv.queries | Where-Object { $_.typeName -in @('Update','Append','Delete','MakeTable') })) {
      $isDead = $quarantinedSet.ContainsKey("query:$($qry.name.ToLowerInvariant())")
      [void]$automationPlan.Add([ordered]@{
        sourceObject = $qry.name; sourceKind = "ActionQuery($($qry.typeName))"
        reachability = if ($isDead) { 'quarantined' } else { 'reachable' }
        recommendedTarget = if ($isDead) { 'retire' } else { 'power_automate_flow' }
        targetType = if ($isDead) { 'retire' } else { 'pending_review' }
        status = 'pending_review'; trigger = ''; summary = ''; targetTables = @(); connectors = @()
      })
    }
  }
}

# Build generic acceptance scenarios from actual target tables & relationships
$acceptScenarios = New-Object System.Collections.ArrayList
[void]$acceptScenarios.Add("Verify 100% row-count parity across all $($targetTables.Count) migrated tables and zero broken lookups.")
if ($targetRels.Count -gt 0) {
  $sampleRel = $targetRels[0]
  [void]$acceptScenarios.Add("Open a parent $($sampleRel.parentTable) record and confirm related $($sampleRel.childTable) rows render in its subgrid.")
}
if ($twoPass.Count -gt 0) {
  [void]$acceptScenarios.Add("Verify self-referencing lookups populated cleanly on: $($twoPass -join ', ').")
}
if ($automationPlan.Count -gt 0) {
  [void]$acceptScenarios.Add("Validate each approved automation item in automationPlan[] (flows, business rules, or plug-ins) end to end.")
}

$contract = [ordered]@{
  contractVersion = '1.2'
  generatedAt = (Get-Date).ToString('o')
  source = [ordered]@{
    fileName = $inv.source.fileName
    sha256 = $inv.source.sha256
    schemaFingerprint = $inv.source.schemaFingerprint
    inventoryPath = $InventoryPath
  }
  facts = [ordered]@{
    objectCounts = $inv.summary
    compatibilityIssues = $inv.compatibilityIssues
    dataAnomalies = $DataAnomalies
  }
  inferences = $inv.inferences
  decisions = [ordered]@{
    solutionName = $SolutionName
    solutionDisplayName = $SolutionDisplayName
    publisherPrefix = $prefix
    optionValuePrefix = $OptionValuePrefix
    primaryAppTarget = $PrimaryAppTarget
    reportingTarget = $ReportingTarget
    reuseTables = $reuseMap
    securityModel = [ordered]@{ ownership = $Ownership; roles = $Roles }
    keepLegacyIds = [bool]$KeepLegacyIds
    convertChoices = $ConvertChoices
    dataCleanupDecisions = $DataCleanupDecisions
    retiredObjects = @()
  }
  targetModel = [ordered]@{
    globalChoices = $globalChoices
    tables = $targetTables
    relationships = $targetRels
  }
  automationPlan = $automationPlan
  dataMigrationPlan = [ordered]@{
    loadOrder = $loadOrder
    twoPassSelfRefTables = $twoPass
    transformations = $transformations
  }
  verificationPlan = [ordered]@{
    rowCountChecks = $true
    fkIntegrityChecks = $true
    ruleChecks = $DataCleanupDecisions
    acceptanceScenarios = $acceptScenarios
  }
}

$outParent = Split-Path -Parent $OutPath
if ($outParent) { New-Item -ItemType Directory -Force -Path $outParent | Out-Null }
$contract | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $OutPath -Encoding UTF8
Write-Output "Migration contract written: $OutPath"
Write-Output "Load order: $($loadOrder -join ' -> ')"
Write-Output "Two-pass self-ref tables: $($twoPass -join ', ')"
