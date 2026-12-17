<#
.SYNOPSIS
  Idempotently builds a polished Unified Interface Model-Driven App from migration-contract.json:
  1. Uploads crisp Fluent-style SVG vector icons (webresourcetype=11) & binds IconVectorName to custom tables
  2. Populates Main Forms (2-column layout with all business fields + child Subgrids + read-only Legacy ID)
     and creates app-scoped Main Forms on reused CDM tables (contact/account/incident)
  3. Populates Default Active Views with the top 6-7 business columns
  4. Builds clean, human-spaced SiteMap navigation, validates, and publishes the Model-Driven App
#>
param(
  [Parameter(Mandatory)][string]$ContractPath,
  [Parameter(Mandatory)][string]$EnvironmentUrl,
  [string]$AccessToken,
  [string]$AppUniqueName,
  [string]$AppDisplayName,
  [string]$AppReceiptOutPath = ".\app-receipt.json"
)

$ErrorActionPreference = 'Stop'
$c = Get-Content -LiteralPath (Resolve-Path -LiteralPath $ContractPath).Path -Raw | ConvertFrom-Json
$prefix = $c.decisions.publisherPrefix
$solutionName = $c.decisions.solutionName
if ([string]::IsNullOrWhiteSpace($AppDisplayName)) {
  $AppDisplayName = if ($c.decisions.solutionDisplayName) { $c.decisions.solutionDisplayName } else { $solutionName }
}
if ([string]::IsNullOrWhiteSpace($AppUniqueName)) {
  $clean = ($solutionName -replace '[^A-Za-z0-9]','').ToLowerInvariant()
  $AppUniqueName = "${prefix}_${clean}"
}

$baseUrl = $EnvironmentUrl.TrimEnd('/')
$apiBase = "$baseUrl/api/data/v9.2"
if ([string]::IsNullOrWhiteSpace($AccessToken)) {
  $AccessToken = (& az account get-access-token --resource $baseUrl --query accessToken -o tsv)
  if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($AccessToken)) { throw "Run 'az login' or pass -AccessToken." }
}

$headers = @{
  'Authorization' = "Bearer $AccessToken"
  'OData-MaxVersion' = '4.0'
  'OData-Version' = '4.0'
  'Accept' = 'application/json'
  'Content-Type' = 'application/json; charset=utf-8'
}

function Invoke-Dv($method, $relUrl, $bodyObj = $null, [switch]$WithSolution, [hashtable]$ExtraHeaders = @{}) {
  $h = $headers.Clone()
  if ($WithSolution) { $h['MSCRM.SolutionUniqueName'] = $solutionName }
  foreach ($ek in $ExtraHeaders.Keys) { $h[$ek] = $ExtraHeaders[$ek] }
  $uri = "$apiBase/$($relUrl.TrimStart('/'))"
  $params = @{ Method = $method; Uri = $uri; Headers = $h }
  if ($null -ne $bodyObj) { $params['Body'] = ($bodyObj | ConvertTo-Json -Depth 12 -Compress) }
  for ($attempt = 1; $attempt -le 4; $attempt++) {
    try { return Invoke-RestMethod @params }
    catch {
      $detail = $_.ErrorDetails.Message
      $isTransient = ($detail -match '0x80040216|0x8004f011|0x80060888|429|503') -or ($_.Exception.Message -match '429|500|502|503|504')
      if ($isTransient -and $attempt -lt 4) { Start-Sleep -Seconds ($attempt * 3); continue }
      throw "Dataverse $method $relUrl failed: $($_.Exception.Message) | $detail"
    }
  }
}

function Format-FriendlyLabel([string]$raw) {
  if ([string]::IsNullOrWhiteSpace($raw)) { return $raw }
  $spaced = $raw -creplace '([a-z0-9])([A-Z])','$1 $2' -replace '_',' '
  return ($spaced -replace '\s+',' ').Trim()
}

function Esc-Xml([string]$s) { return [System.Security.SecurityElement]::Escape($s) }

