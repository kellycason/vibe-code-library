<#
.SYNOPSIS
  Deterministically exports Access table rows to clean UTF-8 JSON payloads according to
  migration-contract.json. Preserves multiline text, quotes, HTML, Decimal precision,
  DateOnly/DateAndTime formats, maps Choice raw values, computes derived Primary Names,
  and extracts OLE Object binaries to files.
#>
param(
  [Parameter(Mandatory)][string]$DbPath,
  [Parameter(Mandatory)][string]$ContractPath,
  [string]$OutDir = ".\migration-data"
)

$ErrorActionPreference = 'Stop'
$ResolvedDb = (Resolve-Path -LiteralPath $DbPath).Path
$Contract = Get-Content -LiteralPath (Resolve-Path -LiteralPath $ContractPath).Path -Raw | ConvertFrom-Json

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$OutDirFull = (Resolve-Path -LiteralPath $OutDir).Path
$DataDir = Join-Path $OutDirFull 'data'
$BlobDir = Join-Path $OutDirFull 'blobs'
New-Item -ItemType Directory -Force -Path $DataDir | Out-Null

# Work on a read-only copy so original DB is never touched
$ext = [System.IO.Path]::GetExtension($ResolvedDb)
$workCopy = Join-Path $OutDirFull ("_export_" + [guid]::NewGuid().ToString('N').Substring(0,8) + $ext)
Copy-Item -LiteralPath $ResolvedDb -Destination $workCopy -Force

# Build Choice lookup map: choiceLogicalName -> @{ rawValue -> intValue }
$choiceValMap = @{}
foreach ($gc in $Contract.targetModel.globalChoices) {
  $m = @{}
  foreach ($opt in $gc.options) {
    $raw = if ($null -ne $opt.sourceRawValue) { "$($opt.sourceRawValue)" } else { "$($opt.label)" }
    $m[$raw] = [int]$opt.value
    $m["$($opt.label)"] = [int]$opt.value
  }
  $choiceValMap[$gc.logicalName] = $m
}

# Build table map by sourceTable
$tableBySource = @{}
foreach ($t in $Contract.targetModel.tables) { $tableBySource[$t.sourceTable] = $t }

$engine = $null; $db = $null
$manifest = [ordered]@{
  exportedAt = (Get-Date).ToString('o')
  sourceFile = [System.IO.Path]::GetFileName($ResolvedDb)
  contractVersion = $Contract.contractVersion
  tables = @()
  extractedBlobs = @()
  warnings = @()
}

