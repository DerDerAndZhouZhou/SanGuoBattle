$script:FrameTunerToolRoot = [System.IO.Path]::GetFullPath(
  (Join-Path $PSScriptRoot '..')
)
$script:FrameTunerArtToolRoot = [System.IO.Path]::GetFullPath(
  (Split-Path -Parent $script:FrameTunerToolRoot)
)
$script:FrameTunerCanonicalRoot = [System.IO.Path]::GetFullPath(
  (Join-Path $script:FrameTunerArtToolRoot 'FrameTuner')
)
$script:FrameTunerTempBase = [System.IO.Path]::GetFullPath(
  (Join-Path ([System.IO.Path]::GetTempPath()) 'HeroDefense-FrameTuner')
)

function Get-FrameTunerReleaseLayout {
  [pscustomobject]@{
    ToolRoot = $script:FrameTunerToolRoot
    ArtToolRoot = $script:FrameTunerArtToolRoot
    CanonicalRoot = $script:FrameTunerCanonicalRoot
    TempBase = $script:FrameTunerTempBase
  }
}

function Assert-FrameTunerPathWithin {
  param(
    [Parameter(Mandatory = $true)][string]$RootPath,
    [Parameter(Mandatory = $true)][string]$PathValue,
    [Parameter(Mandatory = $true)][string]$Label
  )

  $root = [System.IO.Path]::GetFullPath($RootPath).TrimEnd(
    [System.IO.Path]::DirectorySeparatorChar,
    [System.IO.Path]::AltDirectorySeparatorChar
  )
  $full = [System.IO.Path]::GetFullPath($PathValue)
  $prefix = $root + [System.IO.Path]::DirectorySeparatorChar
  if (-not $full.StartsWith(
    $prefix,
    [System.StringComparison]::OrdinalIgnoreCase
  )) {
    throw "$Label escaped its owned root: $full"
  }
  $full
}

function Assert-FrameTunerNoReparseComponents {
  param(
    [Parameter(Mandatory = $true)][string]$RootPath,
    [Parameter(Mandatory = $true)][string]$PathValue,
    [Parameter(Mandatory = $true)][string]$Label
  )

  $full = Assert-FrameTunerPathWithin `
    -RootPath $RootPath `
    -PathValue $PathValue `
    -Label $Label
  $root = [System.IO.Path]::GetFullPath($RootPath)
  $trimChars = [char[]]@('\', '/')
  $relative = $full.Substring(
    $root.TrimEnd($trimChars).Length
  ).TrimStart($trimChars)
  $components = @($root)
  $current = $root
  foreach ($segment in ($relative -split '[\\/]')) {
    if ([string]::IsNullOrWhiteSpace($segment)) {
      continue
    }
    $current = [System.IO.Path]::GetFullPath((Join-Path $current $segment))
    $components += $current
  }
  foreach ($component in $components) {
    if (-not (Test-Path -LiteralPath $component)) {
      continue
    }
    $item = Get-Item -LiteralPath $component -Force
    if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
      throw "$Label must not contain a reparse point: $component"
    }
  }
}

function New-FrameTunerTempRoot {
  param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('stage', 'verify', 'publish')][string]$Purpose
  )

  [void][System.IO.Directory]::CreateDirectory($script:FrameTunerTempBase)
  $baseItem = Get-Item -LiteralPath $script:FrameTunerTempBase -Force
  if (-not $baseItem.PSIsContainer) {
    throw "owned temp base must be a directory: $script:FrameTunerTempBase"
  }
  if (($baseItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
    throw "owned temp base must not be a reparse point: $script:FrameTunerTempBase"
  }
  $leaf = "{0}-{1}-{2}" -f `
    $Purpose, `
    (Get-Date -Format 'yyyyMMdd-HHmmss'), `
    ([guid]::NewGuid().ToString('N').Substring(0, 8))
  $root = Join-Path $script:FrameTunerTempBase $leaf
  if (Test-Path -LiteralPath $root) {
    throw "unique owned temp root already exists: $root"
  }
  [void][System.IO.Directory]::CreateDirectory($root)
  $root
}

function Remove-FrameTunerOwnedTempRoot {
  param([Parameter(Mandatory = $true)][string]$PathValue)

  $full = Assert-FrameTunerPathWithin `
    -RootPath $script:FrameTunerTempBase `
    -PathValue $PathValue `
    -Label 'owned temp root'
  $leaf = Split-Path -Leaf $full
  if ($leaf -notmatch '^(stage|verify|publish)-\d{8}-\d{6}-[0-9a-f]{8}$') {
    throw "owned temp root leaf is invalid: $leaf"
  }
  Assert-FrameTunerNoReparseComponents `
    -RootPath $script:FrameTunerTempBase `
    -PathValue $full `
    -Label 'owned temp root'
  if (-not (Test-Path -LiteralPath $full)) {
    return
  }
  $item = Get-Item -LiteralPath $full -Force
  if (-not $item.PSIsContainer) {
    throw "owned temp root must be a directory: $full"
  }
  $nestedReparsePoints = @(
    Get-ChildItem -LiteralPath $full -Recurse -Force |
      Where-Object {
        ($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0
      }
  )
  if ($nestedReparsePoints.Count -ne 0) {
    throw "owned temp root contains a reparse point: $(
      $nestedReparsePoints[0].FullName
    )"
  }
  Remove-Item -LiteralPath $full -Recurse -Force
}

function Assert-FrameTunerSwapPath {
  param(
    [Parameter(Mandatory = $true)][string]$PathValue,
    [Parameter(Mandatory = $true)]
    [ValidateSet('incoming', 'backup', 'failed')][string]$Kind
  )

  $full = [System.IO.Path]::GetFullPath($PathValue)
  $parent = [System.IO.Path]::GetFullPath((Split-Path -Parent $full))
  if (-not $parent.Equals(
    $script:FrameTunerArtToolRoot,
    [System.StringComparison]::OrdinalIgnoreCase
  )) {
    throw "publish swap path escaped ArtTool root: $full"
  }
  $leaf = Split-Path -Leaf $full
  if ($leaf -notmatch "^\.FrameTuner\.$Kind-\d{8}-\d{6}-[0-9a-f]{8}$") {
    throw "publish swap path leaf is invalid: $leaf"
  }
  $full
}
