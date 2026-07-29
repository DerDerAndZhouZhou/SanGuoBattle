$ErrorActionPreference = 'Stop'

$packageRoot = [System.IO.Path]::GetFullPath(
  (Join-Path $PSScriptRoot '..\dist\FrameTuner-win-x64')
)
$exe = Join-Path $packageRoot 'FrameTuner.exe'
$worker = Join-Path $packageRoot 'worker\FrameTunerWorker.exe'
$appAsar = Join-Path $packageRoot 'resources\app.asar'

if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) {
  throw 'FrameTuner.exe missing: dist/FrameTuner-win-x64/FrameTuner.exe'
}
if (-not (Test-Path -LiteralPath $worker -PathType Leaf)) {
  throw 'FrameTunerWorker.exe missing: dist/FrameTuner-win-x64/worker/FrameTunerWorker.exe'
}
if (-not (Test-Path -LiteralPath $appAsar -PathType Leaf)) {
  throw 'app.asar missing: dist/FrameTuner-win-x64/resources/app.asar'
}

function Get-AsarEntries {
  param(
    [Parameter(Mandatory = $true)][string]$AsarPath
  )
  $stream = [System.IO.File]::OpenRead($AsarPath)
  try {
    $prefix = New-Object byte[] 16
    if ($stream.Read($prefix, 0, $prefix.Length) -ne $prefix.Length) {
      throw 'app.asar header is truncated'
    }
    $headerLength = [BitConverter]::ToUInt32($prefix, 12)
    if ($headerLength -le 0 -or $headerLength -gt (16 * 1024 * 1024)) {
      throw 'app.asar header length is invalid'
    }
    $headerBytes = New-Object byte[] $headerLength
    $offset = 0
    while ($offset -lt $headerBytes.Length) {
      $read = $stream.Read($headerBytes, $offset, $headerBytes.Length - $offset)
      if ($read -le 0) {
        throw 'app.asar header is truncated'
      }
      $offset += $read
    }
    $headerText = [Text.Encoding]::UTF8.GetString($headerBytes).TrimEnd([char]0)
    $header = $headerText | ConvertFrom-Json
    if (-not $header.files) {
      throw 'app.asar header has no files table'
    }

    $entries = New-Object 'System.Collections.Generic.List[string]'
    $queue = New-Object 'System.Collections.Queue'
    $queue.Enqueue([pscustomobject]@{ Node = $header; Prefix = '' })
    while ($queue.Count -gt 0) {
      $current = $queue.Dequeue()
      foreach ($property in $current.Node.files.PSObject.Properties) {
        $entryPath = if ($current.Prefix) {
          "$($current.Prefix)/$($property.Name)"
        } else {
          $property.Name
        }
        $entries.Add($entryPath)
        if ($property.Value.files) {
          $queue.Enqueue([pscustomobject]@{
            Node = $property.Value
            Prefix = $entryPath
          })
        }
      }
    }
    @($entries)
  } finally {
    $stream.Dispose()
  }
}

function Test-IsTestArtifactEntry {
  param(
    [Parameter(Mandatory = $true)][string]$EntryPath
  )
  $normalized = $EntryPath.Replace(
    [System.IO.Path]::DirectorySeparatorChar,
    [System.IO.Path]::AltDirectorySeparatorChar
  )
  ($normalized -match '(^|/)(test|tests|__tests__|spec|specs)(/|$)') -or
    ($normalized -match '(^|/)(test|spec)\.[^/]+$') -or
    ($normalized -match '(^|/)[^/]*\.(test|spec)[^/]*$')
}

$packagePrefix = $packageRoot.TrimEnd(
  [System.IO.Path]::DirectorySeparatorChar,
  [System.IO.Path]::AltDirectorySeparatorChar
) + [System.IO.Path]::DirectorySeparatorChar
$forbiddenPackageEntries = @(
  Get-ChildItem -LiteralPath $packageRoot -Recurse -Force |
    Where-Object {
      $relativePath = $_.FullName.Substring($packagePrefix.Length)
      (Test-IsTestArtifactEntry $relativePath) -or
        ($_.PSIsContainer -and
          $_.Name -match '^(__pycache__|build|dist|\.git)$') -or
        ((-not $_.PSIsContainer) -and
          $_.Extension -match '^\.(py|pyc|pdb|log)$')
    }
)
if ($forbiddenPackageEntries.Count -ne 0) {
  throw "portable package contains forbidden source/cache/test entry: $(
    $forbiddenPackageEntries[0].FullName
  )"
}

$asarEntries = @(Get-AsarEntries $appAsar)
$forbiddenAsarEntries = @(
  $asarEntries |
    Where-Object {
      (Test-IsTestArtifactEntry $_) -or
      ($_ -match '(^|/)(__pycache__)(/|$)') -or
      ($_ -match '^(worker|build|dist|\.git)(/|$)') -or
      ($_ -match '\.(py|pyc|pdb|log)$')
    }
)
if ($forbiddenAsarEntries.Count -ne 0) {
  throw "app.asar contains forbidden source/cache entry: $($forbiddenAsarEntries[0])"
}

