$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'release-layout.ps1')
$layout = Get-FrameTunerReleaseLayout
$root = $layout.ToolRoot
$stageRoot = New-FrameTunerTempRoot -Purpose 'stage'
$buildSucceeded = $false
$locationPushed = $false

function Invoke-Checked {
  param(
    [Parameter(Mandatory = $true)][string]$FilePath,
    [Parameter(Mandatory = $true)][string[]]$Arguments
  )

  & $FilePath @Arguments
  if ($LASTEXITCODE -ne 0) {
    throw "$FilePath failed with exit code $LASTEXITCODE"
  }
}

function Resolve-StagePath {
  param([Parameter(Mandatory = $true)][string]$RelativePath)

  $candidate = [System.IO.Path]::GetFullPath(
    (Join-Path $stageRoot $RelativePath)
  )
  Assert-FrameTunerPathWithin `
    -RootPath $stageRoot `
    -PathValue $candidate `
    -Label 'stage output'
}

function Remove-StageDirectory {
  param(
    [Parameter(Mandatory = $true)][string]$DirectoryPath,
    [Parameter(Mandatory = $true)][string]$ExpectedLeaf
  )

  $full = Assert-FrameTunerPathWithin `
    -RootPath $stageRoot `
    -PathValue $DirectoryPath `
    -Label 'stage cleanup path'
  if ((Split-Path -Leaf $full) -cne $ExpectedLeaf) {
    throw "stage cleanup leaf is not exact: $full"
  }
  Assert-FrameTunerNoReparseComponents `
    -RootPath $stageRoot `
    -PathValue $full `
    -Label 'stage cleanup path'
  if (-not (Test-Path -LiteralPath $full)) {
    return
  }
  $item = Get-Item -LiteralPath $full -Force
  if (-not $item.PSIsContainer) {
    throw "stage cleanup target must be a directory: $full"
  }
  $nestedReparsePoints = @(
    Get-ChildItem -LiteralPath $full -Recurse -Force |
      Where-Object {
        ($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0
      }
  )
  if ($nestedReparsePoints.Count -ne 0) {
    throw "stage cleanup target contains a reparse point: $(
      $nestedReparsePoints[0].FullName
    )"
  }
  Remove-Item -LiteralPath $full -Recurse -Force
}

$packagerOutput = Resolve-StagePath 'FrameTuner-win32-x64'
$portableRoot = Resolve-StagePath 'FrameTuner-win-x64'
$verificationRoot = Resolve-StagePath 'verification'
$manifestPath = Resolve-StagePath 'release-manifest.json'
$workerBuildRoot = Resolve-StagePath 'worker-build'
$savedDontWriteBytecode = [Environment]::GetEnvironmentVariable(
  'PYTHONDONTWRITEBYTECODE',
  [EnvironmentVariableTarget]::Process
)

try {
  Push-Location $root
  $locationPushed = $true
  [Environment]::SetEnvironmentVariable(
    'PYTHONDONTWRITEBYTECODE',
    '1',
    [EnvironmentVariableTarget]::Process
  )

  Invoke-Checked 'npm' @('ci')
  Invoke-Checked 'npm' @('run', 'check')
  Invoke-Checked 'npm' @('test')
  Invoke-Checked 'npm' @('run', 'test:worker')
  Invoke-Checked 'npm' @('run', 'test:e2e')
  Invoke-Checked 'powershell' @(
    '-NoProfile',
    '-ExecutionPolicy',
    'Bypass',
    '-File',
    'scripts/build-worker.ps1',
    '-BuildRoot',
    $workerBuildRoot
  )

  Invoke-Checked 'npx' @(
    '--no-install',
    'electron-packager',
    '.',
    'FrameTuner',
    '--platform=win32',
    '--arch=x64',
    "--out=$stageRoot",
    '--overwrite',
    '--prune=true',
    '--asar',
    '--ignore=^/dist[^/]*($|/)',
    '--ignore=^/build($|/)',
    '--ignore=^/worker($|/)',
    '--ignore=(^|/)(test|tests|__tests__|spec|specs)($|/)',
    '--ignore=(^|/)(test|spec)\.[^/]+$',
    '--ignore=(^|/)[^/]*\.(test|spec)[^/]*$',
    '--ignore=^/\.git($|/)'
  )

  Assert-FrameTunerNoReparseComponents `
    -RootPath $stageRoot `
    -PathValue $packagerOutput `
    -Label 'packager output'
  if (-not (Test-Path -LiteralPath $packagerOutput -PathType Container)) {
    throw 'electron-packager did not produce FrameTuner-win32-x64'
  }
  if (Test-Path -LiteralPath $portableRoot) {
    throw 'portable rename target already exists'
  }
  [System.IO.Directory]::Move($packagerOutput, $portableRoot)

  $builtWorker = Join-Path $workerBuildRoot 'dist\FrameTunerWorker.exe'
  if (-not (Test-Path -LiteralPath $builtWorker -PathType Leaf)) {
    throw 'built worker executable is missing'
  }
  $portableWorkerDirectory = Join-Path $portableRoot 'worker'
  if (Test-Path -LiteralPath $portableWorkerDirectory) {
    throw 'portable worker directory unexpectedly exists before copy'
  }
  [void][System.IO.Directory]::CreateDirectory($portableWorkerDirectory)
  $portableWorker = Join-Path $portableWorkerDirectory 'FrameTunerWorker.exe'
  Copy-Item -LiteralPath $builtWorker -Destination $portableWorker
  if (Test-Path -LiteralPath (Join-Path $portableRoot 'FrameTunerWorker.exe')) {
    throw 'worker executable must only exist in the portable worker directory'
  }
  Remove-StageDirectory `
    -DirectoryPath $workerBuildRoot `
    -ExpectedLeaf 'worker-build'

  $portableExe = Join-Path $portableRoot 'FrameTuner.exe'
  if (-not (Test-Path -LiteralPath $portableExe -PathType Leaf)) {
    throw 'portable FrameTuner.exe is missing'
  }
  Invoke-Checked 'node' @('scripts/set-fuses.mjs', $portableExe)
  Invoke-Checked 'powershell' @(
    '-NoProfile',
    '-ExecutionPolicy',
    'Bypass',
    '-File',
    'scripts/verify-portable.ps1',
    '-PackageRoot',
    $portableRoot,
    '-EvidenceRoot',
    $verificationRoot,
    '-StagedCandidate'
  )

  $portableFiles = @(
    Get-ChildItem -LiteralPath $portableRoot -Recurse -File -Force
  )
  $portableBytes = [long](
    ($portableFiles | Measure-Object -Property Length -Sum).Sum
  )
  $manifest = [ordered]@{
    format = 'HeroDefenseFrameTunerPortableRelease'
    version = 1
    created_at = [DateTime]::UtcNow.ToString('o')
    package_root = $portableRoot
    file_count = $portableFiles.Count
    total_bytes = $portableBytes
    exe_sha256 = (
      Get-FileHash -LiteralPath $portableExe -Algorithm SHA256
    ).Hash
    asar_sha256 = (
      Get-FileHash `
        -LiteralPath (Join-Path $portableRoot 'resources\app.asar') `
        -Algorithm SHA256
    ).Hash
    worker_sha256 = (
      Get-FileHash -LiteralPath $portableWorker -Algorithm SHA256
    ).Hash
    verification = Join-Path $verificationRoot 'normal-start.json'
  }
  [System.IO.File]::WriteAllText(
    $manifestPath,
    ($manifest | ConvertTo-Json -Depth 4) + [Environment]::NewLine,
    [System.Text.UTF8Encoding]::new($false)
  )
  Write-Host "STAGED_PACKAGE_ROOT=$portableRoot"
  Write-Host "STAGED_RELEASE_MANIFEST=$manifestPath"
  Write-Host "STAGED_FILE_COUNT=$($manifest.file_count)"
  Write-Host "STAGED_TOTAL_BYTES=$($manifest.total_bytes)"
  Write-Host "STAGED_EXE_SHA256=$($manifest.exe_sha256)"
  Write-Host "STAGED_ASAR_SHA256=$($manifest.asar_sha256)"
  Write-Host "STAGED_WORKER_SHA256=$($manifest.worker_sha256)"
  $buildSucceeded = $true
} finally {
  [Environment]::SetEnvironmentVariable(
    'PYTHONDONTWRITEBYTECODE',
    $savedDontWriteBytecode,
    [EnvironmentVariableTarget]::Process
  )
  if ($locationPushed) {
    Pop-Location
  }
  if (-not $buildSucceeded -and (Test-Path -LiteralPath $stageRoot)) {
    Remove-FrameTunerOwnedTempRoot -PathValue $stageRoot
  }
}
