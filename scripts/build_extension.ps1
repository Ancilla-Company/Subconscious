<#
.SYNOPSIS
  Builds apps/unified_app for the web and embeds it in apps/chromium_extension/app/.

.DESCRIPTION
  By default this performs the in-place build: the Flutter web app is embedded in
  apps/chromium_extension/app/ and popup.html/sidepanel.html are generated in the
  extension root, so `chrome://extensions -> Load unpacked -> apps/chromium_extension`
  (and the --load-extension launch configs) keep working. This is the original method
  used for local loading and the Chrome Web Store upload; it is never removed.

  -Package additionally assembles a complete, self-contained copy of the extension
  (static shell + generated app/ + pages) into a flavour-specific folder so the
  flavours never clobber each other:
    dev        -> build/extension/dev
    demo       -> build/extension/demo
    production -> build/extension/prod
  -Zip implies -Package and compresses the packaged folder into a single .zip
  (build/extension/subconscious-extension-<flavour>-<version>.zip), the format the
  Microsoft Edge Add-ons gallery expects.

.PARAMETER ServerUrl
  Subconscious server URL baked into the build (default https://api.subconscious.chat).
.PARAMETER Dev
  Dev build: engine dev mode on port 51515, server http://127.0.0.1:5050/ (mirrors the 'GUI (Web)' launch config).
.PARAMETER Demo
  Demo build: wired to the demo engine on port 51513 with the fixed demo token,
  so the extension auto-connects to the committed demo data for store
  screenshots. Mutually exclusive with -Dev.
.PARAMETER SkipBuild
  Reuse apps/unified_app/build/web (only copy, generate pages and verify).
.PARAMETER Package
  Also assemble a complete extension into a flavour-specific folder (build/extension/dev or build/extension/prod).
.PARAMETER Zip
  Implies -Package; also produce a .zip of the packaged folder for the Edge Add-ons gallery.
#>
param(
  [string]$ServerUrl = 'https://api.subconscious.chat',
  [switch]$Dev,
  [switch]$Demo,
  [switch]$SkipBuild,
  [switch]$Package,
  [switch]$Zip
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$appDir = Join-Path $root 'apps/unified_app'
$ext = Join-Path $root 'apps/chromium_extension'
$out = Join-Path $ext 'app'
$webOut = Join-Path $appDir 'build/web'

if ($Dev -and $Demo) { throw 'Use either -Dev or -Demo, not both.' }

$defines = @('--dart-define=SUBCONSCIOUS_EXTENSION=true')
if ($Demo) {
  # Point the extension straight at the demo engine (explicit endpoint + token
  # win over discovery/pairing in main.dart), so it auto-connects to the
  # committed demo data with no account or manual pairing.
  $defines += '--dart-define=SUBCONSCIOUS_ENGINE_DEV=true'
  $defines += '--dart-define=SUBCONSCIOUS_ENGINE_PORT=51513'
  $defines += '--dart-define=SUBCONSCIOUS_ENGINE_URL=http://127.0.0.1:51513/api/v1/'
  $defines += '--dart-define=SUBCONSCIOUS_ENGINE_TOKEN=subconscious-demo-token'
  $defines += '--dart-define=SUBCONSCIOUS_SERVER_URL=http://127.0.0.1:5050/'
} elseif ($Dev) {
  $defines += '--dart-define=SUBCONSCIOUS_ENGINE_DEV=true'
  $defines += '--dart-define=SUBCONSCIOUS_ENGINE_PORT=51515'
  $defines += '--dart-define=SUBCONSCIOUS_SERVER_URL=http://127.0.0.1:5050/'
} else {
  $defines += "--dart-define=SUBCONSCIOUS_SERVER_URL=$ServerUrl"
}

if (-not $SkipBuild) {
  # --csp: dart2js output without dynamic code generation (MV3 forbids 'unsafe-eval').
  # Default CanvasKit renderer (skwasm needs cross-origin isolation headers an extension cannot send).
  $flutterArgs = @('build', 'web', '--release', '--no-web-resources-cdn', '--csp', '--no-source-maps', '--base-href', '/') + $defines
  Write-Host "flutter $($flutterArgs -join ' ')"
  Push-Location $appDir
  try { & flutter @flutterArgs; if ($LASTEXITCODE -ne 0) { throw "flutter build web failed ($LASTEXITCODE)" } }
  finally { Pop-Location }
}
if (-not (Test-Path (Join-Path $webOut 'index.html'))) { throw "Missing $webOut/index.html" }

if (Test-Path $out) { Remove-Item -Recurse -Force $out }
New-Item -ItemType Directory -Force $out | Out-Null
Copy-Item -Recurse -Force (Join-Path $webOut '*') $out

# index.html of the build is only used for the <base> sanity check; pages are generated below.
# Remove the web manifest / service worker leftovers: extension pages don't use them.
foreach ($f in @('manifest.json', 'flutter_service_worker.js', 'version.json')) {
  $p = Join-Path $out $f
  if (Test-Path $p) { Remove-Item -Force $p }
}
$bootstrapPath = Join-Path $out 'flutter_bootstrap.js'
if (-not (Test-Path $bootstrapPath)) { throw 'flutter_bootstrap.js missing from the build' }

# No service worker in an extension: drop the registration settings from the generated bootstrap.
$bs = Get-Content -Raw $bootstrapPath
$bs2 = [regex]::Replace($bs, '_flutter\.loader\.load\(\{\s*serviceWorkerSettings:\s*\{.*?\}\s*\}\);', '_flutter.loader.load();', 'Singleline')
if ($bs2 -eq $bs) { Write-Warning 'Could not strip serviceWorkerSettings from flutter_bootstrap.js' }
Set-Content -NoNewline -Encoding utf8 $bootstrapPath $bs2

# Only the CanvasKit renderer is used (skwasm needs cross-origin isolation); drop the other engine variants and symbol maps.
foreach ($pat in 'skwasm*', 'wimp*', '*.symbols') {
  Get-ChildItem -Recurse -File (Join-Path $out 'canvaskit') -Filter $pat | Remove-Item -Force
}

function New-Page([string]$mode) {
  $bodyClass = $mode
  $modeScript = if ($mode -eq 'popup') { 'mode-popup.js' } else { 'mode-panel.js' }
@"
<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width,initial-scale=1">
  <title>Subconscious</title>
  <base href="app/">
  <link rel="stylesheet" href="/host.css">
  <script src="/host.js"></script>
  <script src="/$modeScript"></script>
</head>
<body class="$bodyClass">
  <script src="/boot.js"></script>
</body>
</html>
"@
}
# GENERATED pages: <base href="app/"> makes Flutter resolve assets under app/; host scripts use root-absolute paths.
# sidepanel.html is the real UI: the toolbar icon opens the side panel directly (background.js +
# the action has no default_popup). popup.html is still generated so the popup path is a one-line
# manifest change away, but it is not wired to the action by default.
Set-Content -Encoding utf8 (Join-Path $ext 'popup.html') (New-Page 'popup')
Set-Content -Encoding utf8 (Join-Path $ext 'sidepanel.html') (New-Page 'panel')

# ---- verification ----
$problems = @()
foreach ($p in 'popup.html', 'sidepanel.html') {
  $h = Get-Content -Raw (Join-Path $ext $p)
  if ($h -match '<script(?![^>]*\bsrc=)[^>]*>') { $problems += "$p has an inline <script>" }
}
# The side-panel-on-click behaviour needs the service worker the manifest declares.
$mf = Get-Content -Raw (Join-Path $ext 'manifest.json') | ConvertFrom-Json
$sw = $mf.background.service_worker
if ($sw) {
  if (-not (Test-Path (Join-Path $ext $sw))) { $problems += "manifest background.service_worker '$sw' is missing" }
} else {
  Write-Warning 'manifest has no background.service_worker; the toolbar icon will not open the side panel directly'
}
$remote = @{}
$textFiles = Get-ChildItem -Recurse -File $out | Where-Object { $_.Extension -in '.js', '.html', '.css', '.json', '.mjs' }
foreach ($f in $textFiles) {
  $c = Get-Content -Raw $f.FullName
  foreach ($m in [regex]::Matches($c, 'https?://[A-Za-z0-9._~:/?#\[\]@!$&''()*+,;=%-]+')) {
    $u = $m.Value
    if ($u -match 'gstatic\.com|googleapis\.com|fonts\.|cdn\.|unpkg\.com|jsdelivr') {
      $key = "$($f.Name): $u"
      $remote[$key] = 1
    }
  }
}
if ($remote.Count) {
  Write-Host 'Remote font/CDN URLs found in the build (verify they are not fetched at runtime):'
  $remote.Keys | Sort-Object | ForEach-Object { Write-Host "  $_" }
}
$evalHits = @()
foreach ($f in Get-ChildItem -Recurse -File $out -Filter *.js) {
  $c = Get-Content -Raw $f.FullName
  $n1 = ([regex]::Matches($c, '\beval\(')).Count
  $n2 = ([regex]::Matches($c, 'new Function\(')).Count
  if ($n1 + $n2 -gt 0) { $evalHits += "$($f.Name): eval( x$n1, new Function( x$n2" }
}
if ($evalHits.Count) { Write-Host 'Dynamic-code hits (check against CSP):'; $evalHits | ForEach-Object { Write-Host "  $_" } }

$size = (Get-ChildItem -Recurse -File $out | Measure-Object Length -Sum).Sum
Write-Host ("app/ size: {0:N1} MB" -f ($size / 1MB))
if ($problems.Count) { $problems | ForEach-Object { Write-Error $_ }; exit 1 }
Write-Host 'Extension build OK. Load apps/chromium_extension as an unpacked extension.'

# ---- flavour-specific packaging (optional) ----
# The in-place build above is the original method and is left untouched. Packaging assembles a
# complete, self-contained extension into a per-flavour folder so dev and prod never collide.
if ($Package -or $Zip) {
  $flavour = if ($Demo) { 'demo' } elseif ($Dev) { 'dev' } else { 'prod' }
  $pkgRoot = Join-Path $root 'build/extension'
  $pkgDir = Join-Path $pkgRoot $flavour
  if (Test-Path $pkgDir) { Remove-Item -Recurse -Force $pkgDir }
  New-Item -ItemType Directory -Force $pkgDir | Out-Null

  # Static shell: everything in apps/chromium_extension except the git-ignored build artefacts
  # and local-only profiles/screenshots. app/ and the generated pages are copied explicitly below.
  $exclude = @('app', '.test-profile', 'screenshots')
  Get-ChildItem -Force $ext | Where-Object { $_.Name -notin $exclude } | ForEach-Object {
    Copy-Item -Recurse -Force $_.FullName (Join-Path $pkgDir $_.Name)
  }
  # Generated Flutter web build.
  Copy-Item -Recurse -Force $out (Join-Path $pkgDir 'app')

  # Drop test-only files that have no place in a published package.
  foreach ($rel in 'tools/redact.test.mjs', 'tools/testpage.html') {
    $p = Join-Path $pkgDir $rel
    if (Test-Path $p) { Remove-Item -Force $p }
  }

  $pkgSize = (Get-ChildItem -Recurse -File $pkgDir | Measure-Object Length -Sum).Sum
  Write-Host ("Packaged $flavour extension -> $pkgDir ({0:N1} MB)" -f ($pkgSize / 1MB))

  if ($Zip) {
    $manifest = Get-Content -Raw (Join-Path $pkgDir 'manifest.json') | ConvertFrom-Json
    $version = $manifest.version
    $zipPath = Join-Path $pkgRoot ("subconscious-extension-$flavour-$version.zip")
    if (Test-Path $zipPath) { Remove-Item -Force $zipPath }

    # The store packages must not contain the manifest "key": it only pins the extension id for
    # unpacked loading, the stores assign their own id and reject a package that has one ("The
    # manifest shouldn't contain the key field"). Strip it from a staging copy so the packaged
    # folder (loaded unpacked) keeps its stable id.
    $zipStage = Join-Path $pkgRoot "zip-stage-$flavour"
    if (Test-Path $zipStage) { Remove-Item -Recurse -Force $zipStage }
    Copy-Item -Recurse -Force $pkgDir $zipStage
    $stageManifest = Join-Path $zipStage 'manifest.json'
    $zipManifest = Get-Content -Raw $stageManifest | ConvertFrom-Json
    if ($zipManifest.PSObject.Properties['key']) {
      $zipManifest.PSObject.Properties.Remove('key')
      Set-Content -NoNewline -Encoding utf8 $stageManifest ($zipManifest | ConvertTo-Json -Depth 20)
    }
    if ((Get-Content -Raw $stageManifest | ConvertFrom-Json).PSObject.Properties['key']) {
      throw 'manifest.json in the store zip still has a "key" field'
    }

    # Zip the folder contents (manifest.json at the archive root), as the Edge/Chrome galleries expect.
    Compress-Archive -Path (Join-Path $zipStage '*') -DestinationPath $zipPath -Force
    Remove-Item -Recurse -Force $zipStage
    $zipSize = (Get-Item $zipPath).Length
    Write-Host ("Zipped $flavour extension -> $zipPath ({0:N1} MB)" -f ($zipSize / 1MB))
  }
}
