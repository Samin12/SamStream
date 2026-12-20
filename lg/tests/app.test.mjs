// SPDX-License-Identifier: AGPL-3.0-only
// Exercise the installable IPK with a TV host stub, a remote, Chromium's
// actual media element and a fictional server. Never reaches a real account.
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { tv } from './tv.mjs';
import { base, server } from './server.mjs';

async function setup(t, { saved = false, exposeTracks = false } = {}) {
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

test('offline · remote navigation, both packaged movies, captions, pause and LG Back', async (t) => {
  const { api, page, screen, remote, focus, shot } = await setup(t);
  assert.match(await focus(), /Quick Connect/);
  await page.getByText('Watch on this TV').waitFor();
  await shot('welcome');
  await remote('ArrowRight', 'Enter');
  await screen('sample');
  const sample = async (ext) => {
    await page.waitForFunction((ext) => {
      const v = document.querySelector('video');
      return (
        v?.currentSrc.endsWith(ext) &&
        v.currentTime > 0.35 &&
        v.videoWidth === 1280 &&
        v.videoHeight === 720 &&
        !v.error &&
        !v.paused &&
        document
          .querySelector('.lg-caption')
          ?.textContent.includes('The Moon fills the sky.')
      );
    }, ext);
    await shot('offline-' + ext);
  };
  await sample('mkv');
  await remote('Enter');
  assert.equal(await page.locator('video').evaluate((v) => v.paused), true);
  await remote('ArrowRight', 'Enter');
  await sample('mp4');
  await remote('Back');
  await screen('welcome');
  assert.equal(await page.locator('video').count(), 0);
  await remote('Back');
  await page.waitForFunction(() => window.didExit);
  assert.deepEqual(api.requests, []);
});

test('pairing · validate address, cancel, retry, approve, restore without another code', async (t) => {
  const { api, page, button, screen, remote, home } = await setup(t);
  await remote('ArrowDown', 'Enter');
  await screen('edit');
  const address = page.getByLabel('Server address');
  for (const bad of [
    'http://tv.test',
    base + '?token=not-a-credential',
    'https://user@tv.test',
  ]) {
    await address.fill(bad);
    await button('Save').click();
    await page.getByRole('alert').waitFor();
    assert.deepEqual(api.requests, []);
  }
  await address.fill('tv.test/jellyfin/web/');
  await button('Save').click();
  await screen('welcome');
  api.disable = true;
  await remote('Enter');
  await screen('error');
  await page.getByText('Couldn’t connect').waitFor();
  api.disable = false;
  await remote('Enter');
  await screen('pair');
  assert.equal(await page.locator('.lg-code').textContent(), '012345');
  assert.ok(
    !(await page.evaluate(() => JSON.stringify(localStorage))).includes(
      'fixture'
    )
  );
  await remote('Back');
  await screen('welcome');
  api.authorized = true;
  await remote('Enter');
  await screen('pair');
  await screen('choose');
  assert.equal(
    api.requests.filter((r) => r.path === '/QuickConnect/Connect').length,
    1
  );
  await remote('Enter');
  await home();
  api.fail = true;
  await page.reload();
  await screen('error');
  await page.getByText('Server unavailable').waitFor();
  api.fail = false;
  await remote('Enter');
  await home();
  assert.equal(
    api.requests.filter((r) => r.path === '/Users/AuthenticateWithQuickConnect')
      .length,
    1
  );
  api.stale = true;
  await page.reload();
  await screen('welcome');
  assert.ok(
    !(await page.evaluate(() => JSON.stringify(localStorage))).includes(
      'fixture'
    )
  );
});

test('series · search with the remote, open a season and inspect a single version without playing', async (t) => {
  const { api, page, button, add, remote, focus, shot } = await setup(t, {
    saved: true,
  });
  api.single = true;
  await add();
  await button('Search').click();
  await page.locator('input:visible').first().fill('Worlds');
  await page.waitForFunction(() =>
    document.body.innerText.includes('Worlds in Motion')
  );
  await remote('ArrowDown');
  assert.match(await focus(), /Worlds in Motion/);
  await remote('Enter');
  await button('Play S01E01').waitFor();
  await page.waitForFunction(() =>
    document.body.innerText.includes('Season 1')
  );
  await page.waitForFunction(() =>
    document.body.innerText.includes('2. Fireline')
  );
  await shot('season');
  await button('Versions').click();
  await page.waitForFunction(() =>
    document.body.innerText.includes('English · Full captions')
  );
  assert.ok(
    api.requests.some((r) => r.path === '/Items/episode1/PlaybackInfo')
  );
  assert.deepEqual(api.files, []);
  assert.equal(await page.locator('video').count(), 0);
});

async function english(page) {
  await page.waitForFunction(() => {
    const v = document.querySelector('video');
    return (
      v?.currentTime > 0.6 &&
      !v.error &&
      v.videoWidth === 160 &&
      Array.from(v.textTracks).some(
        (t) =>
          t.mode === 'showing' &&
          t.activeCues?.[0]?.text?.includes('Moving color bars')
      )
    );
  });
  const audio = await page
    .locator('video')
    .first()
    .evaluate((v) =>
      Array.from(v.audioTracks || []).map((t) => [t.language, t.enabled])
    );
  assert.deepEqual(audio, [
    ['fra', false],
    ['eng', true],
  ]);
}

test('MKV · rank English first, decode with English audio and full captions, isolate favorites and resume', async (t) => {
  const { page, api, button, add, choose, remote, home, shot } = await setup(
    t,
    { saved: true, exposeTracks: true }
  );
  await add();
  await shot('home');
  await button('More info').click();
  await button('Add favorite').click();
  await button('Remove favorite').waitFor();
  await button('Versions').click();
  await page.waitForFunction(() =>
    ['French original', 'English · Full captions'].every((name) =>
      document.body.innerText.includes(name)
    )
  );
  const text = await page.locator('body').innerText();
  assert.ok(
    text.includes('English · Full captions') &&
      text.indexOf('English · Full captions') < text.indexOf('French original')
  );
  assert.deepEqual(api.files, []);
  await shot('versions');
  await remote('Back');
  await button('Play').click();
  await english(page);
  assert.ok(api.files.every((r) => r.path === '/clip/preferred.mkv'));
  await page.waitForFunction(
    () => document.querySelector('video')?.currentTime > 2
  );
  await remote('Back');
  await page
    .getByRole('button', { name: /^Resume from/ })
    .first()
    .waitFor();
  await choose();
  await remote('Enter');
  await home();
  await button('Favorites').click();
  await page.waitForFunction(() =>
    document.body.innerText.includes('Fireline')
  );
  assert.doesNotMatch(await page.locator('body').innerText(), /Earthbound/);
  await choose();
  await remote('ArrowRight', 'Enter');
  await home();
  await button('Favorites').click();
  await page.waitForFunction(() =>
    document.body.innerText.includes('Earthbound')
  );
  assert.doesNotMatch(await page.locator('body').innerText(), /Fireline/);
  await button('Home').click();
  await button('More info').click();
  const resume = page.getByRole('button', { name: /^Resume from/ }).first();
  await resume.waitFor();
  await resume.click();
  await page.waitForFunction(
    () => document.querySelector('video')?.readyState >= 2
  );
  const position = await page
    .locator('video')
    .first()
    .evaluate((v) => v.currentTime);
  assert.ok(position >= 1.6, 'Playback resumed at the saved position');
  await remote('Back');
});

test('MP4 · English speech track and full embedded subtitles over the default French track', async (t) => {
  const { page, api, button, add } = await setup(t, {
    saved: true,
    exposeTracks: true,
  });
  api.style = 'mp4';
  await add();
  await button('Play').click();
  await english(page);
  assert.ok(api.files.some((r) => r.path === '/clip/preferred.mp4'));
});

test('sidecar · the connected server supplies English VTT for a real video', async (t) => {
  const { page, api, button, add } = await setup(t, { saved: true });
  api.style = 'vtt';
  await add();
  await button('Play').click();
  await page.waitForFunction(() => {
    const v = document.querySelector('video');
    return (
      v?.currentTime > 0.5 &&
      v.videoWidth === 1280 &&
      !v.error &&
      Array.from(v.textTracks).some(
        (t) =>
          t.mode === 'showing' &&
          t.activeCues?.[0]?.text?.includes('The Moon fills the sky.')
      )
    );
  });
  assert.ok(
    api.files.some(
      (r) => r.range && r.path.endsWith('/Subtitles/1000/0/Stream.vtt')
    )
  );
});

test('a missing VTT displays a readable warning and the video keeps playing', async (t) => {
  const { page, api, button, add } = await setup(t, { saved: true });
  api.style = 'vtt';
  api.badCaption = true;
  await add();
  await button('Play').click();
  await page
    .getByText('Could not load subtitles. Try another track.')
    .first()
    .waitFor();
  await page.waitForFunction(
    () => document.querySelector('video')?.currentTime > 0.7
  );
});