$workerFiles = @(Get-ChildItem -LiteralPath (Split-Path -Parent $worker) -Recurse -Force -File)
if (($workerFiles.Count -ne 1) -or
  (-not $workerFiles[0].FullName.Equals(
    $worker,
    [System.StringComparison]::OrdinalIgnoreCase
  ))) {
  throw 'portable worker directory must contain only FrameTunerWorker.exe'
}

function Get-ProcessTreeIds {
  param(
    [Parameter(Mandatory = $true)][int]$RootProcessId
  )
  $ids = New-Object 'System.Collections.Generic.HashSet[int]'
  [void]$ids.Add($RootProcessId)
  do {
    $added = $false
    foreach ($candidate in @(Get-CimInstance -ClassName Win32_Process -ErrorAction Stop)) {
      $candidateId = [int]$candidate.ProcessId
      $parentId = [int]$candidate.ParentProcessId
      if ($ids.Contains($parentId) -and $ids.Add($candidateId)) {
        $added = $true
      }
    }
  } while ($added)
  @($ids)
}

function Stop-ProcessTree {
  param(
    [Parameter(Mandatory = $true)][int]$RootProcessId
  )
  $ids = @(Get-ProcessTreeIds $RootProcessId)
  foreach ($childId in @($ids | Where-Object { $_ -ne $RootProcessId })) {
    Stop-Process -Id $childId -Force -ErrorAction SilentlyContinue
  }
  Stop-Process -Id $RootProcessId -Force -ErrorAction SilentlyContinue
}

function Test-ProcessIsOwned {
  param(
    [Parameter(Mandatory = $true)][int]$ProcessId,
    [Parameter(Mandatory = $true)][int[]]$RootProcessIds,
    [Parameter(Mandatory = $true)][hashtable]$ProcessTable
  )
  $visited = New-Object 'System.Collections.Generic.HashSet[int]'
  $current = $ProcessId
  while ($visited.Add($current)) {
    if ($RootProcessIds -contains $current) {
      return $true
    }
    if (-not $ProcessTable.ContainsKey($current)) {
      return $false
    }
    $current = [int]$ProcessTable[$current].ParentProcessId
  }
  $false
}

