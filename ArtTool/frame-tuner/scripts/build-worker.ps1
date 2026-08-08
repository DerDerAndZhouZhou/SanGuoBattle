param(
  [string]$BuildRoot = ''
)

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'release-layout.ps1')
$layout = Get-FrameTunerReleaseLayout

function Assert-NoReparsePathComponents {
  param(
    [Parameter(Mandatory = $true)]
    [string]$RootPath,

    [Parameter(Mandatory = $true)]
    [string]$RelativePath
  )

  $rootFull = [System.IO.Path]::GetFullPath($RootPath).TrimEnd(
    [System.IO.Path]::DirectorySeparatorChar,
    [System.IO.Path]::AltDirectorySeparatorChar
  )
  $expectedPrefix = $rootFull + [System.IO.Path]::DirectorySeparatorChar
  $targetFull = [System.IO.Path]::GetFullPath((Join-Path $rootFull $RelativePath))
  if (-not $targetFull.StartsWith($expectedPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw 'worker build path escaped frame-tuner root'
  }

  $components = @($rootFull)
  $current = $rootFull
  foreach ($segment in ($RelativePath -split '[\\/]')) {
    if ([string]::IsNullOrWhiteSpace($segment)) {
      continue
    }
    $current = [System.IO.Path]::GetFullPath((Join-Path $current $segment))
    $components += $current
  }
  if (-not $current.Equals($targetFull, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw 'worker build component walk did not end at build/worker'
  }

  foreach ($component in $components) {
    if (-not (Test-Path -LiteralPath $component)) {
      continue
    }
    $item = Get-Item -LiteralPath $component -Force
    if (-not $item.PSIsContainer) {
      throw "worker build path component must be a directory: $component"
    }
    if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
      throw "worker build path component must not be a reparse point: $component"
    }
  }
}

$root = $layout.ToolRoot
$artToolRoot = (Resolve-Path -LiteralPath (Join-Path $root '..')).Path
$hasExplicitBuildRoot = -not [string]::IsNullOrWhiteSpace($BuildRoot)
$buildRoot = if ($hasExplicitBuildRoot) {
  Assert-FrameTunerPathWithin `
    -RootPath $layout.TempBase `
    -PathValue $BuildRoot `
    -Label 'worker build root'
} else {
  [System.IO.Path]::GetFullPath((Join-Path $root 'build\worker'))
}
$expectedPrefix = $root.TrimEnd(
  [System.IO.Path]::DirectorySeparatorChar,
  [System.IO.Path]::AltDirectorySeparatorChar
) + [System.IO.Path]::DirectorySeparatorChar

if ($hasExplicitBuildRoot) {
  $stageRoot = [System.IO.Path]::GetFullPath((Split-Path -Parent $buildRoot))
  if ((Split-Path -Leaf $stageRoot) -notmatch
    '^stage-\d{8}-\d{6}-[0-9a-f]{8}$') {
    throw "worker build parent is not an owned stage: $stageRoot"
  }
  if ((Split-Path -Leaf $buildRoot) -cne 'worker-build') {
    throw "worker build root must be named worker-build: $buildRoot"
  }
  Assert-FrameTunerNoReparseComponents `
    -RootPath $layout.TempBase `
    -PathValue $buildRoot `
    -Label 'worker build root'
} else {
  if (-not $buildRoot.StartsWith(
    $expectedPrefix,
    [System.StringComparison]::OrdinalIgnoreCase
  )) {
    throw 'worker build path escaped frame-tuner root'
  }
  Assert-NoReparsePathComponents -RootPath $root -RelativePath 'build\worker'
}

if (Test-Path -LiteralPath $buildRoot) {
  $item = Get-Item -LiteralPath $buildRoot -Force
  $resolved = [System.IO.Path]::GetFullPath($item.FullName)
  if (-not $resolved.Equals($buildRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw 'worker build path did not resolve to the exact build/worker target'
  }
  if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
    throw 'worker build target must not be a reparse point'
  }
  $nestedReparsePoints = @(
    Get-ChildItem -LiteralPath $buildRoot -Recurse -Force |
      Where-Object {
        ($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0
      }
  )
  if ($nestedReparsePoints.Count -ne 0) {
    throw "worker build target contains a reparse point: $(
      $nestedReparsePoints[0].FullName
    )"
  }
  Remove-Item -LiteralPath $resolved -Recurse -Force
}

& python -m PyInstaller `
  --noconfirm `
  --clean `
  --onefile `
  --console `
  --name FrameTunerWorker `
  --distpath (Join-Path $buildRoot 'dist') `
  --workpath (Join-Path $buildRoot 'work') `
  --specpath (Join-Path $buildRoot 'spec') `
  --paths $artToolRoot `
  --hidden-import shared.manifest `
  --collect-all imageio_ffmpeg `
  (Join-Path $root 'worker\main.py')
if ($LASTEXITCODE -ne 0) {
  throw "PyInstaller failed with exit code $LASTEXITCODE"
}

$workerExe = Join-Path $buildRoot 'dist\FrameTunerWorker.exe'
if (-not (Test-Path -LiteralPath $workerExe -PathType Leaf)) {
  throw 'PyInstaller did not produce build/worker/dist/FrameTunerWorker.exe'
}

Write-Host "Worker built: $workerExe"
