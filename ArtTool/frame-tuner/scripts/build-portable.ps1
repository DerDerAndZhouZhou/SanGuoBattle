$ErrorActionPreference = 'Stop'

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

$root = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path
$rootPrefix = $root.TrimEnd(
  [System.IO.Path]::DirectorySeparatorChar,
  [System.IO.Path]::AltDirectorySeparatorChar
) + [System.IO.Path]::DirectorySeparatorChar

function Resolve-ExactOutputPath {
  param(
    [Parameter(Mandatory = $true)][string]$RelativePath
  )
  $candidate = [System.IO.Path]::GetFullPath((Join-Path $root $RelativePath))
  if (-not $candidate.StartsWith($rootPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw "output path escaped frame-tuner root: $RelativePath"
  }
  $candidate
}

function Assert-NoReparsePathComponents {
  param(
    [Parameter(Mandatory = $true)][string]$RootPath,
    [Parameter(Mandatory = $true)][string]$RelativePath
  )

  $rootFull = [System.IO.Path]::GetFullPath($RootPath).TrimEnd(
    [System.IO.Path]::DirectorySeparatorChar,
    [System.IO.Path]::AltDirectorySeparatorChar
  )
  $expectedPrefix = $rootFull + [System.IO.Path]::DirectorySeparatorChar
  $targetFull = [System.IO.Path]::GetFullPath((Join-Path $rootFull $RelativePath))
  if (-not $targetFull.StartsWith($expectedPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw "output path escaped frame-tuner root: $RelativePath"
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
    throw "output component walk did not end at exact target: $RelativePath"
  }

  foreach ($component in $components) {
    if (-not (Test-Path -LiteralPath $component)) {
      continue
    }
    $item = Get-Item -LiteralPath $component -Force
    if (-not $item.PSIsContainer) {
      throw "output path component must be a directory: $component"
    }
    if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
      throw "output path component must not be a reparse point: $component"
    }
  }
}

function Remove-ExactOutputDirectory {
  param(
    [Parameter(Mandatory = $true)][string]$RelativePath
  )
  Assert-NoReparsePathComponents -RootPath $root -RelativePath $RelativePath
  $expected = Resolve-ExactOutputPath $RelativePath
  if (-not (Test-Path -LiteralPath $expected)) {
    return
  }
  $item = Get-Item -LiteralPath $expected -Force
  $resolved = [System.IO.Path]::GetFullPath($item.FullName)
  if (-not $resolved.Equals($expected, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw "output path did not resolve to exact target: $RelativePath"
  }
  if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
    throw "output target must not be a reparse point: $RelativePath"
  }
  Remove-Item -LiteralPath $resolved -Recurse -Force
}

Assert-NoReparsePathComponents -RootPath $root -RelativePath 'dist'

$savedDontWriteBytecode = [Environment]::GetEnvironmentVariable(
  'PYTHONDONTWRITEBYTECODE',
  [EnvironmentVariableTarget]::Process
)

Push-Location $root
try {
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
  Invoke-Checked 'npm' @('run', 'build:worker')

  Remove-ExactOutputDirectory 'dist'
  Invoke-Checked 'npx' @(
    '--no-install',
    'electron-packager',
    '.',
    'FrameTuner',
    '--platform=win32',
    '--arch=x64',
    '--out=dist',
    '--overwrite',
    '--prune=true',
    '--asar',
    '--ignore=^/dist($|/)',
    '--ignore=^/build($|/)',
    '--ignore=^/worker($|/)',
    '--ignore=(^|/)(test|tests|__tests__|spec|specs)($|/)',
    '--ignore=(^|/)(test|spec)\.[^/]+$',
    '--ignore=(^|/)[^/]*\.(test|spec)[^/]*$',
    '--ignore=^/\.git($|/)'
  )

  Assert-NoReparsePathComponents `
    -RootPath $root `
    -RelativePath 'dist\FrameTuner-win32-x64'
  Assert-NoReparsePathComponents `
    -RootPath $root `
    -RelativePath 'dist\FrameTuner-win-x64'

  $packagerOutput = Resolve-ExactOutputPath 'dist\FrameTuner-win32-x64'
  $portableRoot = Resolve-ExactOutputPath 'dist\FrameTuner-win-x64'
  if (-not (Test-Path -LiteralPath $packagerOutput -PathType Container)) {
    throw 'electron-packager did not produce dist/FrameTuner-win32-x64'
  }
  if (Test-Path -LiteralPath $portableRoot) {
    throw 'portable rename target already exists'
  }
  $packagerItem = Get-Item -LiteralPath $packagerOutput -Force
  if (($packagerItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
    throw 'packager output must not be a reparse point'
  }
  [System.IO.Directory]::Move($packagerOutput, $portableRoot)

  $builtWorker = Resolve-ExactOutputPath 'build\worker\dist\FrameTunerWorker.exe'
  if (-not (Test-Path -LiteralPath $builtWorker -PathType Leaf)) {
    throw 'built worker executable is missing'
  }
  $portableWorkerDirectory = Join-Path $portableRoot 'worker'
  if (Test-Path -LiteralPath $portableWorkerDirectory) {
    throw 'portable worker directory unexpectedly exists before copy'
  }
  New-Item -ItemType Directory -Path $portableWorkerDirectory | Out-Null
  $portableWorker = Join-Path $portableWorkerDirectory 'FrameTunerWorker.exe'
  Copy-Item -LiteralPath $builtWorker -Destination $portableWorker
  if (Test-Path -LiteralPath (Join-Path $portableRoot 'FrameTunerWorker.exe')) {
    throw 'worker executable must only exist in the portable worker directory'
  }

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
    'scripts/verify-portable.ps1'
  )
} finally {
  [Environment]::SetEnvironmentVariable(
    'PYTHONDONTWRITEBYTECODE',
    $savedDontWriteBytecode,
    [EnvironmentVariableTarget]::Process
  )
  Pop-Location
}
