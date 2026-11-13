// General-purpose screenshot capture (boilerplate) for Subconscious surfaces.
//
// Captures a crisp PNG of a URL at a chosen logical size and device scale
// factor, using a fresh, un-themed Edge profile. Works for two targets:
//
//   1. The built web app (the full unified_app web build / `GUI (Web)` at
//      http://localhost:8550) - the wide desktop/web layout.
//   2. The demo extension panel, by loading chrome-extension://<id>/sidepanel.html
//      with the demo extension loaded (pass --extension).
//
// This is deliberately minimal and parameterized. For the authentic, docked
// side-panel store screenshots, capture the real Edge window manually with
// scripts/screenshots/capture_window.ps1 instead (a page-level screenshot
// cannot include the browser's side-panel surface).
//
// Usage:
//   node capture.mjs --url http://localhost:8550 --out web_home --width 1280 --height 800 --dsf 2
//   node capture.mjs --extension --panel sidepanel.html --out panel_chat --width 500 --height 800 --dsf 2
//
// Options:
//   --url <url>        Page to capture (ignored when --extension is set).
//   --extension        Load the unpacked demo extension and capture its panel.
//   --panel <file>     Extension page to open (default sidepanel.html).
//   --out <name>       Output base name -> subconscious-brand/screenshots/raw/<name>.png
//   --width/--height   Logical viewport size (default 1280x800).
//   --dsf <n>          Device scale factor for crisp output (default 2).
//   --wait <ms>        Extra settle time before capture (default 6000).
//   --edge <path>      Edge executable (default the standard install path).

import { chromium } from 'playwright';
import os from 'node:os';
import path from 'node:path';
import fs from 'node:fs';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const REPO = path.resolve(HERE, '..', '..');
const EXT = path.join(REPO, 'apps', 'chromium_extension');
const OUT = path.resolve(REPO, '..', 'subconscious-brand', 'screenshots', 'raw');

function arg(name, fallback) {
  const i = process.argv.indexOf(`--${name}`);
  if (i === -1) return fallback;
  const next = process.argv[i + 1];
  return next && !next.startsWith('--') ? next : true;
}

const opts = {
  url: arg('url', 'http://localhost:8550'),
  extension: arg('extension', false) === true,
  panel: arg('panel', 'sidepanel.html'),
  out: arg('out', 'capture'),
  width: parseInt(arg('width', '1280'), 10),
  height: parseInt(arg('height', '800'), 10),
  dsf: parseFloat(arg('dsf', '2')),
  wait: parseInt(arg('wait', '6000'), 10),
  edge:
    arg('edge', '') ||
    process.env.EDGE_PATH ||
    'C:\\Program Files (x86)\\Microsoft\\Edge\\Application\\msedge.exe',
};

async function main() {
  const userDataDir = fs.mkdtempSync(path.join(os.tmpdir(), 'subc-cap-'));
  const launchArgs = [
    '--no-first-run',
    '--no-default-browser-check',
    `--window-size=${opts.width},${opts.height}`,
  ];
  if (opts.extension) {
    launchArgs.push(
      `--disable-extensions-except=${EXT}`,
      `--load-extension=${EXT}`,
    );
  }
  const ctx = await chromium.launchPersistentContext(userDataDir, {
    executablePath: opts.edge,
    headless: false,
    colorScheme: 'light',
    viewport: { width: opts.width, height: opts.height },
    deviceScaleFactor: opts.dsf, // crisp output; this was the "resolution off" fix
    args: launchArgs,
  });

  try {
    let target = opts.url;
    if (opts.extension) {
      let sw = ctx.serviceWorkers()[0];
      if (!sw) sw = await ctx.waitForEvent('serviceworker', { timeout: 15000 });
      const extId = new URL(sw.url()).host;
      target = `chrome-extension://${extId}/${opts.panel}`;
    }
    const page = await ctx.newPage();
    await page.setViewportSize({ width: opts.width, height: opts.height });
    await page.goto(target, { waitUntil: 'domcontentloaded' });
    await page.waitForTimeout(opts.wait);

    fs.mkdirSync(OUT, { recursive: true });
    const file = path.join(OUT, `${opts.out}.png`);
    await page.screenshot({ path: file });
    const px = `${opts.width * opts.dsf}x${opts.height * opts.dsf}`;
    console.log(`Captured ${file} (${opts.width}x${opts.height} @${opts.dsf}x = ${px}px)`);
  } finally {
    await ctx.close();
    try {
      fs.rmSync(userDataDir, { recursive: true, force: true });
    } catch {
      /* best effort */
    }
  }
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
