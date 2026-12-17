<#
.SYNOPSIS
  Deterministic extractor & profiler for Microsoft Access (.accdb / .mdb) databases.
  Copies source safely, reads schema & profiles data via DAO (zero macro execution),
  and optionally exports UI/logic/Data Macros via Access.Application with macros force-disabled.
#>
param(
  [Parameter(Mandatory)][string]$DbPath,
  [string]$OutDir = ".\assessment",
  [switch]$SkipAccessApp,
  [switch]$KeepWorkingCopy
)

$ErrorActionPreference = 'Stop'
$ResolvedSrc = (Resolve-Path -LiteralPath $DbPath).Path
$FileInfo = Get-Item -LiteralPath $ResolvedSrc
$Ext = $FileInfo.Extension.ToLowerInvariant()
$Sha256 = (Get-FileHash -LiteralPath $ResolvedSrc -Algorithm SHA256).Hash

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$OutDirFull = (Resolve-Path -LiteralPath $OutDir).Path
$WorkCopy = Join-Path $OutDirFull ("_work_" + [guid]::NewGuid().ToString('N').Substring(0,8) + $Ext)
Copy-Item -LiteralPath $ResolvedSrc -Destination $WorkCopy -Force

$IsCompiledBinary = $Ext -in @('.accde', '.mde', '.accdr')

$daoTypeMap = @{
  1 = 'Boolean'; 2 = 'Byte'; 3 = 'Integer'; 4 = 'Long'; 5 = 'Currency';
  6 = 'Single'; 7 = 'Double'; 8 = 'DateTime'; 9 = 'Binary'; 10 = 'ShortText';
  11 = 'OLEObject'; 12 = 'LongText'; 15 = 'GUID'; 16 = 'BigInt';
  17 = 'VarBinary'; 18 = 'Char'; 19 = 'Numeric'; 20 = 'Decimal';
  21 = 'Float'; 22 = 'Time'; 23 = 'TimeStamp';
  101 = 'Attachment'; 102 = 'ComplexByte'; 103 = 'ComplexInteger';
  104 = 'ComplexLong'; 105 = 'ComplexSingle'; 106 = 'ComplexDouble';
  107 = 'ComplexGUID'; 108 = 'ComplexDecimal'; 109 = 'ComplexText'
}

$queryTypeMap = @{
  0 = 'Select'; 16 = 'Crosstab'; 32 = 'Delete'; 48 = 'Update';
  64 = 'Append'; 80 = 'MakeTable'; 96 = 'DDL'; 112 = 'PassThrough';
  128 = 'Union'; 144 = 'SPTBulk'; 160 = 'Compound'; 224 = 'Procedure'; 240 = 'Action'
}

function Get-PropSafe($obj, [string]$name) {
  try { return $obj.Properties.Item($name).Value } catch { return $null }
}

function Parse-ValueList([string]$raw, [int]$colCount, [string]$fieldType) {
  if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
  $tokens = @($raw -split ';' | ForEach-Object { $_.Trim().Trim('"') } | Where-Object { $_ -ne '' })
  if ($tokens.Count -eq 0) { return $null }
  $isPaired = ($colCount -eq 2)
  if (-not $isPaired -and $fieldType -in @('Byte','Integer','Long') -and ($tokens.Count % 2 -eq 0)) {
    $allEvenNumeric = $true
    for ($i = 0; $i -lt $tokens.Count; $i += 2) {
      if ($tokens[$i] -notmatch '^-?\d+$') { $allEvenNumeric = $false; break }
    }
    if ($allEvenNumeric) { $isPaired = $true }
  }
  $items = @()
  if ($isPaired) {
    for ($i = 0; $i -lt ($tokens.Count - 1); $i += 2) {
      $items += [ordered]@{ rawValue = $tokens[$i]; label = $tokens[$i + 1] }
    }
  } else {
    foreach ($tk in $tokens) { $items += [ordered]@{ rawValue = $tk; label = $tk } }
  }
  return [ordered]@{ isPaired = $isPaired; items = $items }
}

function Get-DecimalPlaces([object]$val) {
  if ($null -eq $val -or $val -is [System.DBNull]) { return 0 }
  $s = ([System.Convert]::ToString($val, [System.Globalization.CultureInfo]::InvariantCulture)).Trim()
  if ($s -match 'E') {
    try { $s = ([decimal]$val).ToString('0.############################', [System.Globalization.CultureInfo]::InvariantCulture) } catch { return 0 }
  }
  if ($s -match '\.(\d+)$') {
    $frac = $Matches[1].TrimEnd('0')
    return $frac.Length
  }
  return 0
}

$engine = $null
$db = $null

