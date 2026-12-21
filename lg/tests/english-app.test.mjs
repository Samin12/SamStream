// SPDX-License-Identifier: AGPL-3.0-only
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { setup } from './setup.mjs';
import { versions } from './server.mjs';

const catalog = 'https://opensubtitles-v3.strem.io/subtitles/';
const files =
  'https://subs5.strem.io/en/download/subencoding-stremio-utf8/src-api/file/';
const headers = { 'Access-Control-Allow-Origin': '*' };
const cue = 'An English caption from the fixture.';

async function subtitles(t, { episode = false, hold, empty = false } = {}) {
  const app = await setup(t, { saved: true });
  const { api, add, page, button, home, remote } = app;
  api.style = 'vtt';
  api.badCaption = true;
  const external = [];
  await page.route('https://tv.test/jellyfin/Items?**', (route) => {
    const request = route.request(),
      query = new URL(request.url()).searchParams;
    if (request.method() !== 'GET' || query.get('Fields') !== 'ProviderIds')
      return route.fallback();
    const row = {
      Id: episode ? 'orbit' : 'moon',
      Type: episode ? 'Series' : 'Movie',
      ProviderIds: { Imdb: 'tt9999777' },
    };
    return route.fulfill({
      headers,
      json: { Items: query.get('Ids') === row.Id ? [row] : [] },
    });
  });
  const record = async (request) => {
    const all = await request.allHeaders();
    for (const name of [
      'authorization',
      'cookie',
      'x-emby-token',
      'x-mediabrowser-token',
      'referer',
    ]) {
      assert.equal(all[name], undefined, name);
    }
    assert.doesNotMatch(JSON.stringify(all), /fixture|tv\.test/);
    external.push(request.url());
  };
  await page.route(catalog + '**', async (route) => {
    await record(route.request());
    if (hold) await hold;
    if (empty) return route.fulfill({ headers, json: { subtitles: [] } });
    const number = episode ? 1 : 0;
    const row = { lang: 'eng', season: number, episode: number };
    await route.fulfill({
      headers,
      json: {
        subtitles: [
          { ...row, url: 'https://outside.test/track.srt' },
          { ...row, episode: 2, url: files + 22 },
          { ...row, url: files + 10 },
          { ...row, url: files + 11 },
        ],
      },
    });
  });
  await page.route(files + '**', async (route) => {
    await record(route.request());
    if (route.request().url() === files + 10) {
      return route.fulfill({
        status: 302,
        headers: { ...headers, Location: 'https://outside.test/redirect' },
      });
    }
    return route.fulfill({
      headers,
      body: `1\n00:00:00,100 --> 00:00:28,000\n${cue}\n`,
    });
  });
  const settings = async () => {
    await button('Settings').click();
    await page.getByRole('tab', { name: 'Subtitles' }).click();
    const control = page.getByRole('switch', {
      name: 'Find missing English subtitles',
    });
    await control.waitFor();
    assert.match(
      await page.locator('[data-name="open-subtitles"]').innerText(),
      /IP address.*IMDb ID.*season and episode/
    );
    return control;
  };
  const enable = async () => {
    const control = await settings();
    assert.equal(await control.isChecked(), false);
    await control.focus();
    await remote('Enter');
    assert.equal(await control.isChecked(), true);
    await button('Home').click();
    await home();
  };
  await add();
  return { ...app, external, settings, enable };
}