function Pick-IconKey([string]$sourceTable, [string]$junctionKind) {
  $n = $sourceTable.ToLowerInvariant()
  if ($n -match 'bookauthor|author') { return 'author' }
  if ($n -match 'categoryassignment') { return 'tag' }
  if ($junctionKind) { return 'link' }
  if ($n -match 'categor|genre|taxonomy|tag') { return 'category' }
  if ($n -match 'book|publication|catalog|manual') { return 'book' }
  if ($n -match 'event|audit|log|history|timeline|timeentr') { return 'event' }
  if ($n -match 'loan|borrow|checkout|rental|reservation|booking') { return 'loan' }
  if ($n -match 'address|location|site|geo|branch|office') { return 'address' }
  if ($n -match 'patron|employee|staff|person|member|student|contact') { return 'person' }
  if ($n -match 'publisher|company|vendor|supplier|department|account') { return 'building' }
  if ($n -match 'order|invoice|purchase|quote|sale|payment') { return 'order' }
  if ($n -match 'product|item|inventory|asset|equipment') { return 'product' }
  if ($n -match 'project|task|ticket|case|incident|inspection|survey|response') { return 'project' }
  return 'default'
}

function Get-ControlClassId($col) {
  switch ($col.dataverseType) {
    'SingleLineText' {
      switch ($col.format) {
        'Email' { return '{ADA2203E-B4CD-49be-9DDF-234642B43B52}' }
        'URL'   { return '{71716B6C-711E-476c-8AB8-5D11542BFB47}' }
        default { return '{4273EDBD-AC1D-40d3-9FB2-095C621B552D}' }
      }
    }
    'MultilineText' { return '{E0DECE4B-6FC8-4a8f-A065-082708572369}' }
    'WholeNumber'   { return '{C6D124CA-7EDA-4a60-AEA9-7FB8D318B68F}' }
    'BigInt'        { return '{C6D124CA-7EDA-4a60-AEA9-7FB8D318B68F}' }
    'Decimal'       { return '{C3EFE0C3-0EC6-42be-8349-CBD9079DFD8E}' }
    'Currency'      { return '{533B9E00-756B-4312-95A0-DC888637AC78}' }
    'YesNo'         { return '{67FAC785-CD58-4f9f-ABB3-4B7DDC6ED5ED}' }
    'DateTime'      { return '{5B773807-9FB2-42db-97C3-7A91EFF8ADFF}' }
    'Choice'        { return '{3EF39988-22BB-4f0b-BBBE-64B5A3748AEE}' }
    'Lookup'        { return '{270BD3DB-D9AF-4782-9025-509E298DEC0A}' }
    default         { return '{4273EDBD-AC1D-40d3-9FB2-095C621B552D}' }
  }
}

# Load Fluent SVG icon library
$iconLibPath = Join-Path (Split-Path $PSScriptRoot -Parent) 'references\fluent-svg-icons.json'
$iconLib = @{}
if (Test-Path -LiteralPath $iconLibPath) {
  $rawIcons = Get-Content -LiteralPath $iconLibPath -Raw | ConvertFrom-Json
  foreach ($p in $rawIcons.PSObject.Properties) { $iconLib[$p.Name] = $p.Value }
}

# Build child relationship map: parentLogical -> ArrayList of child rels
$childrenByParent = @{}
$tableByLogical = @{}
foreach ($t in $c.targetModel.tables) { $tableByLogical[$t.logicalName] = $t }
foreach ($r in $c.targetModel.relationships) {
  if (-not $childrenByParent.ContainsKey($r.parentTable)) { $childrenByParent[$r.parentTable] = New-Object System.Collections.ArrayList }
  $relSchema = if ($r.schemaName) { $r.schemaName } elseif ($r.parentTable.StartsWith("${prefix}_")) { "$($r.parentTable)_$($r.childTable)_$($r.lookupColumn)" } else { "${prefix}_$($r.parentTable)_$($r.childTable)_$($r.lookupColumn)" }
  $childTbl = $tableByLogical[$r.childTable]
  [void]$childrenByParent[$r.parentTable].Add([ordered]@{
    relSchema = $relSchema
    childLogical = $r.childTable
    childLabel = if ($r.isSelfReference) { "Related " + (Format-FriendlyLabel $childTbl.sourceTable) } else { Format-FriendlyLabel $childTbl.sourceTable }
    lookupCol = $r.lookupColumn
  })
}

# 1. Upload SVG Vector Web Resources & bind IconVectorName to custom tables
Write-Output "=== Step 1: Uploading Fluent SVG icons & binding to custom tables ==="
$uploadedIcons = @{}
$tableIconWebRes = @{}
$entityMetaByLogical = @{}