try {
  $engine = New-Object -ComObject 'DAO.DBEngine.120'
  $db = $engine.OpenDatabase($workCopy, $false, $true)

  foreach ($srcTable in $Contract.dataMigrationPlan.loadOrder) {
    $tDef = $tableBySource[$srcTable]
    if (-not $tDef) { continue }

    $rows = New-Object System.Collections.ArrayList
    $selfRefUpdates = New-Object System.Collections.ArrayList
    $rs = $db.OpenRecordset("SELECT * FROM [$srcTable]")
    $rowNum = 0

    while (-not $rs.EOF) {
      $rowNum++
      $rec = [ordered]@{}
      $selfPatch = [ordered]@{}
      $legacyIdVal = $null

      # Grab legacy PK value first if present
      $legCol = $tDef.columns | Where-Object { $_.logicalName -like '*_legacyid' } | Select-Object -First 1
      if ($legCol) {
        $rawPk = $rs.Fields.Item($legCol.sourceField).Value
        if ($null -ne $rawPk -and -not ($rawPk -is [System.DBNull])) {
          $legacyIdVal = [int]$rawPk
          $rec[$legCol.logicalName] = $legacyIdVal
        }
      }

      foreach ($col in $tDef.columns) {
        if ($col.logicalName -like '*_legacyid') { continue }

        # Derived primary name column
        if ($col.sourceField -like 'DERIVED:*') {
          if ($col.sourceField -match 'FirstName.*LastName') {
            $fn = "$($rs.Fields.Item('FirstName').Value)".Trim()
            $ln = "$($rs.Fields.Item('LastName').Value)".Trim()
            $rec[$col.logicalName] = ("$fn $ln").Trim()
          } else {
            $tag = $tDef.displayName.ToUpperInvariant()
            $rec[$col.logicalName] = if ($null -ne $legacyIdVal) { "$tag-$legacyIdVal" } else { "$tag-$rowNum" }
          }
          continue
        }

        $val = $rs.Fields.Item($col.sourceField).Value
        if ($null -eq $val -or $val -is [System.DBNull]) { continue }

        if ($col.dataverseType -eq 'File_Or_Image_ManualExtract') {
          New-Item -ItemType Directory -Force -Path $BlobDir | Out-Null
          $pkTag = if ($null -ne $legacyIdVal) { $legacyIdVal } else { $rowNum }
          $blobName = "$($srcTable)_$($pkTag)_$($col.sourceField).bin"
          $blobPath = Join-Path $BlobDir $blobName
          [System.IO.File]::WriteAllBytes($blobPath, [byte[]]$val)
          $manifest.extractedBlobs += [ordered]@{
            table = $srcTable; legacyId = $pkTag; field = $col.sourceField; file = "blobs\$blobName"; bytes = ([byte[]]$val).Length
          }
          continue
        }

        if ($col.dataverseType -eq 'Lookup') {
          $fkInt = [int]$val
          if ($col.isSelfReference) {
            $selfPatch[$col.logicalName] = [ordered]@{ targetTable = $col.targetTable; targetLegacyId = $fkInt }
          } else {
            $rec["__lookup_$($col.logicalName)"] = [ordered]@{ targetTable = $col.targetTable; targetLegacyId = $fkInt }
          }
          continue
        }

        if ($col.dataverseType -eq 'Choice') {
          $rawStr = "$val"
          $cm = $choiceValMap[$col.globalChoice]
          if ($cm -and $cm.ContainsKey($rawStr)) {
            $rec[$col.logicalName] = $cm[$rawStr]
          } else {
            $manifest.warnings += "Unmapped Choice value '$rawStr' in $srcTable.$($col.sourceField) (row $rowNum)"
          }
          continue
        }

        switch ($col.dataverseType) {
          'DateTime' {
            $dt = [datetime]$val
            if ($col.dateBehavior -eq 'DateOnly') { $rec[$col.logicalName] = $dt.ToString('yyyy-MM-dd') }
            else { $rec[$col.logicalName] = $dt.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ') }
          }
          'YesNo'       { $rec[$col.logicalName] = [bool]$val }
          'WholeNumber' { $rec[$col.logicalName] = [int]$val }
          'BigInt'      { $rec[$col.logicalName] = [long]$val }
          'Currency'    { $rec[$col.logicalName] = [decimal]$val }
          'Decimal'     { $rec[$col.logicalName] = [decimal]$val }
          default {
            $s = [string]$val
            # Strip Access hyperlink #display#url# wrapper for URL columns
            if ($col.format -eq 'URL' -and $s -match '^[^#]*#([^#]+)#?$') { $s = $Matches[1] }
            $rec[$col.logicalName] = $s
          }
        }
      }

      [void]$rows.Add($rec)
      if ($selfPatch.Count -gt 0) {
        [void]$selfRefUpdates.Add([ordered]@{ legacyId = $legacyIdVal; lookups = $selfPatch })
      }
      $rs.MoveNext()
    }
    $rs.Close()

    $outFile = Join-Path $DataDir "$($tDef.logicalName).json"
    $payload = [ordered]@{
      sourceTable = $srcTable
      logicalName = $tDef.logicalName
      rowCount = $rows.Count
      pass1Rows = $rows
      pass2SelfRefPatches = $selfRefUpdates
    }
    $payload | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $outFile -Encoding UTF8
    $manifest.tables += [ordered]@{
      sourceTable = $srcTable; logicalName = $tDef.logicalName; rows = $rows.Count; selfRefPatches = $selfRefUpdates.Count; file = "data\$($tDef.logicalName).json"
    }
  }

  $manPath = Join-Path $OutDirFull 'export-manifest.json'
  $manifest | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $manPath -Encoding UTF8
  Write-Output "Exported $($manifest.tables.Count) table(s) -> $manPath (Blobs: $($manifest.extractedBlobs.Count), Warnings: $($manifest.warnings.Count))"
  $manifest.tables | ForEach-Object { [pscustomobject]$_ } | Format-Table -AutoSize | Out-String
} finally {
  if ($null -ne $db) { try { $db.Close() } catch {}; [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($db) }
  if ($null -ne $engine) { [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($engine) }
  if (Test-Path -LiteralPath $workCopy) {
    Remove-Item -LiteralPath $workCopy -Force -ErrorAction SilentlyContinue
    $laccdb = [System.IO.Path]::ChangeExtension($workCopy, '.laccdb')
    if (Test-Path -LiteralPath $laccdb) { Remove-Item -LiteralPath $laccdb -Force -ErrorAction SilentlyContinue }
  }
}