test('LG · failed server subtitle falls back to the exact episode with anonymous, non-redirecting requests', async (t) => {
  const { page, button, remote, external, enable } = await subtitles(t, {
    episode: true,
  });
  await enable();
  await button('Search').click();
  await page.locator('input:visible').first().fill('Worlds');
  await page.waitForFunction(() =>
    document.body.innerText.includes('Worlds in Motion')
  );
  await remote('ArrowDown', 'Enter');
  await button('Play S01E01').click();
  await page.waitForFunction((cue) => {
    const v = document.querySelector('video');
    return (
      v?.currentTime > 0 &&
      !v.error &&
      Array.from(v.textTracks).some(
        (t) => t.mode === 'showing' && t.activeCues?.[0]?.text === cue
      )
    );
  }, cue);
  assert.deepEqual(external, [
    catalog + 'series/tt9999777:1:1.json',
    files + 10,
    files + 11,
  ]);
  await page.mouse.move(360, 200);
  await button('Subtitles').click();
  await page.getByRole('menuitem', { name: 'English OpenSubtitles' }).waitFor();
  await page.getByRole('menuitem', { name: 'Off' }).click();
  await page.waitForFunction(() =>
    Array.from(document.querySelector('video').textTracks).every(
      (t) => t.mode !== 'showing'
    )
  );
});

test('LG · a manual Off while the provider is responding prevents any file download', async (t) => {
  const { promise, resolve } = Promise.withResolvers();
  const { page, button, external, enable } = await subtitles(t, {
    hold: promise,
  });
  try {
    await enable();
    const pending = page.waitForRequest(catalog + 'movie/tt9999777.json', {
      timeout: 8000,
    });
    await button('Play').click();
    await pending;
    await page.mouse.move(360, 200);
    await button('Subtitles').click();
    await page.getByRole('menuitem', { name: 'Off' }).click();
  } finally {
    resolve();
  }
  await page.waitForFunction(
    () => document.querySelector('video')?.currentTime > 4
  );
  assert.deepEqual(external, [catalog + 'movie/tt9999777.json']);
  assert.equal(
    await page
      .locator('video')
      .first()
      .evaluate((v) =>
        Array.from(v.textTracks).some((t) => t.mode === 'showing')
      ),
    false
  );
});

test('LG · keep a working forced track when the full English search has no match', async (t) => {
  const { page, api, button, external, enable } = await subtitles(t, {
    empty: true,
  });
  api.badCaption = false;
  await page.route(
    'https://tv.test/jellyfin/Items/moon/PlaybackInfo**',
    (route) => {
      const request = route.request();
      if (request.method() !== 'POST' || request.postDataJSON()?.SkipSubtitles)
        return route.fallback();
      const version = versions('vtt').at(-1);
      version.MediaStreams.at(-1).IsForced = true;
      return route.fulfill({
        headers,
        json: { PlaySessionId: 'sample', MediaSources: [version] },
      });
    }
  );
  await enable();
  await button('Play').click();
  await page
    .getByText('No full English subtitles found. Try another version.')
    .first()
    .waitFor();
  assert.deepEqual(external, [catalog + 'movie/tt9999777.json']);
  await page.waitForFunction(() => {
    const v = document.querySelector('video');
    return (
      v?.currentTime > 2 &&
      !v.paused &&
      Array.from(v.textTracks).some(
        (t) => t.mode === 'showing' && t.cues?.length > 0
      )
    );
  });
});

test('LG · no lookup without consent or with working late English, and the switch is local to a viewer', async (t) => {
  const {
    page,
    button,
    remote,
    external,
    enable,
    api,
    choose,
    home,
    settings,
  } = await subtitles(t);
  await button('Play').click();
  await page.waitForFunction(
    () => document.querySelector('video')?.currentTime > 2.8
  );
  await remote('Back');
  await home();
  assert.deepEqual(external, []);
  await enable();
  api.badCaption = false;
  await page
    .getByRole('button', { name: /^(Play$|Resume from)/ })
    .first()
    .click();
  await page.waitForFunction(() => {
    const v = document.querySelector('video');
    return (
      v?.currentTime > 5 &&
      Array.from(v.textTracks).some(
        (t) => t.mode === 'showing' && t.cues?.length > 0
      )
    );
  });
  assert.deepEqual(external, []);
  await remote('Back');
  await home();
  await choose();
  await remote('Enter');
  await home();
  assert.equal(await (await settings()).isChecked(), false);
});