try {
  $engine = New-Object -ComObject 'DAO.DBEngine.120'
  $db = $engine.OpenDatabase($WorkCopy, $false, $true) # exclusive=$false, readOnly=$true

  $dbProps = [ordered]@{}
  foreach ($p in $db.Properties) {
    try {
      $val = $p.Value
      if ($val -is [System.ValueType] -or $val -is [string]) {
        if ($p.Name -ne 'Name') { $dbProps[$p.Name] = $val }
      }
    } catch {}
  }

  $compatIssues = New-Object System.Collections.ArrayList
  $choiceCandidates = New-Object System.Collections.ArrayList
  $altKeyCandidates = New-Object System.Collections.ArrayList
  $referenceTables = New-Object System.Collections.ArrayList
  $emptyColumns = New-Object System.Collections.ArrayList
  $normalizationCandidates = New-Object System.Collections.ArrayList
  $tables = New-Object System.Collections.ArrayList
  $linkedSources = New-Object System.Collections.ArrayList

  # Relations first so we know FK columns per table
  $relations = New-Object System.Collections.ArrayList
  $fkColsByTable = @{}
  $referencedAsParent = @{}
  $selfReferences = New-Object System.Collections.ArrayList

  foreach ($rel in $db.Relations) {
    if ($rel.Table -like 'MSys*' -or $rel.ForeignTable -like 'MSys*') { continue }
    $relAttrs = [int]$rel.Attributes
    $relFields = @()
    foreach ($rf in $rel.Fields) {
      $relFields += [ordered]@{ tableField = $rf.Name; foreignField = $rf.ForeignName }
      if (-not $fkColsByTable.ContainsKey($rel.ForeignTable)) { $fkColsByTable[$rel.ForeignTable] = @() }
      $fkColsByTable[$rel.ForeignTable] += $rf.ForeignName
      $referencedAsParent[$rel.Table] = $true
    }
    $isSelfRef = ($rel.Table -eq $rel.ForeignTable)
    $relObj = [ordered]@{
      name = $rel.Name
      table = $rel.Table
      foreignTable = $rel.ForeignTable
      isSelfReference = $isSelfRef
      enforceRI = -not [bool]($relAttrs -band 2)
      cascadeUpdate = [bool]($relAttrs -band 256)
      cascadeDelete = [bool]($relAttrs -band 4096)
      oneToOne = [bool]($relAttrs -band 1)
      fields = $relFields
    }
    [void]$relations.Add($relObj)
    if ($isSelfRef) { [void]$selfReferences.Add($relObj) }
  }

  # Tables + profiling
  $schemaLines = New-Object System.Collections.ArrayList
  $totalRows = 0

  foreach ($td in $db.TableDefs) {
    $tname = $td.Name
    if ($tname -like 'MSys*' -or $tname -like '~*') { continue }
    $isLinked = -not [string]::IsNullOrEmpty($td.Connect)
    if ($isLinked) {
      [void]$linkedSources.Add([ordered]@{ table = $tname; connect = $td.Connect; sourceTable = $td.SourceTableName })
    }

    $pkFields = @()
    $indexes = @()
    foreach ($idx in $td.Indexes) {
      $idxFields = @()
      foreach ($ifld in $idx.Fields) { $idxFields += $ifld.Name }
      if ($idx.Primary) { $pkFields = $idxFields }
      $indexes += [ordered]@{
        name = $idx.Name
        primary = [bool]$idx.Primary
        unique = [bool]$idx.Unique
        foreign = [bool]$idx.Foreign
        required = [bool]$idx.Required
        fields = $idxFields
      }
    }

    $rowCount = $null
    if (-not $isLinked) {
      try { $rowCount = [int]$td.RecordCount; $totalRows += $rowCount } catch {}
    }

    $fields = @()
    $fkCols = if ($fkColsByTable.ContainsKey($tname)) { $fkColsByTable[$tname] } else { @() }

    foreach ($f in $td.Fields) {
      $fname = $f.Name
      $tcode = [int]$f.Type
      $tnameType = if ($daoTypeMap.ContainsKey($tcode)) { $daoTypeMap[$tcode] } else { "Unknown($tcode)" }
      $attrs = [int]$f.Attributes
      $isAuto = [bool]($attrs -band 16)
      $expr = Get-PropSafe $f 'Expression'
      $isCalc = -not [string]::IsNullOrEmpty($expr)
      $textFmt = Get-PropSafe $f 'TextFormat'
      $allowMulti = Get-PropSafe $f 'AllowMultipleValues'
      $rowSource = Get-PropSafe $f 'RowSource'
      $rowSourceType = Get-PropSafe $f 'RowSourceType'
      $colCountProp = Get-PropSafe $f 'ColumnCount'
      $colCount = if ($null -ne $colCountProp) { [int]$colCountProp } else { 1 }
      $definedScale = if ($tnameType -eq 'Decimal') { [int](Get-PropSafe $f 'Scale') } else { $null }
      $definedPrecision = if ($tnameType -eq 'Decimal') { [int](Get-PropSafe $f 'Precision') } else { $null }

      [void]$schemaLines.Add("$($tname.ToLowerInvariant()):$($fname.ToLowerInvariant()):$tnameType")

      # Parse Access Value List lookup metadata
      $parsedVL = $null
      if ($rowSourceType -eq 'Value List' -and -not [string]::IsNullOrWhiteSpace($rowSource)) {
        $parsedVL = Parse-ValueList -raw $rowSource -colCount $colCount -fieldType $tnameType
        [void]$choiceCandidates.Add([ordered]@{
          table = $tname; field = $fname; source = 'AccessValueList'
          isPaired = $parsedVL.isPaired
          distinctCount = $parsedVL.items.Count
          values = @($parsedVL.items | ForEach-Object { $_.label })
          valueMap = $parsedVL.items
        })
      }

      # Data profiling for local non-empty tables
      $nonNull = $null; $maxLen = $null; $minVal = $null; $maxVal = $null; $distinctCount = $null
      $maxObservedDecimals = $null; $hasTimeComponent = $null; $containsHtml = $false
      $containsNewlines = $false; $isGuidString = $false; $totalBytes = $null; $maxBytes = $null

      if (-not $isLinked -and $rowCount -gt 0 -and $tnameType -notin @('Attachment') -and $tnameType -notlike 'Complex*') {
        if ($tnameType -in @('OLEObject','Binary','VarBinary')) {
          try {
            $nn = 0; $tb = 0; $mb = 0
            $rsB = $db.OpenRecordset("SELECT [$fname] FROM [$tname]")
            while (-not $rsB.EOF) {
              $bv = $rsB.Fields.Item($fname).Value
              if ($null -ne $bv -and -not ($bv -is [System.DBNull])) {
                $nn++; $bl = $bv.Length; $tb += $bl
                if ($bl -gt $mb) { $mb = $bl }
              }
              $rsB.MoveNext()
            }
            $rsB.Close()
            $nonNull = $nn; $totalBytes = $tb; $maxBytes = $mb
          } catch {}
        } else {
          try {
            $rs = $db.OpenRecordset("SELECT COUNT([$fname]) AS nn FROM [$tname]")
            $nonNull = [int]$rs.Fields.Item('nn').Value
            $rs.Close()
          } catch {}
        }

        if ($nonNull -eq 0) {
          [void]$emptyColumns.Add([ordered]@{ table = $tname; field = $fname; type = $tnameType; hasValueList = ($null -ne $parsedVL) })
        }

        if ($tnameType -in @('ShortText','LongText') -and $nonNull -gt 0) {
          try {
            $rsL = $db.OpenRecordset("SELECT MAX(LEN([$fname])) AS ml FROM [$tname] WHERE [$fname] IS NOT NULL")
            $maxLen = [int]$rsL.Fields.Item('ml').Value
            $rsL.Close()
            if ($maxLen -gt 1048576) {
              [void]$compatIssues.Add([ordered]@{ severity='BLOCKER'; table=$tname; field=$fname; issue="Max text length $maxLen exceeds Dataverse 1,048,576 char limit." })
            }
          } catch {}

          try {
            $vals = @()
            $guidAll = $true; $guidChecked = 0
            $rsT = $db.OpenRecordset("SELECT [$fname] AS v FROM [$tname] WHERE [$fname] IS NOT NULL")
            $seen = New-Object System.Collections.Generic.HashSet[string]
            while (-not $rsT.EOF) {
              $sv = [string]$rsT.Fields.Item('v').Value
              if ($seen.Add($sv) -and $vals.Count -lt 25) { $vals += $sv }
              if ($sv -match '<(div|p|span|strong|em|b|i|u|ul|ol|li|br|a|table|h[1-6])\b[^>]*>') { $containsHtml = $true }
              if ($sv -match '[\r\n]') { $containsNewlines = $true }
              if ($tnameType -eq 'ShortText') {
                $guidChecked++
                if ($sv -notmatch '^\{?[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}\}?$') { $guidAll = $false }
              }
              $rsT.MoveNext()
            }
            $rsT.Close()
            $distinctCount = $seen.Count
            if ($tnameType -eq 'ShortText' -and $guidChecked -gt 0 -and $guidAll) { $isGuidString = $true }

            if ($tnameType -eq 'ShortText' -and $null -eq $parsedVL) {
              $looksLikeEnumName = ($fname -match '(Type|Status|State|Category|Kind|Mode|Priority|Level|Role|Tier|Stage|Class|Group|Region|Country|Language|Nationality)$')
              $looksLikeFreeText = ($fname -match '(Name|Title|Subtitle|Email|Phone|Street|Line\d|City|Postal|Zip|Url|Website|ISBN|Code|Number|ID|Desc|Note|Bio|Comment|Guid)$')
              if ($distinctCount -ge 2 -and $distinctCount -le 12 -and $rowCount -ge 5 -and ($looksLikeEnumName -or (-not $looksLikeFreeText -and $distinctCount -le 8 -and $maxLen -le 40))) {
                [void]$choiceCandidates.Add([ordered]@{
                  table = $tname; field = $fname; source = 'DataCardinality'; isPaired = $false
                  distinctCount = $distinctCount; values = ($vals | Sort-Object)
                })
              }
            }

            if ($tnameType -eq 'ShortText' -and $nonNull -eq $rowCount -and $distinctCount -eq $rowCount -and $rowCount -ge 3 -and ($fname -match '(ISBN|Number|Code|SKU|Email|Key|Guid)$') -and ($fname -notmatch '^(Postal|Zip|Area|Country|State)Code$') -and ($fname -notmatch '^(Phone|Fax|Mobile|Cell|Tel)Number$')) {
              [void]$altKeyCandidates.Add([ordered]@{ table = $tname; fields = @($fname); reason = 'Unique non-null natural key in data (no unique index in Access)' })
            }
          } catch {}
        } elseif ($tnameType -eq 'DateTime' -and $nonNull -gt 0) {
          try {
            $rsM = $db.OpenRecordset("SELECT MIN([$fname]) AS mn, MAX([$fname]) AS mx, SUM(IIF([$fname] IS NULL, 0, IIF(TimeValue([$fname]) <> #00:00:00#, 1, 0))) AS nz FROM [$tname]")
            $minVal = "$($rsM.Fields.Item('mn').Value)"
            $maxVal = "$($rsM.Fields.Item('mx').Value)"
            $hasTimeComponent = ([int]$rsM.Fields.Item('nz').Value -gt 0)
            $rsM.Close()
          } catch {}
        } elseif ($tnameType -in @('Byte','Integer','Long','Currency','Single','Double','Decimal','BigInt') -and $nonNull -gt 0) {
          try {
            $rsM = $db.OpenRecordset("SELECT MIN([$fname]) AS mn, MAX([$fname]) AS mx FROM [$tname] WHERE [$fname] IS NOT NULL")
            $minVal = "$($rsM.Fields.Item('mn').Value)"
            $maxVal = "$($rsM.Fields.Item('mx').Value)"
            $rsM.Close()
            if ($tnameType -in @('Single','Double','Decimal')) {
              $maxDec = 0
              $rsP = $db.OpenRecordset("SELECT [$fname] AS v FROM [$tname] WHERE [$fname] IS NOT NULL")
              while (-not $rsP.EOF) {
                $dp = Get-DecimalPlaces $rsP.Fields.Item('v').Value
                if ($dp -gt $maxDec) { $maxDec = $dp }
                $rsP.MoveNext()
              }
              $rsP.Close()
              $maxObservedDecimals = $maxDec

              $mnNum = [double]$minVal; $mxNum = [double]$maxVal
              if ([math]::Abs($mnNum) -gt 100000000000 -or [math]::Abs($mxNum) -gt 100000000000) {
                [void]$compatIssues.Add([ordered]@{ severity='BLOCKER'; table=$tname; field=$fname; issue="Value range [$minVal .. $maxVal] exceeds Dataverse +/-100B limit." })
              }
              if ($maxDec -gt 10) {
                [void]$compatIssues.Add([ordered]@{ severity='BLOCKER'; table=$tname; field=$fname; issue="Observed $maxDec decimal places exceeds Dataverse Decimal max of 10." })
              }
            }
          } catch {}
        }
      }

      # Dataverse compatibility checks (enriched with observed profile)
      if ($tnameType -eq 'OLEObject') {
        $oleDetail = if ($null -ne $nonNull) { "$nonNull non-null row(s), $totalBytes bytes total" } else { 'binary column' }
        [void]$compatIssues.Add([ordered]@{ severity='BLOCKER'; table=$tname; field=$fname; issue="OLE Object unsupported in Dataverse ($oleDetail); extract binaries to File/Image column, SharePoint, or Blob." })
      }
      if ($tnameType -eq 'Attachment') {
        [void]$compatIssues.Add([ordered]@{ severity='WARN'; table=$tname; field=$fname; issue='Attachment column: Dataverse File holds 1 file per column; multi-file requires child table.' })
      }
      if ($tnameType -like 'Complex*' -or $allowMulti -eq $true) {
        [void]$compatIssues.Add([ordered]@{ severity='WARN'; table=$tname; field=$fname; issue='Multi-value lookup requires conversion to Dataverse Choices or junction table.' })
      }
      if ($isCalc) {
        [void]$compatIssues.Add([ordered]@{ severity='WARN'; table=$tname; field=$fname; issue="Calculated field ($expr): only snapshot migrates; recreate as Dataverse Formula/Calculated column." })
      }
      if ($textFmt -eq 1 -or $containsHtml) {
        $reason = if ($textFmt -eq 1) { 'Access RichText property set' } else { 'HTML markup detected in plain LongText values' }
        [void]$compatIssues.Add([ordered]@{ severity='WARN'; table=$tname; field=$fname; issue="Rich Text / HTML ($reason): configure Dataverse Rich Text control or sanitize to plain text." })
      }
      if ($tnameType -eq 'BigInt') {
        [void]$compatIssues.Add([ordered]@{ severity='WARN'; table=$tname; field=$fname; issue='BigInt supported in Dataverse API but limited in Power Apps UI.' })
      }
      if ($tnameType -in @('Single','Double')) {
        if ($null -ne $maxObservedDecimals -and $maxObservedDecimals -gt 5) {
          [void]$compatIssues.Add([ordered]@{ severity='WARN'; table=$tname; field=$fname; issue="Observed $maxObservedDecimals decimals in $tnameType (Dataverse Float caps at 5) -> MUST map to Decimal(precision=$maxObservedDecimals)." })
        } else {
          [void]$compatIssues.Add([ordered]@{ severity='INFO'; table=$tname; field=$fname; issue="Access $tnameType (<=5 decimals observed): safe as Dataverse Decimal or Float." })
        }
      }
      if ($tnameType -eq 'Decimal' -and (($definedScale -gt 2) -or ($maxObservedDecimals -gt 2))) {
        $reqScale = [math]::Max([int]$definedScale, [int]$maxObservedDecimals)
        [void]$compatIssues.Add([ordered]@{ severity='INFO'; table=$tname; field=$fname; issue="High-precision Decimal (scale=$reqScale): set Dataverse Decimal precision=$reqScale (default 2 would truncate)." })
      }
      if ($isGuidString) {
        [void]$compatIssues.Add([ordered]@{ severity='INFO'; table=$tname; field=$fname; issue='GUID stored as text ({...}): keep as SingleLineText(38) (+ Alternate Key if external ID); Dataverse UniqueIdentifier is PK-only.' })
      }

      $fields += [ordered]@{
        name = $fname
        typeName = $tnameType
        size = [int]$f.Size
        definedPrecision = $definedPrecision
        definedScale = $definedScale
        required = [bool]$f.Required
        isAutoNumber = $isAuto
        isPrimaryKey = ($pkFields -contains $fname)
        isForeignKey = ($fkCols -contains $fname)
        isCalculated = $isCalc
        expression = $expr
        defaultValue = $f.DefaultValue
        validationRule = $f.ValidationRule
        validationText = $f.ValidationText
        caption = Get-PropSafe $f 'Caption'
        description = Get-PropSafe $f 'Description'
        format = Get-PropSafe $f 'Format'
        inputMask = Get-PropSafe $f 'InputMask'
        richText = ($textFmt -eq 1 -or $containsHtml)
        allowMultipleValues = [bool]$allowMulti
        lookupRowSourceType = $rowSourceType
        lookupRowSource = $rowSource
        parsedValueList = $parsedVL
        profile = [ordered]@{
          nonNull = $nonNull; maxLen = $maxLen; min = $minVal; max = $maxVal; distinctCount = $distinctCount
          maxObservedDecimals = $maxObservedDecimals; hasTimeComponent = $hasTimeComponent
          containsHtml = $containsHtml; containsNewlines = $containsNewlines; isGuidString = $isGuidString
          totalBytes = $totalBytes; maxBytes = $maxBytes
        }
      }
    }

    # Junction classification
    $uniqueFkCols = @($fkCols | Select-Object -Unique)
    $nonKeyPayloadCols = @($fields | Where-Object { -not $_.isPrimaryKey -and -not $_.isForeignKey } | ForEach-Object { $_.name })
    $junctionKind = $null
    if ($uniqueFkCols.Count -ge 2 -and $nonKeyPayloadCols.Count -le 2) {
      $junctionKind = if ($nonKeyPayloadCols.Count -eq 0) { 'pure_junction' } else { 'payload_junction' }
      # Check composite uniqueness on the FK pair
      if (-not $isLinked -and $rowCount -gt 0 -and $uniqueFkCols.Count -eq 2) {
        try {
          $f1 = $uniqueFkCols[0]; $f2 = $uniqueFkCols[1]
          $rsJ = $db.OpenRecordset("SELECT COUNT(*) AS dupes FROM (SELECT [$f1], [$f2] FROM [$tname] GROUP BY [$f1], [$f2] HAVING COUNT(*) > 1)")
          $dupes = [int]$rsJ.Fields.Item('dupes').Value
          $rsJ.Close()
          if ($dupes -eq 0) {
            [void]$altKeyCandidates.Add([ordered]@{ table = $tname; fields = @($f1,$f2); reason = 'Composite FK pair has 0 duplicates; candidate Alternate Key' })
          }
        } catch {}
      }
    }

    # Repeating-column flat anti-pattern detection (e.g. Check1..Check4, Item1..Item5)
    $stemGroups = @{}
    foreach ($fld in $fields) {
      if ($fld.name -match '^([A-Za-z_]+?)(\d+)$' -and $fld.name -notmatch '^(Address|Street)Line\d+$') {
        $stem = $Matches[1]
        if (-not $stemGroups.ContainsKey($stem)) { $stemGroups[$stem] = @() }
        $stemGroups[$stem] += $fld.name
      }
    }
    foreach ($stem in $stemGroups.Keys) {
      if ($stemGroups[$stem].Count -ge 3) {
        [void]$normalizationCandidates.Add([ordered]@{
          table = $tname; stem = $stem; columns = ($stemGroups[$stem] | Sort-Object)
          note = 'Repeating numbered columns detected: consider normalizing into a child Dataverse table.'
        })
      }
    }

    # Small reference / lookup table detection
    if ($referencedAsParent.ContainsKey($tname) -and $uniqueFkCols.Count -eq 0 -and $rowCount -gt 0 -and $rowCount -le 20 -and $nonKeyPayloadCols.Count -le 2) {
      [void]$referenceTables.Add([ordered]@{
        table = $tname; rowCount = $rowCount; columns = $nonKeyPayloadCols
        note = 'Small reference/lookup table: keep as Dataverse table or consolidate into Global Choice if static.'
      })
    }

    [void]$tables.Add([ordered]@{
      name = $tname
      isLinked = $isLinked
      connect = $td.Connect
      sourceTableName = $td.SourceTableName
      recordCount = $rowCount
      primaryKey = $pkFields
      junctionKind = $junctionKind
      payloadColumns = if ($junctionKind -and $nonKeyPayloadCols.Count -gt 0) { $nonKeyPayloadCols } else { $null }
      validationRule = $td.ValidationRule
      validationText = $td.ValidationText
      description = Get-PropSafe $td 'Description'
      dateCreated = $td.DateCreated.ToString('o')
      lastUpdated = $td.LastUpdated.ToString('o')
      fields = $fields
      indexes = $indexes
    })
  }

  # Schema fingerprint (for clone detection)
  $sortedSchema = (($schemaLines | Sort-Object) -join "`n")
  $sha = [System.Security.Cryptography.SHA256]::Create()
  $schemaFingerprint = ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($sortedSchema))) -replace '-','').ToLowerInvariant().Substring(0,16)

  # Queries
  $queries = New-Object System.Collections.ArrayList
  foreach ($qd in $db.QueryDefs) {
    if ($qd.Name -like '~*') { continue }
    $params = @()
    try {
      foreach ($prm in $qd.Parameters) {
        $params += [ordered]@{ name = $prm.Name; typeName = $daoTypeMap[[int]$prm.Type] }
      }
    } catch {}
    [void]$queries.Add([ordered]@{
      name = $qd.Name
      typeName = if ($queryTypeMap.ContainsKey([int]$qd.Type)) { $queryTypeMap[[int]$qd.Type] } else { "Type($($qd.Type))" }
      sql = $qd.SQL.Trim()
      connect = $qd.Connect
      returnsRecords = [bool]$qd.ReturnsRecords
      parameters = $params
      dateCreated = $qd.DateCreated.ToString('o')
      lastUpdated = $qd.LastUpdated.ToString('o')
    })
  }

  # Containers
  $containers = [ordered]@{}
  foreach ($cName in @('Forms', 'Reports', 'Scripts', 'Modules')) {
    $docs = @()
    try {
      $c = $db.Containers.Item($cName)
      foreach ($d in $c.Documents) {
        $docs += [ordered]@{
          name = $d.Name
          dateCreated = $d.DateCreated.ToString('o')
          lastUpdated = $d.LastUpdated.ToString('o')
        }
      }
    } catch {}
    $containers[$cName] = $docs
  }

  $db.Close()
  [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($db); $db = $null
  [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($engine); $engine = $null

  # Phase 1B: Safe SaveAsText export + Table Data Macros + Static Reachability
  $dataMacrosFound = @()
  $exportedFiles = @()
  $dynamicFlags = New-Object System.Collections.ArrayList
  $accessExportNote = $null

  if (-not $SkipAccessApp -and -not $IsCompiledBinary) {
    $srcDir = Join-Path $OutDirFull 'source'
    $app = $null
    try {
      $app = New-Object -ComObject 'Access.Application'
      $app.AutomationSecurity = 3 # msoAutomationSecurityForceDisable
      $app.Visible = $false
      $app.OpenCurrentDatabase($WorkCopy, $false)

      $hasUiOrLogic = ($containers['Forms'].Count + $containers['Reports'].Count + $containers['Scripts'].Count + $containers['Modules'].Count + $queries.Count) -gt 0
      if ($hasUiOrLogic) { New-Item -ItemType Directory -Force -Path $srcDir | Out-Null }

      $exportSets = @(
        @{ type = 1; folder = 'queries'; items = ($queries | ForEach-Object { $_.name }) },
        @{ type = 2; folder = 'forms';   items = ($containers['Forms'] | ForEach-Object { $_.name }) },
        @{ type = 3; folder = 'reports'; items = ($containers['Reports'] | ForEach-Object { $_.name }) },
        @{ type = 4; folder = 'macros';  items = ($containers['Scripts'] | ForEach-Object { $_.name }) },
        @{ type = 5; folder = 'modules'; items = ($containers['Modules'] | ForEach-Object { $_.name }) }
      )

      foreach ($es in $exportSets) {
        if ($es.items.Count -eq 0) { continue }
        $sub = Join-Path $srcDir $es.folder
        New-Item -ItemType Directory -Force -Path $sub | Out-Null
        foreach ($itemName in $es.items) {
          $safe = ($itemName -replace '[\\/:*?"<>|]', '_')
          $outFile = Join-Path $sub "$safe.txt"
          try {
            $app.SaveAsText($es.type, $itemName, $outFile)
            if (Test-Path -LiteralPath $outFile) { $exportedFiles += $outFile }
          } catch {}
        }
      }

      # Check Table Data Macros (acTableDataMacro = 10)
      foreach ($t in $tables) {
        if ($t.isLinked) { continue }
        $dmDir = Join-Path $srcDir 'data-macros'
        $safe = ($t.name -replace '[\\/:*?"<>|]', '_')
        $dmTmp = Join-Path $OutDirFull "_dm_$safe.xml"
        try {
          $app.SaveAsText(10, $t.name, $dmTmp)
          if (Test-Path -LiteralPath $dmTmp) {
            if ((Get-Item -LiteralPath $dmTmp).Length -gt 0) {
              New-Item -ItemType Directory -Force -Path $dmDir | Out-Null
              $dmDest = Join-Path $dmDir "$safe.xml"
              Move-Item -LiteralPath $dmTmp -Destination $dmDest -Force
              $dataMacrosFound += $t.name
              $exportedFiles += $dmDest
            } else {
              Remove-Item -LiteralPath $dmTmp -Force -ErrorAction SilentlyContinue
            }
          }
        } catch {
          Remove-Item -LiteralPath $dmTmp -Force -ErrorAction SilentlyContinue
        }
      }
      $app.CloseCurrentDatabase()
    } catch {
      $accessExportNote = "Access.Application export skipped/failed: $($_.Exception.Message)"
    } finally {
      if ($null -ne $app) {
        try { $app.Quit() } catch {}
        [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($app)
      }
    }
  } elseif ($IsCompiledBinary) {
    $accessExportNote = "Compiled Access binary ($Ext): Forms/Reports/VBA source cannot be exported via SaveAsText."
  }

  # Split FE/BE architecture alert
  if ($linkedSources.Count -gt 0) {
    $uniqueBackends = @($linkedSources | ForEach-Object { $_.connect } | Select-Object -Unique)
    [void]$compatIssues.Add([ordered]@{
      severity = 'WARN'; table = '(Database)'; field = '(LinkedTables)'
      issue = "Split FE/BE detected ($($linkedSources.Count) linked table(s) across $($uniqueBackends.Count) external source(s)): assess backend DB(s) too for full relationships, validation rules, and row profiles."
    })
  }

  # Static dynamic-code, cross-object dependency graph & reachability scan
  $objectText = @{}
  foreach ($q in $queries) { $objectText["Query:$($q.name)"] = $q.sql }
  foreach ($ef in $exportedFiles) {
    $relKey = $ef.Substring($OutDirFull.Length).TrimStart('\')
    $txt = Get-Content -LiteralPath $ef -Raw -ErrorAction SilentlyContinue
    if (-not $txt) { continue }

    $folder = Split-Path (Split-Path $relKey -Parent) -Leaf
    $base = [System.IO.Path]::GetFileNameWithoutExtension($ef)
    $objKey = switch ($folder) {
      'queries'     { "Query:$base" }
      'forms'       { "Form:$base" }
      'reports'     { "Report:$base" }
      'macros'      { "Macro:$base" }
      'modules'     { "Module:$base" }
      'data-macros' { "DataMacro:$base" }
      default       { $relKey }
    }
    $objectText[$objKey] = $txt

    $patterns = @(
      @{ tag='DynamicEval'; rx='\bEval\s*\(' },
      @{ tag='DynamicOpenForm'; rx='DoCmd\.OpenForm\s+[^"''\r\n]' },
      @{ tag='DynamicSQL'; rx='(CurrentDb\.Execute|DoCmd\.RunSQL)\s*\(?([^"''\r\n]|[^)\r\n]*&)' },
      @{ tag='OSUsernameAuth'; rx='\bEnviron\s*\(\s*["'']UserName' },
      @{ tag='ExternalCOM'; rx='\b(CreateObject|GetObject)\s*\(' },
      @{ tag='ShellExec'; rx='\bShell\s*\(' }
    )
    foreach ($pat in $patterns) {
      if ($txt -match $pat.rx) {
        [void]$dynamicFlags.Add([ordered]@{ source = $relKey; pattern = $pat.tag })
      }
    }
  }

  $entryPoints = @()
  if ($dbProps.Contains('StartUpForm') -and $dbProps['StartUpForm']) { $entryPoints += "Form:$($dbProps['StartUpForm'])" }
  if (($containers['Scripts'] | Where-Object { $_.name -eq 'AutoExec' })) { $entryPoints += 'Macro:AutoExec' }

  $allNonTableObjects = @()
  foreach ($q in $queries) { $allNonTableObjects += [ordered]@{ kind='Query'; name=$q.name; key="Query:$($q.name)" } }
  foreach ($d in $containers['Forms']) { $allNonTableObjects += [ordered]@{ kind='Form'; name=$d.name; key="Form:$($d.name)" } }
  foreach ($d in $containers['Reports']) { $allNonTableObjects += [ordered]@{ kind='Report'; name=$d.name; key="Report:$($d.name)" } }
  foreach ($d in $containers['Scripts']) { $allNonTableObjects += [ordered]@{ kind='Macro'; name=$d.name; key="Macro:$($d.name)" } }
  foreach ($d in $containers['Modules']) { $allNonTableObjects += [ordered]@{ kind='Module'; name=$d.name; key="Module:$($d.name)" } }

  # Extract public/callable VBA procedure names per standard module
  $moduleProcs = @{}
  foreach ($d in $containers['Modules']) {
    $mKey = "Module:$($d.name)"
    $procs = @()
    if ($objectText.ContainsKey($mKey)) {
      foreach ($m in [regex]::Matches($objectText[$mKey], '(?im)^\s*(?:Public\s+|Global\s+)?(?:Sub|Function)\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(')) {
        $procs += $m.Groups[1].Value
      }
    }
    $moduleProcs[$mKey] = ($procs | Select-Object -Unique)
  }

  # Build directed dependency edges (caller -> callee) across distinct objects
  $edges = New-Object System.Collections.ArrayList
  $referencedBy = @{}
  foreach ($obj in $allNonTableObjects) { $referencedBy[$obj.key] = @() }

  foreach ($callerKey in $objectText.Keys) {
    $callerTxt = $objectText[$callerKey]
    foreach ($target in $allNonTableObjects) {
      if ($target.key -eq $callerKey) { continue }
      $hit = $false
      if ($callerTxt -match ("\b" + [regex]::Escape($target.name) + "\b")) { $hit = $true }
      elseif ($target.kind -eq 'Module' -and $moduleProcs.ContainsKey($target.key)) {
        foreach ($proc in $moduleProcs[$target.key]) {
          if ($callerTxt -match ("\b" + [regex]::Escape($proc) + "\b")) { $hit = $true; break }
        }
      }
      if ($hit) {
        [void]$edges.Add([ordered]@{ from = $callerKey; to = $target.key })
        $referencedBy[$target.key] += $callerKey
      }
    }
  }

  # BFS reachability from entryPoints
  $reachable = New-Object System.Collections.Generic.HashSet[string]
  $bfs = New-Object System.Collections.Generic.Queue[string]
  foreach ($ep in $entryPoints) {
    if ($reachable.Add($ep)) { $bfs.Enqueue($ep) }
  }
  while ($bfs.Count -gt 0) {
    $cur = $bfs.Dequeue()
    foreach ($e in ($edges | Where-Object { $_.from -eq $cur })) {
      if ($reachable.Add($e.to)) { $bfs.Enqueue($e.to) }
    }
  }

  $quarantined = @()
  foreach ($obj in $allNonTableObjects) {
    $isEntry = ($entryPoints -contains $obj.key)
    $refs = @($referencedBy[$obj.key] | Select-Object -Unique)
    $isReachable = $reachable.Contains($obj.key)
    if (-not $isEntry -and $refs.Count -eq 0) {
      $quarantined += [ordered]@{
        kind = $obj.kind; name = $obj.name
        reason = 'Unreferenced by any other object or startup path; quarantine for customer confirmation before dropping.'
      }
    } elseif ($entryPoints.Count -gt 0 -and -not $isReachable) {
      $quarantined += [ordered]@{
        kind = $obj.kind; name = $obj.name
        reason = "Referenced by ($($refs -join ', ')) but unreachable from startup entry points ($($entryPoints -join ', ')); review before dropping."
      }
    }
  }

  $inventory = [ordered]@{
    schemaVersion = '1.1'
    extractedAt = (Get-Date).ToString('o')
    source = [ordered]@{
      fileName = $FileInfo.Name
      fileSizeBytes = $FileInfo.Length
      sha256 = $Sha256
      isCompiledBinary = $IsCompiledBinary
      schemaFingerprint = $schemaFingerprint
    }
    databaseProperties = $dbProps
    summary = [ordered]@{
      tableCount = $tables.Count
      linkedTableCount = $linkedSources.Count
      totalLocalRows = $totalRows
      relationCount = $relations.Count
      selfReferenceCount = $selfReferences.Count
      queryCount = $queries.Count
      formCount = $containers['Forms'].Count
      reportCount = $containers['Reports'].Count
      macroCount = $containers['Scripts'].Count
      moduleCount = $containers['Modules'].Count
      tableDataMacroCount = $dataMacrosFound.Count
      compatibilityBlockers = @($compatIssues | Where-Object { $_.severity -eq 'BLOCKER' }).Count
      compatibilityWarnings = @($compatIssues | Where-Object { $_.severity -eq 'WARN' }).Count
      compatibilityInfo = @($compatIssues | Where-Object { $_.severity -eq 'INFO' }).Count
    }
    linkedSources = $linkedSources
    compatibilityIssues = $compatIssues
    inferences = [ordered]@{
      choiceCandidates = $choiceCandidates
      alternateKeyCandidates = $altKeyCandidates
      referenceTables = $referenceTables
      emptyColumns = $emptyColumns
      normalizationCandidates = $normalizationCandidates
      selfReferences = $selfReferences
      junctionTables = @($tables | Where-Object { $_.junctionKind } | ForEach-Object { [ordered]@{ table=$_.name; kind=$_.junctionKind; payloadColumns=$_.payloadColumns } })
    }
    tables = $tables
    relations = $relations
    queries = $queries
    containers = $containers
    tableDataMacros = $dataMacrosFound
    accessExportNote = $accessExportNote
  }

  $reachability = [ordered]@{
    entryPoints = $entryPoints
    reachableObjects = @($reachable | Sort-Object)
    dependencyEdges = $edges
    dynamicCodeFlags = $dynamicFlags
    quarantinedObjects = $quarantined
    exportedFileCount = $exportedFiles.Count
  }

  $invPath = Join-Path $OutDirFull 'inventory.json'
  $reachPath = Join-Path $OutDirFull 'reachability.json'
  $inventory | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $invPath -Encoding UTF8
  $reachability | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $reachPath -Encoding UTF8

  Write-Output "Inventory written: $invPath"
  Write-Output "Reachability written: $reachPath"
  $inventory.summary | ConvertTo-Json
} finally {
  if ($null -ne $db) { try { $db.Close() } catch {}; [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($db) }
  if ($null -ne $engine) { [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($engine) }
  if (-not $KeepWorkingCopy -and (Test-Path -LiteralPath $WorkCopy)) {
    Remove-Item -LiteralPath $WorkCopy -Force -ErrorAction SilentlyContinue
    $laccdb = [System.IO.Path]::ChangeExtension($WorkCopy, '.laccdb')
    if (Test-Path -LiteralPath $laccdb) { Remove-Item -LiteralPath $laccdb -Force -ErrorAction SilentlyContinue }
  }
}
