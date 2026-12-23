# Windows Flutter SDKs that compare native paths to URL prefixes fail to
# serve local CanvasKit. Use a build-local copy of the test runner only.
$ErrorActionPreference = 'Stop'
$root = Split-Path (Split-Path (Get-Command flutter.bat).Source)
$tools = Join-Path $root 'packages/flutter_tools'
$source = 'lib/src/test/flutter_web_platform.dart'
$original = Get-Content (Join-Path $tools $source) -Raw
$pattern = 'final String fullPath = _fileSystem.path.fromUri(request.url);'
$arguments = @('test','--no-pub','--platform','chrome','--reporter','expanded','test/community_test.dart')
if (!$original.Contains($pattern)) {
  flutter @arguments
  exit $LASTEXITCODE
}
$copy = Join-Path $PSScriptRoot '../build/community-test-tools'
New-Item -ItemType Directory -Force -Path $copy | Out-Null
Copy-Item (Join-Path $tools 'lib') -Destination $copy -Recurse -Force
$utf8 = [Text.UTF8Encoding]::new($false)
[IO.File]::WriteAllText((Join-Path $copy $source), $original.Replace($pattern,'final String fullPath = request.url.path;'),$utf8)
$config = Join-Path $tools '.dart_tool/package_config.json'
$packages = Get-Content $config -Raw | ConvertFrom-Json
foreach ($package in $packages.packages) {
  if ($package.name -eq 'flutter_tools') { $package.rootUri = './' }
  else { $package.rootUri = [Uri]::new([Uri]$config, $package.rootUri).AbsoluteUri }
}
$file = Join-Path $copy 'package_config.json'
[IO.File]::WriteAllText($file,($packages | ConvertTo-Json -Depth 8),$utf8)
$env:FLUTTER_ROOT = $root
& (Join-Path $root 'bin/cache/dart-sdk/bin/dart.exe') "--packages=$file" (Join-Path $tools 'bin/flutter_tools.dart') @arguments
exit $LASTEXITCODE
