param(
  [Parameter(Mandatory = $true)][string]$PackageRoot
)

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'release-layout.ps1')
$layout = Get-FrameTunerReleaseLayout
$artToolRoot = $layout.ArtToolRoot
$destinationRoot = $layout.CanonicalRoot
$packageRoot = [System.IO.Path]::GetFullPath($PackageRoot)
$stageRoot = [System.IO.Path]::GetFullPath((Split-Path -Parent $packageRoot))
$verifier = Join-Path $PSScriptRoot 'verify-portable.ps1'

function Assert-DirectoryUnlocked {
  param(
    [Parameter(Mandatory = $true)][string]$DirectoryPath
  )

  if (-not (Test-Path -LiteralPath $DirectoryPath -PathType Container)) {
    throw "existing canonical package is missing: $DirectoryPath"
  }
  $directory = Get-Item -LiteralPath $DirectoryPath -Force
  if (($directory.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
    throw "publish target must not be a reparse point: $DirectoryPath"
  }
  foreach ($item in @(
    Get-ChildItem -LiteralPath $DirectoryPath -Recurse -Force
  )) {
    if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
      throw "publish target must not contain a reparse point: $($item.FullName)"
    }
    if ($item.PSIsContainer) {
      continue
    }
    try {
      $stream = [System.IO.File]::Open(
        $item.FullName,
        [System.IO.FileMode]::Open,
        [System.IO.FileAccess]::Read,
        [System.IO.FileShare]::None
      )
      $stream.Dispose()
    } catch {
      throw "publish target is locked; no files were changed: $($item.FullName)"
    }
  }
}

function Invoke-PortableVerification {
  param(
    [Parameter(Mandatory = $true)][string]$RootPath,
    [Parameter(Mandatory = $true)][string]$EvidencePath,
    [switch]$StagedCandidate
  )

  $verificationArguments = @(
    '-NoProfile',
    '-ExecutionPolicy',
    'Bypass',
    '-File',
    $verifier,
    '-PackageRoot',
    $RootPath,
    '-EvidenceRoot',
    $EvidencePath
  )
  if ($StagedCandidate) {
    $verificationArguments += '-StagedCandidate'
  }
  & powershell @verificationArguments
  if ($LASTEXITCODE -ne 0) {
    throw "portable verification failed for $RootPath"
  }
}

function Copy-DirectoryContents {
  param(
    [Parameter(Mandatory = $true)][string]$SourcePath,
    [Parameter(Mandatory = $true)][string]$DestinationPath
  )

  if (Test-Path -LiteralPath $DestinationPath) {
    throw "copy destination already exists: $DestinationPath"
  }
  [void][System.IO.Directory]::CreateDirectory($DestinationPath)
  foreach ($item in @(Get-ChildItem -LiteralPath $SourcePath -Force)) {
    Copy-Item `
      -LiteralPath $item.FullName `
      -Destination $DestinationPath `
      -Recurse `
      -Force
  }
}

function Get-PackageEvidence {
  param([Parameter(Mandatory = $true)][string]$RootPath)

  $exePath = Join-Path $RootPath 'FrameTuner.exe'
  $asarPath = Join-Path $RootPath 'resources\app.asar'
  $workerPath = Join-Path $RootPath 'worker\FrameTunerWorker.exe'
  foreach ($requiredPath in @($exePath, $asarPath, $workerPath)) {
    if (-not (Test-Path -LiteralPath $requiredPath -PathType Leaf)) {
      throw "package evidence file is missing: $requiredPath"
    }
  }
  $files = @(Get-ChildItem -LiteralPath $RootPath -Recurse -File -Force)
  [pscustomobject]@{
    FileCount = $files.Count
    TotalBytes = [long](($files | Measure-Object Length -Sum).Sum)
    ExeSha256 = (Get-FileHash -LiteralPath $exePath -Algorithm SHA256).Hash
    AsarSha256 = (Get-FileHash -LiteralPath $asarPath -Algorithm SHA256).Hash
    WorkerSha256 = (
      Get-FileHash -LiteralPath $workerPath -Algorithm SHA256
    ).Hash
  }
}