function Get-FrameTunerTempArtifactPaths {
  param(
    [Parameter(Mandatory = $true)][string]$TempRoot
  )
  $rootPath = [System.IO.Path]::GetFullPath($TempRoot)
  $paths = New-Object 'System.Collections.Generic.HashSet[string]' `
    -ArgumentList ([StringComparer]::OrdinalIgnoreCase)
  $candidates = @(
    Get-ChildItem -LiteralPath $rootPath -Force -ErrorAction Stop |
      Where-Object {
        $_.Name -eq 'HeroDefenseFrameTuner' -or
          $_.Name -like 'FrameTunerSmoke-*' -or
          $_.Name -like 'frame-tuner-smoke-*'
      }
  )
  foreach ($candidate in $candidates) {
    $candidatePath = [System.IO.Path]::GetFullPath($candidate.FullName)
    [void]$paths.Add($candidatePath)
    if (-not $candidate.PSIsContainer) {
      continue
    }
    foreach ($descendant in @(
      Get-ChildItem -LiteralPath $candidatePath -Recurse -Force -ErrorAction Stop
    )) {
      [void]$paths.Add([System.IO.Path]::GetFullPath($descendant.FullName))
    }
  }
  foreach ($artifactPath in $paths) {
    $artifactPath
  }
}

$trackedProcessNames = @('FrameTuner', 'FrameTunerWorker', 'electron')
$baselineProcessIds = @(
  Get-Process -Name $trackedProcessNames -ErrorAction SilentlyContinue |
    ForEach-Object { $_.Id }
)
$environmentNames = @(
  'PATH',
  'NODE_OPTIONS',
  'ELECTRON_RUN_AS_NODE',
  'PYTHONHOME',
  'PYTHONPATH'
)
$savedEnvironment = @{}
foreach ($name in $environmentNames) {
  $savedEnvironment[$name] = [Environment]::GetEnvironmentVariable(
    $name,
    [EnvironmentVariableTarget]::Process
  )
}

$tempRoot = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath())
$baselineTempArtifactPaths = @(
  Get-FrameTunerTempArtifactPaths -TempRoot $tempRoot
)
$baselineTempArtifactSet = New-Object 'System.Collections.Generic.HashSet[string]' `
  -ArgumentList ([StringComparer]::OrdinalIgnoreCase)
foreach ($artifactPath in $baselineTempArtifactPaths) {
  [void]$baselineTempArtifactSet.Add($artifactPath)
}

$resultPath = Join-Path $tempRoot (
  "frame-tuner-smoke-" + [guid]::NewGuid().ToString('N') + '.json'
)
$smokeProcess = $null
$uiProcess = $null
$uiOwnedIds = @()
$smokeTimeoutMilliseconds = 90000

try {
  $systemRoot = [Environment]::GetEnvironmentVariable(
    'SystemRoot',
    [EnvironmentVariableTarget]::Process
  )
  if (-not $systemRoot -or -not (Test-Path -LiteralPath $systemRoot -PathType Container)) {
    throw 'SystemRoot is unavailable for isolated portable verification'
  }
  [Environment]::SetEnvironmentVariable(
    'PATH',
    "$systemRoot\System32;$systemRoot",
    [EnvironmentVariableTarget]::Process
  )
  foreach ($name in @(
    'NODE_OPTIONS',
    'ELECTRON_RUN_AS_NODE',
    'PYTHONHOME',
    'PYTHONPATH'
  )) {
    [Environment]::SetEnvironmentVariable(
      $name,
      $null,
      [EnvironmentVariableTarget]::Process
    )
  }

  $smokeProcess = Start-Process -FilePath $exe `
    -ArgumentList @('--smoke-test', $resultPath) `
    -WindowStyle Hidden `
    -PassThru
  if (-not $smokeProcess.WaitForExit($smokeTimeoutMilliseconds)) {
    Stop-ProcessTree $smokeProcess.Id
    throw "portable smoke timed out after $smokeTimeoutMilliseconds ms"
  }
  if ($smokeProcess.ExitCode -ne 0) {
    throw "portable smoke exit $($smokeProcess.ExitCode)"
  }
  if (-not (Test-Path -LiteralPath $resultPath -PathType Leaf)) {
    throw 'portable smoke did not write its result'
  }
  $resultText = Get-Content -LiteralPath $resultPath -Raw -Encoding UTF8
  $expectedResult = '{"ok":true,"worker":true,"project_roundtrip":true,"renderer_import_clicks":true,"renderer_cancel":true}'
  if ($resultText -cne $expectedResult) {
    throw 'portable smoke result was not the exact expected JSON'
  }
  $payload = $resultText | ConvertFrom-Json
  if (($payload.ok -ne $true) -or
    ($payload.worker -ne $true) -or
    ($payload.project_roundtrip -ne $true)) {
    throw 'portable smoke payload failed'
  }
  if ($payload.renderer_import_clicks -ne $true) {
    throw 'portable renderer import click smoke failed'
  }
  if ($payload.renderer_cancel -ne $true) {
    throw 'portable renderer cancel smoke failed'
  }

  $uiProcess = Start-Process -FilePath $exe -WindowStyle Hidden -PassThru
  Start-Sleep -Seconds 3
  $uiProcess.Refresh()
  if ($uiProcess.HasExited) {
    throw "portable UI exited unexpectedly with code $($uiProcess.ExitCode)"
  }
  $uiOwnedIds = @(Get-ProcessTreeIds $uiProcess.Id)
  if (-not (Get-Command Get-NetTCPConnection -ErrorAction SilentlyContinue)) {
    throw 'Get-NetTCPConnection is unavailable; listening-port check cannot run'
  }
  $listeners = @(
    Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue |
      Where-Object { $uiOwnedIds -contains $_.OwningProcess }
  )
  if ($listeners.Count -ne 0) {
    throw 'FrameTuner opened a listening TCP port'
  }
} finally {
  foreach ($name in $environmentNames) {
    [Environment]::SetEnvironmentVariable(
      $name,
      $savedEnvironment[$name],
      [EnvironmentVariableTarget]::Process
    )
  }
  if ($uiProcess) {
    Stop-ProcessTree $uiProcess.Id
  }
  if ($smokeProcess -and -not $smokeProcess.HasExited) {
    Stop-ProcessTree $smokeProcess.Id
  }
  if (Test-Path -LiteralPath $resultPath) {
    Remove-Item -LiteralPath $resultPath -Force
  }
}

Start-Sleep -Milliseconds 500
$currentTempArtifactPaths = @(
  Get-FrameTunerTempArtifactPaths -TempRoot $tempRoot
)
$newTempArtifacts = @(
  $currentTempArtifactPaths |
    Where-Object { -not $baselineTempArtifactSet.Contains($_) }
)
if ($newTempArtifacts.Count -ne 0) {
  throw "portable verification left temporary artifacts: $(
    $newTempArtifacts -join ', '
  )"
}

$processRows = @(Get-CimInstance -ClassName Win32_Process -ErrorAction Stop)
$processTable = @{}
foreach ($row in $processRows) {
  $processTable[[int]$row.ProcessId] = $row
}
$launchRoots = @(
  if ($smokeProcess) { $smokeProcess.Id }
  if ($uiProcess) { $uiProcess.Id }
)
$residualProcesses = @(
  Get-Process -Name $trackedProcessNames -ErrorAction SilentlyContinue |
    Where-Object {
      ($baselineProcessIds -notcontains $_.Id) -and
      (Test-ProcessIsOwned $_.Id $launchRoots $processTable)
    }
)
if ($residualProcesses.Count -ne 0) {
  foreach ($residual in $residualProcesses) {
    Stop-Process -Id $residual.Id -Force -ErrorAction SilentlyContinue
  }
  throw "portable verification left residual processes: $(
    ($residualProcesses | ForEach-Object { "$($_.ProcessName):$($_.Id)" }) -join ', '
  )"
}

Write-Host 'Portable verification passed: no system Node/Python, no source/cache files, no TCP listener, no residual process.'
