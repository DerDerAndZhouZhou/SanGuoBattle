param(
  [string]$PackageRoot = '',
  [string]$EvidenceRoot = '',
  [switch]$StagedCandidate
)

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'release-layout.ps1')
$layout = Get-FrameTunerReleaseLayout
$productRoot = [System.IO.Path]::GetFullPath(
  (Split-Path -Parent $layout.ArtToolRoot)
)
$packageRoot = if ([string]::IsNullOrWhiteSpace($PackageRoot)) {
  $layout.CanonicalRoot
} else {
  [System.IO.Path]::GetFullPath($PackageRoot)
}
if ($StagedCandidate) {
  $stageRoot = [System.IO.Path]::GetFullPath((Split-Path -Parent $packageRoot))
  $stageRoot = Assert-FrameTunerPathWithin `
    -RootPath $layout.TempBase `
    -PathValue $stageRoot `
    -Label 'staged candidate root'
  if ((Split-Path -Leaf $stageRoot) -notmatch '^stage-\d{8}-\d{6}-[0-9a-f]{8}$') {
    throw "staged candidate root leaf is invalid: $stageRoot"
  }
  if ((Split-Path -Leaf $packageRoot) -cne 'FrameTuner-win-x64') {
    throw "staged candidate package leaf is invalid: $packageRoot"
  }
  Assert-FrameTunerNoReparseComponents `
    -RootPath $layout.TempBase `
    -PathValue $packageRoot `
    -Label 'staged candidate package'
}
$ownedEvidenceRoot = $null
$evidenceRoot = if ([string]::IsNullOrWhiteSpace($EvidenceRoot)) {
  $ownedEvidenceRoot = New-FrameTunerTempRoot -Purpose 'verify'
  $ownedEvidenceRoot
} else {
  [System.IO.Path]::GetFullPath($EvidenceRoot)
}
$exe = Join-Path $packageRoot 'FrameTuner.exe'
$worker = Join-Path $packageRoot 'worker\FrameTunerWorker.exe'
$appAsar = Join-Path $packageRoot 'resources\app.asar'
$normalStartProbe = Join-Path $PSScriptRoot 'verify-normal-start.mjs'
$normalStartScreenshot = Join-Path $evidenceRoot 'normal-start.png'
$normalStartResult = Join-Path $evidenceRoot 'normal-start.json'
$smokeStdout = Join-Path $evidenceRoot 'smoke-stdout.txt'
$smokeStderr = Join-Path $evidenceRoot 'smoke-stderr.txt'

try {
if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) {
  throw "FrameTuner.exe missing: $exe"
}
if (-not (Test-Path -LiteralPath $worker -PathType Leaf)) {
  throw "FrameTunerWorker.exe missing: $worker"
}
if (-not (Test-Path -LiteralPath $appAsar -PathType Leaf)) {
  throw "app.asar missing: $appAsar"
}
if (-not (Test-Path -LiteralPath $normalStartProbe -PathType Leaf)) {
  throw "normal startup probe missing: $normalStartProbe"
}