function Assert-PackageMatchesManifest {
  param(
    [Parameter(Mandatory = $true)][string]$RootPath,
    [Parameter(Mandatory = $true)]$Manifest
  )

  $evidence = Get-PackageEvidence -RootPath $RootPath
  if ($evidence.FileCount -ne [int]$Manifest.file_count) {
    throw "candidate manifest file count mismatch for $RootPath"
  }
  if ($evidence.TotalBytes -ne [long]$Manifest.total_bytes) {
    throw "candidate manifest byte count mismatch for $RootPath"
  }
  $hashChecks = @(
    [pscustomobject]@{
      Actual = $evidence.ExeSha256
      Expected = [string]$Manifest.exe_sha256
      Label = 'EXE'
    }
    [pscustomobject]@{
      Actual = $evidence.AsarSha256
      Expected = [string]$Manifest.asar_sha256
      Label = 'ASAR'
    }
    [pscustomobject]@{
      Actual = $evidence.WorkerSha256
      Expected = [string]$Manifest.worker_sha256
      Label = 'Worker'
    }
  )
  foreach ($check in $hashChecks) {
    if (-not ([string]$check.Actual).Equals(
      [string]$check.Expected,
      [System.StringComparison]::OrdinalIgnoreCase
    )) {
      throw "candidate manifest $($check.Label) hash mismatch for $RootPath"
    }
  }
}

function Assert-CandidateManifest {
  param(
    [Parameter(Mandatory = $true)][string]$StagePath,
    [Parameter(Mandatory = $true)][string]$CandidatePath
  )

  $manifestPath = [System.IO.Path]::GetFullPath(
    (Join-Path $StagePath 'release-manifest.json')
  )
  $verificationPath = [System.IO.Path]::GetFullPath(
    (Join-Path $StagePath 'verification\normal-start.json')
  )
  if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
    throw "candidate manifest is missing: $manifestPath"
  }
  if (-not (Test-Path -LiteralPath $verificationPath -PathType Leaf)) {
    throw "candidate verification evidence is missing: $verificationPath"
  }
  $topLevel = @(Get-ChildItem -LiteralPath $StagePath -Force)
  $expectedNames = @(
    'FrameTuner-win-x64',
    'verification',
    'release-manifest.json'
  )
  if ($topLevel.Count -ne $expectedNames.Count) {
    throw "candidate stage has unexpected top-level entries: $StagePath"
  }
  foreach ($expectedName in $expectedNames) {
    if (-not @($topLevel | Where-Object { $_.Name -ceq $expectedName }).Count) {
      throw "candidate stage entry is missing: $expectedName"
    }
  }
  $manifest = (
    Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8
  ) | ConvertFrom-Json
  if ($manifest.format -cne 'HeroDefenseFrameTunerPortableRelease' -or
    [int]$manifest.version -ne 1) {
    throw "candidate manifest format/version is invalid: $manifestPath"
  }
  $manifestPackageRoot = [System.IO.Path]::GetFullPath(
    [string]$manifest.package_root
  )
  if (-not $manifestPackageRoot.Equals(
    $CandidatePath,
    [System.StringComparison]::OrdinalIgnoreCase
  )) {
    throw "candidate manifest package root mismatch: $manifestPackageRoot"
  }
  $manifestVerification = [System.IO.Path]::GetFullPath(
    [string]$manifest.verification
  )
  if (-not $manifestVerification.Equals(
    $verificationPath,
    [System.StringComparison]::OrdinalIgnoreCase
  )) {
    throw "candidate manifest verification path mismatch: $manifestVerification"
  }
  Assert-PackageMatchesManifest `
    -RootPath $CandidatePath `
    -Manifest $manifest
  $manifest
}

