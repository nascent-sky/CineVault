# Run from the checkout with a configured .env. Never pass the entire file
# to a distributable build, since it also contains the development TMDB key.
[CmdletBinding()]
param(
  [ValidateSet('web','windows','apk','all')]
  [string]$Target = 'all'
)
$ErrorActionPreference = 'Stop'
Push-Location (Split-Path -Parent $PSScriptRoot)
$previousSigning = $env:CINEVAULT_REQUIRE_RELEASE_SIGNING
try {
  $settings = @{}
  foreach ($line in Get-Content -LiteralPath .env) {
    if ($line -match '^\s*(SUPABASE_URL|SUPABASE_PUBLISHABLE_KEY|CINEVAULT_WEB_URL)\s*=\s*(.*)$') {
      $settings[$Matches[1]] = $Matches[2].Trim().Trim('"').Trim("'")
    }
  }
  if ($settings.SUPABASE_URL -notmatch '^https://[a-z0-9]{20}\.supabase\.co/?$' -or
      $settings.SUPABASE_PUBLISHABLE_KEY -notmatch '^sb_publishable_[a-zA-Z0-9_-]+$' -or
      $settings.CINEVAULT_WEB_URL -notmatch '^https://[a-z0-9.-]+/?$') {
    throw 'Set the Supabase HTTPS URL, publishable key and HTTPS profile-sharing origin in .env.'
  }
  $defines = foreach ($key in $settings.Keys) { "--dart-define=$key=$($settings[$key])" }
  $targets = if ($Target -eq 'all') { @('web','windows','apk') } else { @($Target) }
  foreach ($platform in $targets) {
    $flags = @()
    if ($platform -eq 'web') { $flags += '--no-web-resources-cdn' }
    if ($platform -eq 'apk') { $env:CINEVAULT_REQUIRE_RELEASE_SIGNING = 'true' }
    flutter build $platform --release --no-pub @flags @defines
    if ($LASTEXITCODE) { throw "Flutter $platform build failed." }
  }
} finally {
  $env:CINEVAULT_REQUIRE_RELEASE_SIGNING = $previousSigning
  Pop-Location
}
