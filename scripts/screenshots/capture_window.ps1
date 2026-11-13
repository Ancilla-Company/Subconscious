<#
.SYNOPSIS
  Capture the foreground Microsoft Edge window to a PNG for store screenshots.

.DESCRIPTION
  Takes an OS-level screenshot of the Edge browser window (so the real, docked
  extension side panel is included — something a page-level screenshot cannot
  capture). Saves the raw window grab, then normalizes it to exactly 1280x800
  with the image CLI tool.

  Intended manual flow:
    1. Run the "Engine (Demo)" launch config (and seed once).
    2. Run the "Chromium Extension (Demo, Edge)" launch config, picking a topic.
    3. In Edge, open the Subconscious side panel and navigate to the matching
       thread / screen.
    4. With that Edge window focused, run this (via the "Demo: Capture
       screenshot" task), which grabs the window and writes the final image.

.PARAMETER Name
  Output base name (e.g. "chat_article"). The final image is written to
  subconscious-brand/screenshots/<Name>.png.

.PARAMETER Delay
  Seconds to wait before capturing, to let you focus the Edge window (default 4).

.PARAMETER NoResize
  Save only the raw window grab; skip the 1280x800 normalize step.
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)][string]$Name,
  [int]$Delay = 4,
  [switch]$NoResize
)
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)   # repo root
$brand = Join-Path (Split-Path -Parent $root) 'subconscious-brand'
$rawDir = Join-Path $brand 'screenshots/raw'
$outDir = Join-Path $brand 'screenshots'
New-Item -ItemType Directory -Force $rawDir | Out-Null
New-Item -ItemType Directory -Force $outDir | Out-Null
$rawPath = Join-Path $rawDir "$Name.raw.png"
$outPath = Join-Path $outDir "$Name.png"

Write-Host "Focus the Edge window with the side panel open. Capturing in $Delay s..."
Start-Sleep -Seconds $Delay

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type @"
using System;
using System.Runtime.InteropServices;
public class Win32 {
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
}
"@

[Win32]::SetProcessDPIAware() | Out-Null
$hwnd = [Win32]::GetForegroundWindow()
$rect = New-Object Win32+RECT
[void][Win32]::GetWindowRect($hwnd, [ref]$rect)
$width = $rect.Right - $rect.Left
$height = $rect.Bottom - $rect.Top
if ($width -le 0 -or $height -le 0) { throw "Could not read the foreground window bounds." }

$bmp = New-Object System.Drawing.Bitmap $width, $height
$gfx = [System.Drawing.Graphics]::FromImage($bmp)
$gfx.CopyFromScreen($rect.Left, $rect.Top, 0, 0, (New-Object System.Drawing.Size $width, $height))
$bmp.Save($rawPath, [System.Drawing.Imaging.ImageFormat]::Png)
$gfx.Dispose(); $bmp.Dispose()
Write-Host "Raw window capture: $rawPath ($width x $height)"

if ($NoResize) { return }

# Normalize to exactly 1280x800 WITHOUT distortion: scale to 1280 wide keeping
# aspect, then crop the height to 800 (from the top, keeping the browser chrome
# and the panel header). The Edge Add-ons gallery requires exactly 1280x800.
$imgTool = Join-Path (Split-Path -Parent $root) 'subconscious-tools/img/img_tool.py'
if (-not (Test-Path $imgTool)) {
  Write-Warning "img_tool.py not found at $imgTool; leaving the raw capture only."
  Copy-Item $rawPath $outPath -Force
  return
}
$tmp = Join-Path $rawDir "$Name.w1280.png"
# 1) scale to 1280 wide (height follows, aspect preserved)
& conda run -n subconscious python $imgTool resize $rawPath $tmp --width 1280
if ($LASTEXITCODE -ne 0) { throw "img_tool resize failed ($LASTEXITCODE)" }
# Determine the scaled height to decide crop vs pad to reach 800.
Add-Type -AssemblyName System.Drawing
$img = [System.Drawing.Image]::FromFile($tmp)
$scaledH = $img.Height
$img.Dispose()
if ($scaledH -ge 800) {
  # Crop the top 1280x800 (keeps the toolbar + panel header; drops extra height).
  & conda run -n subconscious python $imgTool crop $tmp $outPath --crop 0 0 1280 800
} else {
  # Shorter than 800: pad onto a 1280x800 white canvas, top-aligned via center.
  & conda run -n subconscious python $imgTool resize $tmp $outPath --width 1280 --height 800 --pad --background white
}
if ($LASTEXITCODE -ne 0) { throw "img_tool normalize failed ($LASTEXITCODE)" }
Remove-Item $tmp -ErrorAction SilentlyContinue
Write-Host "Final screenshot: $outPath (1280 x 800)"
