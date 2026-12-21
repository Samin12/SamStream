// SPDX-License-Identifier: AGPL-3.0-only
// Exercise the installable IPK with a TV host stub, a remote, Chromium's
// actual media element and a fictional server. Never reaches a real account.
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { setup } from './setup.mjs';
import { base } from './server.mjs';
import { vp9 } from './compat.mjs';

test(
  vp9
    ? 'offline · report missing H.264 support, offer both formats and return with Back'
    : 'offline · remote navigation, both packaged movies, captions, pause and LG Back',
  async (t) => {
    const { api, page, screen, remote, focus, shot } = await setup(t);
    assert.match(await focus(), /Quick Connect/);
    await page.getByText('Watch on this TV').waitFor();
    await shot('welcome');
    await remote('ArrowRight', 'Enter');
    await screen('sample');
    if (vp9) {
      await page.getByRole('alert').waitFor();
      assert.match(
        await page.getByRole('alert').innerText(),
        /MKV sample. Try MP4/
      );
      assert.equal(await focus(), 'Try MP4');
      await remote('Enter');
      await page.getByRole('alert').waitFor();
      assert.match(
        await page.getByRole('alert').innerText(),
        /MP4 sample. Try MKV/
      );
      assert.equal(await focus(), 'Try MKV');
      await remote('Back');
      await screen('welcome');
      assert.deepEqual(api.requests, []);
      return;
    }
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
  }
);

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

test('Continue watching · remove a whole series, undo even the last item and keep removals after a reload', async (t) => {
  const { page, api, remote, home, focus, shot } = await setup(t, {
    saved: true,
  });
  api.resumeEpisode = true;
  api.nextEpisode = true;
  await remote('Enter');
  await home();
  const row = page.locator('[data-row="resume"]');
  const cards = row.locator('[data-ui="wide-card-title"]');
  const edit = row.getByRole('button', { name: 'Edit' });
  const editor = page.locator('[data-name="continue-editor"]');
  await edit.waitFor();
  await row.getByText('Worlds in Motion').waitFor();
  assert.deepEqual(await cards.allTextContents(), [
    'Worlds in Motion',
    'Red Planet',
  ]);
  await row.locator('[data-ui="wide-card"] button').first().focus();
  await remote('ArrowUp');
  assert.equal(await focus(), 'Edit');
  await remote('Enter');
  await editor.waitFor();
  assert.match(await focus(), /Worlds in Motion.*Remove/);
  await remote('Enter');
  assert.match(await focus(), /Worlds in Motion.*Undo/);
  assert.deepEqual(await cards.allTextContents(), ['Red Planet']);
  await shot('continue-editor');
  await remote('ArrowDown', 'Enter');
  assert.match(await focus(), /Red Planet.*Undo/);
  assert.equal(await row.count(), 0);
  await remote('Enter');
  assert.deepEqual(await cards.allTextContents(), ['Red Planet']);
  await remote('Back');
  await editor.waitFor({ state: 'hidden' });
  assert.equal(await focus(), 'Edit');
  // A different episode offered by Next Up alone stays hidden.
  api.resumeEpisode = false;
  await page.reload();
  await home();
  await edit.waitFor();
  assert.deepEqual(await cards.allTextContents(), ['Red Planet']);
  await edit.click();
  await editor.getByRole('button', { name: /Red Planet.*Remove/ }).click();
  await editor.getByRole('button', { name: 'Done' }).click();
  await editor.waitFor({ state: 'hidden' });
  assert.equal(await row.count(), 0);
  assert.deepEqual(api.files, []);
});

test('Continue watching · editing a separate Next up row also clears its featured preview', async (t) => {
  const { page, api, remote, home } = await setup(t, { saved: true });
  api.nextEpisode = true;
  await remote('Enter');
  await home();
  // Reopen this fictional profile with the split rows and focus-following hero.
  await page.evaluate(() => {
    const main = Object.keys(localStorage).find((key) =>
      key.includes('.main:')
    );
    localStorage.setItem(
      main.split(':')[0] + ':display:aiostreams-web',
      JSON.stringify({
        saved: '1',
        mergeNextUp: '0',
        featured: 'resume,next-up',
        heroMode: 'follow',
      })
    );
  });
  await page.reload();
  const next = page.locator('[data-row="next-up"]');
  const hero = page.locator('[data-follow] [data-ui="hero-title"]');
  await next.getByRole('button', { name: /Worlds in Motion/ }).focus();
  await hero.getByText('Worlds in Motion').waitFor();
  await next.getByRole('button', { name: 'Edit' }).click();
  const editor = page.locator('[data-name="continue-editor"]');
  await editor
    .getByRole('button', { name: /Worlds in Motion.*Remove/ })
    .click();
  await editor.getByRole('button', { name: 'Done' }).click();
  await editor.waitFor({ state: 'hidden' });
  assert.equal(await next.count(), 0);
  await hero.getByText('Red Planet').waitFor();
  assert.deepEqual(api.files, []);
});

