// SPDX-License-Identifier: AGPL-3.0-only
import assert from 'node:assert/strict';
import { tv } from './tv.mjs';
import { base, server } from './server.mjs';

export async function setup(t, { saved = false, exposeTracks = false } = {}) {
  const device = await tv({ exposeTracks });
  const { page, browser, remote, errors, events, go } = device;
  const api = await server(page);
  t.after(async () => {
    await browser.close();
    assert.deepEqual(errors, [], 'No unhandled errors');
    assert.deepEqual(events, [], 'No network access outside the fixture');
    assert.deepEqual(api.writes, [], 'No writes to the server account');
    assert.deepEqual(api.unknown, [], 'No unexpected server routes');
  });
  if (saved)
    await page.addInitScript((base) => {
      if (sessionStorage.getItem('test-initialized')) return;
      sessionStorage.setItem('test-initialized', '1');
      localStorage.setItem('samstream.lg.server', base);
      localStorage.setItem(
        'jellyfin_credentials',
        JSON.stringify({
          Servers: [
            {
              Id: 'test',
              ManualAddress: base,
              AccessToken: 'fixture',
              UserId: 'viewer',
            },
          ],
        })
      );
      sessionStorage.setItem('samstream.pick', '1');
    }, base);
  const button = (name) =>
    page.getByRole('button', { name, exact: true }).first();
  const screen = async (name) => {
    await page.locator('[data-lg-screen="' + name + '"]').waitFor();
    await page.waitForFunction(() =>
      document.activeElement?.hasAttribute('data-nav-start')
    );
  };
  const home = async () => {
    await button('More info').waitFor();
    await page.waitForFunction(() => !document.getElementById('splash'));
    assert.equal(await page.locator('[data-name="new-app"]').count(), 0);
  };
  const add = async (viewer = 'Sky') => {
    await remote('ArrowRight', 'Enter');
    await screen('edit');
    await page.getByLabel('Profile name').fill(viewer);
    await remote('ArrowDown', 'Enter');
    await home();
  };
  const choose = async () => {
    await button('Switch profile').click();
    await screen('choose');
  };
  await go();
  await screen(saved ? 'choose' : 'welcome');
  return { ...device, api, button, screen, home, add, choose };
}
