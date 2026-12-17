<#
.SYNOPSIS
  Idempotent 2-pass JSON data loader + post-load verifier for Dataverse.
  Pass 1 loads rows in topological order via Alternate Key PATCH upserts.
  Pass 2 patches self-referencing lookups once all rows exist.
  Verifies row counts against migration-contract.json.
#>
param(
  [Parameter(Mandatory)][string]$ContractPath,
  [Parameter(Mandatory)][string]$ExportDir,
  [Parameter(Mandatory)][string]$DeployReceiptPath,
  [string]$EnvironmentUrl,
  [string]$AccessToken,
  [string]$VerifyOutPath = ".\verify-migration.json",
  [int]$BatchSize = 50,
  [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$Contract = Get-Content -LiteralPath (Resolve-Path -LiteralPath $ContractPath).Path -Raw | ConvertFrom-Json
$Receipt  = Get-Content -LiteralPath (Resolve-Path -LiteralPath $DeployReceiptPath).Path -Raw | ConvertFrom-Json
$ExportFull = (Resolve-Path -LiteralPath $ExportDir).Path
$prefix = $Contract.decisions.publisherPrefix
$legKey = "${prefix}_legacyid"

# Map logicalName -> entitySetName
$entitySetMap = @{}
foreach ($rt in $Receipt.tables) { $entitySetMap[$rt.logicalName] = $rt.entitySetName }

$tableBySource = @{}
foreach ($t in $Contract.targetModel.tables) { $tableBySource[$t.sourceTable] = $t }

function Build-ODataPayload($rowObj) {
  $body = [ordered]@{}
  foreach ($prop in $rowObj.PSObject.Properties) {
    if ($prop.Name -eq $legKey) { continue } # Supplied in PATCH alternate-key URL
    if ($prop.Name -like '__lookup_*') {
      $lkpCol = $prop.Name.Substring(9)
      $tLogical = $prop.Value.targetTable
      $tId = $prop.Value.targetLegacyId
      $tSet = $entitySetMap[$tLogical]
      $body["${lkpCol}@odata.bind"] = "/$tSet($legKey=$tId)"
    } else {
      $body[$prop.Name] = $prop.Value
    }
  }
  return $body
}

if ($DryRun) {
  Write-Output "=== DRY RUN: 2-Pass Dataverse Data Migration Plan ==="
  $p1Total = 0; $p2Total = 0; $checks = @()
  foreach ($srcTable in $Contract.dataMigrationPlan.loadOrder) {
    $tDef = $tableBySource[$srcTable]
    $dataFile = Join-Path $ExportFull "data\$($tDef.logicalName).json"
    $d = Get-Content -LiteralPath $dataFile -Raw | ConvertFrom-Json
    $p1Total += $d.rowCount
    $p2Total += $d.pass2SelfRefPatches.Count
    $eSet = $entitySetMap[$tDef.logicalName]
    $sampleUrl = if ($d.pass1Rows.Count -gt 0) { "PATCH /$eSet($legKey=$($d.pass1Rows[0].$legKey))" } else { "(0 rows)" }
    Write-Output ("  [Pass 1] {0,-24} -> {1,-28} rows={2,4} | {3}" -f $srcTable, $eSet, $d.rowCount, $sampleUrl)
    if ($d.pass2SelfRefPatches.Count -gt 0) {
      Write-Output ("  [Pass 2] {0,-24} -> self-lookup patches={1}" -f $srcTable, $d.pass2SelfRefPatches.Count)
    }
    $checks += [ordered]@{ table = $tDef.logicalName; expectedRows = $tDef.rowCount; exportedRows = $d.rowCount; match = ($tDef.rowCount -eq $d.rowCount) }
  }
  $ver = [ordered]@{ verifiedAt = (Get-Date).ToString('o'); dryRun = $true; pass1TotalRows = $p1Total; pass2Patches = $p2Total; tableChecks = $checks }
  $ver | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $VerifyOutPath -Encoding UTF8
  Write-Output "Dry-run verified: Pass 1 = $p1Total rows, Pass 2 = $p2Total self-ref patches -> $VerifyOutPath"
  exit 0
}

if ([string]::IsNullOrWhiteSpace($EnvironmentUrl)) { throw "EnvironmentUrl required for live migration." }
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

$errors = New-Object System.Collections.ArrayList

function Send-DvBatch {
  param(
    [int]$PassNum,
    [string]$EntitySet,
    [array]$Items # array of @{ legacyId = ...; relativeUrl = "/api/data/v9.2/..."; json = "..." }
  )
  if (-not $Items -or $Items.Count -eq 0) { return }
  $crlf = "`r`n"
  $boundary = "batch_$([guid]::NewGuid().ToString('N'))"
  $sb = New-Object System.Text.StringBuilder
  foreach ($it in $Items) {
    [void]$sb.Append("--$boundary$crlf")
    [void]$sb.Append("Content-Type: application/http$crlf")
    [void]$sb.Append("Content-Transfer-Encoding: binary$crlf$crlf")
    [void]$sb.Append("PATCH $($it.relativeUrl) HTTP/1.1$crlf")
    [void]$sb.Append("Content-Type: application/json; charset=utf-8$crlf$crlf")
    [void]$sb.Append("$($it.json)$crlf")
  }
  [void]$sb.Append("--$boundary--$crlf")
  $bodyBytes = [System.Text.Encoding]::UTF8.GetBytes($sb.ToString())

  $bHeaders = @{
    'Authorization'    = "Bearer $AccessToken"
    'OData-MaxVersion' = '4.0'
    'OData-Version'    = '4.0'
    'Accept'           = 'application/json'
    'Prefer'           = 'odata.continue-on-error'
    'Content-Type'     = "multipart/mixed; boundary=$boundary"
  }

  $respText = $null
  for ($attempt = 1; $attempt -le 4; $attempt++) {
    try {
      $resp = Invoke-WebRequest -Method POST -Uri "$apiBase/`$batch" -Headers $bHeaders -Body $bodyBytes -UseBasicParsing
      $respText = if ($resp.Content -is [byte[]]) { [System.Text.Encoding]::UTF8.GetString($resp.Content) } else { [string]$resp.Content }
      break
    } catch {
      $statusCode = 0
      $retrySec = $attempt * 3
      if ($_.Exception.Response) {
        try { $statusCode = [int]$_.Exception.Response.StatusCode } catch {}
        try {
          $ra = $_.Exception.Response.Headers['Retry-After']
          if ($ra) { $retrySec = [int]$ra }
        } catch {}
      }
      if (($statusCode -eq 429 -or $statusCode -eq 503 -or $statusCode -eq 502) -and $attempt -lt 4) {
        Write-Warning "  [Batch retry $attempt] HTTP $statusCode on $EntitySet — waiting ${retrySec}s..."
        Start-Sleep -Seconds $retrySec
        continue
      }
      foreach ($it in $Items) {
        [void]$errors.Add([ordered]@{ pass = $PassNum; table = $EntitySet; legacyId = $it.legacyId; error = "Batch HTTP ${statusCode}: $($_.Exception.Message)" })
      }
      return
    }
  }

  if (-not $respText) { return }
  $matches = [regex]::Matches($respText, 'HTTP/1\.1\s+(\d{3})\s+([^\r\n]*)')
  for ($i = 0; $i -lt $matches.Count -and $i -lt $Items.Count; $i++) {
    $code = [int]$matches[$i].Groups[1].Value
    if ($code -ge 400) {
      $startIdx = $matches[$i].Index
      $endIdx = if ($i + 1 -lt $matches.Count) { $matches[$i + 1].Index } else { $respText.Length }
      $snippet = $respText.Substring($startIdx, [math]::Min(400, $endIdx - $startIdx)) -replace '[\r\n]+', ' '
      [void]$errors.Add([ordered]@{ pass = $PassNum; table = $EntitySet; legacyId = $Items[$i].legacyId; error = "HTTP ${code}: $snippet" })
    }
  }
}

function Invoke-ChunkedUpsert {
  param([int]$PassNum, [string]$EntitySet, [array]$AllItems)
  if (-not $AllItems -or $AllItems.Count -eq 0) { return }
  if ($BatchSize -le 1) {
    foreach ($it in $AllItems) {
      try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($it.json)
        [void](Invoke-RestMethod -Method PATCH -Uri "$baseUrl$($it.relativeUrl)" -Headers $headers -Body $bytes)
      } catch {
        [void]$errors.Add([ordered]@{ pass = $PassNum; table = $EntitySet; legacyId = $it.legacyId; error = $_.Exception.Message })
      }
    }
    return
  }
  for ($offset = 0; $offset -lt $AllItems.Count; $offset += $BatchSize) {
    $end = [math]::Min($offset + $BatchSize - 1, $AllItems.Count - 1)
    $chunk = @($AllItems[$offset..$end])
    Send-DvBatch -PassNum $PassNum -EntitySet $EntitySet -Items $chunk
  }
}

$sw = [System.Diagnostics.Stopwatch]::StartNew()

# Pass 1: Topological upsert via Legacy ID Alternate Key (OData $batch)
foreach ($srcTable in $Contract.dataMigrationPlan.loadOrder) {
  $tDef = $tableBySource[$srcTable]
  $eSet = $entitySetMap[$tDef.logicalName]
  $d = Get-Content -LiteralPath (Join-Path $ExportFull "data\$($tDef.logicalName).json") -Raw | ConvertFrom-Json
  Write-Output "[Pass 1] Loading $($d.rowCount) rows -> $eSet (batchSize=$BatchSize)"
  $items = New-Object System.Collections.ArrayList
  foreach ($r in $d.pass1Rows) {
    $id = $r.$legKey
    $payload = Build-ODataPayload $r
    [void]$items.Add([ordered]@{
      legacyId    = $id
      relativeUrl = "/api/data/v9.2/$eSet($legKey=$id)"
      json        = ($payload | ConvertTo-Json -Depth 10 -Compress)
    })
  }
  Invoke-ChunkedUpsert -PassNum 1 -EntitySet $eSet -AllItems $items.ToArray()
}

# Pass 2: Patch self-referencing lookups (OData $batch)
foreach ($srcTable in $Contract.dataMigrationPlan.twoPassSelfRefTables) {
  $tDef = $tableBySource[$srcTable]
  $eSet = $entitySetMap[$tDef.logicalName]
  $d = Get-Content -LiteralPath (Join-Path $ExportFull "data\$($tDef.logicalName).json") -Raw | ConvertFrom-Json
  Write-Output "[Pass 2] Patching $($d.pass2SelfRefPatches.Count) self-lookups -> $eSet (batchSize=$BatchSize)"
  $items = New-Object System.Collections.ArrayList
  foreach ($p in $d.pass2SelfRefPatches) {
    $patchBody = [ordered]@{}
    foreach ($lp in $p.lookups.PSObject.Properties) {
      $tSet = $entitySetMap[$lp.Value.targetTable]
      $patchBody["$($lp.Name)@odata.bind"] = "/$tSet($legKey=$($lp.Value.targetLegacyId))"
    }
    [void]$items.Add([ordered]@{
      legacyId    = $p.legacyId
      relativeUrl = "/api/data/v9.2/$eSet($legKey=$($p.legacyId))"
      json        = ($patchBody | ConvertTo-Json -Depth 5 -Compress)
    })
  }
  Invoke-ChunkedUpsert -PassNum 2 -EntitySet $eSet -AllItems $items.ToArray()
}

$sw.Stop()
Write-Output ("Data load finished in {0:N1}s (Errors={1})" -f $sw.Elapsed.TotalSeconds, $errors.Count)

# Post-load row count verification (filter by legacy ID on reused existing tables so pre-existing rows aren't miscounted)
$checks = @()
$allMatch = $true
foreach ($t in $Contract.targetModel.tables) {
  $eSet = $entitySetMap[$t.logicalName]
  $cntHeaders = $headers.Clone(); $cntHeaders['Prefer'] = 'odata.include-annotations="*",odata.maxpagesize=1'
  $filterPart = if ($t.targetAction -eq 'reuse_existing') { "&`$filter=$([uri]::EscapeDataString("$legKey ne null"))" } else { '' }
  $res = Invoke-RestMethod -Method GET -Uri "$apiBase/${eSet}?`$select=$legKey&`$count=true$filterPart" -Headers $cntHeaders
  $actual = [int]$res.'@odata.count'
  $ok = ($actual -eq [int]$t.rowCount)
  if (-not $ok) { $allMatch = $false }
  $checks += [ordered]@{ table = $t.logicalName; targetAction = $t.targetAction; expectedRows = [int]$t.rowCount; actualRows = $actual; match = $ok }
}

$verify = [ordered]@{
  verifiedAt = (Get-Date).ToString('o')
  dryRun = $false
  allRowCountsMatch = $allMatch
  errorCount = $errors.Count
  tableChecks = $checks
  errors = $errors
}
$verify | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $VerifyOutPath -Encoding UTF8
Write-Output "Verification written: $VerifyOutPath (AllMatch=$allMatch, Errors=$($errors.Count))"
$checks | ForEach-Object { [pscustomobject]$_ } | Format-Table -AutoSize | Out-String