foreach ($t in $c.targetModel.tables) {
  $em = Invoke-Dv 'GET' "EntityDefinitions(LogicalName='$($t.logicalName)')?`$select=MetadataId,LogicalName,ObjectTypeCode,PrimaryIdAttribute,PrimaryNameAttribute,IconVectorName"
  $entityMetaByLogical[$t.logicalName] = $em
  if ($t.targetAction -eq 'reuse_existing') { continue } # Keep native Fluent icons on standard CDM tables

  $iconKey = Pick-IconKey $t.sourceTable $t.junctionKind
  $svgText = if ($iconLib.ContainsKey($iconKey)) { $iconLib[$iconKey] } else { $iconLib['default'] }
  if (-not $svgText) { continue }

  $wrName = "${prefix}_icon_${iconKey}.svg"
  if (-not $uploadedIcons.ContainsKey($wrName)) {
    $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($svgText))
    $exWr = (Invoke-Dv 'GET' "webresourceset?`$filter=name%20eq%20'$wrName'&`$select=webresourceid").value
    if ($exWr.Count -gt 0) {
      [void](Invoke-Dv 'PATCH' "webresourceset($($exWr[0].webresourceid))" @{ content = $b64; displayname = "Icon: $iconKey" } -WithSolution)
      $wrId = $exWr[0].webresourceid
    } else {
      $wrRes = Invoke-Dv 'POST' 'webresourceset' @{ name = $wrName; displayname = "Icon: $iconKey"; webresourcetype = 11; content = $b64 } -WithSolution -ExtraHeaders @{ Prefer = 'return=representation' }
      $wrId = $wrRes.webresourceid
    }
    $uploadedIcons[$wrName] = $wrId
    Write-Output "  [SVG] $wrName ($wrId)"
  }
  $tableIconWebRes[$t.logicalName] = $wrName
}

# Publish web resources only if any custom table still needs its icon bound
$tablesNeedingIcon = @($c.targetModel.tables | Where-Object { $tableIconWebRes.ContainsKey($_.logicalName) -and $entityMetaByLogical[$_.logicalName].IconVectorName -ne $tableIconWebRes[$_.logicalName] })
if ($tablesNeedingIcon.Count -gt 0) {
  [void](Invoke-Dv 'POST' 'PublishAllXml' @{})
  foreach ($t in $tablesNeedingIcon) {
    $wrName = $tableIconWebRes[$t.logicalName]
    $fullEnt = Invoke-Dv 'GET' "EntityDefinitions(LogicalName='$($t.logicalName)')"
    $fullEnt.IconVectorName = $wrName
    [void](Invoke-Dv 'PUT' "EntityDefinitions(LogicalName='$($t.logicalName)')" $fullEnt -WithSolution -ExtraHeaders @{ 'MSCRM.MergeLabels' = 'true' })
    Write-Output "  [IconBound] $($t.logicalName) -> $wrName"
  }
}

