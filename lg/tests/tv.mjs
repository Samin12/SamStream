// SPDX-License-Identifier: AGPL-3.0-only
import { chromium } from 'playwright-core';
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { verifyIpk, filename, root, digest } from '../verify.mjs';
import { vp9 } from './compat.mjs';

// Exercise the real packaged files. No running site, account, or LG hardware.
export async function tv({ exposeTracks = false } = {}) {
  const bytes = readFileSync(join(root, 'lg/out', filename));
  const location = join(root, '.local/lg/check');
  const app = join(location, 'build-' + digest(bytes).slice(0, 12));
  verifyIpk(bytes, (name, data) => {
    const target = join(app, name);
    mkdirSync(dirname(target), { recursive: true });
    if (!existsSync(target) || !readFileSync(target).equals(data))
      writeFileSync(target, data);
  });
  const browser = await chromium.launch({
    ...(process.env.CHROME_BIN
      ? { executablePath: process.env.CHROME_BIN }
      : { channel: 'chrome' }),
    headless: true,
    chromiumSandbox: process.platform === 'darwin',
    args: [
      '--autoplay-policy=no-user-gesture-required',
      '--disable-background-networking',
      '--disable-sync',
      '--host-resolver-rules=MAP * ~NOTFOUND',
      ...(exposeTracks ? ['--enable-blink-features=AudioVideoTracks'] : []),
    ],
  });
  const context = await browser.newContext({
    viewport: { width: 1280, height: 720 },
    locale: 'en-US',
    serviceWorkers: 'block',
  });
  const events = [],
    errors = [];
  const page = await context.newPage();
  page.setDefaultTimeout(12000);
  page.on('pageerror', (error) => errors.push(error.message.slice(0, 250)));
  await page.addInitScript(() => {
    window.webOSSystem = {
      deviceInfo: JSON.stringify({
        modelName: 'Fixture TV',
        platformVersion: '23',
      }),
      setWindowProperty() {},
      platformBack() {
        window.didExit = true;
      },
    };
  });
  // Reject unexpected network access. Specific, more recent routes can mock a server.
  await page.route(/^https?:/, (route) => {
    const url = new URL(route.request().url());
    events.push(url.host + url.pathname);
    return route.abort();
  });
  await page.routeWebSocket(/.*/, (socket) => {
    events.push('websocket');
    return socket.close();
  });
  const go = () => page.goto(pathToFileURL(join(app, 'index.html')).href);
  const shot = async (name) => {
    if (process.env.SAMSTREAM_QA_IMAGES)
      await page.screenshot({
        path: join(location, (vp9 ? 'compat-' : '') + name + '.png'),
        animations: 'disabled',
      });
  };
  const focus = () =>
    page.evaluate(() => {
      const el = document.activeElement;
      return (el?.getAttribute('aria-label') || el?.textContent || '')
        .trim()
        .slice(0, 80);
    });
  const remote = async (...keys) => {
    for (const key of keys) {
      if (key === 'Back') {
        await page.evaluate(() => {
          for (const type of ['keydown', 'keyup'])
            (document.activeElement || document).dispatchEvent(
              new KeyboardEvent(type, {
                key: 'GoBack',
                keyCode: 461,
                bubbles: true,
                cancelable: true,
              })
            );
        });
      } else await page.keyboard.press(key);
      await page.waitForTimeout(120);
    }
  };
  return { browser, page, events, errors, go, shot, focus, remote };
}