function Remove-PublishSwapDirectory {
  param(
    [Parameter(Mandatory = $true)][string]$DirectoryPath,
    [Parameter(Mandatory = $true)]
    [ValidateSet('incoming', 'backup', 'failed')][string]$Kind
  )

  $full = Assert-FrameTunerSwapPath `
    -PathValue $DirectoryPath `
    -Kind $Kind
  if (-not (Test-Path -LiteralPath $full)) {
    return
  }
  $item = Get-Item -LiteralPath $full -Force
  if (-not $item.PSIsContainer) {
    throw "publish swap target must be a directory: $full"
  }
  if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
    throw "publish swap target must not be a reparse point: $full"
  }
  $nestedReparsePoints = @(
    Get-ChildItem -LiteralPath $full -Recurse -Force |
      Where-Object {
        ($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0
      }
  )
  if ($nestedReparsePoints.Count -ne 0) {
    throw "publish swap target contains a reparse point: $(
      $nestedReparsePoints[0].FullName
    )"
  }
  Remove-Item -LiteralPath $full -Recurse -Force
}

$stageRoot = Assert-FrameTunerPathWithin `
  -RootPath $layout.TempBase `
  -PathValue $stageRoot `
  -Label 'candidate stage root'
if ((Split-Path -Leaf $stageRoot) -notmatch
  '^stage-\d{8}-\d{6}-[0-9a-f]{8}$') {
  throw "candidate stage root is not tool-owned: $stageRoot"
}
if ((Split-Path -Leaf $packageRoot) -cne 'FrameTuner-win-x64') {
  throw "candidate package must be named FrameTuner-win-x64: $packageRoot"
}
if (-not (Test-Path -LiteralPath $packageRoot -PathType Container)) {
  throw "candidate package does not exist: $packageRoot"
}
if (-not (Test-Path -LiteralPath $destinationRoot -PathType Container)) {
  throw "existing canonical package is required: $destinationRoot"
}
Assert-FrameTunerNoReparseComponents `
  -RootPath $layout.TempBase `
  -PathValue $packageRoot `
  -Label 'candidate package'
$stageReparsePoints = @(
  Get-ChildItem -LiteralPath $stageRoot -Recurse -Force |
    Where-Object {
      ($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0
    }
)
if ($stageReparsePoints.Count -ne 0) {
  throw "candidate stage contains a reparse point: $(
    $stageReparsePoints[0].FullName
  )"
}

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$nonce = [guid]::NewGuid().ToString('N').Substring(0, 8)
$incomingRoot = Assert-FrameTunerSwapPath `
  -PathValue (Join-Path $artToolRoot ".FrameTuner.incoming-$stamp-$nonce") `
  -Kind 'incoming'
$backupRoot = Assert-FrameTunerSwapPath `
  -PathValue (Join-Path $artToolRoot ".FrameTuner.backup-$stamp-$nonce") `
  -Kind 'backup'
$failedRoot = Assert-FrameTunerSwapPath `
  -PathValue (Join-Path $artToolRoot ".FrameTuner.failed-$stamp-$nonce") `
  -Kind 'failed'
foreach ($swapPath in @($incomingRoot, $backupRoot, $failedRoot)) {
  if (Test-Path -LiteralPath $swapPath) {
    throw "publish swap path already exists: $swapPath"
  }
}
$publishTempRoot = New-FrameTunerTempRoot -Purpose 'publish'
$destinationMoved = $false
$incomingMoved = $false
$publishCommitted = $false