# 2. Resolve Default Active View IDs for ALL tables (needed for Subgrid <ViewId>) & populate custom Active Views
Write-Output "`n=== Step 2: Resolving Default Active Views & updating custom views ==="
$defaultViewIdByLogical = @{}
foreach ($t in $c.targetModel.tables) {
  $em = $entityMetaByLogical[$t.logicalName]
  $views = (Invoke-Dv 'GET' "savedqueries?`$filter=returnedtypecode%20eq%20'$($t.logicalName)'%20and%20querytype%20eq%200&`$select=savedqueryid,name,isdefault").value
  if ($views.Count -eq 0) { continue }
  # Prefer org-wide "Active <Table>" view over "My Active <Table>" so subgrids show all related records for any user
  $vq = $views | Where-Object { $_.name -match '^Active\s' -and $_.name -notmatch '^My\s' } | Select-Object -First 1
  if (-not $vq) { $vq = $views | Where-Object { $_.isdefault -eq $true } | Select-Object -First 1 }
  if (-not $vq) { $vq = $views[0] }
  $defaultViewIdByLogical[$t.logicalName] = "{$($vq.savedqueryid.ToString().ToUpper())}"

  if ($t.targetAction -eq 'reuse_existing') {
    Write-Output "  [View:CDM] $($t.logicalName) '$($vq.name)': using $($defaultViewIdByLogical[$t.logicalName])"
    continue
  }

  # Pick up to 7 meaningful columns: Primary Name first, then required/business cols (skip Multiline, File, LegacyID)
  $viewCols = New-Object System.Collections.ArrayList
  [void]$viewCols.Add($em.PrimaryNameAttribute)
  foreach ($col in $t.columns) {
    if ($viewCols.Count -ge 7) { break }
    if ($col.logicalName -eq $em.PrimaryNameAttribute) { continue }
    if ($col.logicalName -like '*_legacyid') { continue }
    if ($col.dataverseType -in @('MultilineText','File_Or_Image_ManualExtract')) { continue }
    [void]$viewCols.Add($col.logicalName)
  }

  $cells = @()
  $fetchAttrs = @("<attribute name=`"$($em.PrimaryIdAttribute)`" />")
  $idx = 0
  foreach ($vc in $viewCols) {
    $w = if ($idx -eq 0) { 220 } else { 135 }
    $cells += "<cell name=`"$vc`" width=`"$w`" />"
    $fetchAttrs += "<attribute name=`"$vc`" />"
    $idx++
  }

  $layoutXml = "<grid name=`"resultset`" object=`"$($em.ObjectTypeCode)`" jump=`"$($em.PrimaryNameAttribute)`" select=`"1`" icon=`"1`" preview=`"1`"><row name=`"result`" id=`"$($em.PrimaryIdAttribute)`">$($cells -join '')</row></grid>"
  $fetchXml  = "<fetch version=`"1.0`" mapping=`"logical`" savedqueryid=`"{$($vq.savedqueryid)}`"><entity name=`"$($t.logicalName)`">$($fetchAttrs -join '')<order attribute=`"$($em.PrimaryNameAttribute)`" descending=`"false`" /><filter type=`"and`"><condition attribute=`"statecode`" operator=`"eq`" value=`"0`" /></filter></entity></fetch>"

  [void](Invoke-Dv 'PATCH' "savedqueries($($vq.savedqueryid))" @{ layoutxml = $layoutXml; fetchxml = $fetchXml } -WithSolution)
  Write-Output "  [View] $($t.logicalName) '$($vq.name)': $($viewCols.Count) cols ($($viewCols -join ', '))"
}

# Helper: build clean 2-column Main Form XML + Related Subgrids
function Build-MainFormXml($t, $em, $childRels) {
  $normalCols = @()
  $memoCols = @()
  $legacyCols = @()
  foreach ($col in $t.columns) {
    if ($t.platformComputedPrimaryName -and $col.logicalName -eq $em.PrimaryNameAttribute) { continue }
    if ($col.dataverseType -eq 'File_Or_Image_ManualExtract') { continue }
    if ($col.logicalName -like '*_legacyid') { $legacyCols += $col }
    elseif ($col.dataverseType -eq 'MultilineText') { $memoCols += $col }
    else { $normalCols += $col }
  }
  # Put Primary Name first if present in normalCols
  $ordered = @()
  $ordered += ($normalCols | Where-Object { $_.isPrimaryName })
  $ordered += ($normalCols | Where-Object { -not $_.isPrimaryName })

  $leftCols = @(); $rightCols = @()
  for ($i = 0; $i -lt $ordered.Count; $i++) {
    if ($i % 2 -eq 0) { $leftCols += $ordered[$i] } else { $rightCols += $ordered[$i] }
  }

  function New-CellXml($col, [switch]$ReadOnly, [switch]$FullMemo) {
    $cid = "{$([guid]::NewGuid().ToString().ToUpper())}"
    $cls = Get-ControlClassId $col
    $lbl = Esc-Xml (Format-FriendlyLabel $col.displayName)
    $dis = if ($ReadOnly) { ' disabled="true"' } else { '' }
    $spanAttr = if ($FullMemo) { ' colspan="2" rowspan="4" auto="false"' } else { '' }
    return "<cell id=`"$cid`" showlabel=`"true`" locklevel=`"0`"$spanAttr><labels><label description=`"$lbl`" languagecode=`"1033`" /></labels><control id=`"$($col.logicalName)`" classid=`"$cls`" datafieldname=`"$($col.logicalName)`"$dis /></cell>"
  }

  $maxPairs = [math]::Max($leftCols.Count, $rightCols.Count)
  $rowsXml = New-Object System.Text.StringBuilder
  for ($r = 0; $r -lt $maxPairs; $r++) {
    $c1 = if ($r -lt $leftCols.Count) { New-CellXml $leftCols[$r] } else { "<cell id=`"{$([guid]::NewGuid().ToString().ToUpper())}`" showlabel=`"false`"><labels><label description=`"`" languagecode=`"1033`" /></labels></cell>" }
    $c2 = if ($r -lt $rightCols.Count) { New-CellXml $rightCols[$r] } else { "<cell id=`"{$([guid]::NewGuid().ToString().ToUpper())}`" showlabel=`"false`"><labels><label description=`"`" languagecode=`"1033`" /></labels></cell>" }
    [void]$rowsXml.Append("<row>$c1$c2</row>")
  }
  foreach ($mc in $memoCols) {
    [void]$rowsXml.Append("<row>$(New-CellXml $mc -FullMemo)</row><row /><row /><row />")
  }

  $legacySec = ''
  if ($legacyCols.Count -gt 0) {
    $legRow = "<row>$(New-CellXml $legacyCols[0] -ReadOnly)<cell id=`"{$([guid]::NewGuid().ToString().ToUpper())}`" showlabel=`"false`"><labels><label description=`"`" languagecode=`"1033`" /></labels></cell></row>"
    $legacySec = "<section name=`"sec_migration`" showlabel=`"true`" showbar=`"true`" IsUserDefined=`"1`" columns=`"11`" id=`"{$([guid]::NewGuid().ToString().ToUpper())}`"><labels><label description=`"Migration Reference`" languagecode=`"1033`" /></labels><rows>$legRow</rows></section>"
  }

  $relatedTab = ''
  if ($childRels -and $childRels.Count -gt 0) {
    $sgSections = New-Object System.Text.StringBuilder
    $sgIdx = 0
    foreach ($cr in $childRels) {
      $sgIdx++
      $sgName = "sg_$($cr.childLogical)_$sgIdx"
      $sgLbl  = Esc-Xml $cr.childLabel
      $sgUid  = "{$([guid]::NewGuid().ToString().ToLower())}"
      $vid    = $defaultViewIdByLogical[$cr.childLogical]
      if (-not $vid) { throw "Missing Default Active ViewId for subgrid target '$($cr.childLogical)'." }
      $sgCell = "<cell id=`"{$([guid]::NewGuid().ToString().ToUpper())}`" showlabel=`"true`" colspan=`"1`" rowspan=`"6`" auto=`"false`"><labels><label description=`"$sgLbl`" languagecode=`"1033`" /></labels><control id=`"$sgName`" classid=`"{E7A81278-8635-4d9e-8D4D-59480B391C5B}`" uniqueid=`"$sgUid`" indicationOfSubgrid=`"true`"><parameters><ViewId>$vid</ViewId><IsUserView>false</IsUserView><RelationshipName>$($cr.relSchema)</RelationshipName><TargetEntityType>$($cr.childLogical)</TargetEntityType><AutoExpand>Fixed</AutoExpand><EnableQuickFind>true</EnableQuickFind><EnableViewPicker>true</EnableViewPicker><EnableJumpBar>false</EnableJumpBar><ChartGridMode>Grid</ChartGridMode><IsUserChart>false</IsUserChart><EnableChartPicker>false</EnableChartPicker><RecordsPerPage>8</RecordsPerPage><HeaderColorCode>#F3F3F3</HeaderColorCode><ViewIds>$vid</ViewIds></parameters></control></cell>"
      [void]$sgSections.Append("<section name=`"sec_$sgName`" showlabel=`"true`" showbar=`"true`" IsUserDefined=`"1`" columns=`"1`" id=`"{$([guid]::NewGuid().ToString().ToUpper())}`"><labels><label description=`"$sgLbl`" languagecode=`"1033`" /></labels><rows><row>$sgCell</row><row /><row /><row /><row /><row /></rows></section>")
    }
    $relatedTab = "<tab name=`"tab_related`" verticallayout=`"true`" id=`"{$([guid]::NewGuid().ToString().ToUpper())}`" IsUserDefined=`"1`"><labels><label description=`"Related Records`" languagecode=`"1033`" /></labels><columns><column width=`"100%`"><sections>$($sgSections.ToString())</sections></column></columns></tab>"
  }

  $genTitle = Esc-Xml ((Format-FriendlyLabel $t.displayName) + " Details")
  return "<form><tabs><tab name=`"tab_general`" verticallayout=`"true`" id=`"{$([guid]::NewGuid().ToString().ToUpper())}`" IsUserDefined=`"1`"><labels><label description=`"General`" languagecode=`"1033`" /></labels><columns><column width=`"100%`"><sections><section name=`"sec_details`" showlabel=`"true`" showbar=`"true`" IsUserDefined=`"1`" columns=`"11`" id=`"{$([guid]::NewGuid().ToString().ToUpper())}`"><labels><label description=`"$genTitle`" languagecode=`"1033`" /></labels><rows>$($rowsXml.ToString())</rows></section>$legacySec</sections></column></columns></tab>$relatedTab</tabs></form>"
}

# 3. Update Main Forms on custom tables + create app-scoped Main Forms on reused CDM tables
Write-Output "`n=== Step 3: Populating Main Forms & Related Subgrids ==="
$customFormIdsToBind = @()
foreach ($t in $c.targetModel.tables) {
  $em = $entityMetaByLogical[$t.logicalName]
  [object[]]$childRels = if ($childrenByParent.ContainsKey($t.logicalName)) { $childrenByParent[$t.logicalName].ToArray() } else { @() }
  $formXml = Build-MainFormXml $t $em $childRels

  if ($t.targetAction -eq 'reuse_existing') {
    $cdmFormName = "$AppDisplayName - $(Format-FriendlyLabel $t.sourceTable)"
    $exF = (Invoke-Dv 'GET' "systemforms?`$filter=objecttypecode%20eq%20'$($t.logicalName)'%20and%20name%20eq%20'$([uri]::EscapeDataString($cdmFormName))'%20and%20type%20eq%202&`$select=formid").value
    if ($exF.Count -gt 0) {
      [void](Invoke-Dv 'PATCH' "systemforms($($exF[0].formid))" @{ formxml = $formXml } -WithSolution)
      $fid = $exF[0].formid
      $fst = 'updated'
    } else {
      $fRes = Invoke-Dv 'POST' 'systemforms' @{ name = $cdmFormName; objecttypecode = $t.logicalName; type = 2; formxml = $formXml } -WithSolution -ExtraHeaders @{ Prefer = 'return=representation' }
      $fid = $fRes.formid
      $fst = 'created'
    }
    $customFormIdsToBind += $fid
    Write-Output "  [Form:CDM] $($t.logicalName) '$cdmFormName': $fst ($($t.columns.Count) cols, $($childRels.Count) subgrids)"
  } else {
    $forms = (Invoke-Dv 'GET' "systemforms?`$filter=objecttypecode%20eq%20'$($t.logicalName)'%20and%20type%20eq%202&`$select=formid,name").value
    if ($forms.Count -gt 0) {
      [void](Invoke-Dv 'PATCH' "systemforms($($forms[0].formid))" @{ formxml = $formXml } -WithSolution)
      Write-Output "  [Form] $($t.logicalName) '$($forms[0].name)': updated ($($t.columns.Count) cols, $($childRels.Count) subgrids)"
    }
  }
}

# 4. Create or retrieve AppModule (check unpublished too)
Write-Output "`n=== Step 4: Building Model-Driven App & SiteMap ==="
$existingApps = (Invoke-Dv 'GET' "appmodules/Microsoft.Dynamics.CRM.RetrieveUnpublishedMultiple()?`$filter=uniquename%20eq%20'$AppUniqueName'&`$select=appmoduleid,name,uniquename").value
if ($existingApps.Count -gt 0) {
  $appId = $existingApps[0].appmoduleid
  $appStatus = 'exists'
} else {
  $appBody = @{
    name = $AppDisplayName
    uniquename = $AppUniqueName
    description = "Migrated from $($c.source.fileName)"
    webresourceid = '953b9fac-1e5e-e611-80d6-00155ded156f'
    clienttype = 4
    navigationtype = 0
  }
  $createdApp = Invoke-Dv 'POST' 'appmodules' $appBody -WithSolution -ExtraHeaders @{ Prefer = 'return=representation' }
  $appId = $createdApp.appmoduleid
  $appStatus = 'created'
}
Write-Output "AppModule '$AppDisplayName' ($AppUniqueName): $appStatus ($appId)"

# 5. Build clean human-spaced Sitemap XML with SVG icons
$coreSubAreas = @()
$otherSubAreas = @()
$entityMetaIds = @()
foreach ($t in $c.targetModel.tables) {
  $em = $entityMetaByLogical[$t.logicalName]
  $entityMetaIds += $em.MetadataId
  $title = Esc-Xml (Format-FriendlyLabel $t.sourceTable)
  $saId = "sub_$($t.logicalName)"
  $iconAttr = if ($tableIconWebRes.ContainsKey($t.logicalName)) { " Icon=`"`$webresource:$($tableIconWebRes[$t.logicalName])`"" } else { '' }
  $saXml = "<SubArea Id=`"$saId`" Entity=`"$($t.logicalName)`" Title=`"$title`"$iconAttr />"
  if ($t.junctionKind) { $otherSubAreas += $saXml } else { $coreSubAreas += $saXml }
}

$grpOther = if ($otherSubAreas.Count -gt 0) {
  "<Group Id=`"grp_links`" Title=`"Assignments &amp; Links`">$($otherSubAreas -join '')</Group>"
} else { '' }

$safeAppTitle = Esc-Xml $AppDisplayName
$sitemapXml = "<SiteMap IntroducedVersion=`"7.0.0.0`"><Area Id=`"area_main`" Title=`"$safeAppTitle`" ShowGroups=`"true`"><Group Id=`"grp_core`" Title=`"Records`">$($coreSubAreas -join '')</Group>$grpOther</Area></SiteMap>"

$smUnique = "${AppUniqueName}_sitemap"
$existingSm = (Invoke-Dv 'GET' "sitemaps?`$filter=sitemapnameunique%20eq%20'$smUnique'&`$select=sitemapid").value
if ($existingSm.Count -gt 0) {
  $smId = $existingSm[0].sitemapid
  [void](Invoke-Dv 'PATCH' "sitemaps($smId)" @{ sitemapxml = $sitemapXml } -WithSolution)
  $smStatus = 'updated'
} else {
  $smRes = Invoke-Dv 'POST' 'sitemaps' @{ sitemapname = $AppDisplayName; sitemapnameunique = $smUnique; sitemapxml = $sitemapXml } -WithSolution -ExtraHeaders @{ Prefer = 'return=representation' }
  $smId = $smRes.sitemapid
  $smStatus = 'created'
}
Write-Output "SiteMap ($smUnique): $smStatus ($smId)"

# 6. Bind SiteMap + all Entities + custom CDM forms into AppModule
$components = New-Object System.Collections.ArrayList
[void]$components.Add(@{ '@odata.type' = 'Microsoft.Dynamics.CRM.sitemap'; sitemapid = $smId })
foreach ($eid in $entityMetaIds) {
  [void]$components.Add(@{ '@odata.type' = 'Microsoft.Dynamics.CRM.entity'; entityid = $eid })
}
foreach ($fid in $customFormIdsToBind) {
  [void]$components.Add(@{ '@odata.type' = 'Microsoft.Dynamics.CRM.systemform'; formid = $fid })
}
[void](Invoke-Dv 'POST' 'AddAppComponents' @{ AppId = $appId; Components = $components })

# 7. Validate & Publish
$valRes = Invoke-Dv 'GET' "ValidateApp(AppModuleId=$appId)"
Write-Output "ValidateApp Success: $($valRes.AppValidationResponse.ValidationSuccess)"
[void](Invoke-Dv 'POST' 'PublishAllXml' @{})

$appUrl = "$baseUrl/main.aspx?appid=$appId"
$outObj = [ordered]@{
  deployedAt = (Get-Date).ToString('o')
  appModuleId = $appId
  uniqueName = $AppUniqueName
  displayName = $AppDisplayName
  siteMapId = $smId
  svgIconsUploaded = $uploadedIcons.Keys
  validationSuccess = $valRes.AppValidationResponse.ValidationSuccess
  appUrl = $appUrl
}
$outObj | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $AppReceiptOutPath -Encoding UTF8
Write-Output "Model-Driven App published: $appUrl"
