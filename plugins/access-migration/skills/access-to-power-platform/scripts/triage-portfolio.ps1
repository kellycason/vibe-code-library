<#
.SYNOPSIS
  Fast DAO-only portfolio scanner for folders of Access databases (.accdb/.mdb/.accde/.mde).
  Detects exact schema clones, shared linked-table backends, compiled binaries, and complexity tiers.
#>
param(
  [Parameter(Mandatory)][string]$FolderPath,
  [string]$OutDir = ".\triage"
)

$ErrorActionPreference = 'Stop'
$Root = (Resolve-Path -LiteralPath $FolderPath).Path
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$OutDirFull = (Resolve-Path -LiteralPath $OutDir).Path

$files = Get-ChildItem -LiteralPath $Root -Recurse -File |
  Where-Object { $_.Extension.ToLowerInvariant() -in @('.accdb','.mdb','.accde','.mde') -and $_.Name -notlike '_work_*' -and $_.Name -notlike '_scan_*' }

$engine = New-Object -ComObject 'DAO.DBEngine.120'
$results = New-Object System.Collections.ArrayList

try {
  foreach ($f in $files) {
    $ext = $f.Extension.ToLowerInvariant()
    $isCompiled = $ext -in @('.accde', '.mde')
    $tmp = Join-Path $OutDirFull ("_scan_" + [guid]::NewGuid().ToString('N').Substring(0,8) + $ext)
    Copy-Item -LiteralPath $f.FullName -Destination $tmp -Force

    $db = $null
    try {
      $db = $engine.OpenDatabase($tmp, $false, $true)
      $tCount = 0; $lCount = 0; $rows = 0; $qCount = 0
      $backends = New-Object System.Collections.Generic.HashSet[string]
      $schemaSig = New-Object System.Collections.ArrayList

      foreach ($td in $db.TableDefs) {
        if ($td.Name -like 'MSys*' -or $td.Name -like '~*') { continue }
        $tCount++
        if (-not [string]::IsNullOrEmpty($td.Connect)) {
          $lCount++
          [void]$backends.Add($td.Connect)
        } else {
          try { $rows += [int]$td.RecordCount } catch {}
        }
        foreach ($fld in $td.Fields) { [void]$schemaSig.Add("$($td.Name.ToLowerInvariant()):$($fld.Name.ToLowerInvariant()):$($fld.Type)") }
      }
      foreach ($qd in $db.QueryDefs) { if ($qd.Name -notlike '~*') { $qCount++ } }

      $fCount = try { $db.Containers.Item('Forms').Documents.Count } catch { 0 }
      $rCount = try { $db.Containers.Item('Reports').Documents.Count } catch { 0 }
      $mCount = try { $db.Containers.Item('Scripts').Documents.Count } catch { 0 }
      $vCount = try { $db.Containers.Item('Modules').Documents.Count } catch { 0 }
      $relCount = ($db.Relations | Where-Object { $_.Table -notlike 'MSys*' -and $_.ForeignTable -notlike 'MSys*' } | Measure-Object).Count

      $sha = [System.Security.Cryptography.SHA256]::Create()
      $fp = ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes((($schemaSig | Sort-Object) -join "`n")))) -replace '-','').ToLowerInvariant().Substring(0,16)

      $tier = if ($qCount -eq 0 -and $fCount -eq 0 -and $rCount -eq 0 -and $mCount -eq 0 -and $vCount -eq 0) {
        'Tier1_DataOnly'
      } elseif ($vCount -eq 0 -and $mCount -le 2 -and $rCount -le 2 -and $lCount -eq 0) {
        'Tier2_Simple'
      } elseif ($vCount -le 5 -and $lCount -le 5) {
        'Tier3_Moderate'
      } else {
        'Tier4_Complex'
      }

      [void]$results.Add([ordered]@{
        file = $f.Name
        path = $f.FullName
        sizeKB = [math]::Round($f.Length / 1KB, 1)
        lastModified = $f.LastWriteTime.ToString('yyyy-MM-dd')
        isCompiled = $isCompiled
        schemaFingerprint = $fp
        tier = $tier
        tables = $tCount
        linkedTables = $lCount
        rows = $rows
        relations = $relCount
        queries = $qCount
        forms = $fCount
        reports = $rCount
        macros = $mCount
        modules = $vCount
        linkedBackends = ($backends -join '; ')
        error = ''
      })
    } catch {
      [void]$results.Add([ordered]@{
        file = $f.Name; path = $f.FullName; sizeKB = [math]::Round($f.Length / 1KB, 1)
        lastModified = $f.LastWriteTime.ToString('yyyy-MM-dd'); isCompiled = $isCompiled
        schemaFingerprint = ''; tier = 'Error'; tables = 0; linkedTables = 0; rows = 0
        relations = 0; queries = 0; forms = 0; reports = 0; macros = 0; modules = 0
        linkedBackends = ''; error = $_.Exception.Message
      })
    } finally {
      if ($null -ne $db) { try { $db.Close() } catch {}; [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($db) }
      Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
      $laccdb = [System.IO.Path]::ChangeExtension($tmp, '.laccdb')
      if (Test-Path -LiteralPath $laccdb) { Remove-Item -LiteralPath $laccdb -Force -ErrorAction SilentlyContinue }
    }
  }

  # Flag duplicate schema fingerprints
  $fpCounts = @{}
  foreach ($r in $results) {
    if ($r.schemaFingerprint) { $fpCounts[$r.schemaFingerprint] = ($fpCounts[$r.schemaFingerprint] + 1) }
  }
  foreach ($r in $results) {
    $r['cloneGroupSize'] = if ($r.schemaFingerprint) { $fpCounts[$r.schemaFingerprint] } else { 0 }
  }

  $jsonOut = Join-Path $OutDirFull 'portfolio-triage.json'
  $csvOut  = Join-Path $OutDirFull 'portfolio-triage.csv'
  $results | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $jsonOut -Encoding UTF8
  $results | ForEach-Object { [pscustomobject]$_ } | Export-Csv -LiteralPath $csvOut -NoTypeInformation -Encoding UTF8

  Write-Output "Scanned $($results.Count) database(s) -> $csvOut"
  $results | ForEach-Object { [pscustomobject]$_ } | Select-Object file,tier,tables,rows,queries,forms,reports,modules,schemaFingerprint,cloneGroupSize | Format-Table -AutoSize | Out-String
} finally {
  [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($engine)
}
