<#
.SYNOPSIS
  Renders crisp PNG screenshots of Reader's Library and Player screens across
  all 4 themes (Light, Sepia, Dark, AMOLED) using headless Flutter widget tests
  with real system fonts so humans or agents can visually inspect theme taste,
  contrast, and highlight cohesion in ~10 seconds without an emulator.
#>
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
Push-Location (Join-Path $repoRoot 'app')
try {
  flutter test test/theme_visual_preview_test.dart
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
  $outDir = Join-Path $repoRoot 'build\theme_previews'
  Write-Host "`nTheme previews rendered to: $outDir" -ForegroundColor Green
  Get-ChildItem -Path $outDir -Filter '*.png' | Sort-Object Name | ForEach-Object {
    Write-Host ("  - {0} ({1:N1} KB)" -f $_.Name, ($_.Length / 1KB))
  }
} finally {
  Pop-Location
}