$requiredRuntimeFiles = @(
  'chrome_100_percent.pak',
  'chrome_200_percent.pak',
  'resources.pak',
  'icudtl.dat',
  'locales\en-US.pak',
  'locales\zh-CN.pak'
)
foreach ($relativePath in $requiredRuntimeFiles) {
  $requiredPath = Join-Path $packageRoot $relativePath
  if (-not (Test-Path -LiteralPath $requiredPath -PathType Leaf)) {
    throw "portable Electron runtime file missing: $requiredPath"
  }
}
$localeFiles = @(Get-ChildItem -LiteralPath (Join-Path $packageRoot 'locales') -File)
if ($localeFiles.Count -lt 2) {
  throw 'portable package must contain Electron locale resources'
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
$evidenceFull = [System.IO.Path]::GetFullPath($evidenceRoot)
if ($evidenceFull.Equals($packageRoot, [System.StringComparison]::OrdinalIgnoreCase) -or
  $evidenceFull.StartsWith($packagePrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
  throw 'portable verification evidence must be stored outside the package'
}
[void][System.IO.Directory]::CreateDirectory($evidenceFull)
foreach ($oldSmokeLog in @($smokeStdout, $smokeStderr)) {
  if (Test-Path -LiteralPath $oldSmokeLog) {
    Remove-Item -LiteralPath $oldSmokeLog -Force
  }
}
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
      ($_ -match '^(worker|build|dist[^/]*|\.git)(/|$)') -or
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

function Get-FreeLoopbackPort {
  $listener = [System.Net.Sockets.TcpListener]::new(
    [System.Net.IPAddress]::Loopback,
    0
  )
  try {
    $listener.Start()
    ([System.Net.IPEndPoint]$listener.LocalEndpoint).Port
  } finally {
    $listener.Stop()
  }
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
          $_.Name -like 'FrameTunerVerify-*' -or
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
  'FRAME_TUNER_TEST_MODE',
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
$normalProfilePath = Join-Path $tempRoot (
  "FrameTunerVerify-" + [guid]::NewGuid().ToString('N')
)
$nodeCommand = (Get-Command node -ErrorAction Stop).Source
$smokeProcess = $null
$normalProcess = $null
$uiProcess = $null
$normalOwnedIds = @()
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
    'FRAME_TUNER_TEST_MODE',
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
    -ArgumentList @(
      '--smoke-test',
      $resultPath,
      '--smoke-product-root',
      $productRoot
    ) `
    -WindowStyle Hidden `
    -RedirectStandardOutput $smokeStdout `
    -RedirectStandardError $smokeStderr `
    -PassThru
  [void]$smokeProcess.Handle
  if (-not $smokeProcess.WaitForExit($smokeTimeoutMilliseconds)) {
    Stop-ProcessTree $smokeProcess.Id
    throw "portable smoke timed out after $smokeTimeoutMilliseconds ms"
  }
  $smokeProcess.WaitForExit()
  $smokeProcess.Refresh()
  $smokeExitCode = $smokeProcess.ExitCode
  if ($smokeExitCode -ne 0) {
    $smokeOutput = @(
      if (Test-Path -LiteralPath $smokeStdout -PathType Leaf) {
        Get-Content -LiteralPath $smokeStdout -Raw -Encoding UTF8
      }
      if (Test-Path -LiteralPath $smokeStderr -PathType Leaf) {
        Get-Content -LiteralPath $smokeStderr -Raw -Encoding UTF8
      }
    ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    $smokeDetail = if ($smokeOutput.Count -eq 0) {
      '<no smoke output>'
    } else {
      ($smokeOutput -join [Environment]::NewLine).Trim()
    }
    throw "portable smoke exit ${smokeExitCode}: $smokeDetail"
  }
  if (-not (Test-Path -LiteralPath $resultPath -PathType Leaf)) {
    throw 'portable smoke did not write its result'
  }
  $resultText = Get-Content -LiteralPath $resultPath -Raw -Encoding UTF8
  $expectedResult = '{"ok":true,"worker":true,"project_roundtrip":true,"renderer_import_clicks":true,"renderer_cancel":true,"renderer_playback":true,"renderer_frame_click":true,"renderer_frame_drag":true}'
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
  if ($payload.renderer_playback -ne $true) {
    throw 'portable renderer playback smoke failed'
  }
  if ($payload.renderer_frame_click -ne $true) {
    throw 'portable renderer frame click smoke failed'
  }
  if ($payload.renderer_frame_drag -ne $true) {
    throw 'portable renderer frame drag smoke failed'
  }
  foreach ($smokeLog in @($smokeStdout, $smokeStderr)) {
    if (Test-Path -LiteralPath $smokeLog) {
      Remove-Item -LiteralPath $smokeLog -Force
    }
  }

  $normalPort = Get-FreeLoopbackPort
  $normalEndpoint = "http://127.0.0.1:$normalPort"
  $normalArguments = @(
    "--remote-debugging-address=127.0.0.1",
    "--remote-debugging-port=$normalPort",
    "--user-data-dir=$normalProfilePath"
  )
  if ($StagedCandidate) {
    $normalArguments += @('--product-root', $productRoot)
    [Environment]::SetEnvironmentVariable(
      'FRAME_TUNER_TEST_MODE',
      '1',
      [EnvironmentVariableTarget]::Process
    )
  }
  try {
    $normalProcess = Start-Process -FilePath $exe `
      -ArgumentList $normalArguments `
      -WindowStyle Hidden `
      -PassThru
  } finally {
    if ($StagedCandidate) {
      [Environment]::SetEnvironmentVariable(
        'FRAME_TUNER_TEST_MODE',
        $null,
        [EnvironmentVariableTarget]::Process
      )
    }
  }
  $normalDeadline = [DateTime]::UtcNow.AddSeconds(20)
  $debugReady = $false
  while ([DateTime]::UtcNow -lt $normalDeadline) {
    $normalProcess.Refresh()
    if ($normalProcess.HasExited) {
      throw "portable normal startup exited before renderer inspection: $(
        $normalProcess.ExitCode
      )"
    }
    try {
      $version = Invoke-RestMethod `
        -Uri "$normalEndpoint/json/version" `
        -TimeoutSec 1 `
        -ErrorAction Stop
      if ($version.webSocketDebuggerUrl) {
        $debugReady = $true
        break
      }
    } catch {
      Start-Sleep -Milliseconds 100
    }
  }
  if (-not $debugReady) {
    throw 'portable normal startup did not expose its loopback inspection endpoint'
  }

  New-Item -ItemType Directory -Path $evidenceRoot -Force | Out-Null
  foreach ($oldEvidence in @($normalStartScreenshot, $normalStartResult)) {
    if (Test-Path -LiteralPath $oldEvidence) {
      Remove-Item -LiteralPath $oldEvidence -Force
    }
  }
  $probeErrorActionPreference = $ErrorActionPreference
  try {
    $ErrorActionPreference = 'Continue'
    $probeOutput = @(
      & $nodeCommand $normalStartProbe `
        '--endpoint' $normalEndpoint `
        '--screenshot' $normalStartScreenshot 2>&1
    )
    $probeExitCode = $LASTEXITCODE
  } finally {
    $ErrorActionPreference = $probeErrorActionPreference
  }
  if ($probeExitCode -ne 0) {
    throw "portable normal startup probe failed: $($probeOutput -join [Environment]::NewLine)"
  }
  $probeJson = @(
    $probeOutput |
      ForEach-Object { [string]$_ } |
      Where-Object { $_.TrimStart().StartsWith('{') }
  ) | Select-Object -Last 1
  if (-not $probeJson) {
    throw 'portable normal startup probe did not return JSON'
  }
  $normalPayload = $probeJson | ConvertFrom-Json
  if ($normalPayload.ok -ne $true) {
    throw 'portable normal startup probe reported failure'
  }
  [System.IO.File]::WriteAllText(
    $normalStartResult,
    $probeJson + [Environment]::NewLine,
    [System.Text.UTF8Encoding]::new($false)
  )
  $normalOwnedIds = @(Get-ProcessTreeIds $normalProcess.Id)
  Stop-ProcessTree $normalProcess.Id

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
  if ($normalProcess) {
    Stop-ProcessTree $normalProcess.Id
  }
  if ($smokeProcess -and -not $smokeProcess.HasExited) {
    Stop-ProcessTree $smokeProcess.Id
  }
  if (Test-Path -LiteralPath $resultPath) {
    Remove-Item -LiteralPath $resultPath -Force
  }
  if (Test-Path -LiteralPath $normalProfilePath) {
    $profileFull = [System.IO.Path]::GetFullPath($normalProfilePath)
    $tempPrefix = $tempRoot.TrimEnd(
      [System.IO.Path]::DirectorySeparatorChar,
      [System.IO.Path]::AltDirectorySeparatorChar
    ) + [System.IO.Path]::DirectorySeparatorChar
    if (-not $profileFull.StartsWith(
      $tempPrefix,
      [System.StringComparison]::OrdinalIgnoreCase
    )) {
      throw "normal startup profile escaped temp root: $profileFull"
    }
    Remove-Item -LiteralPath $profileFull -Recurse -Force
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
  if ($normalProcess) { $normalProcess.Id }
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

Write-Host "Normal startup evidence: $normalStartResult"
Write-Host 'Portable verification passed: complete Electron runtime, renderer DOM, no system Node/Python dependency, no source/cache files, no TCP listener, no residual process.'
} finally {
  if ($ownedEvidenceRoot -and (Test-Path -LiteralPath $ownedEvidenceRoot)) {
    Remove-FrameTunerOwnedTempRoot -PathValue $ownedEvidenceRoot
  }
}