try {
  $candidateManifest = Assert-CandidateManifest `
    -StagePath $stageRoot `
    -CandidatePath $packageRoot
  Invoke-PortableVerification `
    -RootPath $packageRoot `
    -EvidencePath (Join-Path $publishTempRoot 'candidate') `
    -StagedCandidate
  Invoke-PortableVerification `
    -RootPath $destinationRoot `
    -EvidencePath (Join-Path $publishTempRoot 'preexisting-canonical')

  Assert-DirectoryUnlocked -DirectoryPath $destinationRoot
  Copy-DirectoryContents `
    -SourcePath $packageRoot `
    -DestinationPath $incomingRoot
  Assert-PackageMatchesManifest `
    -RootPath $incomingRoot `
    -Manifest $candidateManifest
  Invoke-PortableVerification `
    -RootPath $incomingRoot `
    -EvidencePath (Join-Path $publishTempRoot 'incoming')

  Assert-DirectoryUnlocked -DirectoryPath $destinationRoot
  [System.IO.Directory]::Move($destinationRoot, $backupRoot)
  $destinationMoved = $true
  [System.IO.Directory]::Move($incomingRoot, $destinationRoot)
  $incomingMoved = $true

  Assert-PackageMatchesManifest `
    -RootPath $destinationRoot `
    -Manifest $candidateManifest
  Invoke-PortableVerification `
    -RootPath $destinationRoot `
    -EvidencePath (Join-Path $publishTempRoot 'canonical')
  $publishCommitted = $true

  Remove-PublishSwapDirectory `
    -DirectoryPath $backupRoot `
    -Kind 'backup'
  Remove-FrameTunerOwnedTempRoot -PathValue $stageRoot
  Remove-FrameTunerOwnedTempRoot -PathValue $publishTempRoot
  Write-Host "PUBLISHED_PACKAGE_ROOT=$destinationRoot"
  Write-Host 'PUBLISHED_BACKUP_ROOT='
} catch {
  $originalError = $_
  if ($publishCommitted) {
    throw "new canonical passed verification but zero-history cleanup failed; backup=$backupRoot stage=$stageRoot evidence=$publishTempRoot; $(
      $originalError.Exception.Message
    )"
  }

  $recoveryProven = -not $destinationMoved
  try {
    if ($incomingMoved -and (Test-Path -LiteralPath $destinationRoot)) {
      [System.IO.Directory]::Move($destinationRoot, $failedRoot)
    }

    if ($destinationMoved) {
      if (-not (Test-Path -LiteralPath $backupRoot -PathType Container)) {
        throw "rollback backup is missing: $backupRoot"
      }
      if (Test-Path -LiteralPath $destinationRoot) {
        throw "rollback destination is occupied: $destinationRoot"
      }
      [System.IO.Directory]::Move($backupRoot, $destinationRoot)
      Invoke-PortableVerification `
        -RootPath $destinationRoot `
        -EvidencePath (Join-Path $publishTempRoot 'restored')
      $recoveryProven = $true
    }
    if (-not $incomingMoved -and (Test-Path -LiteralPath $incomingRoot)) {
      Remove-PublishSwapDirectory `
        -DirectoryPath $incomingRoot `
        -Kind 'incoming'
    }
  } catch {
    $rollbackError = $_
    if (Test-Path -LiteralPath $stageRoot) {
      try {
        Remove-FrameTunerOwnedTempRoot -PathValue $stageRoot
      } catch {
      }
    }
    $remainingPaths = @(
      $destinationRoot,
      $backupRoot,
      $failedRoot,
      $publishTempRoot
    ) | Where-Object { Test-Path -LiteralPath $_ }
    throw "publish failed and rollback could not be proven; preserve recovery path(s): $(
      $remainingPaths -join ', '
    ); original=$($originalError.Exception.Message); rollback=$(
      $rollbackError.Exception.Message
    )"
  }

  if ($recoveryProven) {
    try {
      if (Test-Path -LiteralPath $failedRoot) {
        Remove-PublishSwapDirectory `
          -DirectoryPath $failedRoot `
          -Kind 'failed'
      }
      Remove-FrameTunerOwnedTempRoot -PathValue $stageRoot
      Remove-FrameTunerOwnedTempRoot -PathValue $publishTempRoot
    } catch {
      throw "canonical rollback was verified but zero-history cleanup failed; stage=$stageRoot failed=$failedRoot evidence=$publishTempRoot; original=$(
        $originalError.Exception.Message
      ); cleanup=$($_.Exception.Message)"
    }
  }
  throw $originalError
}