test('Continue watching · a held OK can remove and undo Next Up without progress or a rating', async (t) => {
  const { page, api, remote, home, focus } = await setup(t, { saved: true });
  api.nextEpisode = true;
  await remote('Enter');
  await home();
  const row = page.locator('[data-row="resume"]');
  const episode = row.getByRole('button', { name: /Worlds in Motion/ });
  await episode.focus();
  await page.keyboard.down('Enter');
  const remove = page.getByRole('menuitem', {
    name: 'Remove from continue watching',
  });
  await remove.waitFor();
  await page.keyboard.up('Enter');
  await remove.focus();
  await remote('Enter');
  await episode.waitFor({ state: 'hidden' });
  assert.equal(await focus(), 'Undo');
  await remote('Enter');
  await episode.waitFor();
  assert.deepEqual(api.files, []);
});

test('Continue watching · a guest keeps the episode and position until real playback brings the show back', async (t) => {
  const { page, api, remote, home, add, choose, button } = await setup(t, {
    saved: true,
  });
  api.single = true;
  api.resumeEpisode = true;
  await add();
  const row = page.locator('[data-row="resume"]');
  const findShow = async () => {
    await button('Search').click();
    await page.locator('input:visible').first().fill('Worlds');
    await page
      .locator(
        '[data-page="search"]:not([aria-hidden="true"]) [data-ui="search-results"]'
      )
      .getByText('Worlds in Motion')
      .filter({ visible: true })
      .first()
      .click();
  };
  await findShow();
  await button('Play S01E01').click();
  await page.waitForFunction(
    () => document.querySelector('video')?.currentTime > 2
  );
  await remote('Back');
  await button('Resume S01E01').waitFor();
  await button('Home').click();
  await row.getByRole('button', { name: 'Edit' }).click();
  const editor = page.locator('[data-name="continue-editor"]');
  await editor
    .getByRole('button', { name: /Worlds in Motion.*Remove/ })
    .click();
  await editor.getByRole('button', { name: 'Done' }).click();
  await editor.waitFor({ state: 'hidden' });
  assert.equal(await row.count(), 0);
  await choose();
  await remote('Enter');
  await home();
  await row.getByText('Worlds in Motion').waitFor();
  await choose();
  await remote('ArrowRight', 'Enter');
  await home();
  assert.equal(await row.count(), 0);
  await findShow();
  await button('Resume S01E01').waitFor();
  await button('Versions').click();
  await page
    .getByText('English · Full captions')
    .filter({ visible: true })
    .first()
    .waitFor();
  await remote('Back');
  await button('Home').click();
  assert.equal(await row.count(), 0);
  await findShow();
  await button('Resume S01E01').click();
  await page.waitForFunction(
    () => document.querySelector('video')?.readyState >= 2
  );
  assert.ok(
    await page
      .locator('video')
      .first()
      .evaluate((v) => v.currentTime >= 1.6)
  );
  await remote('Back');
  await button('Home').click();
  await row.getByRole('button', { name: /Worlds in Motion/ }).waitFor();

  // Marking this episode watched also advances the local show's timestamp.
  // The next episode must stay hidden until a real play or explicit Undo.
  await row.getByRole('button', { name: 'Edit' }).click();
  await editor
    .getByRole('button', { name: /Worlds in Motion.*Remove/ })
    .click();
  await editor.getByRole('button', { name: 'Done' }).click();
  await editor.waitFor({ state: 'hidden' });
  await findShow();
  await button('Resume S01E01').waitFor();
  await page
    .locator(
      '[data-page="item"]:not([aria-hidden="true"]) [data-ui="episode-card"], [data-page="item"]:not([aria-hidden="true"]) [data-ui="episode-list-item"]'
    )
    .first()
    .click({ button: 'right' });
  await page
    .getByRole('menuitem', { name: 'Mark watched', exact: true })
    .click();
  await button('Play S01E02').waitFor();
  await button('Home').click();
  await home();
  assert.equal(
    await row.getByRole('button', { name: /Worlds in Motion/ }).count(),
    0
  );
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
  // Chromium 94 has no native inert support. The retained home page must
  // stay hidden from accessibility tools while the item is on top.
  await page
    .locator('[data-page="home"][aria-hidden="true"]')
    .waitFor({ state: 'attached' });
  await button('Play').waitFor();
  assert.equal(
    await page.getByRole('button', { name: 'Play', exact: true }).count(),
    1
  );
  await button('Play').click();
  await english(page);
  assert.ok(
    api.files.length > 0 &&
      api.files.every((r) => r.path === '/clip/preferred.mkv')
  );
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
  const metadata = api.requests.filter((r) => r.path.endsWith('/PlaybackInfo'));
  assert.ok(metadata[0].skipSubtitles);
  assert.ok(metadata.some((r) => !r.skipSubtitles && r.media === 'preferred'));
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

test('Play asks before a known non-English version and recovers from an empty result', async (t) => {
  // A CSS :has() in document.querySelector throws on webOS 23. Reproduce
  // that limit even on current test browsers while clicking inside a modal.
  const { page, api, button, add } = await setup(t, { saved: true });
  await page.evaluate(() => {
    if (!CSS.supports('selector(:has(*))')) return;
    const query = document.querySelector.bind(document);
    document.querySelector = (selector) => {
      if (selector.includes(':has(')) {
        throw new DOMException(
          'Unsupported selector on webOS 23',
          'SyntaxError'
        );
      }
      return query(selector);
    };
  });
  api.frenchOnly = true;
  await add();
  await button('Play').click();
  await page.waitForFunction(() =>
    document.body.innerText.includes('French original')
  );
  assert.deepEqual(api.files, []);
  api.empty = true;
  await button('Search again').click();
  await page.getByText('No versions were found.').first().waitFor();
  api.empty = false;
  api.frenchOnly = false;
  await button('Search again').click();
  await page.waitForFunction(() =>
    document.body.innerText.includes('English · Full captions')
  );
  assert.ok(
    api.requests.filter((r) => r.refresh && r.path.endsWith('/PlaybackInfo'))
      .length >= 2
  );
  assert.deepEqual(api.files, []);
});

test('viewer controls · reject duplicate names, change avatar, keep on Back, remove only the local viewer', async (t) => {
  const { page, button, screen, add, choose, remote, home, shot } = await setup(
    t,
    { saved: true }
  );
  await add();
  await button('More info').click();
  await button('Add favorite').click();
  await button('Remove favorite').waitFor();
  await choose();
  await button('Manage profiles').click();
  await screen('manage');
  await remote('ArrowRight', 'Enter');
  await screen('edit');
  const field = page.getByLabel('Profile name');
  await field.fill('   my   profile  ');
  await button('Save profile').click();
  await page.getByRole('alert').waitFor();
  await field.fill('Arden');
  await button('Fern').click();
  await button('Save profile').click();
  await screen('manage');
  await page.getByText('Arden', { exact: true }).waitFor();
  await button('Done').click();
  await screen('choose');
  await shot('profiles');
  await remote('Enter');
  await home();
  await button('More info').click();
  await button('Remove favorite').waitFor();
  await choose();
  await button('Manage profiles').click();
  await screen('manage');
  await remote('ArrowRight', 'Enter');
  await screen('edit');
  assert.equal(await button('Fern').getAttribute('aria-pressed'), 'true');
  await button('Remove profile').click();
  await screen('remove');
  await page.getByText('Remove Arden?', { exact: true }).waitFor();
  await remote('Back');
  await screen('edit');
  assert.equal(await field.inputValue(), 'Arden');
  await button('Remove profile').click();
  await screen('remove');
  await button('Remove profile').click();
  await screen('manage');
  assert.equal(
    await page.locator('.lg-viewers .lg-face:not(.lg-plus)').count(),
    1
  );
  assert.equal(
    await page.evaluate(() =>
      Object.keys(localStorage).some((k) => k.endsWith(':library'))
    ),
    false
  );
  await button('Done').click();
  await screen('choose');
  await remote('Enter');
  await home();
  await button('Favorites').click();
  await page.waitForFunction(() =>
    document.body.innerText.includes('Fireline')
  );
});
